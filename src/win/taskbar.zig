//! The taskbar window: the speeds (and other chosen items) inside the
//! Windows taskbar.
//!
//! - Classic taskbar (Windows 10 and older): the window becomes a child of
//!   the band that holds the task list (ReBarWindow32), and the task list
//!   (MSTaskSwWClass) is shrunk to make room. Explorer widens the list
//!   again whenever buttons come and go, so every tick checks and shrinks
//!   it again. On close the list gets its full width back.
//! - Windows 11: the window becomes a child of Shell_TrayWnd and sits left
//!   of the notification area (or at the left end, by the Start button).
//! - Otherwise, or when embedding fails, a small floating window above the
//!   taskbar corner.
//!
//! The window is layered (a child layered window needs Windows 8 and the
//! manifest's Windows 8 entry). When explorer restarts our child window is
//! destroyed with its parent; the app recreates the taskbar window on
//! TaskbarCreated, and `tick` notices a lost window in any case.

const std = @import("std");
const w = @import("w32.zig");
const L = w.L;
const core = @import("core");
const render = @import("render.zig");
const platform = @import("platform.zig");
const plugins_mod = @import("plugins.zig");
const App = @import("app.zig").App;
const layout = core.taskbar_layout;
const units = core.units;
const i18n = core.i18n;
const host = core.plugin_host;
const Rect = core.snap.Rect;

const log = std.log.scoped(.taskbar);

pub const class_name = L("TrafficMonitorZigTaskbar");
const GWLP_USERDATA: i32 = -21;

/// Built-in items plus plugin items.
pub const max_cells = layout.Builtin.order.len + plugins_mod.max_rows;

// Sizes in DIP at the taskbar's DPI.
const font_dip = 12;
const row_dip = 17;
const pad_dip = 2;
const arrow_dip = 11;
const label_gap_dip = 6;
const corner_margin_dip = 8;
/// Floating: tries to embed again this often (ticks), e.g. when the app
/// started before explorer or explorer is still setting up its taskbar.
const retry_ticks = 5;

pub const Mode = enum { classic, win11, floating };

/// Why the window floats.
pub const FloatReason = enum { none, no_taskbar, embed_failed, no_room, present_failed };

const Source = union(enum) {
    builtin: layout.Builtin,
    plugin: host.ItemRef,
};

pub const Taskbar = struct {
    app: *App,
    hwnd: ?w.HWND = null,
    renderer: render.Renderer,
    mode: Mode = .floating,
    float_reason: FloatReason = .no_taskbar,
    dpi: u32 = w.USER_DEFAULT_SCREEN_DPI,

    // Explorer's windows; null when not found.
    shell: ?w.HWND = null,
    band: ?w.HWND = null,
    list: ?w.HWND = null,
    notify: ?w.HWND = null,
    start: ?w.HWND = null,
    /// The task list's full rectangle in band coordinates, restored on close.
    list_full: ?Rect = null,
    /// Where we last put the task list; any other rectangle means explorer
    /// laid it out again.
    list_set: ?Rect = null,

    /// Window position relative to its parent (screen when floating).
    pos: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    size: [2]i32 = .{ 0, 0 },
    arrange: layout.Arrange = .two_rows,
    n_cells: usize = 0,
    cells: [max_cells]render.TaskbarCell = undefined,
    sources: [max_cells]Source = undefined,
    text: [max_cells][2][plugins_mod.text_len * 3]u8 = undefined,

    /// The window was destroyed under us (explorer exited).
    lost: bool = false,
    ticks: u32 = 0,
    // Counters for the self-test.
    presents: u32 = 0,
    attaches: u32 = 0,

    var registered = false;

    pub fn create(app: *App) !*Taskbar {
        if (!registered) {
            const wc: w.WNDCLASSEXW = .{
                .style = w.CS_DBLCLKS,
                .lpfnWndProc = wndProc,
                .hInstance = app.hinst,
                .hCursor = w.LoadCursorW(null, w.IDC_ARROW),
                .lpszClassName = class_name,
            };
            if (w.RegisterClassExW(&wc) == 0) return error.RegisterClass;
            registered = true;
        }
        const tb = try app.gpa.create(Taskbar);
        errdefer app.gpa.destroy(tb);
        tb.* = .{
            .app = app,
            .renderer = try render.Renderer.initSized(std.mem.span(app.renderer.font_name), 1, .{
                .value = font_dip,
                .label = font_dip,
                .value_bold = false,
            }),
        };
        errdefer tb.renderer.deinit();
        // WM_NCCREATE stores `tb` and sets `tb.hwnd`.
        _ = w.CreateWindowExW(
            w.WS_EX_LAYERED | w.WS_EX_TOOLWINDOW | w.WS_EX_NOACTIVATE,
            class_name,
            i18n.get(app.lang, .app_name),
            w.WS_POPUP,
            0,
            0,
            1,
            1,
            null,
            null,
            app.hinst,
            tb,
        ) orelse return error.CreateWindow;
        if (app.plugins) |p| p.taskbar_hwnd = tb.hwnd;
        tb.attach();
        tb.rebuild();
        _ = w.ShowWindow(tb.hwnd.?, w.SW_SHOWNOACTIVATE);
        tb.redraw();
        return tb;
    }

    pub fn destroy(tb: *Taskbar) void {
        const gpa = tb.app.gpa;
        tb.restoreList();
        if (tb.app.plugins) |p| p.taskbar_hwnd = null;
        if (tb.hwnd) |h| {
            if (w.IsWindow(h) != 0) _ = w.DestroyWindow(h);
        }
        tb.renderer.deinit();
        gpa.destroy(tb);
    }

    // --- Finding the taskbar ----------------------------------------------------

    fn attach(tb: *Taskbar) void {
        tb.attaches += 1;
        tb.restoreList();
        tb.shell = null;
        tb.band = null;
        tb.list = null;
        tb.notify = null;
        tb.start = null;
        tb.list_full = null;
        tb.list_set = null;

        const shell = w.FindWindowW(L("Shell_TrayWnd"), null) orelse return tb.float(.no_taskbar);
        tb.shell = shell;
        tb.updateDpi();
        const win11 = w.FindWindowExW(shell, null, L("Windows.UI.Composition.DesktopWindowContentBridge"), null) != null and
            platform.windowsBuild() >= 22000;
        if (win11) {
            tb.notify = w.FindWindowExW(shell, null, L("TrayNotifyWnd"), null);
            tb.start = w.FindWindowExW(shell, null, L("Start"), null);
            if (!tb.embed(shell)) return tb.float(.embed_failed);
            tb.mode = .win11;
        } else {
            const band = w.FindWindowExW(shell, null, L("ReBarWindow32"), null) orelse
                w.FindWindowExW(shell, null, L("WorkerW"), null) orelse return tb.float(.embed_failed);
            const list = w.FindWindowExW(band, null, L("MSTaskSwWClass"), null) orelse
                w.FindWindowExW(band, null, L("MSTaskListWClass"), null) orelse return tb.float(.embed_failed);
            tb.band = band;
            tb.list = list;
            tb.notify = w.FindWindowExW(shell, null, L("TrayNotifyWnd"), null);
            if (!tb.embed(band)) return tb.float(.embed_failed);
            tb.mode = .classic;
        }
        tb.float_reason = .none;
        log.info("embedded in the {t} taskbar", .{tb.mode});
    }

    /// Makes the window a child of `parent` (a window of explorer's).
    fn embed(tb: *Taskbar, parent: w.HWND) bool {
        const hwnd = tb.hwnd.?;
        const style: u32 = @truncate(@as(usize, @bitCast(w.GetWindowLongPtrW(hwnd, w.GWL_STYLE))));
        _ = w.SetWindowLongPtrW(hwnd, w.GWL_STYLE, @intCast((style & ~w.WS_POPUP) | w.WS_CHILD));
        _ = w.SetParent(hwnd, parent);
        if (w.GetParent(hwnd) != parent) {
            log.warn("could not join the taskbar", .{});
            _ = w.SetWindowLongPtrW(hwnd, w.GWL_STYLE, @intCast(style));
            return false;
        }
        return true;
    }

    fn float(tb: *Taskbar, reason: FloatReason) void {
        const hwnd = tb.hwnd.?;
        tb.restoreList();
        tb.list_full = null;
        tb.list_set = null;
        if (tb.mode != .floating or w.GetParent(hwnd) != null) {
            _ = w.SetParent(hwnd, null);
            const style: u32 = @truncate(@as(usize, @bitCast(w.GetWindowLongPtrW(hwnd, w.GWL_STYLE))));
            _ = w.SetWindowLongPtrW(hwnd, w.GWL_STYLE, @intCast((style & ~w.WS_CHILD) | w.WS_POPUP));
        }
        const changed = tb.mode != .floating or tb.float_reason != reason;
        tb.mode = .floating;
        tb.float_reason = reason;
        if (reason == .no_taskbar) tb.updateDpi();
        if (changed) log.info("floating ({t})", .{reason});
    }

    fn updateDpi(tb: *Taskbar) void {
        var dpi: u32 = 0;
        if (tb.shell) |s| {
            if (tb.app.get_dpi_for_window) |f| dpi = f(s);
        }
        if (dpi == 0) {
            if (w.GetDC(null)) |dc| {
                dpi = @intCast(@max(w.GetDeviceCaps(dc, w.LOGPIXELSX), 0));
                _ = w.ReleaseDC(null, dc);
            }
        }
        if (dpi == 0) dpi = w.USER_DEFAULT_SCREEN_DPI;
        if (dpi != tb.dpi or tb.renderer.scale != scaleFor(dpi)) {
            tb.dpi = dpi;
            tb.renderer.setScale(scaleFor(dpi)) catch {};
        }
    }

    fn scaleFor(dpi: u32) f32 {
        return @as(f32, @floatFromInt(dpi)) / 96.0;
    }

    fn px(tb: *const Taskbar, dip: i32) i32 {
        return tb.renderer.px(dip);
    }

    /// Gives the task list its full size back.
    fn restoreList(tb: *Taskbar) void {
        const list = tb.list orelse return;
        const full = tb.list_full orelse return;
        if (w.IsWindow(list) == 0) return;
        if (tb.list_set) |set| {
            // Only undo our own change.
            if (!std.meta.eql(clientRect(list, tb.band.?), set)) return;
        }
        _ = w.MoveWindow(list, full.left, full.top, full.width(), full.height(), 1);
        tb.list_set = null;
    }

    // --- Items and layout ---------------------------------------------------------

    fn unitOptions(tb: *const Taskbar) units.Options {
        var o = tb.app.unitOptions();
        o.short = tb.app.settings.tbar_speed_short_mode;
        return o;
    }

    /// Collects the items and works out the window's size.
    pub fn rebuild(tb: *Taskbar) void {
        const st = &tb.app.settings;
        var n: usize = 0;
        var bbuf: [layout.Builtin.order.len]layout.Builtin = undefined;
        for (layout.builtinsFromMask(st.tbar_display_item, &bbuf)) |b| {
            tb.sources[n] = .{ .builtin = b };
            n += 1;
        }
        if (tb.app.plugins) |p| {
            outer: for (p.mgr.plugins.items, 0..) |*pl, pi| {
                if (!pl.active()) continue;
                for (pl.items.items, 0..) |it, ii| {
                    if (n == max_cells) break :outer;
                    if (!st.tbar_plugin_items.contains(it.id)) continue;
                    tb.sources[n] = .{ .plugin = .{ .plugin = @intCast(pi), .item = @intCast(ii) } };
                    n += 1;
                }
            }
        }
        // Always show something.
        if (n == 0) {
            tb.sources[0] = .{ .builtin = .up };
            tb.sources[1] = .{ .builtin = .down };
            n = 2;
        }
        tb.n_cells = n;

        var widths: [max_cells]i32 = undefined;
        for (tb.sources[0..n], 0..) |src, i| widths[i] = tb.cellWidth(src);

        const m: layout.Metrics = .{ .row_h = tb.px(row_dip), .gap = tb.px(st.tbar_item_space), .pad = tb.px(pad_dip) };
        tb.arrange = tb.chooseArrange(m);
        var rects: [max_cells]Rect = undefined;
        tb.size = layout.arrange(widths[0..n], tb.arrange, m, rects[0..n]);
        for (rects[0..n], tb.sources[0..n], 0..) |r, src, i| {
            tb.cells[i] = .{
                .x = r.left,
                .y = r.top,
                .w = r.width(),
                .h = r.height(),
                .kind = switch (src) {
                    .builtin => |b| switch (b) {
                        .up => .up,
                        .down => .down,
                        else => .text,
                    },
                    .plugin => |ref| if (tb.app.plugins.?.mgr.item(ref).custom_draw) .custom else .text,
                },
            };
        }
        tb.adjust();
    }

    /// After a settings change: the new layout may fit where the old one
    /// did not.
    pub fn settingsChanged(tb: *Taskbar) void {
        if (tb.mode == .floating and tb.float_reason == .no_room) tb.attach();
        tb.rebuild();
        tb.redraw();
    }

    fn chooseArrange(tb: *const Taskbar, m: layout.Metrics) layout.Arrange {
        if (tb.mode == .classic) {
            const band = clientRect(tb.band.?, null);
            if (band.height() > band.width()) return .column;
            if (band.height() < m.row_h * 2 + m.pad * 2) return .one_row;
        }
        if (tb.mode == .win11) {
            const r = windowRect(tb.shell.?);
            if (r.height() < m.row_h * 2 + m.pad * 2) return .one_row;
        }
        return if (tb.app.settings.tbar_horizontal_arrange) .one_row else .two_rows;
    }

    fn widest(tb: *Taskbar, samples: []const []const u8, kind: render.Renderer.FontKind) i32 {
        var best: i32 = 0;
        for (samples) |s| best = @max(best, tb.renderer.measure(s, kind));
        return best;
    }

    fn rateTemplate(tb: *Taskbar) i32 {
        const o = tb.unitOptions();
        var b: [3][32]u8 = undefined;
        const samples = [_][]const u8{
            units.formatRate(&b[0], 1000 * 1024 - 1, o),
            units.formatRate(&b[1], 1000 * 1024 * 1024 - 1, o),
            units.formatRate(&b[2], 1000 * 1024 * 1024 * 1024 - 1, o),
        };
        return tb.widest(&samples, .value);
    }

    fn cellWidth(tb: *Taskbar, src: Source) i32 {
        const lang = tb.app.lang;
        const gap = tb.px(label_gap_dip);
        switch (src) {
            .builtin => |b| switch (b) {
                .up, .down => return tb.px(arrow_dip) + tb.rateTemplate(),
                .total => return tb.renderer.measure(i18n.utf8(lang, .label_total), .label) + gap + tb.rateTemplate(),
                .cpu, .memory => {
                    var pb: [16]u8 = undefined;
                    const pct = units.formatPercent(&pb, 100, tb.app.settings.hide_percent);
                    const label = if (b == .cpu) i18n.utf8(lang, .label_cpu) else i18n.utf8(lang, .label_mem);
                    return tb.renderer.measure(label, .label) + gap + tb.renderer.measure(pct, .value);
                },
                .cpu_temp => {
                    var tb_: [16]u8 = undefined;
                    return tb.renderer.measure(i18n.utf8(lang, .label_temp), .label) + gap + tb.renderer.measure(core.sensor.format(&tb_, 100, false), .value);
                },
                .today => {
                    var sb: [32]u8 = undefined;
                    const size = units.formatSize(&sb, 1000 * 1024 * 1024 * 1024 - 1, .{ .short = true });
                    return tb.renderer.measure(i18n.utf8(lang, .label_today), .label) + gap + tb.renderer.measure(size, .value);
                },
            },
            .plugin => |ref| {
                const p = tb.app.plugins.?;
                const it = p.mgr.item(ref);
                if (it.custom_draw) return tb.px(if (it.width_dip > 0) it.width_dip else 60);
                var lb: [plugins_mod.text_len * 3]u8 = undefined;
                var vb: [plugins_mod.text_len * 3]u8 = undefined;
                const label = p.textUtf8(ref, .label, &lb) orelse "";
                const sample = p.textUtf8(ref, .sample, &vb) orelse p.textUtf8(ref, .value, &vb) orelse "";
                const lw = tb.renderer.measure(label, .label);
                return lw + (if (lw > 0) gap else 0) + tb.renderer.measure(sample, .value);
            },
        }
    }

    /// Puts the window (and the shrunk task list) in place.
    pub fn adjust(tb: *Taskbar) void {
        const hwnd = tb.hwnd orelse return;
        const st = &tb.app.settings;
        const size = tb.size;
        switch (tb.mode) {
            .classic => {
                const band = tb.band.?;
                const list = tb.list.?;
                const cur = clientRect(list, band);
                // Explorer laid the list out again (buttons changed, the
                // taskbar moved or resized): that is its full size now.
                if (tb.list_set == null or !std.meta.eql(cur, tb.list_set.?)) tb.list_full = cur;
                const bc = clientRect(band, null);
                const placed = layout.Classic.place(.{
                    .band = bc,
                    .list = tb.list_full.?,
                    .size = size,
                    .on_left = st.tbar_wnd_on_left,
                    .horizontal = bc.width() >= bc.height(),
                    .offset_x = tb.px(st.tbar_offset_x),
                    .offset_y = tb.px(st.tbar_offset_y),
                    .gap = tb.px(2),
                }) orelse {
                    tb.float(.no_room);
                    return tb.adjust();
                };
                if (!std.meta.eql(cur, placed.list)) {
                    const l = placed.list;
                    _ = w.MoveWindow(list, l.left, l.top, l.width(), l.height(), 1);
                }
                tb.list_set = placed.list;
                tb.moveTo(placed.window, null);
            },
            .win11 => {
                const shell = tb.shell.?;
                const centered = platform.taskbarCentered();
                const widgets_shown = platform.taskbarWidgets();
                const on_left = st.tbar_wnd_on_left and centered;
                const r = layout.Win11.place(.{
                    .taskbar = windowRect(shell),
                    .notify = if (tb.notify) |n| windowRect(n) else null,
                    .start = if (tb.start) |s| windowRect(s) else null,
                    .size = size,
                    .centered = centered,
                    .widgets = if (on_left) widgets_shown else st.tbar_avoid_widgets and widgets_shown,
                    .on_left = st.tbar_wnd_on_left,
                    .next_to_start = st.tbar_wnd_snap,
                    .widgets_space = tb.px(st.tbar_left_space_win11),
                    .clock_space = tb.px(st.tbar_right_space_win11),
                    .offset_x = tb.px(st.tbar_offset_x),
                    .offset_y = tb.px(st.tbar_offset_y),
                    .gap = tb.px(2),
                });
                // Win11.place is relative to the taskbar's window rectangle;
                // a child is placed in client coordinates.
                const tr = windowRect(shell);
                var pt: w.POINT = .{ .x = tr.left + r.left, .y = tr.top + r.top };
                _ = w.ScreenToClient(shell, &pt);
                tb.moveTo(r.moveTo(pt.x, pt.y), w.HWND_TOP);
            },
            .floating => tb.moveTo(tb.floatingRect(), w.HWND_TOPMOST),
        }
        _ = hwnd;
    }

    /// Floating: above the notification area when there is a taskbar,
    /// otherwise the bottom-right corner of the primary work area.
    fn floatingRect(tb: *const Taskbar) Rect {
        const ww = tb.size[0];
        const wh = tb.size[1];
        const margin = tb.px(corner_margin_dip);
        var mi: w.MONITORINFO = .{};
        const mon = w.MonitorFromPoint(.{ .x = 0, .y = 0 }, w.MONITOR_DEFAULTTOPRIMARY);
        if (mon == null or w.GetMonitorInfoW(mon.?, &mi) == 0) {
            return .{ .left = 0, .top = 0, .right = ww, .bottom = wh };
        }
        const work = toRect(mi.rcWork);
        const x = work.right - ww - margin;
        const y = work.bottom - wh - margin;
        return .{ .left = x, .top = y, .right = x + ww, .bottom = y + wh };
    }

    fn moveTo(tb: *Taskbar, r: Rect, z: ?w.HWND) void {
        tb.pos = r;
        const flags: u32 = w.SWP_NOACTIVATE | (if (z == null and tb.mode == .classic) w.SWP_NOZORDER else 0);
        _ = w.SetWindowPos(tb.hwnd.?, z, r.left, r.top, r.width(), r.height(), flags);
    }

    // --- Drawing ------------------------------------------------------------------

    pub fn redraw(tb: *Taskbar) void {
        const hwnd = tb.hwnd orelse return;
        if (tb.lost) return;
        const app = tb.app;
        const m = &app.model;
        const o = tb.unitOptions();
        const lang = app.lang;
        for (tb.sources[0..tb.n_cells], 0..) |src, i| {
            const cell = &tb.cells[i];
            const buf = &tb.text[i];
            cell.label = "";
            cell.value = "";
            switch (src) {
                .builtin => |b| switch (b) {
                    .up => cell.value = units.formatRate(&buf[1], m.tx_rate, o),
                    .down => cell.value = units.formatRate(&buf[1], m.rx_rate, o),
                    .total => {
                        cell.label = i18n.utf8(lang, .label_total);
                        cell.value = units.formatRate(&buf[1], m.tx_rate +| m.rx_rate, o);
                    },
                    .cpu => {
                        cell.label = i18n.utf8(lang, .label_cpu);
                        cell.value = if (m.cpu_percent) |c| units.formatPercent(&buf[1], c, app.settings.hide_percent) else "-";
                    },
                    .cpu_temp => {
                        cell.label = i18n.utf8(lang, .label_temp);
                        cell.value = core.sensor.format(&buf[1], app.cpuTemp(), false);
                    },
                    .memory => {
                        cell.label = i18n.utf8(lang, .label_mem);
                        cell.value = if (m.memory) |mem| units.formatPercent(&buf[1], mem.percent(), app.settings.hide_percent) else "-";
                    },
                    .today => {
                        const t = m.todayTotals();
                        cell.label = i18n.utf8(lang, .label_today);
                        cell.value = units.formatSize(&buf[1], t.up_bytes +| t.down_bytes, .{ .short = true });
                    },
                },
                .plugin => |ref| {
                    const p = app.plugins.?;
                    if (!p.mgr.itemActive(ref)) {
                        // The plugin crashed: leave the cell empty.
                        cell.kind = .text;
                        continue;
                    }
                    if (cell.kind == .text) {
                        cell.label = p.textUtf8(ref, .label, &buf[0]) orelse "";
                        cell.value = p.textUtf8(ref, .value, &buf[1]) orelse "";
                    }
                },
            }
        }
        const floating = tb.mode == .floating;
        const frame: render.TaskbarFrame = .{
            .cells = tb.cells[0..tb.n_cells],
            .dark = if (floating) app.dark else platform.taskbarDark(),
            .panel = floating,
            .palette = .get(app.dark, app.accent),
            .custom = .{ .ctx = tb, .draw = drawCustom },
        };
        tb.renderer.drawTaskbar(tb.size[0], tb.size[1], &frame) catch |e| {
            log.warn("drawing failed: {t}", .{e});
            return;
        };
        if (tb.renderer.presentInPlace(hwnd)) {
            tb.presents +%= 1;
        } else if (tb.mode != .floating) {
            // A child layered window needs Windows 8; float instead.
            log.warn("showing the embedded window failed ({d}); floating", .{w.GetLastError()});
            tb.float(.present_failed);
            tb.rebuild();
            tb.redraw();
        }
    }

    fn drawCustom(ctx: *anyopaque, i: usize, t: *const render.Target) void {
        const tb: *Taskbar = @ptrCast(@alignCast(ctx));
        switch (tb.sources[i]) {
            .plugin => |ref| if (tb.app.plugins) |p| p.drawItem(ref, t),
            .builtin => {},
        }
    }

    // --- Upkeep -----------------------------------------------------------------

    /// Once per sample. Returns false when the window is gone and the
    /// taskbar window has to be created again.
    pub fn tick(tb: *Taskbar) bool {
        tb.ticks +%= 1;
        const hwnd = tb.hwnd orelse return false;
        if (tb.lost or w.IsWindow(hwnd) == 0) return false;
        switch (tb.mode) {
            .classic, .win11 => {
                if (w.IsWindow(tb.shell) == 0) return false;
                if (tb.mode == .classic and (w.IsWindow(tb.list) == 0 or w.IsWindow(tb.band) == 0)) return false;
                const old_dpi = tb.dpi;
                tb.updateDpi();
                if (old_dpi != tb.dpi) tb.rebuild() else tb.adjust();
            },
            .floating => {
                // No taskbar yet, or explorer still building it: try again.
                // A window that cannot be shown inside it, or did not fit,
                // stays floating until the settings change.
                if (tb.float_reason != .present_failed and tb.float_reason != .no_room and tb.ticks % retry_ticks == 0 and w.FindWindowW(L("Shell_TrayWnd"), null) != null) {
                    tb.attach();
                    tb.rebuild();
                } else {
                    // Stay above the taskbar when it comes forward.
                    tb.adjust();
                }
            },
        }
        tb.redraw();
        return true;
    }

    /// The item under a point in the window's client area.
    fn itemAt(tb: *const Taskbar, x: i32, y: i32) ?host.ItemRef {
        for (tb.cells[0..tb.n_cells], tb.sources[0..tb.n_cells]) |c, src| {
            if (x >= c.x and x < c.x + c.w and y >= c.y and y < c.y + c.h) {
                return switch (src) {
                    .plugin => |ref| ref,
                    .builtin => null,
                };
            }
        }
        return null;
    }

    fn pluginMouse(tb: *Taskbar, ev: core.plugin_abi.MouseEvent, lp: w.LPARAM) bool {
        const p = tb.app.plugins orelse return false;
        const x = w.xParam(lp);
        const y = w.yParam(lp);
        const ref = tb.itemAt(x, y) orelse return false;
        const handled = p.mgr.mouse(ref, ev, x, y, @ptrCast(tb.hwnd), core.plugin_abi.mouse_flag_taskbar);
        if (handled) tb.redraw();
        return handled;
    }

    fn handle(tb: *Taskbar, msg: u32, wp: w.WPARAM, lp: w.LPARAM) ?w.LRESULT {
        _ = wp;
        switch (msg) {
            w.WM_RBUTTONUP => if (!tb.pluginMouse(.right_click, lp)) tb.app.showMenu(),
            w.WM_LBUTTONUP => _ = tb.pluginMouse(.left_click, lp),
            w.WM_LBUTTONDBLCLK => if (!tb.pluginMouse(.double_click, lp)) tb.app.runDoubleClick(tb.app.settings.tbar_double_click_action),
            // Destroyed with explorer's window: the app makes a new one.
            w.WM_DESTROY => tb.lost = true,
            else => return null,
        }
        return 0;
    }

    /// For the self-test: the task list's screen rectangle (classic).
    pub fn listScreenRect(tb: *const Taskbar) ?Rect {
        const l = tb.list orelse return null;
        if (w.IsWindow(l) == 0) return null;
        return windowRect(l);
    }

    pub fn screenRect(tb: *const Taskbar) Rect {
        return windowRect(tb.hwnd.?);
    }
};

fn wndProc(hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) callconv(.winapi) w.LRESULT {
    if (msg == 0x0081) { // WM_NCCREATE
        const cs: *const ?*Taskbar = @ptrFromInt(@as(usize, @bitCast(lp)));
        if (cs.*) |tb| {
            tb.hwnd = hwnd;
            _ = w.SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(tb)));
        }
        return w.DefWindowProcW(hwnd, msg, wp, lp);
    }
    const ptr: usize = @bitCast(w.GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (ptr != 0) {
        const tb: *Taskbar = @ptrFromInt(ptr);
        if (msg == w.WM_NCDESTROY) {
            _ = w.SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            tb.lost = true;
        } else if (tb.handle(msg, wp, lp)) |r| return r;
    }
    return w.DefWindowProcW(hwnd, msg, wp, lp);
}

fn toRect(r: w.RECT) Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

fn windowRect(hwnd: w.HWND) Rect {
    var r: w.RECT = .{};
    _ = w.GetWindowRect(hwnd, &r);
    return toRect(r);
}

/// `hwnd`'s rectangle in `parent`'s client coordinates, or its own client
/// rectangle when `parent` is null.
fn clientRect(hwnd: w.HWND, parent: ?w.HWND) Rect {
    if (parent) |p| {
        const r = windowRect(hwnd);
        var a: w.POINT = .{ .x = r.left, .y = r.top };
        var b: w.POINT = .{ .x = r.right, .y = r.bottom };
        _ = w.ScreenToClient(p, &a);
        _ = w.ScreenToClient(p, &b);
        return .{ .left = a.x, .top = a.y, .right = b.x, .bottom = b.y };
    }
    var r: w.RECT = .{};
    _ = w.GetClientRect(hwnd, &r);
    return toRect(r);
}
