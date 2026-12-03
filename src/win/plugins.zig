//! Windows side of plugins: finding and loading the DLLs in
//! `<exe folder>\plugins`, the `ITrafficMonitor` and `IPluginDrawer`
//! objects handed to them, and drawing their items in the window.
//!
//! Every call into a plugin goes through `core.plugin_host.Manager`, which
//! guards it; the calls plugins make back into us (the host and drawer
//! methods below) only read our state and never fail.

const std = @import("std");
const w = @import("w32.zig");
const g = w.gdip;
const L = w.L;
const core = @import("core");
const render = @import("render.zig");
const abi = core.plugin_abi;
const host = core.plugin_host;
const guard = core.guard;
const units = core.units;
const i18n = core.i18n;

const log = std.log.scoped(.plugins);

/// What plugins can ask the host for. The app refreshes it every sample.
pub const Values = struct {
    up: u64 = 0,
    down: u64 = 0,
    cpu: ?f32 = null,
    memory: ?f32 = null,
    cpu_temp: ?f32 = null,
    today_up: u64 = 0,
    today_down: u64 = 0,
    unit: units.Options = .{},
    hide_percent: bool = false,
};

pub const Notify = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, msg: []const u16) void,
};

/// Rows shown in the window at most.
pub const max_rows = 16;
pub const text_len = 64;

const HostImpl = extern struct {
    base: abi.Host,
    owner: *Plugins,
};

const DrawerImpl = extern struct {
    base: abi.Drawer,
    owner: *Plugins,
};

pub const Plugins = struct {
    gpa: std.mem.Allocator,
    mgr: host.Manager,
    host: HostImpl,
    drawer: DrawerImpl,

    hwnd: ?w.HWND = null,
    /// The taskbar window while it exists.
    taskbar_hwnd: ?w.HWND = null,
    dpi: u32 = w.USER_DEFAULT_SCREEN_DPI,
    /// ARGB.
    accent: u32 = 0xFF2F80ED,
    lang: i18n.Lang,
    values: Values = .{},
    notify: ?Notify = null,
    /// `<exe folder>\plugins\`, for "open plugin folder".
    dir: [:0]u16,

    /// Items shown in the window, in order.
    shown: std.ArrayList(host.ItemRef) = .empty,
    rows: [max_rows]render.Row = undefined,
    row_text: [max_rows][2][text_len * 3]u8 = undefined,
    /// The target being drawn into while a drawer call is in progress.
    target: ?*const render.Target = null,
    formats: [3]?*g.StringFormat = @splat(null),
    formats_wrap: [3]?*g.StringFormat = @splat(null),
    /// Custom draws done through the drawer / with GDI, for the self-test.
    draws_ex: u32 = 0,
    draws_legacy: u32 = 0,
    /// Returned by GetMonitorValueString; plugins copy it right away.
    value_str: [64:0]u16 = @splat(0),

    pub fn create(gpa: std.mem.Allocator, lang: i18n.Lang, config_dir: []const u8, disabled: []const u8) !*Plugins {
        // The config folder plugins keep their settings in.
        var cfg: std.ArrayList(u16) = .empty;
        defer cfg.deinit(gpa);
        try appendUtf16(gpa, &cfg, config_dir);
        if (cfg.items.len > 0 and cfg.items[cfg.items.len - 1] != '\\') try cfg.append(gpa, '\\');
        try cfg.appendSlice(gpa, L("plugins\\"));
        try cfg.append(gpa, 0);
        _ = w.CreateDirectoryW(@ptrCast(cfg.items.ptr), null);

        const dir = try pluginDir(gpa);
        errdefer gpa.free(dir);

        const p = try gpa.create(Plugins);
        errdefer gpa.destroy(p);
        p.* = .{
            .gpa = gpa,
            .mgr = undefined,
            .host = .{ .base = .{ .vtable = &host_vtable }, .owner = p },
            .drawer = .{ .base = .{ .vtable = &drawer_vtable }, .owner = p },
            .lang = lang,
            .dir = dir,
        };
        p.mgr = try .init(gpa, &p.host.base, cfg.items[0 .. cfg.items.len - 1]);
        errdefer p.mgr.deinit();
        p.createFormats();
        try p.loadAll(disabled);
        return p;
    }

    pub fn destroy(p: *Plugins) void {
        const gpa = p.gpa;
        for (p.mgr.plugins.items) |*pl| {
            if (host.Manager.unloadable(pl)) _ = w.FreeLibrary(@ptrCast(pl.module.?));
        }
        p.mgr.deinit();
        p.shown.deinit(gpa);
        for (p.formats ++ p.formats_wrap) |f| if (f) |x| {
            _ = g.GdipDeleteStringFormat(x);
        };
        gpa.free(p.dir);
        gpa.destroy(p);
    }

    fn createFormats(p: *Plugins) void {
        const aligns = [3]i32{ g.StringAlignmentNear, g.StringAlignmentFar, g.StringAlignmentCenter };
        for (aligns, 0..) |a, i| {
            if (g.GdipCreateStringFormat(g.StringFormatFlagsNoWrap, 0, &p.formats[i]) == g.Ok) {
                _ = g.GdipSetStringFormatAlign(p.formats[i].?, a);
                _ = g.GdipSetStringFormatLineAlign(p.formats[i].?, g.StringAlignmentCenter);
            }
            if (g.GdipCreateStringFormat(0, 0, &p.formats_wrap[i]) == g.Ok) {
                _ = g.GdipSetStringFormatAlign(p.formats_wrap[i].?, a);
            }
        }
    }

    fn loadAll(p: *Plugins, disabled: []const u8) !void {
        var pattern: [300]u16 = undefined;
        const pat = joinZ(&pattern, p.dir, L("*.dll")) orelse return;
        var fd: w.WIN32_FIND_DATAW = .{};
        const h = w.FindFirstFileW(pat, &fd);
        if (h == w.INVALID_HANDLE_VALUE) return;
        defer _ = w.FindClose(h);
        // Missing dependencies of a plugin must not pop up system dialogs.
        const old_mode = w.SetErrorMode(w.SEM_FAILCRITICALERRORS | w.SEM_NOOPENFILEERRORBOX);
        defer _ = w.SetErrorMode(old_mode);
        while (true) {
            if (fd.dwFileAttributes & w.FILE_ATTRIBUTE_DIRECTORY == 0) {
                const name = std.mem.sliceTo(&fd.cFileName, 0);
                p.loadOne(name, disabled) catch |e| log.warn("loading a plugin failed: {t}", .{e});
            }
            if (w.FindNextFileW(h, &fd) == 0) break;
        }
        log.info("plugins: {d} loaded, {d} disabled, {d} failed", .{ p.mgr.count(.loaded), p.mgr.count(.disabled), p.mgr.plugins.items.len - p.mgr.count(.loaded) - p.mgr.count(.disabled) });
    }

    fn loadOne(p: *Plugins, name_w: []const u16, disabled: []const u8) !void {
        var name_buf: [260 * 3]u8 = undefined;
        const name = name_buf[0..std.unicode.wtf16LeToWtf8(&name_buf, name_w)];
        if (csvContains(disabled, name)) return p.mgr.addFailed(name, .disabled, 0);

        var path_buf: [600]u16 = undefined;
        const path = joinZ(&path_buf, p.dir, name_w) orelse return p.mgr.addFailed(name, .load_failed, 206);
        // A plugin's DllMain runs inside LoadLibrary, so that is guarded too.
        const module = guard.call(?w.HINSTANCE, path, struct {
            fn f(pa: [*:0]const u16) ?w.HINSTANCE {
                return w.LoadLibraryExW(pa, null, w.LOAD_WITH_ALTERED_SEARCH_PATH);
            }
        }.f) catch {
            log.err("plugin {s} crashed while loading ({s})", .{ name, guard.describe(guard.last_code) });
            return p.mgr.addFailed(name, .faulted, guard.last_code);
        } orelse {
            const err = w.GetLastError();
            log.warn("plugin {s} could not be loaded (error {d})", .{ name, err });
            return p.mgr.addFailed(name, .load_failed, err);
        };
        const entry: ?abi.GetInstanceFn = @ptrCast(w.GetProcAddress(module, abi.entry_point));
        const get = entry orelse {
            _ = w.FreeLibrary(module);
            return p.mgr.addFailed(name, .no_entry_point, 0);
        };
        const instance = guard.call(?*abi.Plugin, get, struct {
            fn f(fp: abi.GetInstanceFn) ?*abi.Plugin {
                return fp();
            }
        }.f) catch {
            log.err("plugin {s} crashed in {s}", .{ name, abi.entry_point });
            // Not freed: it may have left something running.
            return p.mgr.addFailed(name, .faulted, guard.last_code);
        };
        try p.mgr.add(name, module, instance);
    }

    /// Rebuilds the list of items shown in the window.
    pub fn refreshShown(p: *Plugins, hidden: []const u8) void {
        p.shown.clearRetainingCapacity();
        for (p.mgr.plugins.items, 0..) |*pl, pi| {
            if (!pl.active()) continue;
            for (pl.items.items, 0..) |it, ii| {
                if (csvContains(hidden, it.id)) continue;
                if (p.shown.items.len >= max_rows) return;
                p.shown.append(p.gpa, .{ .plugin = @intCast(pi), .item = @intCast(ii) }) catch return;
            }
        }
    }

    /// Rows still shown; a plugin that crashed loses its rows.
    pub fn rowCount(p: *const Plugins) usize {
        var n: usize = 0;
        for (p.shown.items) |r| n += @intFromBool(p.mgr.itemActive(r));
        return n;
    }

    /// Once per sample.
    pub fn sample(p: *Plugins) void {
        const v = p.values;
        const info: abi.MonitorInfo = .{
            .up_speed = v.up,
            .down_speed = v.down,
            .cpu_usage = if (v.cpu) |c| @intFromFloat(@round(c)) else 0,
            .memory_usage = if (v.memory) |m| @intFromFloat(@round(m)) else 0,
        };
        p.mgr.sample(&info);
    }

    /// The rows for this frame, with their text read from the plugins.
    pub fn frameRows(p: *Plugins) []const render.Row {
        var n: usize = 0;
        for (p.shown.items) |ref| {
            if (!p.mgr.itemActive(ref)) continue;
            const it = p.mgr.item(ref);
            var row: render.Row = .{ .custom = it.custom_draw };
            if (!it.custom_draw) {
                row.label = p.textUtf8(ref, .label, &p.row_text[n][0]) orelse continue;
                row.value = p.textUtf8(ref, .value, &p.row_text[n][1]) orelse continue;
            }
            p.rows[n] = row;
            n += 1;
        }
        return p.rows[0..n];
    }

    pub fn textUtf8(p: *Plugins, ref: host.ItemRef, kind: host.TextKind, out: *[text_len * 3]u8) ?[]const u8 {
        var buf: [text_len]u16 = undefined;
        const s = p.mgr.text(ref, kind, &buf) orelse return null;
        return out[0..std.unicode.wtf16LeToWtf8(out, s)];
    }

    /// The item drawn in row `row` of the last frame.
    pub fn rowItem(p: *const Plugins, row: usize) ?host.ItemRef {
        var n: usize = 0;
        for (p.shown.items) |ref| {
            if (!p.mgr.itemActive(ref)) continue;
            if (n == row) return ref;
            n += 1;
        }
        return null;
    }

    pub fn customDraw(p: *Plugins) render.CustomDraw {
        return .{ .ctx = p, .draw = drawRow };
    }

    fn drawRow(ctx: *anyopaque, row: usize, t: *const render.Target) void {
        const p: *Plugins = @ptrCast(@alignCast(ctx));
        const ref = p.rowItem(row) orelse return;
        p.drawItem(ref, t);
    }

    /// Lets a custom-drawn item draw itself into `t`.
    pub fn drawItem(p: *Plugins, ref: host.ItemRef, t: *const render.Target) void {
        p.target = t;
        defer p.target = null;
        _ = g.GdipSetClipRectI(t.graphics, t.x, t.y, t.w, t.h, g.CombineModeReplace);
        if (p.mgr.drawEx(ref, &p.drawer.base, t.x, t.y, t.w, t.h, t.dark)) {
            p.draws_ex +%= 1;
            return;
        }
        if (!p.mgr.itemActive(ref)) return;
        p.drawLegacy(ref, t);
        p.draws_legacy +%= 1;
    }

    /// Plugins before API 8 draw with GDI on a device context. GDI does not
    /// write alpha, so the row is filled opaque first and made opaque again
    /// afterwards; the panel behind it is nearly opaque anyway.
    fn drawLegacy(p: *Plugins, ref: host.ItemRef, t: *const render.Target) void {
        _ = g.GdipFlush(t.graphics, g.FlushIntentionSync);
        const x0: usize = @intCast(@max(t.x, 0));
        const y0: usize = @intCast(@max(t.y, 0));
        const x1: usize = @min(@as(usize, @intCast(@max(t.x + t.w, 0))), t.stride);
        const y1: usize = @min(@as(usize, @intCast(@max(t.y + t.h, 0))), t.rows);
        if (x0 >= x1 or y0 >= y1) return;
        const bg = t.palette.bg | 0xFF000000;
        var y = y0;
        while (y < y1) : (y += 1) @memset(t.bits[y * t.stride + x0 .. y * t.stride + x1], bg);

        const old_font = if (t.gdi_font) |f| w.SelectObject(t.dc, f) else null;
        _ = w.SetTextColor(t.dc, colorref(t.palette.text));
        _ = w.SetBkMode(t.dc, w.TRANSPARENT);
        p.mgr.drawLegacy(ref, @ptrCast(t.dc), t.x, t.y, t.w, t.h, t.dark);
        _ = w.GdiFlush();
        if (old_font) |f| _ = w.SelectObject(t.dc, f);

        y = y0;
        while (y < y1) : (y += 1) {
            for (t.bits[y * t.stride + x0 .. y * t.stride + x1]) |*px| px.* |= 0xFF000000;
        }
    }

    /// Settings that plugins can follow (API 2+), sent after a change.
    pub fn sendSettings(p: *Plugins) void {
        const u = p.values.unit;
        p.mgr.extended(.main_short_mode, if (u.short) L("1") else L("0"));
        p.mgr.extended(.main_separate_with_space, if (u.space) L("1") else L("0"));
        p.mgr.extended(.main_unit_byte, if (u.bits) L("0") else L("1"));
        p.mgr.extended(.main_unit_select, switch (u.unit) {
            .auto => L("0"),
            .kilo => L("1"),
            .mega => L("2"),
        });
        p.mgr.extended(.main_hide_unit, if (u.hide_unit) L("1") else L("0"));
        p.mgr.extended(.main_hide_percent, if (p.values.hide_percent) L("1") else L("0"));
    }
};

/// `<exe folder>\plugins\`
fn pluginDir(gpa: std.mem.Allocator) ![:0]u16 {
    var buf: [600]u16 = undefined;
    const n = w.GetModuleFileNameW(null, &buf, buf.len);
    if (n == 0 or n >= buf.len) return error.NoExePath;
    const exe = buf[0..n];
    const slash = std.mem.lastIndexOfScalar(u16, exe, '\\') orelse return error.NoExePath;
    var out: std.ArrayList(u16) = .empty;
    errdefer out.deinit(gpa);
    try out.appendSlice(gpa, exe[0 .. slash + 1]);
    try out.appendSlice(gpa, L("plugins\\"));
    return out.toOwnedSliceSentinel(gpa, 0);
}

fn joinZ(buf: []u16, a: []const u16, b: []const u16) ?[*:0]const u16 {
    if (a.len + b.len + 1 > buf.len) return null;
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len..][0..b.len], b);
    buf[a.len + b.len] = 0;
    return @ptrCast(buf.ptr);
}

fn appendUtf16(gpa: std.mem.Allocator, list: *std.ArrayList(u16), s: []const u8) !void {
    const n = try std.unicode.calcWtf16LeLen(s);
    try list.ensureUnusedCapacity(gpa, n);
    const dest = list.unusedCapacitySlice()[0..n];
    _ = try std.unicode.wtf8ToWtf16Le(dest, s);
    list.items.len += n;
}

pub fn csvContains(list: []const u8, item: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, ',');
    while (it.next()) |e| if (e.len > 0 and std.mem.eql(u8, e, item)) return true;
    return false;
}

/// ARGB to COLORREF (0x00BBGGRR).
fn colorref(argb: u32) u32 {
    return ((argb & 0xFF) << 16) | (argb & 0xFF00) | ((argb >> 16) & 0xFF);
}

/// COLORREF and an alpha to ARGB.
fn toArgb(color: u32, alpha: u8) u32 {
    return (@as(u32, alpha) << 24) | ((color & 0xFF) << 16) | (color & 0xFF00) | ((color >> 16) & 0xFF);
}

// --- ITrafficMonitor ---------------------------------------------------------------

fn ownerH(h: *const abi.Host) *Plugins {
    const impl: *const HostImpl = @fieldParentPtr("base", h);
    return impl.owner;
}

/// What GetVersion tells plugins: the version this build was made as.
const app_version = std.unicode.utf8ToUtf16LeStringLiteral(@import("build_options").version);

const host_vtable: abi.Host.VTable = .{
    .GetAPIVersion = struct {
        fn f(_: *abi.Host) callconv(abi.cc) i32 {
            return abi.Host.version;
        }
    }.f,
    .GetVersion = struct {
        fn f(_: *abi.Host) callconv(abi.cc) abi.WStr {
            return app_version;
        }
    }.f,
    .GetMonitorValue = struct {
        fn f(h: *abi.Host, item: abi.MonitorItem) callconv(abi.cc) f64 {
            const v = ownerH(h).values;
            return switch (item) {
                .up => @floatFromInt(v.up),
                .down => @floatFromInt(v.down),
                .cpu => v.cpu orelse 0,
                .memory => v.memory orelse 0,
                .cpu_temp => v.cpu_temp orelse 0,
                .today_up => @floatFromInt(v.today_up),
                .today_down => @floatFromInt(v.today_down),
                else => 0,
            };
        }
    }.f,
    .GetMonitorValueString = struct {
        fn f(h: *abi.Host, item: abi.MonitorItem, _: i32) callconv(abi.cc) abi.WStr {
            const p = ownerH(h);
            const v = p.values;
            var buf: [48]u8 = undefined;
            const s: []const u8 = switch (item) {
                .up => units.formatRate(&buf, v.up, v.unit),
                .down => units.formatRate(&buf, v.down, v.unit),
                .cpu => if (v.cpu) |c| units.formatPercent(&buf, c, v.hide_percent) else "--",
                .memory => if (v.memory) |m| units.formatPercent(&buf, m, v.hide_percent) else "--",
                .cpu_temp => core.sensor.format(&buf, v.cpu_temp, false),
                .today_up => units.formatSize(&buf, v.today_up, .{}),
                .today_down => units.formatSize(&buf, v.today_down, .{}),
                else => "--",
            };
            const n = std.unicode.wtf8ToWtf16Le(&p.value_str, s) catch 0;
            p.value_str[n] = 0;
            return &p.value_str;
        }
    }.f,
    .ShowNotifyMessage = struct {
        fn f(h: *abi.Host, msg: abi.WStr) callconv(abi.cc) void {
            const p = ownerH(h);
            const m = msg orelse return;
            if (p.notify) |n| n.f(n.ctx, std.mem.span(m));
        }
    }.f,
    .GetLanguageId = struct {
        fn f(h: *const abi.Host) callconv(abi.cc) u16 {
            return if (ownerH(h).lang == .zh) 0x0804 else 0x0409;
        }
    }.f,
    .GetPluginConfigDir = struct {
        fn f(h: *const abi.Host) callconv(abi.cc) abi.WStr {
            return ownerH(h).mgr.config_dir.ptr;
        }
    }.f,
    .GetDPI = struct {
        fn f(h: *const abi.Host, _: abi.DpiType) callconv(abi.cc) i32 {
            return @intCast(ownerH(h).dpi);
        }
    }.f,
    .GetThemeColor = struct {
        fn f(h: *const abi.Host) callconv(abi.cc) u32 {
            return colorref(ownerH(h).accent);
        }
    }.f,
    .GetStringRes = struct {
        fn f(_: *abi.Host, _: abi.WStr, _: abi.WStr) callconv(abi.cc) abi.WStr {
            return L("");
        }
    }.f,
    .GetMainWindowHwnd = struct {
        fn f(h: *abi.Host) callconv(abi.cc) abi.Hwnd {
            return @ptrCast(ownerH(h).hwnd);
        }
    }.f,
    .GetTaskbarWindowHwnd = struct {
        fn f(h: *abi.Host) callconv(abi.cc) abi.Hwnd {
            return @ptrCast(ownerH(h).taskbar_hwnd);
        }
    }.f,
};

// --- IPluginDrawer -----------------------------------------------------------------

/// The target being drawn into, or null if a plugin calls the drawer
/// outside DrawItemEx (it then draws nothing).
fn targetOf(d: *abi.Drawer) ?*const render.Target {
    const impl: *DrawerImpl = @fieldParentPtr("base", d);
    return impl.owner.target;
}

fn ownerD(d: *abi.Drawer) *Plugins {
    const impl: *DrawerImpl = @fieldParentPtr("base", d);
    return impl.owner;
}

fn withBrush(color: u32, f: anytype, args: anytype) void {
    var b: ?*g.Brush = null;
    if (g.GdipCreateSolidFill(color, &b) != g.Ok) return;
    defer _ = g.GdipDeleteBrush(b.?);
    _ = @call(.auto, f, .{b.?} ++ args);
}

fn makePen(color: u32, width: i32, dot: bool) ?*g.Pen {
    var pen: ?*g.Pen = null;
    if (g.GdipCreatePen1(color, @floatFromInt(@max(width, 1)), g.UnitPixel, &pen) != g.Ok) return null;
    if (dot) _ = g.GdipSetPenDashStyle(pen.?, g.DashStyleDot);
    return pen;
}

fn drawImage(gr: *g.Graphics, img: *g.Image, x: i32, y: i32, wd: i32, ht: i32, mode: abi.StretchMode) void {
    var iw: u32 = 0;
    var ih: u32 = 0;
    _ = g.GdipGetImageWidth(img, &iw);
    _ = g.GdipGetImageHeight(img, &ih);
    if (iw == 0 or ih == 0 or wd <= 0 or ht <= 0) return;
    if (mode == .stretch) {
        _ = g.GdipDrawImageRectI(gr, img, x, y, wd, ht);
        return;
    }
    const sx = @as(f32, @floatFromInt(wd)) / @as(f32, @floatFromInt(iw));
    const sy = @as(f32, @floatFromInt(ht)) / @as(f32, @floatFromInt(ih));
    const s = if (mode == .fill) @max(sx, sy) else @min(sx, sy);
    const dw: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(iw)) * s));
    const dh: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(ih)) * s));
    _ = g.GdipDrawImageRectI(gr, img, x + @divTrunc(wd - dw, 2), y + @divTrunc(ht - dh, 2), dw, dh);
}

const drawer_vtable: abi.Drawer.VTable = .{
    .GetAPIVersion = struct {
        fn f(_: *abi.Drawer) callconv(abi.cc) i32 {
            return abi.Drawer.version;
        }
    }.f,
    .DrawWindowText = struct {
        fn f(d: *abi.Drawer, x: i32, y: i32, wd: i32, ht: i32, text: abi.WStr, color: u32, al: abi.Alignment, multi: bool, alpha: u8) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            const s = std.mem.span(text orelse return);
            const p = ownerD(d);
            const idx: usize = switch (al) {
                .right => 1,
                .center => 2,
                else => 0,
            };
            const fmt = (if (multi) p.formats_wrap[idx] else p.formats[idx]) orelse return;
            const rect: g.RectF = .{ .x = @floatFromInt(x), .y = @floatFromInt(y), .w = @floatFromInt(wd), .h = @floatFromInt(ht) };
            withBrush(toArgb(color, alpha), struct {
                fn draw(b: *g.Brush, gr: *g.Graphics, str: []const u16, font: *g.Font, r: *const g.RectF, fm: *g.StringFormat) g.Status {
                    return g.GdipDrawString(gr, str.ptr, @intCast(@min(str.len, 4096)), font, r, fm, b);
                }
            }.draw, .{ t.graphics, s, t.font, &rect, fmt });
        }
    }.f,
    .SetDrawRect = struct {
        fn f(d: *abi.Drawer, x: i32, y: i32, wd: i32, ht: i32) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            // Plugins may narrow drawing but never reach outside their row.
            _ = g.GdipSetClipRectI(t.graphics, t.x, t.y, t.w, t.h, g.CombineModeReplace);
            _ = g.GdipSetClipRectI(t.graphics, x, y, wd, ht, g.CombineModeIntersect);
        }
    }.f,
    .FillRect = struct {
        fn f(d: *abi.Drawer, x: i32, y: i32, wd: i32, ht: i32, color: u32, alpha: u8) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            withBrush(toArgb(color, alpha), struct {
                fn draw(b: *g.Brush, gr: *g.Graphics, a: i32, bb: i32, c: i32, e: i32) g.Status {
                    return g.GdipFillRectangleI(gr, b, a, bb, c, e);
                }
            }.draw, .{ t.graphics, x, y, wd, ht });
        }
    }.f,
    .DrawRectOutLine = struct {
        fn f(d: *abi.Drawer, x: i32, y: i32, wd: i32, ht: i32, color: u32, width: i32, dot: bool, alpha: u8, radius: i32) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            const pen = makePen(toArgb(color, alpha), width, dot) orelse return;
            defer _ = g.GdipDeletePen(pen);
            if (radius <= 0) {
                _ = g.GdipDrawRectangleI(t.graphics, pen, x, y, wd, ht);
                return;
            }
            var path: ?*g.Path = null;
            if (g.GdipCreatePath(g.FillModeAlternate, &path) != g.Ok) return;
            defer _ = g.GdipDeletePath(path.?);
            const fx: f32 = @floatFromInt(x);
            const fy: f32 = @floatFromInt(y);
            const fw: f32 = @floatFromInt(wd);
            const fh: f32 = @floatFromInt(ht);
            const dd = @min(@as(f32, @floatFromInt(radius)) * 2, @min(fw, fh));
            _ = g.GdipAddPathArc(path.?, fx, fy, dd, dd, 180, 90);
            _ = g.GdipAddPathArc(path.?, fx + fw - dd, fy, dd, dd, 270, 90);
            _ = g.GdipAddPathArc(path.?, fx + fw - dd, fy + fh - dd, dd, dd, 0, 90);
            _ = g.GdipAddPathArc(path.?, fx, fy + fh - dd, dd, dd, 90, 90);
            _ = g.GdipClosePathFigure(path.?);
            _ = g.GdipDrawPath(t.graphics, pen, path.?);
        }
    }.f,
    .DrawBitmap = struct {
        fn f(d: *abi.Drawer, hbm: ?*anyopaque, x: i32, y: i32, wd: i32, ht: i32, mode: abi.StretchMode, _: u8) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            var bmp: ?*g.Bitmap = null;
            if (g.GdipCreateBitmapFromHBITMAP(hbm orelse return, null, &bmp) != g.Ok) return;
            defer _ = g.GdipDisposeImage(@ptrCast(bmp.?));
            drawImage(t.graphics, @ptrCast(bmp.?), x, y, wd, ht, mode);
        }
    }.f,
    .DrawIcon = struct {
        fn f(d: *abi.Drawer, hicon: ?*anyopaque, x: i32, y: i32, wd: i32, ht: i32) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            var bmp: ?*g.Bitmap = null;
            if (g.GdipCreateBitmapFromHICON(hicon orelse return, &bmp) != g.Ok) return;
            defer _ = g.GdipDisposeImage(@ptrCast(bmp.?));
            drawImage(t.graphics, @ptrCast(bmp.?), x, y, wd, ht, .stretch);
        }
    }.f,
    .GetTextExtent = struct {
        fn f(d: *abi.Drawer, text: abi.WStr, wd: *i32, ht: *i32) callconv(abi.cc) void {
            wd.* = 0;
            ht.* = 0;
            const t = targetOf(d) orelse return;
            const s = std.mem.span(text orelse return);
            const layout: g.RectF = .{ .w = 10000, .h = 10000 };
            var box: g.RectF = .{};
            if (g.GdipMeasureString(t.graphics, s.ptr, @intCast(@min(s.len, 4096)), t.font, &layout, null, &box, null, null) != g.Ok) return;
            wd.* = @intFromFloat(@ceil(box.w));
            ht.* = @intFromFloat(@ceil(box.h));
        }
    }.f,
    .DrawLine = struct {
        fn f(d: *abi.Drawer, x1: i32, y1: i32, x2: i32, y2: i32, color: u32, width: i32, dot: bool, alpha: u8) callconv(abi.cc) void {
            const t = targetOf(d) orelse return;
            const pen = makePen(toArgb(color, alpha), width, dot) orelse return;
            defer _ = g.GdipDeletePen(pen);
            _ = g.GdipDrawLineI(t.graphics, pen, x1, y1, x2, y2);
        }
    }.f,
    .GetHDC = struct {
        fn f(d: *abi.Drawer) callconv(abi.cc) ?*anyopaque {
            const t = targetOf(d) orelse return null;
            _ = g.GdipFlush(t.graphics, g.FlushIntentionSync);
            return @ptrCast(t.dc);
        }
    }.f,
};

test "colour conversions" {
    try std.testing.expectEqual(@as(u32, 0x00EF8030), colorref(0xFF3080EF));
    try std.testing.expectEqual(@as(u32, 0x803080EF), toArgb(0x00EF8030, 0x80));
}

test "csv lookup" {
    try std.testing.expect(csvContains("a.dll,b.dll", "b.dll"));
    try std.testing.expect(!csvContains("a.dll,b.dll", "b"));
    try std.testing.expect(!csvContains("", "a"));
}
