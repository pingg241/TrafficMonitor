//! The floating window, tray icon and context menu.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const w = @import("w32.zig");
const L = w.L;
const core = @import("core");
const sys = @import("sys.zig");
const platform = @import("platform.zig");
const render = @import("render.zig");
const smoke_mod = @import("smoke.zig");
const history_window = @import("history_window.zig");
const plugins_mod = @import("plugins.zig");
const taskbar_mod = @import("taskbar.zig");
const sensor_client = @import("sensor_client.zig");
const update_check = @import("update_check.zig");
const build_options = @import("build_options");
const units = core.units;
const snap = core.snap;
const motion = core.motion;
const i18n = core.i18n;
const Settings = core.settings.Settings;
const Edge = core.settings.Edge;
const Rect = snap.Rect;

const log = std.log.scoped(.app);

pub const class_name = L("TrafficMonitorZigWnd");

const Timer = enum(usize) { sample = 1, animate = 2, hide_delay = 3, housekeeping = 4, drag = 5, smoke = 6, update = 7, hover = 8, _ };

const WM_TRAY = w.WM_APP + 1;
/// Sent by a second instance to bring this one forward.
pub const WM_SHOW_EXISTING = w.WM_APP + 2;
/// An update check finished; lParam is the `update_check.Check`.
pub const WM_UPDATE_DONE = w.WM_APP + 3;
const GWLP_USERDATA: i32 = -21;

/// Released within this of a screen edge, the window springs onto it;
/// pushed past one while dragging, it stretches at most this far.
const snap_zone_dip = 24;
const rubber_factor = 0.35;
/// Before a docked window collapses after the cursor left it, and after
/// it was dropped onto the edge.
const hide_delay_ms = 600;
const drop_hide_ms = 280;
/// The cursor rests on the capsule this long before the panel comes out.
const hover_ms = 150;

/// Animation timings (ms) and how far each spring passes its end.
pub const Motion = struct {
    pub const snap_ms = 320;
    pub const snap_overshoot = 0.06;
    pub const collapse_ms = 260;
    pub const collapse_overshoot = 0.03;
    pub const pop_ms = 120;
    pub const pop_scale = 1.15;
    pub const expand_ms = 220;
    pub const expand_overshoot = 0.04;
    pub const flash_ms = 360;
    /// Frame interval: about 60 fps while moving, 20 fps for the glow.
    pub const frame_ms = 15;
    pub const flash_frame_ms = 50;
};
/// Traffic (bytes/s, both ways) above which the capsule's mark lights up.
const busy_rate = 8 * 1024;
const history_save_interval_ns = 60 * std.time.ns_per_s;

const Cmd = enum(u16) {
    conn_auto = 100,
    show_details,
    show_graph,
    always_on_top,
    click_through,
    lock_position,
    snap_edges,
    edge_hide,
    unit_auto,
    unit_kilo,
    unit_mega,
    unit_bits,
    unit_short,
    theme_system,
    theme_dark,
    theme_light,
    hide_fullscreen,
    autostart,
    history,
    conn_info,
    toggle_window,
    open_dir,
    open_plugin_dir,
    exit,
    taskbar_show,
    taskbar_on_left,
    taskbar_one_row,
    temp_show,
    temp_tip,
    temp_get_driver,
    temp_allow,
    temp_remove,
    update_download,
    update_check_now,
    update_at_start,
    _,

    const opacity_base = 200;
    // Plugin menu ranges.
    const plugin_item_base = 2000; // + index into Plugins' item list
    const plugin_cmd_base = 3000; // + plugin * 32 + command
    const plugin_options_base = 5100; // + plugin
    const plugin_about_base = 5200;
    const plugin_toggle_base = 5300;
    const max_plugins = 64;
    // Taskbar window items: built-ins, then plugin items (flat index).
    const taskbar_builtin_base = 5400;
    const taskbar_plugin_base = 5500;
    const taskbar_plugin_max = 400;
    const opacity_steps = [_]u8{ 100, 90, 80, 70, 60, 50 };
    const conn_base = 1000;
};

/// What the window shows: where its body is (logical pixels, without the
/// shadow margin) and how much of the panel and of the capsule mark is
/// visible.
pub const Look = struct {
    rect: motion.FRect,
    content: f32,
    handle: f32,
    pulse: f32 = 0,
};

/// One animation, a pure function of the time since it started.
pub const Tween = struct {
    kind: Kind,
    from: Look,
    to: Look,
    start_ns: u64,
    ms: u32,
    overshoot: f32 = 0,
    /// When the panel's content and the capsule mark fade, as fractions
    /// of the time.
    content_win: [2]f32 = .{ 0, 1 },
    handle_win: [2]f32 = .{ 0, 1 },
    /// A spring towards a screen edge bounces off it (keeps inside).
    bounce: ?motion.FRect = null,

    const Kind = enum { move, collapse, pop, expand, flash };

    pub fn at(tw: Tween, t: f32) Look {
        var r = motion.FRect.lerp(tw.from.rect, tw.to.rect, motion.spring(t, tw.overshoot));
        if (tw.bounce) |area| r = motion.reflectInto(r, area);
        return .{
            .rect = r,
            .content = motion.mix(tw.from.content, tw.to.content, motion.window(t, tw.content_win[0], tw.content_win[1])),
            .handle = motion.mix(tw.from.handle, tw.to.handle, motion.window(t, tw.handle_win[0], tw.handle_win[1])),
            .pulse = if (tw.kind == .flash) @sin(std.math.pi * std.math.clamp(t, 0, 1)) else 0,
        };
    }
};
const Drag = struct { grab_x: i32, grab_y: i32, start_x: i32, start_y: i32, moved: bool = false };

pub const Options = struct {
    /// Use this folder for config and history instead of the usual one.
    config_dir: ?[]const u8 = null,
    /// Run the self-test in `smoke.zig` and quit.
    smoke_test: bool = false,
};

pub const App = struct {
    gpa: Allocator,
    io: Io,
    hinst: w.HINSTANCE,
    hwnd: ?w.HWND = null,
    lang: i18n.Lang,

    settings: Settings,
    ini: core.ini.Ini,
    dir: Io.Dir,
    dir_path: []u8,

    model: core.model.Model = .{},
    sampler: sys.NetSampler = .{},
    clock: sys.Clock,
    renderer: render.Renderer,

    dpi: u32 = w.USER_DEFAULT_SCREEN_DPI,
    /// Position while shown; the window is elsewhere while hidden or moving.
    shown: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    current: Rect = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    dock_edge: Edge = .none,
    hidden: bool = false,
    anim: ?Tween = null,
    /// The capsule's mark: what the network was doing at the last sample.
    handle_level: render.Handle.Level = .idle,
    hover_pending: bool = false,
    /// The next hide was caused by dropping the window on the edge, so it
    /// happens even with the cursor still over it.
    drop_collapse: bool = false,
    /// The capsule ignores the cursor until it has left once (it was right
    /// there when the window collapsed after a drop).
    need_leave: bool = false,
    /// Overrides the system's "animate controls" setting (self-test).
    animations_override: ?bool = null,
    drag: ?Drag = null,
    tracking_leave: bool = false,
    in_menu: bool = false,
    fullscreen_hidden: bool = false,

    tray: w.NOTIFYICONDATAW = .{},
    tray_added: bool = false,
    msg_taskbar_created: u32 = 0,
    icon: ?w.HICON = null,
    icon_small: ?w.HICON = null,

    dark: bool = true,
    accent: u32 = 0xFF2F80ED,
    last_history_save_ns: u64 = 0,
    get_dpi_for_window: ?w.GetDpiForWindowFn = null,
    menu_owner: ?w.HWND = null,
    sample_count: u32 = 0,
    smoke: ?smoke_mod.Smoke = null,
    /// The traffic history window while it is open; it clears this itself
    /// when it closes.
    history_win: ?*history_window.HistoryWindow = null,
    plugins: ?*plugins_mod.Plugins = null,
    taskbar: ?*taskbar_mod.Taskbar = null,
    /// Plugin rows the window is sized for.
    plugin_rows: usize = 0,
    /// CPU temperature, while shown anywhere.
    temps: ?*sensor_client.Temps = null,
    last_temp_alert_ns: ?u64 = null,
    temp_was_hot: bool = false,
    /// What the last tray balloon was about (a click on it acts on that).
    balloon: enum { none, plugin, temperature, update } = .none,
    /// An update check in flight, and the newer release found, if any.
    update_check: ?*update_check.Check = null,
    update_ids: u32 = 0,
    update_tag: core.settings.FixedString(40) = .{},
    update_page: core.settings.FixedString(300) = .{},
    /// The last check's outcome, for the self-test.
    update_last: ?std.meta.Tag(core.update.Outcome) = null,

    up_buf: [32]u8 = undefined,
    down_buf: [32]u8 = undefined,
    cpu_buf: [32]u8 = undefined,
    mem_buf: [32]u8 = undefined,

    pub fn init(gpa: Allocator, io: Io, opt: Options) !*App {
        const hinst = w.GetModuleHandleW(null) orelse return error.NoModule;
        const lang = i18n.fromLangId(w.GetUserDefaultUILanguage());

        const dir_path = if (opt.config_dir) |d| try gpa.dupe(u8, d) else try platform.configDir(gpa, io);
        errdefer gpa.free(dir_path);
        var dir = try Io.Dir.cwd().createDirPathOpen(io, dir_path, .{});
        errdefer dir.close(io);

        var ini = core.store.loadIni(io, dir, gpa) catch |e| blk: {
            log.warn("config.ini unreadable ({t}), using defaults", .{e});
            break :blk core.ini.Ini.init(gpa);
        };
        errdefer ini.deinit();
        const settings = Settings.load(&ini);

        const today = sys.localDate();
        var history = core.store.loadHistory(io, dir, gpa, today) catch |e| blk: {
            log.warn("history unreadable ({t}), starting empty", .{e});
            break :blk core.history.History{};
        };
        errdefer history.deinit(gpa);

        const font = if (lang == .zh) L("Microsoft YaHei UI") else L("Segoe UI");
        var renderer = try render.Renderer.init(font, 1);
        errdefer renderer.deinit();

        const app = try gpa.create(App);
        app.* = .{
            .gpa = gpa,
            .io = io,
            .hinst = hinst,
            .lang = lang,
            .settings = settings,
            .ini = ini,
            .dir = dir,
            .dir_path = dir_path,
            .clock = .init(),
            .renderer = renderer,
        };
        app.model.history = history;
        if (opt.smoke_test) app.smoke = .{};
        if (w.LoadLibraryW(L("user32.dll"))) |user32| {
            app.get_dpi_for_window = @ptrCast(w.GetProcAddress(user32, "GetDpiForWindow"));
        }
        app.refreshTheme();
        return app;
    }

    pub fn deinit(app: *App) void {
        const gpa = app.gpa;
        app.cancelUpdateCheck();
        if (app.taskbar) |tb| tb.destroy();
        app.taskbar = null;
        app.stopTemps();
        if (app.plugins) |p| p.destroy();
        app.sampler.deinit(gpa);
        app.model.deinit(gpa);
        app.renderer.deinit();
        app.ini.deinit();
        app.dir.close(app.io);
        gpa.free(app.dir_path);
        if (app.icon) |i| _ = w.DestroyIcon(i);
        if (app.icon_small) |i| _ = w.DestroyIcon(i);
        gpa.destroy(app);
    }

    // --- Window creation ---------------------------------------------------

    pub fn createWindow(app: *App) !void {
        app.icon = @ptrCast(w.LoadImageW(app.hinst, 1, w.IMAGE_ICON, 0, 0, w.LR_DEFAULTCOLOR));
        app.icon_small = @ptrCast(w.LoadImageW(app.hinst, 1, w.IMAGE_ICON, w.GetSystemMetrics(w.SM_CXSMICON), w.GetSystemMetrics(w.SM_CYSMICON), w.LR_DEFAULTCOLOR));
        const wc: w.WNDCLASSEXW = .{
            .style = w.CS_DBLCLKS,
            .lpfnWndProc = wndProc,
            .hInstance = app.hinst,
            .hIcon = app.icon,
            .hIconSm = app.icon_small,
            .hCursor = w.LoadCursorW(null, w.IDC_ARROW),
            .lpszClassName = class_name,
        };
        if (w.RegisterClassExW(&wc) == 0) return error.RegisterClass;
        // Popup menus need a foreground owner to close when the user
        // clicks elsewhere, and the floating window must never take the
        // focus (WS_EX_NOACTIVATE). So menus get a hidden window of their
        // own.
        const owner_class = L("TrafficMonitorZigMenuOwner");
        const owner_wc: w.WNDCLASSEXW = .{ .lpfnWndProc = ownerProc, .hInstance = app.hinst, .lpszClassName = owner_class };
        if (w.RegisterClassExW(&owner_wc) != 0) {
            app.menu_owner = w.CreateWindowExW(w.WS_EX_TOOLWINDOW, owner_class, L(""), w.WS_POPUP, 0, 0, 0, 0, null, null, app.hinst, null);
        }
        app.msg_taskbar_created = w.RegisterWindowMessageW(L("TaskbarCreated"));

        const size = app.sizeForDpi(w.USER_DEFAULT_SCREEN_DPI);
        const hwnd = w.CreateWindowExW(
            w.WS_EX_LAYERED | w.WS_EX_TOOLWINDOW | w.WS_EX_NOACTIVATE,
            class_name,
            i18n.get(app.lang, .app_name),
            w.WS_POPUP,
            0,
            0,
            size[0],
            size[1],
            null,
            null,
            app.hinst,
            app,
        ) orelse return error.CreateWindow;
        app.hwnd = hwnd;

        app.loadPlugins();
        app.placeInitially();
        app.applyStyles();
        app.sample();
        app.updateTaskbar();
        app.addTray();
        _ = w.SetTimer(hwnd, @backingInt(Timer.sample), app.settings.monitor_time_span, null);
        _ = w.SetTimer(hwnd, @backingInt(Timer.housekeeping), 2000, null);
        // The first automatic update check waits until the desktop has
        // settled; then it is looked at every ten minutes (at most one
        // check a day).
        if (app.smoke == null) _ = w.SetTimer(hwnd, @backingInt(Timer.update), 15_000, null);
        if (!app.settings.hide_main_window) _ = w.ShowWindow(hwnd, w.SW_SHOWNOACTIVATE);
        if (app.dock_edge != .none) app.scheduleHide();
        if (app.smoke) |*sm| {
            _ = w.SetTimer(hwnd, @backingInt(Timer.smoke), smoke_mod.step_ms, null);
            @import("crash.zig").startWatchdog(&sm.beats, 60);
        }
    }

    fn windowDpi(app: *App) u32 {
        if (app.get_dpi_for_window) |f| {
            const d = f(app.hwnd.?);
            if (d != 0) return d;
        }
        const dc = w.GetDC(null) orelse return w.USER_DEFAULT_SCREEN_DPI;
        defer _ = w.ReleaseDC(null, dc);
        return @intCast(w.GetDeviceCaps(dc, w.LOGPIXELSY));
    }

    pub fn sizeForDpi(app: *const App, dpi: u32) [2]i32 {
        const s = @as(f32, @floatFromInt(dpi)) / w.USER_DEFAULT_SCREEN_DPI;
        return .{
            @intFromFloat(@round(render.Layout.width * s)),
            @intFromFloat(@round(@as(f32, @floatFromInt(render.Layout.height(app.settings.show_details, app.plugin_rows))) * s)),
        };
    }

    pub fn scale(app: *const App) f32 {
        return @as(f32, @floatFromInt(app.dpi)) / w.USER_DEFAULT_SCREEN_DPI;
    }

    fn dip(app: *const App, v: f32) i32 {
        return @intFromFloat(@round(v * app.scale()));
    }

    /// Room around the panel for its shadow; the window is this much
    /// bigger than the panel on every side.
    pub fn marginPx(app: *const App) i32 {
        return app.dip(render.Layout.shadow);
    }

    pub fn windowRectFor(app: *const App, r: Rect) Rect {
        const m = app.marginPx();
        return .{ .left = r.left - m, .top = r.top - m, .right = r.right + m, .bottom = r.bottom + m };
    }

    /// The docked capsule, half of it past the edge.
    pub fn handleRect(app: *const App) Rect {
        const L_ = render.Layout;
        return snap.handleRect(app.shown, app.dock_edge, app.dip(L_.handle_long), app.dip(L_.handle_thick), app.dip(L_.handle_visible));
    }

    fn placeInitially(app: *App) void {
        var buf: [16]snap.Monitor = undefined;
        const mons = monitors(&buf);
        const s = app.settings;
        const have_pos = s.position_x != std.math.minInt(i32) and s.position_y != std.math.minInt(i32);

        // Move to the saved spot first so the DPI is that monitor's.
        const size0 = app.sizeForDpi(w.USER_DEFAULT_SCREEN_DPI);
        var r: Rect = if (have_pos)
            .{ .left = s.position_x, .top = s.position_y, .right = s.position_x + size0[0], .bottom = s.position_y + size0[1] }
        else
            snap.ensureVisible(.{ .left = 1 << 20, .top = 1 << 20, .right = (1 << 20) + size0[0], .bottom = (1 << 20) + size0[1] }, mons, 24);
        app.setWindowRect(r);
        app.dpi = app.windowDpi();
        app.renderer.setScale(app.scale()) catch {};
        const size = app.sizeForDpi(app.dpi);
        r = r.moveTo(r.left, r.top);
        r.right = r.left + size[0];
        r.bottom = r.top + size[1];
        r = snap.ensureVisible(r, mons, @intFromFloat(24 * app.scale()));

        app.dock_edge = .none;
        if (app.autoHideAllowed() and s.docked_edge != .none) {
            if (snap.reattach(r, s.docked_edge, mons)) |re| {
                r = re;
                app.dock_edge = s.docked_edge;
            }
        }
        app.shown = r;
        app.setWindowRect(r);
    }

    fn autoHideAllowed(app: *const App) bool {
        // A click-through window cannot be hovered, so it could never come
        // back out.
        return app.settings.edge_auto_hide and !app.settings.mouse_penetrate;
    }

    /// Puts the panel (or capsule) at `r`; the window around it is bigger
    /// by the shadow margin.
    pub fn setWindowRect(app: *App, r: Rect) void {
        app.current = r;
        const o = app.windowRectFor(r);
        _ = w.SetWindowPos(app.hwnd.?, null, o.left, o.top, o.width(), o.height(), w.SWP_NOZORDER | w.SWP_NOACTIVATE);
    }

    fn moveWindowTo(app: *App, r: Rect) void {
        app.current = r;
        const m = app.marginPx();
        _ = w.SetWindowPos(app.hwnd.?, null, r.left - m, r.top - m, 0, 0, w.SWP_NOSIZE | w.SWP_NOZORDER | w.SWP_NOACTIVATE);
    }

    pub fn applyStyles(app: *App) void {
        const hwnd = app.hwnd.?;
        var ex: u32 = @truncate(@as(usize, @bitCast(w.GetWindowLongPtrW(hwnd, w.GWL_EXSTYLE))));
        if (app.settings.mouse_penetrate) ex |= w.WS_EX_TRANSPARENT else ex &= ~w.WS_EX_TRANSPARENT;
        _ = w.SetWindowLongPtrW(hwnd, w.GWL_EXSTYLE, @bitCast(@as(usize, ex)));
        const topmost = app.settings.always_on_top or app.dock_edge != .none;
        _ = w.SetWindowPos(hwnd, if (topmost) w.HWND_TOPMOST else w.HWND_NOTOPMOST, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE | w.SWP_FRAMECHANGED);
    }

    pub fn refreshTheme(app: *App) void {
        app.dark = switch (app.settings.theme) {
            .system => platform.systemDark(),
            .dark => true,
            .light => false,
        };
        app.accent = platform.accentColor();
        if (app.history_win) |hw| hw.applyTheme();
        if (app.plugins) |p| p.accent = app.accent;
        // Taskbar colours or alignment may have changed.
        if (app.taskbar) |tb| tb.settingsChanged();
    }

    // --- Taskbar window ------------------------------------------------------------

    /// Creates or removes the taskbar window to match the settings.
    pub fn updateTaskbar(app: *App) void {
        if (app.settings.show_taskbar_wnd and app.taskbar == null) {
            app.taskbar = taskbar_mod.Taskbar.create(app) catch |e| blk: {
                log.warn("taskbar window unavailable: {t}", .{e});
                break :blk null;
            };
        } else if (!app.settings.show_taskbar_wnd) {
            if (app.taskbar) |tb| tb.destroy();
            app.taskbar = null;
        }
    }

    /// After explorer restarted, or when the window was lost.
    pub fn recreateTaskbar(app: *App) void {
        if (app.taskbar) |tb| tb.destroy();
        app.taskbar = null;
        app.updateTaskbar();
    }

    fn taskbarChanged(app: *App) void {
        app.saveSettings();
        if (app.taskbar) |tb| tb.settingsChanged();
    }

    // --- Plugins -----------------------------------------------------------------

    fn loadPlugins(app: *App) void {
        const p = plugins_mod.Plugins.create(app.gpa, app.lang, app.dir_path, app.settings.plugin_disabled.slice()) catch |e| {
            log.warn("plugins unavailable: {t}", .{e});
            return;
        };
        app.plugins = p;
        p.hwnd = app.hwnd;
        p.accent = app.accent;
        p.notify = .{ .ctx = app, .f = pluginNotify };
        app.updatePluginValues();
        p.sendSettings();
        p.refreshShown(app.settings.plugin_hidden_items.slice());
        app.plugin_rows = p.rowCount();
    }

    fn updatePluginValues(app: *App) void {
        const p = app.plugins orelse return;
        const m = &app.model;
        const t = m.todayTotals();
        p.values = .{
            .up = m.tx_rate,
            .down = m.rx_rate,
            .cpu = m.cpu_percent,
            .memory = if (m.memory) |mem| mem.percent() else null,
            .cpu_temp = app.cpuTemp(),
            .today_up = t.up_bytes,
            .today_down = t.down_bytes,
            .unit = app.unitOptions(),
            .hide_percent = app.settings.hide_percent,
        };
        p.dpi = app.dpi;
    }

    fn pluginNotify(ctx: *anyopaque, msg: []const u16) void {
        const app: *App = @ptrCast(@alignCast(ctx));
        if (!app.tray_added) return;
        var t = app.tray;
        t.uFlags = w.NIF_INFO;
        t.dwInfoFlags = w.NIIF_INFO | w.NIIF_NOSOUND;
        const n = @min(msg.len, t.szInfo.len - 1);
        @memcpy(t.szInfo[0..n], msg[0..n]);
        t.szInfo[n] = 0;
        app.balloon = .plugin;
        const title = i18n.get(app.lang, .plugin_notification);
        const tn = @min(title.len, t.szInfoTitle.len - 1);
        @memcpy(t.szInfoTitle[0..tn], title[0..tn]);
        t.szInfoTitle[tn] = 0;
        _ = w.Shell_NotifyIconW(w.NIM_MODIFY, &t);
    }

    // --- CPU temperature -------------------------------------------------------

    /// The CPU temperature to show, or null ("--").
    pub fn cpuTemp(app: *const App) ?f32 {
        const t = app.temps orelse return null;
        return t.celsius;
    }

    fn tempWanted(app: *const App) bool {
        const st = &app.settings;
        return st.cpuTempOn() or (st.show_taskbar_wnd and st.tbar_display_item & core.taskbar_layout.Builtin.cpu_temp.bit() != 0);
    }

    pub fn updateTemps(app: *App, now: u64) void {
        if (!app.tempWanted()) return app.stopTemps();
        const t = app.temps orelse blk: {
            const t = app.gpa.create(sensor_client.Temps) catch return;
            t.* = .init(if (app.smoke != null) .fake else .real);
            app.temps = t;
            break :blk t;
        };
        t.registered_exe = app.settings.sensor_task_exe.slice();
        t.tick(now);
        app.alertTemp(now);
    }

    pub fn stopTemps(app: *App) void {
        const t = app.temps orelse return;
        t.deinit();
        app.gpa.destroy(t);
        app.temps = null;
    }

    /// A tray balloon when the CPU gets hotter than the user's limit; again
    /// only after it has cooled down and ten minutes have passed.
    fn alertTemp(app: *App, now: u64) void {
        const st = &app.settings;
        const c = app.cpuTemp() orelse return;
        const hot = c >= @as(f32, @floatFromInt(st.cpu_temp_tip_value));
        defer app.temp_was_hot = hot;
        if (!st.cpu_temp_tip_enable or !hot or app.temp_was_hot or !app.tray_added) return;
        if (app.last_temp_alert_ns) |last| if (now -% last < 10 * 60 * std.time.ns_per_s) return;
        app.last_temp_alert_ns = now;
        var tb: [16]u8 = undefined;
        var mb: [160]u8 = undefined;
        const msg = fillIn(&mb, i18n.utf8(app.lang, .temp_alert), "{s}", core.sensor.format(&tb, c, false));
        var t = app.tray;
        t.uFlags = w.NIF_INFO;
        t.dwInfoFlags = w.NIIF_INFO;
        const n = std.unicode.wtf8ToWtf16Le(t.szInfo[0 .. t.szInfo.len - 1], msg) catch 0;
        t.szInfo[n] = 0;
        app.balloon = .temperature;
        const title = i18n.get(app.lang, .temp_alert_title);
        const tn = @min(title.len, t.szInfoTitle.len - 1);
        @memcpy(t.szInfoTitle[0..tn], title[0..tn]);
        t.szInfoTitle[tn] = 0;
        _ = w.Shell_NotifyIconW(w.NIM_MODIFY, &t);
    }

    /// The CPU temperature submenu: shown or not, the state of reading, and
    /// the one-time steps to set it up (or take it away).
    pub fn temperatureMenu(app: *App) ?w.HMENU {
        const st = &app.settings;
        const lang = app.lang;
        const menu = w.CreatePopupMenu() orelse return null;
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.cpuTempOn()), @backingInt(Cmd.temp_show), i18n.get(lang, .temp_show));
        var lb: [96]u8 = undefined;
        var vb: [8]u8 = undefined;
        const limit = std.fmt.bufPrint(&vb, "{d}", .{st.cpu_temp_tip_value}) catch "80";
        var wb: [128]u16 = undefined;
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.cpu_temp_tip_enable), @backingInt(Cmd.temp_tip), utf16z(&wb, fillIn(&lb, i18n.utf8(lang, .temp_tip), "{d}", limit)));
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);

        // What is happening now, greyed out.
        const state: sensor_client.State = if (app.temps) |t| t.state else .off;
        var sb: [200]u8 = undefined;
        var tb: [16]u8 = undefined;
        const state_text: []const u8 = switch (state) {
            .off => i18n.utf8(lang, .temp_state_off),
            .no_driver => i18n.utf8(lang, .temp_state_no_driver),
            .not_registered => i18n.utf8(lang, .temp_state_not_registered),
            .moved => i18n.utf8(lang, .temp_state_moved),
            .starting => i18n.utf8(lang, .temp_state_starting),
            .ok => std.fmt.bufPrint(&sb, "{s}: {s}", .{ i18n.utf8(lang, .temp_state_ok), core.sensor.format(&tb, app.cpuTemp(), false) }) catch "",
            .failed => std.fmt.bufPrint(&sb, "{s} ({t})", .{ i18n.utf8(lang, .temp_state_failed), app.temps.?.failure }) catch "",
            .unreachable_helper => i18n.utf8(lang, .temp_state_unreachable),
        };
        var full: [300]u8 = undefined;
        const acpi = state != .ok and app.temps != null and app.temps.?.source == .acpi;
        const shown = if (acpi)
            std.fmt.bufPrint(&full, "{s} · {s}{s}", .{ state_text, core.sensor.format(&tb, app.cpuTemp(), false), i18n.utf8(lang, .temp_state_acpi) }) catch state_text
        else
            state_text;
        var stw: [300]u16 = undefined;
        _ = w.AppendMenuW(menu, w.MF_STRING | w.MF_GRAYED, 0, utf16z(&stw, shown));

        const installed = sensor_client.pawnioInstalled();
        const registered = st.sensor_task_exe.slice().len > 0;
        if (!installed) _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.temp_get_driver), i18n.get(lang, .temp_get_driver));
        if (installed and (!registered or state == .moved or state == .not_registered)) {
            _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.temp_allow), i18n.get(lang, if (state == .moved) .temp_allow_again else .temp_allow));
        }
        if (registered) _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.temp_remove), i18n.get(lang, .temp_remove));
        return menu;
    }

    /// Registers the helper task (one UAC prompt) and turns the display on.
    fn allowTemps(app: *App) void {
        if (!sensor_client.pawnioInstalled()) {
            _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .temp_no_driver_hint), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
            return;
        }
        switch (sensor_client.registerTask(app.gpa, app.dir_path)) {
            .done => {
                var exe_buf: [1024]u16 = undefined;
                if (platform.exePath(&exe_buf)) |exe| {
                    var u: [3100]u8 = undefined;
                    const n = std.unicode.wtf16LeToWtf8(&u, exe);
                    app.settings.sensor_task_exe.set(u[0..n]);
                }
                app.settings.hardware_monitor_item |= Settings.hw_cpu;
                app.saveSettings();
                // Start over, so the new task is used straight away.
                app.stopTemps();
                app.updateTemps(app.clock.nowNs());
                app.relayout();
                _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .temp_allowed), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
            },
            .cancelled => {},
            .failed => _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .temp_allow_failed), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONWARNING),
        }
    }

    /// Removes the helper task (another UAC prompt).
    fn removeTemps(app: *App) void {
        app.stopTemps();
        switch (sensor_client.unregisterTask(app.gpa)) {
            .done => {
                app.settings.sensor_task_exe.set("");
                app.settings.hardware_monitor_item &= ~Settings.hw_cpu;
                app.saveSettings();
                app.relayout();
                _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .temp_removed), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
            },
            .cancelled => {},
            .failed => {
                // Gone already (or never there): forget it here too.
                app.settings.sensor_task_exe.set("");
                app.saveSettings();
            },
        }
        app.updateTemps(app.clock.nowNs());
    }

    /// The plugin row under the cursor, if any.
    fn pluginRowAtCursor(app: *App) ?core.plugin_host.ItemRef {
        const p = app.plugins orelse return null;
        if (app.plugin_rows == 0 or app.hidden) return null;
        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        const y_dip = @as(f32, @floatFromInt(pt.y - app.current.top)) / app.scale();
        const top: f32 = @floatFromInt(render.Layout.itemsTop(app.settings.show_details));
        if (y_dip < top) return null;
        const row: usize = @intFromFloat((y_dip - top) / render.Layout.item_h);
        return p.rowItem(row);
    }

    /// Passes a click to the plugin item under the cursor. True if the
    /// plugin handled it.
    fn pluginMouse(app: *App, ev: core.plugin_abi.MouseEvent) bool {
        const p = app.plugins orelse return false;
        const ref = app.pluginRowAtCursor() orelse return false;
        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        const handled = p.mgr.mouse(ref, ev, pt.x - app.current.left, pt.y - app.current.top, @ptrCast(app.hwnd), 0);
        if (handled) app.redraw();
        return handled;
    }

    // --- Sampling and drawing ------------------------------------------------

    fn sample(app: *App) void {
        const ifaces = app.sampler.read(app.gpa) catch |e| blk: {
            log.warn("reading interfaces failed: {t}", .{e});
            break :blk &.{};
        };
        const now = app.clock.nowNs();
        app.sample_count +%= 1;
        app.model.tick(app.gpa, &app.settings, .{
            .now_ns = now,
            .date = sys.localDate(),
            .interfaces = ifaces,
            .cpu_times = sys.cpuTimes(),
            .memory = sys.memory(),
        }) catch |e| log.warn("update failed: {t}", .{e});

        if (app.model.history.dirty and now -% app.last_history_save_ns >= history_save_interval_ns) {
            app.saveHistory();
            app.last_history_save_ns = now;
        }
        app.updateTemps(now);
        app.updatePluginValues();
        if (app.plugins) |p| p.sample();
        // The capsule is only redrawn when its mark changes.
        if (app.hidden) app.updateHandle() else app.redraw();
        if (app.taskbar) |tb| {
            if (!tb.tick()) app.recreateTaskbar();
        }
        app.updateTrayTip();
        if (app.history_win) |hw| hw.refresh();
    }

    pub fn unitOptions(app: *const App) units.Options {
        const s = app.settings;
        return .{
            .unit = s.speed_unit,
            .bits = !s.unit_byte,
            .short = s.speed_short_mode,
            .space = s.separate_value_unit_with_space,
            .hide_unit = s.hide_unit,
        };
    }

    pub fn redraw(app: *App) void {
        const hwnd = app.hwnd orelse return;
        const m = &app.model;
        const opt = app.unitOptions();
        var frame: render.Frame = .{
            .up_text = units.formatRate(&app.up_buf, m.tx_rate, opt),
            .down_text = units.formatRate(&app.down_buf, m.rx_rate, opt),
            .swap = app.settings.swap_up_down,
            .details = app.settings.show_details,
            .palette = .get(app.dark, app.accent),
            .dark = app.dark,
            .cpu_label = i18n.utf8(app.lang, .label_cpu),
            .mem_label = i18n.utf8(app.lang, .label_mem),
        };
        if (app.settings.show_details) {
            frame.cpu_text = if (m.cpu_percent) |p| units.formatPercent(&app.cpu_buf, p, app.settings.hide_percent) else "-";
            if (app.settings.cpuTempOn()) {
                // "23%  47°C" on the CPU meter.
                var tb: [16]u8 = undefined;
                const temp = core.sensor.format(&tb, app.cpuTemp(), false);
                const n = frame.cpu_text.len;
                if (n + 2 + temp.len <= app.cpu_buf.len) {
                    std.mem.copyForwards(u8, app.cpu_buf[0..n], frame.cpu_text);
                    @memcpy(app.cpu_buf[n..][0..2], "  ");
                    @memcpy(app.cpu_buf[n + 2 ..][0..temp.len], temp);
                    frame.cpu_text = app.cpu_buf[0 .. n + 2 + temp.len];
                }
            }
            frame.cpu_frac = (m.cpu_percent orelse 0) / 100;
            if (m.memory) |mem| {
                frame.mem_frac = mem.percent() / 100;
                frame.mem_text = switch (app.settings.memory_display) {
                    .percent => units.formatPercent(&app.mem_buf, mem.percent(), app.settings.hide_percent),
                    .used => units.formatSize(&app.mem_buf, mem.used(), .{ .short = true }),
                    .available => units.formatSize(&app.mem_buf, mem.available, .{ .short = true }),
                };
            } else frame.mem_text = "-";
        }
        if (app.plugins) |p| {
            frame.rows = p.frameRows();
            frame.custom = p.customDraw();
            // A plugin that crashed loses its rows: items that were past
            // the row limit take its place, and the window is resized.
            if (frame.rows.len != app.plugin_rows) {
                p.refreshShown(app.settings.plugin_hidden_items.slice());
                app.plugin_rows = p.rowCount();
                return app.relayout();
            }
        }
        if (app.settings.show_graph) {
            frame.graph = .{ .rx = &m.rx_graph, .tx = &m.tx_graph, .max = m.graphMax() };
        }
        // The body, and the window around it with room for the shadow.
        // Size, position and pixels change in one UpdateLayeredWindow call,
        // so a morph between panel and capsule never flickers.
        const lk = app.look();
        const mg: f32 = @floatFromInt(app.marginPx());
        const wx = @floor(lk.rect.x - mg);
        const wy = @floor(lk.rect.y - mg);
        const ww: i32 = @intFromFloat(@ceil(lk.rect.right() + mg) - wx);
        const wh: i32 = @intFromFloat(@ceil(lk.rect.bottom() + mg) - wy);
        frame.margin = mg;
        frame.body = .{ .x = lk.rect.x - wx, .y = lk.rect.y - wy, .w = lk.rect.w, .h = lk.rect.h };
        if (app.hidden or app.anim != null) {
            // The panel's layout stays where the panel is while the body
            // shrinks to the capsule or grows back from it.
            const sh = snap.toF(app.shown);
            frame.content = .{ .x = sh.x - wx, .y = sh.y - wy, .w = sh.w, .h = sh.h };
        }
        frame.content_alpha = lk.content;
        if (lk.handle > 0) frame.handle = .{ .edge = app.dock_edge, .alpha = lk.handle, .level = app.handle_level, .pulse = lk.pulse };
        app.renderer.draw(ww, wh, &frame) catch |e| {
            log.warn("drawing failed: {t}", .{e});
            return;
        };
        const alpha: u8 = @intCast(@as(u32, app.settings.transparency) * 255 / 100);
        app.renderer.present(hwnd, .{ .x = @intFromFloat(wx), .y = @intFromFloat(wy) }, alpha);
    }

    /// Recomputes the size after a DPI or content change, keeping the
    /// window docked if it was.
    pub fn relayout(app: *App) void {
        const size = app.sizeForDpi(app.dpi);
        var r = app.shown;
        r.right = r.left + size[0];
        r.bottom = r.top + size[1];
        var buf: [16]snap.Monitor = undefined;
        const mons = monitors(&buf);
        if (app.dock_edge != .none) {
            if (snap.reattach(r, app.dock_edge, mons)) |re| r = re else app.undock();
        } else if (!app.settings.allow_out_of_border) {
            r = snap.clampInto(r, mons[snap.monitorFor(r, mons)].work);
        }
        app.shown = r;
        app.stopAnim();
        const target = if (app.hidden) app.handleRect() else r;
        app.setWindowRect(target);
        app.redraw();
    }

    fn undock(app: *App) void {
        app.dock_edge = .none;
        app.settings.docked_edge = .none;
        if (app.hidden) {
            app.hidden = false;
            app.setWindowRect(app.shown);
        }
        app.applyStyles();
    }

    // --- Docking and animation -----------------------------------------------
    //
    // A window flush with an outer screen edge collapses into a small
    // capsule, half past the edge. Resting the cursor on it brings the
    // panel back out. Every animation is a `Tween`: positions come from the
    // time since it started (the timer only decides how often a frame is
    // drawn), and with "animate controls" off in Windows it jumps to the end.

    /// Where things settle with no animation running.
    fn restLook(app: *const App) Look {
        if (app.hidden) return .{ .rect = snap.toF(app.handleRect()), .content = 0, .handle = 1 };
        return .{ .rect = snap.toF(app.current), .content = 1, .handle = 0 };
    }

    fn look(app: *const App) Look {
        const a = app.anim orelse return app.restLook();
        if (a.kind == .move) return app.restLook();
        return a.at(app.tweenT(a));
    }

    fn tweenT(app: *const App, a: Tween) f32 {
        const elapsed = app.clock.nowNs() -| a.start_ns;
        return @as(f32, @floatFromInt(elapsed)) / @as(f32, @floatFromInt(@as(u64, a.ms) * std.time.ns_per_ms));
    }

    fn animationsOn(app: *const App) bool {
        if (app.animations_override) |o| return o;
        var on: w.BOOL = w.TRUE;
        if (w.SystemParametersInfoW(w.SPI_GETCLIENTAREAANIMATION, 0, &on, 0) == 0) return true;
        return on != 0;
    }

    fn startTween(app: *App, tw: Tween) void {
        var t = tw;
        t.start_ns = app.clock.nowNs();
        if (!app.animationsOn()) {
            app.stopAnim();
            app.finishTween(t);
            return;
        }
        app.anim = t;
        const interval: u32 = if (t.kind == .flash) Motion.flash_frame_ms else Motion.frame_ms;
        _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.animate), interval, null);
    }

    pub fn stopAnim(app: *App) void {
        app.anim = null;
        if (app.hwnd) |h| _ = w.KillTimer(h, @backingInt(Timer.animate));
    }

    fn stepAnim(app: *App) void {
        const a = app.anim orelse return app.stopAnim();
        const t = app.tweenT(a);
        if (t >= 1) {
            app.stopAnim();
            return app.finishTween(a);
        }
        const lk = a.at(t);
        if (a.kind == .move) {
            app.moveWindowTo(snap.fromF(lk.rect));
        } else {
            app.current = snap.fromF(lk.rect);
            app.redraw();
        }
    }

    /// Lands a tween at its end and starts whatever follows it.
    fn finishTween(app: *App, a: Tween) void {
        switch (a.kind) {
            .move => {
                app.moveWindowTo(snap.fromF(a.to.rect));
                app.landed();
            },
            .collapse => {
                app.current = app.handleRect();
                app.redraw();
                // Dropped with the cursor on the spot the capsule now
                // covers: wait until it moves away before reacting.
                if (app.cursorOverWindow(true)) {
                    app.need_leave = true;
                    app.trackLeave();
                }
            },
            .pop => app.startExpand(),
            .expand => {
                app.current = app.shown;
                app.redraw();
                app.trackLeave();
                if (!app.cursorOverWindow(false)) app.scheduleHide();
            },
            .flash => app.redraw(),
        }
    }

    fn scheduleHide(app: *App) void {
        if (app.dock_edge == .none or app.hidden) return;
        app.drop_collapse = false;
        _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.hide_delay), hide_delay_ms, null);
    }

    fn onHideTimer(app: *App) void {
        _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hide_delay));
        const force = app.drop_collapse;
        app.drop_collapse = false;
        app.collapse(force);
    }

    /// Shrinks the panel into the capsule on its edge. Unless `force`d,
    /// not while the cursor is on it.
    pub fn collapse(app: *App, force: bool) void {
        if (app.dock_edge == .none or app.hidden or app.drag != null or app.in_menu) return;
        if (!force and app.cursorOverWindow(false)) return;
        if (app.anim) |a| if (a.kind == .move) return;
        const from = app.look();
        app.hidden = true;
        app.handle_level = app.trafficLevel();
        app.startTween(.{
            .kind = .collapse,
            .from = from,
            .to = .{ .rect = snap.toF(app.handleRect()), .content = 0, .handle = 1 },
            .start_ns = 0,
            .ms = Motion.collapse_ms,
            .overshoot = Motion.collapse_overshoot,
            // The text goes in the first few frames, the mark comes in the
            // last few: a short crossfade, never both at once.
            .content_win = .{ 0, 0.22 },
            .handle_win = .{ 0.62, 1 },
        });
    }

    /// The capsule swells a little, then the panel grows out of it.
    fn startPop(app: *App) void {
        if (!app.hidden or app.anim != null) return;
        const rest = app.restLook();
        const ax: f32, const ay: f32 = switch (app.dock_edge) {
            .left => .{ 0, 0.5 },
            .right => .{ 1, 0.5 },
            .top => .{ 0.5, 0 },
            .bottom => .{ 0.5, 1 },
            .none => .{ 0.5, 0.5 },
        };
        var to = rest;
        to.rect = rest.rect.scaled(Motion.pop_scale, ax, ay);
        app.startTween(.{ .kind = .pop, .from = rest, .to = to, .start_ns = 0, .ms = Motion.pop_ms });
    }

    fn startExpand(app: *App) void {
        const from = app.look();
        app.hidden = false;
        app.startTween(.{
            .kind = .expand,
            .from = from,
            .to = .{ .rect = snap.toF(app.shown), .content = 1, .handle = 0 },
            .start_ns = 0,
            .ms = Motion.expand_ms,
            .overshoot = Motion.expand_overshoot,
            .content_win = .{ 0.45, 1 },
            .handle_win = .{ 0, 0.3 },
        });
    }

    /// Brings the panel out now (tray, a second instance, the self-test).
    pub fn expand(app: *App) void {
        if (!app.hidden) return;
        _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hover));
        app.hover_pending = false;
        app.need_leave = false;
        app.startExpand();
    }

    fn trafficLevel(app: *const App) render.Handle.Level {
        const m = &app.model;
        if (m.rx_rate +| m.tx_rate < busy_rate) return .idle;
        return if (m.rx_rate >= m.tx_rate) .down else .up;
    }

    /// While collapsed only the capsule's mark changes, and only when the
    /// traffic level does: one short glow, then no timer runs at all.
    pub fn updateHandle(app: *App) void {
        const level = app.trafficLevel();
        if (level == app.handle_level) return;
        app.handle_level = level;
        // A running move or morph draws it; a glow starts over.
        if (app.anim) |a| if (a.kind != .flash) return;
        const rest = app.restLook();
        app.startTween(.{ .kind = .flash, .from = rest, .to = rest, .start_ns = 0, .ms = Motion.flash_ms });
        app.redraw();
    }

    /// `with_margin`: count the shadow around it too (a bigger target for
    /// the small capsule).
    fn cursorOverWindow(app: *App, with_margin: bool) bool {
        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        const r = if (with_margin) app.windowRectFor(app.current) else app.current;
        return r.containsPoint(pt.x, pt.y);
    }

    fn trackLeave(app: *App) void {
        if (app.tracking_leave) return;
        var tme: w.TRACKMOUSEEVENT = .{ .dwFlags = w.TME_LEAVE, .hwndTrack = app.hwnd.? };
        if (w.TrackMouseEvent(&tme) != 0) app.tracking_leave = true;
    }

    // --- Mouse ------------------------------------------------------------------

    fn onMouseMove(app: *App) void {
        app.trackLeave();
        if (app.hidden) {
            if (app.need_leave or app.hover_pending) return;
            if (app.anim) |a| if (a.kind != .flash) return;
            app.hover_pending = true;
            _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.hover), hover_ms, null);
            return;
        }
        // A drop onto the edge collapses even with the cursor still there.
        if (!app.drop_collapse) _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hide_delay));
        app.dragStep();
    }

    fn onHoverTimer(app: *App) void {
        _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hover));
        app.hover_pending = false;
        if (!app.hidden or app.need_leave) return;
        if (!app.cursorOverWindow(true)) return;
        if (app.anim) |a| {
            if (a.kind != .flash) return;
            app.stopAnim();
        }
        app.startPop();
    }

    fn onMouseLeave(app: *App) void {
        app.tracking_leave = false;
        app.need_leave = false;
        if (app.hover_pending) {
            _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hover));
            app.hover_pending = false;
        }
        if (app.drag == null) app.scheduleHide();
    }

    /// Moves the window to follow the cursor. Driven both by mouse
    /// messages and by a timer, so the drag keeps going even when mouse
    /// messages stop arriving (lost capture, fast movement). Pushed past a
    /// screen edge it stretches like a rubber band; where it lands is
    /// decided when the button is released.
    fn dragStep(app: *App) void {
        const d = &(app.drag orelse return);
        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        if (!d.moved) {
            const threshold = @max(3, app.dip(3));
            if (@abs(pt.x - d.start_x) < threshold and @abs(pt.y - d.start_y) < threshold) return;
            d.moved = true;
        }
        var r = app.current.moveTo(pt.x - d.grab_x, pt.y - d.grab_y);
        if (!app.settings.allow_out_of_border) {
            var buf: [16]snap.Monitor = undefined;
            const mons = monitors(&buf);
            const work = mons[snap.monitorFor(r, mons)].work;
            r = snap.rubberBand(r, work, @floatFromInt(app.dip(snap_zone_dip)), rubber_factor);
        }
        if (r.eql(app.current)) return;
        app.moveWindowTo(r);
    }

    fn primaryButtonDown() bool {
        const vk: i32 = if (w.GetSystemMetrics(w.SM_SWAPBUTTON) != 0) w.VK_RBUTTON else w.VK_LBUTTON;
        return w.GetAsyncKeyState(vk) < 0;
    }

    fn onDragTimer(app: *App) void {
        if (app.drag == null) {
            _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.drag));
            return;
        }
        app.dragStep();
        if (!primaryButtonDown()) app.onLButtonUp();
    }

    fn onLButtonDown(app: *App) void {
        if (app.settings.lock_window_pos or app.hidden) return;
        // Only the panel itself, not its shadow, picks the window up.
        if (!app.cursorOverWindow(false)) return;
        if (app.anim) |a| {
            app.stopAnim();
            // Caught mid-spring it stays where it is; growing out of the
            // capsule it is finished at once.
            if (a.kind != .move) app.finishTween(a);
        }
        app.drop_collapse = false;
        _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.hide_delay));
        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        app.drag = .{
            .grab_x = pt.x - app.current.left,
            .grab_y = pt.y - app.current.top,
            .start_x = pt.x,
            .start_y = pt.y,
        };
        _ = w.SetCapture(app.hwnd.?);
        _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.drag), 10, null);
    }

    fn onLButtonUp(app: *App) void {
        if (app.drag == null) return;
        app.dragStep(); // land exactly where the button was released
        const d = app.drag.?;
        app.drag = null;
        _ = w.KillTimer(app.hwnd.?, @backingInt(Timer.drag));
        if (w.GetCapture() == app.hwnd) _ = w.ReleaseCapture();
        if (!d.moved) {
            _ = app.pluginMouse(.left_click);
            return;
        }
        // Moving to a screen with another scale is applied only now, so
        // the panel does not change size under the cursor mid-drag.
        const dpi = app.windowDpi();
        if (dpi != app.dpi) {
            const old_w = app.current.width();
            const old_h = app.current.height();
            app.dpi = dpi;
            app.renderer.setScale(app.scale()) catch {};
            const size = app.sizeForDpi(dpi);
            var pt: w.POINT = .{};
            _ = w.GetCursorPos(&pt);
            const gx = @divTrunc(d.grab_x * size[0], @max(old_w, 1));
            const gy = @divTrunc(d.grab_y * size[1], @max(old_h, 1));
            app.setWindowRect(.{ .left = pt.x - gx, .top = pt.y - gy, .right = pt.x - gx + size[0], .bottom = pt.y - gy + size[1] });
            app.redraw();
        }
        app.dropAt(app.current);
    }

    /// Where a dragged window released at `r` comes to rest: within the
    /// snap zone of an edge it springs onto it (bouncing off the edge, never
    /// past it); stretched past an edge it springs back.
    pub fn dropAt(app: *App, r: Rect) void {
        var buf: [16]snap.Monitor = undefined;
        const mons = monitors(&buf);
        const work = mons[snap.monitorFor(r, mons)].work;
        const keep_inside = !app.settings.allow_out_of_border;
        var target = r;
        if (app.settings.snap_to_edges) {
            target = snap.snapMove(r, mons, app.dip(snap_zone_dip), keep_inside);
        } else if (keep_inside) {
            target = snap.clampInto(r, work);
        }
        if (!r.eql(app.current)) app.moveWindowTo(r);
        if (target.eql(r)) return app.landed();
        const inside = target.left >= work.left and target.top >= work.top and target.right <= work.right and target.bottom <= work.bottom;
        const from: Look = .{ .rect = snap.toF(r), .content = 1, .handle = 0 };
        app.startTween(.{
            .kind = .move,
            .from = from,
            .to = .{ .rect = snap.toF(target), .content = 1, .handle = 0 },
            .start_ns = 0,
            .ms = Motion.snap_ms,
            .overshoot = Motion.snap_overshoot,
            .bounce = if (inside) snap.toF(work) else null,
        });
    }

    /// After a drop: remember the spot, and dock (and soon collapse) when
    /// it is flush with an outer screen edge.
    fn landed(app: *App) void {
        app.shown = app.current;
        var buf: [16]snap.Monitor = undefined;
        app.dock_edge = if (app.autoHideAllowed()) snap.hideEdge(app.shown, monitors(&buf)) else .none;
        app.settings.docked_edge = app.dock_edge;
        app.applyStyles();
        app.saveSettings();
        if (app.dock_edge != .none) {
            app.drop_collapse = true;
            _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.hide_delay), drop_hide_ms, null);
        }
    }

    fn onDoubleClick(app: *App) void {
        if (app.pluginMouse(.double_click)) return;
        app.runDoubleClick(app.settings.double_click_action);
    }

    pub fn runDoubleClick(app: *App, action: core.settings.DoubleClick) void {
        switch (action) {
            .connection_info => app.showConnectionInfo(),
            .history => app.showHistory(),
            .toggle_details => app.toggle(&app.settings.show_details),
            .task_manager => _ = w.ShellExecuteW(null, L("open"), L("taskmgr.exe"), null, null, w.SW_SHOWNORMAL),
            .run_program => {
                var buf: [300]u16 = undefined;
                const path = utf16z(&buf, app.settings.double_click_exe.slice());
                if (path.len > 0) _ = w.ShellExecuteW(null, L("open"), path, null, null, w.SW_SHOWNORMAL);
            },
            .options, .change_skin => app.showMenu(),
            .none => {},
        }
    }

    // --- Menu -------------------------------------------------------------------

    pub fn showMenu(app: *App) void {
        const hwnd = app.hwnd.?;
        const menu = w.CreatePopupMenu() orelse return;
        defer _ = w.DestroyMenu(menu);
        const t = struct {
            fn s(a: *App, id: i18n.Id) w.LPCWSTR {
                return i18n.get(a.lang, id);
            }
        }.s;
        const st = &app.settings;

        // Connections: physical and virtual adapters, ignoring the filter
        // layers and loopback that the old version listed.
        var names: std.ArrayList([]u8) = .empty;
        defer {
            for (names.items) |n| app.gpa.free(n);
            names.deinit(app.gpa);
        }
        const conn = w.CreatePopupMenu() orelse return;
        _ = w.AppendMenuW(conn, w.MF_STRING | w.MFT_RADIOCHECK | check(st.auto_select or app.model.selection_missing), @backingInt(Cmd.conn_auto), t(app, .menu_auto_select));
        _ = w.AppendMenuW(conn, w.MF_SEPARATOR, 0, null);
        for (app.sampler.ifaces.items) |i| {
            if (!core.model.Model.selectable(i)) continue;
            if (names.items.len >= 64) break;
            const desc = app.gpa.dupe(u8, i.description) catch break;
            names.append(app.gpa, desc) catch {
                app.gpa.free(desc);
                break;
            };
            var label_buf: [600]u8 = undefined;
            const label = std.fmt.bufPrint(&label_buf, "{s}  ({s}){s}", .{
                i.alias,
                i.description,
                if (i.sample.up) "" else " ×",
            }) catch i.description;
            var wbuf: [600]u16 = undefined;
            const selected = !st.auto_select and !app.model.selection_missing and std.meta.eql(app.model.selection, core.traffic.Selection{ .one = i.sample.id });
            _ = w.AppendMenuW(conn, w.MF_STRING | w.MFT_RADIOCHECK | check(selected), Cmd.conn_base + names.items.len - 1, utf16z(&wbuf, label));
        }
        _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(conn), t(app, .menu_connection));
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.conn_info), t(app, .menu_connection_info));
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.history), t(app, .menu_history));
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);

        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.show_details), @backingInt(Cmd.show_details), t(app, .menu_show_details));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.show_graph), @backingInt(Cmd.show_graph), t(app, .menu_show_graph));

        const unit_menu = w.CreatePopupMenu() orelse return;
        _ = w.AppendMenuW(unit_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.speed_unit == .auto), @backingInt(Cmd.unit_auto), t(app, .menu_unit_auto));
        _ = w.AppendMenuW(unit_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.speed_unit == .kilo), @backingInt(Cmd.unit_kilo), t(app, .menu_unit_kilo));
        _ = w.AppendMenuW(unit_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.speed_unit == .mega), @backingInt(Cmd.unit_mega), t(app, .menu_unit_mega));
        _ = w.AppendMenuW(unit_menu, w.MF_SEPARATOR, 0, null);
        _ = w.AppendMenuW(unit_menu, w.MF_STRING | check(!st.unit_byte), @backingInt(Cmd.unit_bits), t(app, .menu_unit_bits));
        _ = w.AppendMenuW(unit_menu, w.MF_STRING | check(st.speed_short_mode), @backingInt(Cmd.unit_short), t(app, .menu_unit_short));
        _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(unit_menu), t(app, .menu_units));

        const theme_menu = w.CreatePopupMenu() orelse return;
        _ = w.AppendMenuW(theme_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.theme == .system), @backingInt(Cmd.theme_system), t(app, .menu_theme_system));
        _ = w.AppendMenuW(theme_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.theme == .dark), @backingInt(Cmd.theme_dark), t(app, .menu_theme_dark));
        _ = w.AppendMenuW(theme_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.theme == .light), @backingInt(Cmd.theme_light), t(app, .menu_theme_light));
        _ = w.AppendMenuW(theme_menu, w.MF_SEPARATOR, 0, null);
        for (Cmd.opacity_steps, 0..) |pct, n| {
            var lb: [16]u16 = undefined;
            var ub: [16]u8 = undefined;
            const label = std.fmt.bufPrint(&ub, "{d}%", .{pct}) catch unreachable;
            _ = w.AppendMenuW(theme_menu, w.MF_STRING | w.MFT_RADIOCHECK | check(st.transparency == pct), Cmd.opacity_base + n, utf16z(&lb, label));
        }
        _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(theme_menu), t(app, .menu_theme));
        if (app.pluginMenu()) |pm| _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(pm), t(app, .menu_plugins));
        if (app.taskbarMenu()) |tm| _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(tm), t(app, .menu_taskbar));
        if (app.temperatureMenu()) |tm| _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(tm), t(app, .menu_temperature));
        if (app.updateMenu()) |um| _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(um), t(app, .menu_update));
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);

        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.always_on_top), @backingInt(Cmd.always_on_top), t(app, .menu_always_on_top));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.snap_to_edges), @backingInt(Cmd.snap_edges), t(app, .menu_snap_to_edges));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.edge_auto_hide) | (if (st.mouse_penetrate) w.MF_GRAYED else 0), @backingInt(Cmd.edge_hide), t(app, .menu_edge_auto_hide));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.lock_window_pos), @backingInt(Cmd.lock_position), t(app, .menu_lock_position));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.mouse_penetrate), @backingInt(Cmd.click_through), t(app, .menu_click_through));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.hide_when_fullscreen), @backingInt(Cmd.hide_fullscreen), t(app, .menu_hide_when_fullscreen));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(platform.autostartEnabled()), @backingInt(Cmd.autostart), t(app, .menu_autostart));
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.toggle_window), t(app, if (st.hide_main_window) .menu_show_window else .menu_hide_window));
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.open_dir), t(app, .menu_open_config_dir));
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.exit), t(app, .menu_exit));

        var pt: w.POINT = .{};
        _ = w.GetCursorPos(&pt);
        app.in_menu = true;
        defer app.in_menu = false;
        const owner = app.menu_owner orelse hwnd;
        _ = w.SetForegroundWindow(owner);
        const cmd = w.TrackPopupMenu(menu, w.TPM_RIGHTBUTTON | w.TPM_RETURNCMD | w.TPM_NONOTIFY, pt.x, pt.y, 0, owner, null);
        _ = w.PostMessageW(owner, 0, 0, 0); // WM_NULL, see KB135788
        if (cmd > 0) app.runCommand(@intCast(cmd), names.items);
        if (!app.cursorOverWindow(false)) app.scheduleHide();
    }

    fn check(on: bool) u32 {
        return if (on) w.MF_CHECKED else 0;
    }

    /// The taskbar window submenu: shown or not, which items, where.
    pub fn taskbarMenu(app: *App) ?w.HMENU {
        const st = &app.settings;
        const menu = w.CreatePopupMenu() orelse return null;
        const lang = app.lang;
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.show_taskbar_wnd), @backingInt(Cmd.taskbar_show), i18n.get(lang, .menu_taskbar_show));
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
        const names = [_]i18n.Id{ .item_up, .item_down, .item_total, .item_cpu, .item_cpu_temp, .item_memory, .item_today };
        for (core.taskbar_layout.Builtin.order, names, 0..) |b, name, i| {
            _ = w.AppendMenuW(menu, w.MF_STRING | check(st.tbar_display_item & b.bit() != 0), Cmd.taskbar_builtin_base + i, i18n.get(lang, name));
        }
        if (app.plugins) |p| {
            var index: usize = 0;
            var any = false;
            for (p.mgr.plugins.items) |*pl| {
                for (pl.items.items) |it| {
                    defer index += 1;
                    if (!pl.active() or index >= Cmd.taskbar_plugin_max) continue;
                    if (!any) _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
                    any = true;
                    var wb: [200]u16 = undefined;
                    _ = w.AppendMenuW(menu, w.MF_STRING | check(st.tbar_plugin_items.contains(it.id)), Cmd.taskbar_plugin_base + index, utf16z(&wb, it.name));
                }
            }
        }
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.tbar_wnd_on_left), @backingInt(Cmd.taskbar_on_left), i18n.get(lang, .menu_taskbar_on_left));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(st.tbar_horizontal_arrange), @backingInt(Cmd.taskbar_one_row), i18n.get(lang, .menu_taskbar_one_row));
        return menu;
    }

    /// Returns true if `id` was a taskbar item command.
    fn runTaskbarItemCommand(app: *App, id: u16) bool {
        const st = &app.settings;
        const order = core.taskbar_layout.Builtin.order;
        if (id >= Cmd.taskbar_builtin_base and id < Cmd.taskbar_builtin_base + order.len) {
            st.tbar_display_item ^= order[id - Cmd.taskbar_builtin_base].bit();
            app.taskbarChanged();
            return true;
        }
        if (id >= Cmd.taskbar_plugin_base and id < Cmd.taskbar_plugin_base + Cmd.taskbar_plugin_max) {
            const p = app.plugins orelse return true;
            var index: usize = id - Cmd.taskbar_plugin_base;
            for (p.mgr.plugins.items) |pl| {
                if (index < pl.items.items.len) {
                    const item_id = pl.items.items[index].id;
                    _ = st.tbar_plugin_items.setContained(item_id, !st.tbar_plugin_items.contains(item_id));
                    app.taskbarChanged();
                    return true;
                }
                index -= pl.items.items.len;
            }
            return true;
        }
        return false;
    }

    /// The Plugins submenu: per plugin, its items (shown or not), its own
    /// commands, options, about and disable.
    pub fn pluginMenu(app: *App) ?w.HMENU {
        const p = app.plugins orelse return null;
        const lang = app.lang;
        const menu = w.CreatePopupMenu() orelse return null;
        var item_index: usize = 0;
        for (p.mgr.plugins.items, 0..) |*pl, pi| {
            if (pi >= Cmd.max_plugins) break;
            const sub = w.CreatePopupMenu() orelse break;
            for (pl.items.items) |it| {
                defer item_index += 1;
                if (!pl.active()) continue;
                var wb: [200]u16 = undefined;
                const shown = !app.settings.plugin_hidden_items.contains(it.id);
                _ = w.AppendMenuW(sub, w.MF_STRING | check(shown), Cmd.plugin_item_base + item_index, utf16z(&wb, it.name));
            }
            if (pl.active()) {
                const n = p.mgr.commandCount(pi);
                if (n > 0) _ = w.AppendMenuW(sub, w.MF_SEPARATOR, 0, null);
                for (0..n) |ci| {
                    var nb: [128]u16 = undefined;
                    const name = p.mgr.commandName(pi, ci, nb[0 .. nb.len - 1]) orelse continue;
                    nb[name.len] = 0;
                    _ = w.AppendMenuW(sub, w.MF_STRING | check(p.mgr.commandChecked(pi, ci)), Cmd.plugin_cmd_base + pi * 32 + ci, @ptrCast(&nb));
                }
                _ = w.AppendMenuW(sub, w.MF_SEPARATOR, 0, null);
                _ = w.AppendMenuW(sub, w.MF_STRING, Cmd.plugin_options_base + pi, i18n.get(lang, .plugin_options));
            } else if (pl.items.items.len > 0) {
                _ = w.AppendMenuW(sub, w.MF_SEPARATOR, 0, null);
            }
            _ = w.AppendMenuW(sub, w.MF_STRING, Cmd.plugin_about_base + pi, i18n.get(lang, .plugin_about));
            const disabled = pl.state == .disabled;
            _ = w.AppendMenuW(sub, w.MF_STRING, Cmd.plugin_toggle_base + pi, i18n.get(lang, if (disabled) .plugin_enable else .plugin_disable));

            var label: [300]u8 = undefined;
            const suffix: []const u8 = switch (pl.state) {
                .loaded => "",
                .disabled => i18n.utf8(lang, .plugin_state_disabled),
                .faulted => i18n.utf8(lang, .plugin_state_faulted),
                else => i18n.utf8(lang, .plugin_state_failed),
            };
            const text = std.fmt.bufPrint(&label, "{s}{s}", .{ pl.name(), suffix }) catch pl.name();
            var tb: [300]u16 = undefined;
            _ = w.AppendMenuW(menu, w.MF_POPUP, @intFromPtr(sub), utf16z(&tb, text));
        }
        if (p.mgr.plugins.items.len == 0) {
            _ = w.AppendMenuW(menu, w.MF_STRING | w.MF_GRAYED, 0, i18n.get(lang, .plugin_none));
        }
        _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
        _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.open_plugin_dir), i18n.get(lang, .plugin_open_dir));
        return menu;
    }

    /// Returns true if `id` was a plugin command.
    fn runPluginCommand(app: *App, id: u16) bool {
        const p = app.plugins orelse return false;
        const n_plugins = p.mgr.plugins.items.len;
        if (id >= Cmd.plugin_item_base and id < Cmd.plugin_cmd_base) {
            var index: usize = id - Cmd.plugin_item_base;
            for (p.mgr.plugins.items) |pl| {
                if (index < pl.items.items.len) {
                    const item_id = pl.items.items[index].id;
                    const st = &app.settings.plugin_hidden_items;
                    _ = st.setContained(item_id, !st.contains(item_id));
                    p.refreshShown(st.slice());
                    app.plugin_rows = p.rowCount();
                    app.saveSettings();
                    app.relayout();
                    return true;
                }
                index -= pl.items.items.len;
            }
            return true;
        }
        if (id >= Cmd.plugin_cmd_base and id < Cmd.plugin_cmd_base + Cmd.max_plugins * 32) {
            const off = id - Cmd.plugin_cmd_base;
            if (off / 32 < n_plugins) p.mgr.runCommand(off / 32, off % 32, @ptrCast(app.hwnd));
            app.redraw();
            return true;
        }
        if (id >= Cmd.plugin_options_base and id < Cmd.plugin_options_base + Cmd.max_plugins) {
            const pi = id - Cmd.plugin_options_base;
            if (pi < n_plugins) {
                if (p.mgr.showOptions(pi, @ptrCast(app.menu_owner orelse app.hwnd)) == null) {
                    _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .plugin_no_options), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
                }
                app.redraw();
            }
            return true;
        }
        if (id >= Cmd.plugin_about_base and id < Cmd.plugin_about_base + Cmd.max_plugins) {
            const pi = id - Cmd.plugin_about_base;
            if (pi < n_plugins) app.showPluginInfo(&p.mgr.plugins.items[pi]);
            return true;
        }
        if (id >= Cmd.plugin_toggle_base and id < Cmd.plugin_toggle_base + Cmd.max_plugins) {
            const pi = id - Cmd.plugin_toggle_base;
            if (pi < n_plugins) {
                const pl = &p.mgr.plugins.items[pi];
                const st = &app.settings.plugin_disabled;
                _ = st.setContained(pl.file_name, !st.contains(pl.file_name));
                app.saveSettings();
                _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .plugin_restart_hint), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
            }
            return true;
        }
        return false;
    }

    fn showPluginInfo(app: *App, pl: *const core.plugin_host.Plugin) void {
        var buf: [2048]u8 = undefined;
        var wr: std.Io.Writer = .fixed(&buf);
        const lang = app.lang;
        wr.print("{s}\n", .{pl.name()}) catch {};
        const desc = pl.infoText(.description);
        if (desc.len > 0) wr.print("{s}\n", .{desc}) catch {};
        wr.writeAll("\n") catch {};
        const fields = [_]struct { i18n.Id, core.plugin_abi.InfoIndex }{
            .{ .plugin_author, .author },
            .{ .plugin_version, .version },
            .{ .plugin_copyright, .copyright },
            .{ .plugin_url, .url },
        };
        inline for (fields) |f| {
            const v = pl.infoText(f[1]);
            if (v.len > 0) wr.print("{s}: {s}\n", .{ i18n.utf8(lang, f[0]), v }) catch {};
        }
        wr.print("{s}: {s}\n", .{ i18n.utf8(lang, .plugin_file), pl.file_name }) catch {};
        const status: []const u8 = switch (pl.state) {
            .loaded => i18n.utf8(lang, .plugin_status_ok),
            .disabled => i18n.utf8(lang, .plugin_state_disabled),
            .load_failed => if (pl.os_error == 193) i18n.utf8(lang, .plugin_status_not_x64) else i18n.utf8(lang, .plugin_state_failed),
            .no_entry_point, .no_instance => i18n.utf8(lang, .plugin_status_no_entry),
            .unsupported_version => i18n.utf8(lang, .plugin_status_version),
            .faulted => i18n.utf8(lang, .plugin_status_crashed),
        };
        wr.print("{s}: {s}", .{ i18n.utf8(lang, .plugin_status), status }) catch {};
        if (pl.state == .load_failed and pl.os_error != 193) wr.print(" ({d})", .{pl.os_error}) catch {};
        if (pl.state == .faulted) wr.print(" ({s}, 0x{X:0>8})", .{ pl.fault_in, pl.fault_code }) catch {};
        app.messageBox(.menu_plugins, wr.buffered());
    }

    fn toggle(app: *App, field: *bool) void {
        field.* = !field.*;
        app.settingsChanged();
    }

    fn runCommand(app: *App, id: u16, conn_names: []const []u8) void {
        const st = &app.settings;
        if (id >= Cmd.conn_base and id - Cmd.conn_base < conn_names.len) {
            st.auto_select = false;
            st.connection_name.set(conn_names[id - Cmd.conn_base]);
            return app.settingsChanged();
        }
        if (app.runPluginCommand(id)) return;
        if (app.runTaskbarItemCommand(id)) return;
        if (id >= Cmd.opacity_base and id - Cmd.opacity_base < Cmd.opacity_steps.len) {
            st.transparency = Cmd.opacity_steps[id - Cmd.opacity_base];
            return app.settingsChanged();
        }
        switch (@as(Cmd, @fromBackingInt(@intCast(id)))) {
            .conn_auto => {
                st.auto_select = true;
                app.settingsChanged();
            },
            .show_details => {
                st.show_details = !st.show_details;
                app.saveSettings();
                app.relayout();
            },
            .show_graph => app.toggle(&st.show_graph),
            .always_on_top => {
                st.always_on_top = !st.always_on_top;
                app.applyStyles();
                app.saveSettings();
            },
            .click_through => {
                st.mouse_penetrate = !st.mouse_penetrate;
                if (st.mouse_penetrate) {
                    app.undock();
                    _ = w.MessageBoxW(app.hwnd, i18n.get(app.lang, .click_through_hint), i18n.get(app.lang, .app_name), w.MB_OK | w.MB_ICONINFORMATION);
                }
                app.addTray();
                app.applyStyles();
                app.saveSettings();
            },
            .lock_position => app.toggle(&st.lock_window_pos),
            .snap_edges => app.toggle(&st.snap_to_edges),
            .edge_hide => {
                st.edge_auto_hide = !st.edge_auto_hide;
                if (!app.autoHideAllowed()) {
                    app.undock();
                } else {
                    var buf: [16]snap.Monitor = undefined;
                    app.dock_edge = snap.hideEdge(app.shown, monitors(&buf));
                    st.docked_edge = app.dock_edge;
                    app.applyStyles();
                    app.scheduleHide();
                }
                app.saveSettings();
            },
            .unit_auto, .unit_kilo, .unit_mega => |c| {
                st.speed_unit = switch (c) {
                    .unit_kilo => .kilo,
                    .unit_mega => .mega,
                    else => .auto,
                };
                app.settingsChanged();
            },
            .unit_bits => {
                st.unit_byte = !st.unit_byte;
                app.settingsChanged();
            },
            .unit_short => app.toggle(&st.speed_short_mode),
            .temp_show => {
                st.hardware_monitor_item ^= Settings.hw_cpu;
                app.saveSettings();
                app.updateTemps(app.clock.nowNs());
                app.relayout();
            },
            .temp_tip => app.toggle(&st.cpu_temp_tip_enable),
            .temp_get_driver => sensor_client.openDriverPage(),
            .temp_allow => app.allowTemps(),
            .temp_remove => app.removeTemps(),
            .update_download => app.openUpdatePage(),
            .update_check_now => app.startUpdateCheck(true),
            .update_at_start => app.toggle(&st.check_update_when_start),
            .theme_system, .theme_dark, .theme_light => |c| {
                st.theme = switch (c) {
                    .theme_dark => .dark,
                    .theme_light => .light,
                    else => .system,
                };
                app.refreshTheme();
                app.settingsChanged();
            },
            .hide_fullscreen => app.toggle(&st.hide_when_fullscreen),
            .autostart => _ = platform.setAutostart(!platform.autostartEnabled()),
            .history => app.showHistory(),
            .conn_info => app.showConnectionInfo(),
            .toggle_window => {
                st.hide_main_window = !st.hide_main_window;
                app.addTray();
                app.updateVisibility();
                app.saveSettings();
            },
            .open_dir => {
                var buf: [1024]u16 = undefined;
                _ = w.ShellExecuteW(null, L("open"), utf16z(&buf, app.dir_path), null, null, w.SW_SHOWNORMAL);
            },
            .open_plugin_dir => if (app.plugins) |p| {
                _ = w.CreateDirectoryW(p.dir, null);
                _ = w.ShellExecuteW(null, L("open"), p.dir, null, null, w.SW_SHOWNORMAL);
            },
            .exit => _ = w.DestroyWindow(app.hwnd.?),
            .taskbar_show => {
                st.show_taskbar_wnd = !st.show_taskbar_wnd;
                app.updateTaskbar();
                app.saveSettings();
            },
            .taskbar_on_left => {
                st.tbar_wnd_on_left = !st.tbar_wnd_on_left;
                app.taskbarChanged();
            },
            .taskbar_one_row => {
                st.tbar_horizontal_arrange = !st.tbar_horizontal_arrange;
                app.taskbarChanged();
            },
            _ => {},
        }
    }

    fn settingsChanged(app: *App) void {
        app.updatePluginValues();
        if (app.plugins) |p| p.sendSettings();
        app.saveSettings();
        app.redraw();
        if (app.taskbar) |tb| tb.settingsChanged();
        app.updateTrayTip();
    }

    fn updateVisibility(app: *App) void {
        const visible = !app.settings.hide_main_window and !app.fullscreen_hidden;
        _ = w.ShowWindow(app.hwnd.?, if (visible) w.SW_SHOWNOACTIVATE else w.SW_HIDE);
        if (visible) app.applyStyles();
    }

    // --- Tray -------------------------------------------------------------------

    fn trayWanted(app: *const App) bool {
        // Without the window or with a click-through window, the tray icon
        // is the only way back to the menu.
        return app.settings.show_notify_icon or app.settings.hide_main_window or app.settings.mouse_penetrate;
    }

    fn addTray(app: *App) void {
        if (!app.trayWanted()) return app.removeTray();
        if (app.tray_added) return;
        app.tray = .{
            .hWnd = app.hwnd,
            .uID = 1,
            .uFlags = w.NIF_MESSAGE | w.NIF_ICON | w.NIF_TIP,
            .uCallbackMessage = WM_TRAY,
            .hIcon = app.icon_small,
        };
        app.fillTrayTip();
        app.tray_added = w.Shell_NotifyIconW(w.NIM_ADD, &app.tray) != 0;
    }

    fn removeTray(app: *App) void {
        if (!app.tray_added) return;
        _ = w.Shell_NotifyIconW(w.NIM_DELETE, &app.tray);
        app.tray_added = false;
    }

    fn fillTrayTip(app: *App) void {
        const m = &app.model;
        const opt = app.unitOptions();
        var a: [32]u8 = undefined;
        var b: [32]u8 = undefined;
        var c: [32]u8 = undefined;
        var d: [32]u8 = undefined;
        const today = m.todayTotals();
        var text: [256]u8 = undefined;
        const s = std.fmt.bufPrint(&text, "↑ {s}   ↓ {s}\n{s}: ↑ {s}  ↓ {s}", .{
            units.formatRate(&a, m.tx_rate, opt),
            units.formatRate(&b, m.rx_rate, opt),
            i18n.utf8(app.lang, .label_today),
            units.formatSize(&c, today.up_bytes, .{}),
            units.formatSize(&d, today.down_bytes, .{}),
        }) catch return;
        const n = std.unicode.wtf8ToWtf16Le(app.tray.szTip[0 .. app.tray.szTip.len - 1], s[0..@min(s.len, app.tray.szTip.len - 1)]) catch 0;
        app.tray.szTip[n] = 0;
    }

    fn updateTrayTip(app: *App) void {
        if (!app.tray_added or !app.settings.show_tool_tip) return;
        app.fillTrayTip();
        app.tray.uFlags = w.NIF_TIP;
        _ = w.Shell_NotifyIconW(w.NIM_MODIFY, &app.tray);
    }

    fn onTray(app: *App, lp: w.LPARAM) void {
        switch (w.loword(lp)) {
            w.WM_RBUTTONUP => app.showMenu(),
            w.NIN_BALLOONUSERCLICK => if (app.balloon == .update) app.openUpdatePage(),
            w.WM_LBUTTONDBLCLK => {
                app.settings.hide_main_window = !app.settings.hide_main_window;
                app.updateVisibility();
                app.saveSettings();
            },
            else => {},
        }
    }

    // --- Updates ---------------------------------------------------------------

    pub const version = build_options.version;

    fn currentVersion() core.update.Version {
        return core.update.Version.parse(version) orelse .{};
    }

    fn unixSeconds() i64 {
        var ft: w.FILETIME = undefined;
        w.GetSystemTimeAsFileTime(&ft);
        // 100 ns steps since 1601.
        return @as(i64, @intCast(ft.toU64() / 10_000_000)) - 11_644_473_600;
    }

    fn autoCheckUpdate(app: *App) void {
        const st = &app.settings;
        if (!st.check_update_when_start or app.update_check != null) return;
        const now = unixSeconds();
        if (!core.update.due(st.update_last_check, now)) return;
        st.update_last_check = now;
        app.saveSettings();
        app.startUpdateCheck(false);
    }

    /// Starts a check on a worker thread; `onUpdateDone` gets the answer.
    pub fn startUpdateCheck(app: *App, manual: bool) void {
        if (app.update_check) |c| {
            // One at a time; a click while one runs makes it speak up.
            if (manual) c.manual = true;
            return;
        }
        app.update_check = update_check.Check.start(app.gpa, app.hwnd, WM_UPDATE_DONE, app.nextUpdateId(), manual, core.update.owner, core.update.repo, version) catch |e| {
            log.warn("update check not started: {t}", .{e});
            if (manual) _ = app.updateBox(.update_failed, "", w.MB_OK | w.MB_ICONWARNING);
            return;
        };
    }

    fn nextUpdateId(app: *App) u32 {
        app.update_ids +%= 1;
        return app.update_ids;
    }

    pub fn cancelUpdateCheck(app: *App) void {
        const c = app.update_check orelse return;
        app.update_check = null;
        c.cancel();
        c.destroy();
    }

    fn onUpdateDone(app: *App, id: usize, c: *update_check.Check) void {
        // A check that was cancelled has already been freed: only the
        // current one is looked at.
        const cur = app.update_check orelse return;
        if (cur != c or cur.id != id) return;
        app.update_check = null;
        const manual = c.manual;
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        app.onUpdateOutcome(c.finish(arena.allocator(), currentVersion()), manual);
    }

    /// Acts on a check's outcome: remembers a newer release for the menu,
    /// tells about it once in the tray (automatic checks) or in a message
    /// box (when the user asked).
    pub fn onUpdateOutcome(app: *App, out: core.update.Outcome, manual: bool) void {
        app.update_last = out;
        switch (out) {
            .available => |rel| {
                app.update_tag.set(rel.tag);
                app.update_page.set(rel.page);
            },
            .up_to_date, .no_release => {
                app.update_tag.set("");
                app.update_page.set("");
            },
            .failed => |f| log.info("update check failed: {t}", .{f}),
        }
        switch (out) {
            .available => |rel| log.info("update: {s} is available", .{rel.tag}),
            .up_to_date => |rel| log.info("update: latest is {s}", .{rel.tag}),
            .no_release => log.info("update: no release published", .{}),
            .failed => {},
        }
        if (manual) {
            switch (out) {
                .available => |rel| if (app.updateBox(.update_available, rel.tag, w.MB_YESNO | w.MB_ICONINFORMATION) == w.IDYES) app.openUpdatePage(),
                .up_to_date => _ = app.updateBox(.update_up_to_date, "", w.MB_OK | w.MB_ICONINFORMATION),
                .no_release => _ = app.updateBox(.update_no_release, "", w.MB_OK | w.MB_ICONINFORMATION),
                .failed => _ = app.updateBox(.update_failed, "", w.MB_OK | w.MB_ICONWARNING),
            }
            return;
        }
        if (core.update.shouldNotify(out, app.settings.update_notified.slice())) {
            app.settings.update_notified.set(out.available.tag);
            app.saveSettings();
            app.notifyUpdate(out.available.tag);
        }
    }

    fn notifyUpdate(app: *App, tag: []const u8) void {
        if (!app.tray_added) return; // the menu still offers it
        var mb: [200]u8 = undefined;
        const msg = fillIn(&mb, i18n.utf8(app.lang, .update_balloon), "{s}", tag);
        var t = app.tray;
        t.uFlags = w.NIF_INFO;
        t.dwInfoFlags = w.NIIF_INFO | w.NIIF_NOSOUND;
        const n = std.unicode.wtf8ToWtf16Le(t.szInfo[0 .. t.szInfo.len - 1], msg) catch 0;
        t.szInfo[n] = 0;
        const title = i18n.get(app.lang, .update_title);
        const tn = @min(title.len, t.szInfoTitle.len - 1);
        @memcpy(t.szInfoTitle[0..tn], title[0..tn]);
        t.szInfoTitle[tn] = 0;
        app.balloon = .update;
        _ = w.Shell_NotifyIconW(w.NIM_MODIFY, &t);
    }

    /// A message box about updates: `{s}` is the new tag, `{c}` this
    /// program's version. In the self-test it is only logged.
    fn updateBox(app: *App, comptime id: i18n.Id, tag: []const u8, flags: u32) i32 {
        var b1: [400]u8 = undefined;
        var b2: [400]u8 = undefined;
        const a = fillIn(&b1, i18n.utf8(app.lang, id), "{s}", tag);
        const text = fillIn(&b2, a, "{c}", version);
        if (app.smoke != null) {
            log.info("update box: {s}", .{text});
            return w.IDNO;
        }
        const wide = std.unicode.wtf8ToWtf16LeAllocZ(app.gpa, text) catch return 0;
        defer app.gpa.free(wide);
        return w.MessageBoxW(app.hwnd, wide, i18n.get(app.lang, .update_title), flags);
    }

    /// Opens the release page in the browser, after checking once more
    /// that it is this project's page on github.com.
    pub fn openUpdatePage(app: *App) void {
        const page = app.update_page.slice();
        if (!core.update.pageOk(page, core.update.owner, core.update.repo)) return;
        if (app.smoke != null) {
            log.info("would open {s}", .{page});
            return;
        }
        var buf: [320]u16 = undefined;
        _ = w.ShellExecuteW(null, w.L("open"), utf16z(&buf, page), null, null, w.SW_SHOWNORMAL);
    }

    fn updateMenu(app: *App) ?w.HMENU {
        const lang = app.lang;
        const menu = w.CreatePopupMenu() orelse return null;
        if (app.update_tag.slice().len > 0) {
            var lb: [120]u8 = undefined;
            var wb: [120]u16 = undefined;
            _ = w.AppendMenuW(menu, w.MF_STRING, @backingInt(Cmd.update_download), utf16z(&wb, fillIn(&lb, i18n.utf8(lang, .update_download), "{s}", app.update_tag.slice())));
            _ = w.AppendMenuW(menu, w.MF_SEPARATOR, 0, null);
        }
        const busy = app.update_check != null;
        _ = w.AppendMenuW(menu, w.MF_STRING | (if (busy) w.MF_GRAYED else 0), @backingInt(Cmd.update_check_now), i18n.get(lang, if (busy) .update_checking else .update_check_now));
        _ = w.AppendMenuW(menu, w.MF_STRING | check(app.settings.check_update_when_start), @backingInt(Cmd.update_at_start), i18n.get(lang, .update_check_at_start));
        return menu;
    }

    // --- Information boxes -------------------------------------------------------

    fn messageBox(app: *App, title: i18n.Id, text: []const u8) void {
        const buf = std.unicode.wtf8ToWtf16LeAllocZ(app.gpa, text) catch return;
        defer app.gpa.free(buf);
        _ = w.MessageBoxW(null, buf, i18n.get(app.lang, title), w.MB_OK | w.MB_ICONINFORMATION);
    }

    pub fn showHistory(app: *App) void {
        if (app.history_win) |hw| return hw.bringToFront();
        app.history_win = history_window.HistoryWindow.open(app) catch |e| blk: {
            log.warn("opening the history window failed: {t}", .{e});
            break :blk null;
        };
    }

    fn showConnectionInfo(app: *App) void {
        var out: std.Io.Writer.Allocating = .init(app.gpa);
        defer out.deinit();
        app.writeConnectionInfo(&out.writer) catch return;
        app.messageBox(.info_title, out.written());
    }

    fn writeConnectionInfo(app: *App, wr: *std.Io.Writer) !void {
        var buf: [32]u8 = undefined;
        const sel = app.model.selection;
        if (sel == .auto) try wr.print("{s}\n\n", .{i18n.utf8(app.lang, .info_auto)});
        var any = false;
        for (app.sampler.ifaces.items) |i| {
            if (!sel.includes(i.sample)) continue;
            if (sel == .auto and !i.sample.up) continue;
            any = true;
            try wr.print("{s}: {s}\n{s}: {s}\n{s}: {s}\n\n", .{
                i18n.utf8(app.lang, .info_name),  i.alias,
                i18n.utf8(app.lang, .info_desc),  i.description,
                i18n.utf8(app.lang, .info_speed), units.formatRate(&buf, i.link_speed_bps / 8, .{ .bits = true }),
            });
        }
        if (!any) try wr.writeAll(i18n.utf8(app.lang, .no_connection));
    }

    // --- Persistence -------------------------------------------------------------

    fn saveSettings(app: *App) void {
        app.settings.position_x = app.shown.left;
        app.settings.position_y = app.shown.top;
        app.settings.save(&app.ini) catch return;
        core.store.saveIni(app.io, app.dir, app.gpa, &app.ini) catch |e| log.warn("saving config failed: {t}", .{e});
    }

    fn saveHistory(app: *App) void {
        core.store.saveHistory(app.io, app.dir, app.gpa, &app.model.history) catch |e| log.warn("saving history failed: {t}", .{e});
    }

    fn housekeeping(app: *App) void {
        if (app.settings.hide_when_fullscreen) {
            const fs = platform.fullscreenAppRunning();
            if (fs != app.fullscreen_hidden) {
                app.fullscreen_hidden = fs;
                app.updateVisibility();
            }
        } else if (app.fullscreen_hidden) {
            app.fullscreen_hidden = false;
            app.updateVisibility();
        }
        // Other topmost windows (the taskbar, some games' launchers) can end
        // up above ours; reassert from time to time.
        if (!app.fullscreen_hidden and !app.settings.hide_main_window and (app.settings.always_on_top or app.dock_edge != .none))
            _ = w.SetWindowPos(app.hwnd.?, w.HWND_TOPMOST, 0, 0, 0, 0, w.SWP_NOMOVE | w.SWP_NOSIZE | w.SWP_NOACTIVATE);
    }

    fn onDisplayChange(app: *App) void {
        var buf: [16]snap.Monitor = undefined;
        const mons = monitors(&buf);
        app.shown = snap.ensureVisible(app.shown, mons, @intFromFloat(24 * app.scale()));
        app.dpi = app.windowDpi();
        app.renderer.setScale(app.scale()) catch {};
        app.relayout();
    }

    fn onDpiChanged(app: *App, wp: w.WPARAM, lp: w.LPARAM) void {
        // Mid-drag the new size waits for the button to be released.
        if (app.drag != null) return;
        app.dpi = w.hiword(wp);
        app.renderer.setScale(app.scale()) catch {};
        const suggested: *const w.RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
        if (app.drag == null and !app.hidden and app.anim == null) {
            app.shown = app.shown.moveTo(suggested.left + app.marginPx(), suggested.top + app.marginPx());
        }
        app.relayout();
    }

    fn onDestroy(app: *App) void {
        if (app.history_win) |hw| hw.close();
        if (app.menu_owner) |o| _ = w.DestroyWindow(o);
        app.menu_owner = null;
        inline for (comptime @typeInfo(Timer).@"enum".field_names) |name| _ = w.KillTimer(app.hwnd.?, @backingInt(@field(Timer, name)));
        if (app.taskbar) |tb| tb.destroy();
        app.taskbar = null;
        app.stopTemps();
        app.cancelUpdateCheck();
        app.removeTray();
        app.saveSettings();
        app.saveHistory();
        w.PostQuitMessage(0);
    }

    fn handle(app: *App, msg: u32, wp: w.WPARAM, lp: w.LPARAM) ?w.LRESULT {
        switch (msg) {
            w.WM_TIMER => switch (@as(Timer, @fromBackingInt(@intCast(wp)))) {
                .sample => app.sample(),
                .animate => app.stepAnim(),
                .hide_delay => app.onHideTimer(),
                .hover => app.onHoverTimer(),
                .housekeeping => app.housekeeping(),
                .update => {
                    _ = w.SetTimer(app.hwnd.?, @backingInt(Timer.update), 10 * 60 * 1000, null);
                    app.autoCheckUpdate();
                },
                .drag => app.onDragTimer(),
                .smoke => if (app.smoke) |*sm| sm.step(app),
                _ => return null,
            },
            w.WM_MOUSEMOVE => app.onMouseMove(),
            w.WM_MOUSELEAVE => app.onMouseLeave(),
            w.WM_LBUTTONDOWN => app.onLButtonDown(),
            w.WM_LBUTTONUP => app.onLButtonUp(),
            // Losing capture does not end a drag; the drag timer notices
            // when the button is released.
            w.WM_CAPTURECHANGED => {},
            w.WM_LBUTTONDBLCLK => app.onDoubleClick(),
            w.WM_RBUTTONUP => if (!app.pluginMouse(.right_click)) app.showMenu(),
            WM_TRAY => app.onTray(lp),
            WM_UPDATE_DONE => app.onUpdateDone(wp, @ptrFromInt(@as(usize, @bitCast(lp)))),
            WM_SHOW_EXISTING => {
                app.settings.hide_main_window = false;
                app.updateVisibility();
                app.expand();
            },
            w.WM_DPICHANGED => app.onDpiChanged(wp, lp),
            w.WM_DISPLAYCHANGE => app.onDisplayChange(),
            w.WM_SETTINGCHANGE => {
                // Theme switches and taskbar moves (work area changes).
                app.refreshTheme();
                app.onDisplayChange();
            },
            w.WM_POWERBROADCAST => {
                if (wp == w.PBT_APMRESUMEAUTOMATIC or wp == w.PBT_APMRESUMESUSPEND) app.model.meter.reset();
                return 1;
            },
            w.WM_QUERYENDSESSION => {
                app.saveHistory();
                app.saveSettings();
                return 1;
            },
            w.WM_ENDSESSION => if (wp != 0) {
                app.saveHistory();
                app.saveSettings();
            },
            w.WM_CLOSE => _ = w.DestroyWindow(app.hwnd.?),
            w.WM_DESTROY => app.onDestroy(),
            else => {
                if (msg == app.msg_taskbar_created and msg != 0) {
                    // Explorer restarted: the icon has to be added again.
                    app.tray_added = false;
                    app.addTray();
                    if (app.settings.show_taskbar_wnd) app.recreateTaskbar();
                    return 0;
                }
                return null;
            },
        }
        return 0;
    }
};

fn ownerProc(hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) callconv(.winapi) w.LRESULT {
    return w.DefWindowProcW(hwnd, msg, wp, lp);
}

fn wndProc(hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) callconv(.winapi) w.LRESULT {
    if (msg == 0x0081) { // WM_NCCREATE: lpCreateParams is the first field of CREATESTRUCTW
        const cs: *const ?*App = @ptrFromInt(@as(usize, @bitCast(lp)));
        if (cs.*) |app| {
            app.hwnd = hwnd;
            _ = w.SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(app)));
        }
        return w.DefWindowProcW(hwnd, msg, wp, lp);
    }
    const ptr: usize = @bitCast(w.GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (ptr != 0) {
        const app: *App = @ptrFromInt(ptr);
        if (app.handle(msg, wp, lp)) |r| return r;
    }
    return w.DefWindowProcW(hwnd, msg, wp, lp);
}

// --- Helpers ----------------------------------------------------------------------

fn utf16z(buf: []u16, utf8: []const u8) [:0]const u16 {
    if (buf.len == 0) unreachable;
    const src = utf8[0..@min(utf8.len, buf.len - 1)];
    const n = std.unicode.wtf8ToWtf16Le(buf[0 .. buf.len - 1], src) catch 0;
    buf[n] = 0;
    return buf[0..n :0];
}

const MonitorList = struct { buf: []snap.Monitor, len: usize = 0 };

fn monitorProc(mon: w.HMONITOR, _: ?w.HDC, _: *w.RECT, data: w.LPARAM) callconv(.winapi) w.BOOL {
    const list: *MonitorList = @ptrFromInt(@as(usize, @bitCast(data)));
    if (list.len >= list.buf.len) return w.FALSE;
    var mi: w.MONITORINFO = .{};
    if (w.GetMonitorInfoW(mon, &mi) == 0) return w.TRUE;
    const m: snap.Monitor = .{ .full = toRect(mi.rcMonitor), .work = toRect(mi.rcWork) };
    // Keep the primary monitor first.
    if (mi.dwFlags & 1 != 0 and list.len > 0) {
        list.buf[list.len] = list.buf[0];
        list.buf[0] = m;
    } else {
        list.buf[list.len] = m;
    }
    list.len += 1;
    return w.TRUE;
}

/// All monitors, primary first. Never empty.
pub fn monitors(buf: *[16]snap.Monitor) []const snap.Monitor {
    var list: MonitorList = .{ .buf = buf };
    _ = w.EnumDisplayMonitors(null, null, monitorProc, @bitCast(@intFromPtr(&list)));
    if (list.len == 0) {
        buf[0] = .{ .full = .{ .left = 0, .top = 0, .right = 1920, .bottom = 1080 }, .work = .{ .left = 0, .top = 0, .right = 1920, .bottom = 1040 } };
        list.len = 1;
    }
    return buf[0..list.len];
}

fn toRect(r: w.RECT) Rect {
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// `template` with its one `placeholder` replaced by `value`.
fn fillIn(buf: []u8, template: []const u8, placeholder: []const u8, value: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, template, placeholder) orelse return template;
    return std.fmt.bufPrint(buf, "{s}{s}{s}", .{ template[0..at], value, template[at + placeholder.len ..] }) catch template;
}

test "fillIn" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Warn at 80°C", fillIn(&buf, "Warn at {d}°C", "{d}", "80"));
    try std.testing.expectEqualStrings("no slot", fillIn(&buf, "no slot", "{d}", "80"));
}
