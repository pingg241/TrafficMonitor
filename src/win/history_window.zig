//! The traffic history window: a month calendar shaded by how much was
//! transferred each day, and a year view with one bar per month.
//!
//! What goes where comes from `core.calendar`; this file only lays it out,
//! draws it with GDI+ into an off-screen DIB and handles input. The window
//! is owned by `App`, which creates it on demand and is told when it closes.

const std = @import("std");
const w = @import("w32.zig");
const g = w.gdip;
const L = w.L;
const core = @import("core");
const sys = @import("sys.zig");
const render = @import("render.zig");
const App = @import("app.zig").App;
const cal = core.calendar;
const units = core.units;
const i18n = core.i18n;
const Date = core.history.Date;
const Month = cal.Month;

const log = std.log.scoped(.history_window);

pub const class_name = L("TrafficMonitorZigHistory");
const GWLP_USERDATA: i32 = -21;
const style = w.WS_OVERLAPPED | w.WS_CAPTION | w.WS_SYSMENU | w.WS_MINIMIZEBOX;

/// Client size and layout in device-independent pixels.
const D = struct {
    const width = 560;
    const height = 476;
    const pad = 16;
    const header_y = 14;
    const header_h = 32;
    const summary_y = 52;
    const summary_h = 20;
    const weekdays_y = 82;
    const weekdays_h = 20;
    const grid_y = 104;
    const grid_h = 312;
    const status_y = 424;
    const status_h = 36;
    const nav_w = 30;
    const today_w = 60;
    const seg_w = 46;
    const gap = 4;
};

const Colors = struct {
    bg: u32,
    surface: u32,
    hover: u32,
    text: u32,
    dim: u32,
    faint: u32,
    border: u32,
    accent: u32,
    on_accent: u32,
    up: u32,
    down: u32,

    fn get(dark: bool, accent: u32) Colors {
        const p = render.Palette.get(dark, accent);
        return if (dark) .{
            .bg = 0xFF1C1D21,
            .surface = 0xFF27282D,
            .hover = 0xFF34363C,
            .text = 0xFFF3F4F6,
            .dim = 0xFF9097A1,
            .faint = 0xFF555A63,
            .border = 0x22FFFFFF,
            .accent = accent,
            .on_accent = 0xFFFFFFFF,
            .up = p.up,
            .down = p.down,
        } else .{
            .bg = 0xFFF7F7F9,
            .surface = 0xFFECEDF0,
            .hover = 0xFFE0E2E7,
            .text = 0xFF1F2328,
            .dim = 0xFF6B7280,
            .faint = 0xFFB4B9C2,
            .border = 0x1A000000,
            .accent = accent,
            .on_accent = 0xFFFFFFFF,
            .up = p.up,
            .down = p.down,
        };
    }

    /// Accent at the opacity used for a shading level.
    fn heat(c: Colors, lvl: u3) u32 {
        const alpha = [_]u32{ 0, 0x48, 0x78, 0xB0, 0xEE };
        return (c.accent & 0x00FFFFFF) | (alpha[lvl] << 24);
    }
};

pub const View = enum { month, year };

/// Something under the mouse.
pub const Target = union(enum) {
    none,
    prev,
    next,
    today,
    month_view,
    year_view,
    cell: u8,
    bar: u8,

    fn eql(a: Target, b: Target) bool {
        return std.meta.eql(a, b);
    }
};

const Error = error{GdiFailed};

fn check(s: g.Status) Error!void {
    if (s != g.Ok) return error.GdiFailed;
}

pub const HistoryWindow = struct {
    app: *App,
    hwnd: ?w.HWND = null,
    /// Set once creation succeeded; from then on WM_NCDESTROY frees this.
    owned_by_window: bool = false,

    view: View = .month,
    month: Month,
    year: u16,
    week_start: cal.Weekday,
    hover: Target = .none,
    tracking_leave: bool = false,
    dpi: u32 = w.USER_DEFAULT_SCREEN_DPI,
    /// Frames painted, for the self-test.
    paints: u32 = 0,

    family: ?*g.FontFamily = null,
    title_font: ?*g.Font = null,
    text_font: ?*g.Font = null,
    small_font: ?*g.Font = null,
    day_font: ?*g.Font = null,
    day_bold: ?*g.Font = null,
    near: ?*g.StringFormat = null,
    center: ?*g.StringFormat = null,
    far: ?*g.StringFormat = null,

    dc: ?w.HDC = null,
    bmp: ?w.HBITMAP = null,
    old_bmp: ?w.HGDIOBJ = null,
    bits: ?*anyopaque = null,
    surf_w: i32 = 0,
    surf_h: i32 = 0,

    /// Opens the window showing the current month. GDI+ must already be
    /// started (the app's renderer does that and outlives this window).
    pub fn open(app: *App) !*HistoryWindow {
        try registerClass(app.hinst);
        const now = todayOf(app);
        const hw = try app.gpa.create(HistoryWindow);
        errdefer app.gpa.destroy(hw);
        hw.* = .{ .app = app, .month = .of(now), .year = now.year, .week_start = weekStart(app.lang) };
        errdefer hw.releaseGdi();
        try hw.initText();
        try hw.setFonts();

        // Start on the monitor the floating window is on, then size for
        // that monitor's DPI.
        const work = monitorWork(app.hwnd);
        const x = work.left + @divTrunc(work.right - work.left - D.width, 2);
        const y = work.top + @divTrunc(work.bottom - work.top - D.height, 2);
        const hwnd = w.CreateWindowExW(0, class_name, i18n.get(app.lang, .history_title), style, x, y, D.width, D.height, null, null, app.hinst, hw) orelse return error.CreateWindow;
        hw.owned_by_window = true;
        hw.hwnd = hwnd;
        hw.dpi = windowDpi(app, hwnd);
        hw.setFonts() catch {};
        hw.applyTheme();
        hw.placeCentered(work);
        _ = w.ShowWindow(hwnd, w.SW_SHOWNORMAL);
        _ = w.SetForegroundWindow(hwnd);
        return hw;
    }

    pub fn bringToFront(hw: *HistoryWindow) void {
        const hwnd = hw.hwnd orelse return;
        if (w.IsIconic(hwnd) != 0) _ = w.ShowWindow(hwnd, w.SW_RESTORE);
        _ = w.SetForegroundWindow(hwnd);
    }

    pub fn close(hw: *HistoryWindow) void {
        if (hw.hwnd) |h| _ = w.DestroyWindow(h);
    }

    /// New data or a new day: draw again.
    pub fn refresh(hw: *HistoryWindow) void {
        if (hw.hwnd) |h| _ = w.InvalidateRect(h, null, w.FALSE);
    }

    pub fn applyTheme(hw: *HistoryWindow) void {
        const hwnd = hw.hwnd orelse return;
        const dark: w.BOOL = @intFromBool(hw.app.dark);
        _ = w.DwmSetWindowAttribute(hwnd, w.DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, @sizeOf(w.BOOL));
        hw.refresh();
    }

    fn scale(hw: *const HistoryWindow) f32 {
        return @as(f32, @floatFromInt(hw.dpi)) / w.USER_DEFAULT_SCREEN_DPI;
    }

    fn placeCentered(hw: *HistoryWindow, work: w.RECT) void {
        const s = hw.scale();
        var rc: w.RECT = .{ .left = 0, .top = 0, .right = @intFromFloat(@round(D.width * s)), .bottom = @intFromFloat(@round(D.height * s)) };
        adjustForDpi(&rc, hw.dpi);
        const ww = rc.right - rc.left;
        const wh = rc.bottom - rc.top;
        const x = work.left + @divTrunc(work.right - work.left - ww, 2);
        const y = work.top + @max(0, @divTrunc(work.bottom - work.top - wh, 2));
        _ = w.SetWindowPos(hw.hwnd.?, null, x, y, ww, wh, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
    }

    // --- Navigation ------------------------------------------------------------

    fn today(hw: *const HistoryWindow) Date {
        return todayOf(hw.app);
    }

    fn latest(hw: *const HistoryWindow) Month {
        return .of(hw.today());
    }

    fn earliest(hw: *const HistoryWindow) Month {
        const last = hw.latest();
        const first = cal.firstMonth(&hw.app.model.history) orelse return last;
        return if (first.order(last) == .gt) last else first;
    }

    pub fn canStep(hw: *const HistoryWindow, delta: i2) bool {
        return switch (hw.view) {
            .month => if (delta < 0) hw.month.order(hw.earliest()) == .gt else hw.month.order(hw.latest()) == .lt,
            .year => if (delta < 0) hw.year > hw.earliest().year else hw.year < hw.latest().year,
        };
    }

    pub fn step(hw: *HistoryWindow, delta: i2) void {
        if (!hw.canStep(delta)) return;
        switch (hw.view) {
            .month => hw.month = if (delta < 0) hw.month.prev() else hw.month.next(),
            .year => hw.year = if (delta < 0) hw.year - 1 else hw.year + 1,
        }
        hw.hover = .none;
        hw.refresh();
    }

    fn atToday(hw: *const HistoryWindow) bool {
        return switch (hw.view) {
            .month => hw.month.order(hw.latest()) == .eq,
            .year => hw.year == hw.today().year,
        };
    }

    pub fn goToday(hw: *HistoryWindow) void {
        hw.month = hw.latest();
        hw.year = hw.month.year;
        hw.refresh();
    }

    pub fn setView(hw: *HistoryWindow, v: View) void {
        if (hw.view == v) return;
        if (v == .year) hw.year = hw.month.year;
        if (v == .month and hw.month.year != hw.year) {
            // Same month in the year being looked at, kept in range.
            var m: Month = .{ .year = hw.year, .month = hw.month.month };
            if (m.order(hw.latest()) == .gt) m = hw.latest();
            if (m.order(hw.earliest()) == .lt) m = hw.earliest();
            hw.month = m;
        }
        hw.view = v;
        hw.hover = .none;
        hw.refresh();
    }

    fn activate(hw: *HistoryWindow, t: Target) void {
        switch (t) {
            .none => {},
            .prev => hw.step(-1),
            .next => hw.step(1),
            .today => hw.goToday(),
            .month_view => hw.setView(.month),
            .year_view => hw.setView(.year),
            .cell => |i| {
                // A day of the neighbouring month opens that month.
                const v = hw.monthView();
                const c = v.cells[i];
                if (c.in_month or c.future and Month.of(c.date).order(hw.latest()) == .gt) return;
                hw.month = .of(c.date);
                hw.refresh();
            },
            .bar => |i| {
                const m: Month = .{ .year = hw.year, .month = i + 1 };
                if (m.order(hw.latest()) == .gt) return;
                hw.month = m;
                hw.setView(.month);
            },
        }
    }

    fn clickable(hw: *HistoryWindow, t: Target) bool {
        return switch (t) {
            .none => false,
            .prev => hw.canStep(-1),
            .next => hw.canStep(1),
            .today => !hw.atToday(),
            .month_view => hw.view != .month,
            .year_view => hw.view != .year,
            .cell => |i| blk: {
                const c = hw.monthView().cells[i];
                break :blk !c.in_month and Month.of(c.date).order(hw.latest()) != .gt;
            },
            .bar => |i| (Month{ .year = hw.year, .month = i + 1 }).order(hw.latest()) != .gt,
        };
    }

    pub fn onKey(hw: *HistoryWindow, vk: usize) bool {
        switch (vk) {
            w.VK_LEFT, w.VK_PRIOR => hw.step(-1),
            w.VK_RIGHT, w.VK_NEXT => hw.step(1),
            w.VK_HOME => hw.goToday(),
            w.VK_UP, w.VK_DOWN => hw.setView(if (hw.view == .month) .year else .month),
            w.VK_ESCAPE => hw.close(),
            else => return false,
        }
        return true;
    }

    fn monthView(hw: *const HistoryWindow) cal.MonthView {
        return cal.monthView(&hw.app.model.history, hw.month, hw.week_start, hw.today());
    }

    // --- Layout ------------------------------------------------------------------

    const Geo = struct {
        s: f32,
        w: f32,
        title: g.RectF,
        prev: g.RectF,
        today: g.RectF,
        next: g.RectF,
        seg_month: g.RectF,
        seg_year: g.RectF,
        summary: g.RectF,
        weekdays: g.RectF,
        grid: g.RectF,
        status: g.RectF,

        fn init(s: f32, width: f32) Geo {
            const pad = D.pad * s;
            const hy = D.header_y * s;
            const hh = D.header_h * s;
            const seg_w = D.seg_w * s;
            const year_x = width - pad - seg_w;
            const month_x = year_x - seg_w;
            const next_x = month_x - 14 * s - D.nav_w * s;
            const today_x = next_x - D.gap * s - D.today_w * s;
            const prev_x = today_x - D.gap * s - D.nav_w * s;
            return .{
                .s = s,
                .w = width,
                .title = .{ .x = pad, .y = hy, .w = prev_x - pad * 2, .h = hh },
                .prev = .{ .x = prev_x, .y = hy, .w = D.nav_w * s, .h = hh },
                .today = .{ .x = today_x, .y = hy, .w = D.today_w * s, .h = hh },
                .next = .{ .x = next_x, .y = hy, .w = D.nav_w * s, .h = hh },
                .seg_month = .{ .x = month_x, .y = hy, .w = seg_w, .h = hh },
                .seg_year = .{ .x = year_x, .y = hy, .w = seg_w, .h = hh },
                .summary = .{ .x = pad, .y = D.summary_y * s, .w = width - pad * 2, .h = D.summary_h * s },
                .weekdays = .{ .x = pad, .y = D.weekdays_y * s, .w = width - pad * 2, .h = D.weekdays_h * s },
                .grid = .{ .x = pad, .y = D.grid_y * s, .w = width - pad * 2, .h = D.grid_h * s },
                .status = .{ .x = pad, .y = D.status_y * s, .w = width - pad * 2, .h = D.status_h * s },
            };
        }

        /// Cell rectangle in a grid of `rows` weeks.
        fn cell(geo_: Geo, rows: u8, row: usize, col: usize) g.RectF {
            const gap = D.gap * geo_.s;
            const cw = (geo_.grid.w + gap) / 7;
            const ch = (geo_.grid.h + gap) / @as(f32, @floatFromInt(rows));
            return .{
                .x = geo_.grid.x + cw * @as(f32, @floatFromInt(col)),
                .y = geo_.grid.y + ch * @as(f32, @floatFromInt(row)),
                .w = cw - gap,
                .h = ch - gap,
            };
        }

        /// Column of month `i` in the year view, spanning the weekday row
        /// and the grid.
        fn bar(geo_: Geo, i: usize) g.RectF {
            const cw = geo_.grid.w / 12;
            return .{ .x = geo_.grid.x + cw * @as(f32, @floatFromInt(i)), .y = geo_.weekdays.y, .w = cw, .h = geo_.grid.y + geo_.grid.h - geo_.weekdays.y };
        }
    };

    fn geo(hw: *const HistoryWindow) Geo {
        var rc: w.RECT = .{};
        if (hw.hwnd) |h| _ = w.GetClientRect(h, &rc);
        const s = hw.scale();
        const width: f32 = if (rc.right > 0) @floatFromInt(rc.right) else D.width * s;
        return .init(s, width);
    }

    fn hitTest(hw: *HistoryWindow, x: f32, y: f32) Target {
        const gm = hw.geo();
        const inside = struct {
            fn f(r: g.RectF, px: f32, py: f32) bool {
                return px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h;
            }
        }.f;
        if (inside(gm.prev, x, y)) return .prev;
        if (inside(gm.next, x, y)) return .next;
        if (inside(gm.today, x, y)) return .today;
        if (inside(gm.seg_month, x, y)) return .month_view;
        if (inside(gm.seg_year, x, y)) return .year_view;
        switch (hw.view) {
            .month => {
                const v = hw.monthView();
                for (0..v.rows) |row| for (0..7) |col| {
                    if (inside(gm.cell(v.rows, row, col), x, y)) return .{ .cell = @intCast(row * 7 + col) };
                };
            },
            .year => for (0..12) |i| {
                if (inside(gm.bar(i), x, y)) return .{ .bar = @intCast(i) };
            },
        }
        return .none;
    }

    fn onMouseMove(hw: *HistoryWindow, lp: w.LPARAM) void {
        if (!hw.tracking_leave) {
            var tme: w.TRACKMOUSEEVENT = .{ .dwFlags = w.TME_LEAVE, .hwndTrack = hw.hwnd.? };
            hw.tracking_leave = w.TrackMouseEvent(&tme) != 0;
        }
        const t = hw.hitTest(@floatFromInt(w.xParam(lp)), @floatFromInt(w.yParam(lp)));
        if (!t.eql(hw.hover)) {
            hw.hover = t;
            hw.refresh();
        }
    }

    // --- Text ---------------------------------------------------------------------

    fn initText(hw: *HistoryWindow) Error!void {
        const name = if (hw.app.lang == .zh) L("Microsoft YaHei UI") else L("Segoe UI");
        if (g.GdipCreateFontFamilyFromName(name, null, &hw.family) != g.Ok) {
            try check(g.GdipGetGenericFontFamilySansSerif(&hw.family));
        }
        inline for (.{ .{ "near", g.StringAlignmentNear }, .{ "center", g.StringAlignmentCenter }, .{ "far", g.StringAlignmentFar } }) |f| {
            try check(g.GdipCreateStringFormat(g.StringFormatFlagsNoWrap, 0, &@field(hw, f[0])));
            try check(g.GdipSetStringFormatAlign(@field(hw, f[0]).?, f[1]));
            try check(g.GdipSetStringFormatLineAlign(@field(hw, f[0]).?, g.StringAlignmentCenter));
        }
    }

    const fonts = .{
        .{ "title_font", 17, g.FontStyleBold },
        .{ "text_font", 12.5, g.FontStyleRegular },
        .{ "small_font", 11, g.FontStyleRegular },
        .{ "day_font", 12.5, g.FontStyleRegular },
        .{ "day_bold", 12.5, g.FontStyleBold },
    };

    fn releaseFonts(hw: *HistoryWindow) void {
        inline for (fonts) |f| {
            if (@field(hw, f[0])) |p| _ = g.GdipDeleteFont(p);
            @field(hw, f[0]) = null;
        }
    }

    fn setFonts(hw: *HistoryWindow) Error!void {
        hw.releaseFonts();
        const s = hw.scale();
        inline for (fonts) |f| {
            try check(g.GdipCreateFont(hw.family.?, f[1] * s, f[2], g.UnitPixel, &@field(hw, f[0])));
        }
    }

    fn releaseSurface(hw: *HistoryWindow) void {
        if (hw.dc) |dc| {
            if (hw.old_bmp) |o| _ = w.SelectObject(dc, o);
            _ = w.DeleteDC(dc);
        }
        if (hw.bmp) |b| _ = w.DeleteObject(@ptrCast(b));
        hw.dc = null;
        hw.bmp = null;
        hw.old_bmp = null;
        hw.bits = null;
        hw.surf_w = 0;
        hw.surf_h = 0;
    }

    fn releaseGdi(hw: *HistoryWindow) void {
        hw.releaseSurface();
        hw.releaseFonts();
        inline for (.{ "near", "center", "far" }) |f| {
            if (@field(hw, f)) |p| _ = g.GdipDeleteStringFormat(p);
            @field(hw, f) = null;
        }
        if (hw.family) |f| _ = g.GdipDeleteFontFamily(f);
        hw.family = null;
    }

    fn ensureSurface(hw: *HistoryWindow, width: i32, height: i32) Error!void {
        if (hw.dc != null and hw.surf_w == width and hw.surf_h == height) return;
        hw.releaseSurface();
        const info: w.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = width, .biHeight = -height } };
        const dc = w.CreateCompatibleDC(null) orelse return error.GdiFailed;
        errdefer _ = w.DeleteDC(dc);
        var bits: ?*anyopaque = null;
        const bmp = w.CreateDIBSection(null, &info, w.DIB_RGB_COLORS, &bits, null, 0) orelse return error.GdiFailed;
        hw.old_bmp = w.SelectObject(dc, @ptrCast(bmp));
        hw.dc = dc;
        hw.bmp = bmp;
        hw.bits = bits;
        hw.surf_w = width;
        hw.surf_h = height;
    }

    // --- Painting -----------------------------------------------------------------

    fn paint(hw: *HistoryWindow) void {
        const hwnd = hw.hwnd orelse return;
        var ps: w.PAINTSTRUCT = .{};
        const hdc = w.BeginPaint(hwnd, &ps) orelse return;
        defer _ = w.EndPaint(hwnd, &ps);
        var rc: w.RECT = .{};
        _ = w.GetClientRect(hwnd, &rc);
        if (rc.right <= 0 or rc.bottom <= 0) return;
        hw.ensureSurface(rc.right, rc.bottom) catch return;
        hw.draw(rc.right, rc.bottom) catch |e| {
            log.warn("drawing failed: {t}", .{e});
            return;
        };
        _ = w.BitBlt(hdc, 0, 0, rc.right, rc.bottom, hw.dc, 0, 0, w.SRCCOPY);
        hw.paints +%= 1;
    }

    fn draw(hw: *HistoryWindow, width: i32, height: i32) Error!void {
        var bitmap: ?*g.Bitmap = null;
        try check(g.GdipCreateBitmapFromScan0(width, height, width * 4, g.PixelFormat32bppPARGB, hw.bits, &bitmap));
        defer _ = g.GdipDisposeImage(@ptrCast(bitmap.?));
        var gr: ?*g.Graphics = null;
        try check(g.GdipGetImageGraphicsContext(@ptrCast(bitmap.?), &gr));
        defer _ = g.GdipDeleteGraphics(gr.?);
        _ = g.GdipSetSmoothingMode(gr.?, g.SmoothingModeAntiAlias);
        _ = g.GdipSetPixelOffsetMode(gr.?, g.PixelOffsetModeHalf);
        _ = g.GdipSetTextRenderingHint(gr.?, g.TextRenderingHintAntiAliasGridFit);

        const c: Canvas = .{ .g = gr.?, .hw = hw, .col = .get(hw.app.dark, hw.app.accent), .geo = .init(hw.scale(), @floatFromInt(width)) };
        try check(g.GdipGraphicsClear(c.g, c.col.bg));
        c.header();
        switch (hw.view) {
            .month => c.month(),
            .year => c.year(),
        }
    }
};

/// One frame being drawn.
const Canvas = struct {
    g: *g.Graphics,
    hw: *HistoryWindow,
    col: Colors,
    geo: HistoryWindow.Geo,

    fn s(c: Canvas, dip: f32) f32 {
        return dip * c.geo.s;
    }

    fn lang(c: Canvas) i18n.Lang {
        return c.hw.app.lang;
    }

    const Align = enum { near, center, far };

    fn text(c: Canvas, utf8: []const u8, font: ?*g.Font, r: g.RectF, color: u32, al: Align) void {
        var buf: [160]u16 = undefined;
        if (utf8.len > buf.len) return;
        const n = std.unicode.wtf8ToWtf16Le(&buf, utf8) catch return;
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(color, &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        const fmt = switch (al) {
            .near => c.hw.near,
            .center => c.hw.center,
            .far => c.hw.far,
        };
        _ = g.GdipDrawString(c.g, &buf, @intCast(n), font.?, &r, fmt, b.?);
    }

    fn textW(c: Canvas, s16: [:0]const u16, font: ?*g.Font, r: g.RectF, color: u32, al: Align) void {
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(color, &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        const fmt = switch (al) {
            .near => c.hw.near,
            .center => c.hw.center,
            .far => c.hw.far,
        };
        _ = g.GdipDrawString(c.g, s16.ptr, @intCast(s16.len), font.?, &r, fmt, b.?);
    }

    fn rounded(r: g.RectF, radius: f32) ?*g.Path {
        var p: ?*g.Path = null;
        if (g.GdipCreatePath(g.FillModeAlternate, &p) != g.Ok) return null;
        const d = @min(radius * 2, @min(r.w, r.h));
        if (d <= 0) {
            _ = g.GdipAddPathLine(p.?, r.x, r.y, r.x + r.w, r.y);
            _ = g.GdipAddPathLine(p.?, r.x + r.w, r.y, r.x + r.w, r.y + r.h);
            _ = g.GdipAddPathLine(p.?, r.x + r.w, r.y + r.h, r.x, r.y + r.h);
        } else {
            _ = g.GdipAddPathArc(p.?, r.x, r.y, d, d, 180, 90);
            _ = g.GdipAddPathArc(p.?, r.x + r.w - d, r.y, d, d, 270, 90);
            _ = g.GdipAddPathArc(p.?, r.x + r.w - d, r.y + r.h - d, d, d, 0, 90);
            _ = g.GdipAddPathArc(p.?, r.x, r.y + r.h - d, d, d, 90, 90);
        }
        _ = g.GdipClosePathFigure(p.?);
        return p;
    }

    fn fill(c: Canvas, r: g.RectF, radius: f32, argb: u32) void {
        if (r.w <= 0 or r.h <= 0 or argb >> 24 == 0) return;
        const p = rounded(r, radius) orelse return;
        defer _ = g.GdipDeletePath(p);
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(argb, &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        _ = g.GdipFillPath(c.g, b.?, p);
    }

    fn outline(c: Canvas, r: g.RectF, radius: f32, argb: u32, width: f32) void {
        const half = width / 2;
        const p = rounded(.{ .x = r.x + half, .y = r.y + half, .w = r.w - width, .h = r.h - width }, radius) orelse return;
        defer _ = g.GdipDeletePath(p);
        var pen: ?*g.Pen = null;
        if (g.GdipCreatePen1(argb, width, g.UnitPixel, &pen) != g.Ok) return;
        defer _ = g.GdipDeletePen(pen.?);
        _ = g.GdipDrawPath(c.g, pen.?, p);
    }

    /// A small filled triangle centred vertically in `r`, at its left. Drawn
    /// rather than typed: not every font has the arrow characters.
    fn arrow(c: Canvas, r: g.RectF, up: bool, color: u32) void {
        const half = c.s(4);
        const cx = r.x + half + c.s(1);
        const cy = r.y + r.h / 2;
        const pts: [3]g.PointF = if (up) .{
            .{ .x = cx, .y = cy - half },
            .{ .x = cx + half, .y = cy + half * 0.6 },
            .{ .x = cx - half, .y = cy + half * 0.6 },
        } else .{
            .{ .x = cx, .y = cy + half },
            .{ .x = cx + half, .y = cy - half * 0.6 },
            .{ .x = cx - half, .y = cy - half * 0.6 },
        };
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(color, &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        _ = g.GdipFillPolygon(c.g, b.?, &pts, 3, g.FillModeAlternate);
    }

    fn hovered(c: Canvas, t: Target) bool {
        return c.hw.hover.eql(t);
    }

    // --- Header ------------------------------------------------------------------

    fn header(c: Canvas) void {
        const hw = c.hw;
        var buf: [48]u8 = undefined;
        const title = switch (hw.view) {
            .month => monthTitle(&buf, c.lang(), hw.month),
            .year => yearTitle(&buf, c.lang(), hw.year),
        };
        c.text(title, hw.title_font, c.geo.title, c.col.text, .near);

        c.button(.prev, c.geo.prev, "‹", hw.title_font);
        c.button(.today, c.geo.today, i18n.utf8(c.lang(), .history_today), hw.text_font);
        c.button(.next, c.geo.next, "›", hw.title_font);

        // Month | Year switch.
        const seg: g.RectF = .{ .x = c.geo.seg_month.x, .y = c.geo.seg_month.y, .w = c.geo.seg_month.w * 2, .h = c.geo.seg_month.h };
        const r = c.s(7);
        c.fill(seg, r, c.col.surface);
        const inset = c.s(3);
        inline for (.{ .{ View.month, Target.month_view, "seg_month", i18n.Id.history_month }, .{ View.year, Target.year_view, "seg_year", i18n.Id.history_year } }) |e| {
            const rect = @field(c.geo, e[2]);
            const inner: g.RectF = .{ .x = rect.x + inset, .y = rect.y + inset, .w = rect.w - inset * 2, .h = rect.h - inset * 2 };
            const selected = hw.view == e[0];
            if (selected) {
                c.fill(inner, r - inset, c.col.accent);
            } else if (c.hovered(e[1])) {
                c.fill(inner, r - inset, c.col.hover);
            }
            c.text(i18n.utf8(c.lang(), e[3]), hw.text_font, rect, if (selected) c.col.on_accent else c.col.dim, .center);
        }

        c.summary();
    }

    fn button(c: Canvas, t: Target, r: g.RectF, label: []const u8, font: ?*g.Font) void {
        const enabled = c.hw.clickable(t);
        if (enabled and c.hovered(t)) c.fill(r, c.s(7), c.col.hover);
        c.text(label, font, r, if (enabled) c.col.text else c.col.faint, .center);
    }

    fn summary(c: Canvas) void {
        const hw = c.hw;
        var total: core.history.Totals = .{};
        var count: u32 = 0;
        switch (hw.view) {
            .month => {
                const v = hw.monthView();
                total = v.total;
                count = v.days_with_traffic;
            },
            .year => {
                const v = cal.yearView(&hw.app.model.history, hw.year);
                total = v.total;
                for (v.months) |m| count += @intFromBool(m.total() > 0);
            },
        }
        var a: [32]u8 = undefined;
        var b: [32]u8 = undefined;
        var t: [32]u8 = undefined;
        var line: [128]u8 = undefined;
        const r = c.geo.summary;
        // Coloured arrows, then the numbers.
        const aw = c.s(14);
        var x = r.x;
        const seg_w = c.s(118);
        c.arrow(.{ .x = x, .y = r.y, .w = aw, .h = r.h }, true, c.col.up);
        c.text(units.formatSize(&a, total.up_bytes, .{}), hw.text_font, .{ .x = x + aw, .y = r.y, .w = seg_w, .h = r.h }, c.col.text, .near);
        x += seg_w;
        c.arrow(.{ .x = x, .y = r.y, .w = aw, .h = r.h }, false, c.col.down);
        c.text(units.formatSize(&b, total.down_bytes, .{}), hw.text_font, .{ .x = x + aw, .y = r.y, .w = seg_w, .h = r.h }, c.col.text, .near);
        x += seg_w;
        const tot = std.fmt.bufPrint(&line, "{s}  {s}", .{ i18n.utf8(c.lang(), .history_total), units.formatSize(&t, total.total(), .{}) }) catch "";
        c.text(tot, hw.text_font, .{ .x = x, .y = r.y, .w = seg_w + c.s(40), .h = r.h }, c.col.text, .near);

        var cbuf: [48]u8 = undefined;
        const counted = switch (c.lang()) {
            .zh => if (hw.view == .month)
                std.fmt.bufPrint(&cbuf, "{d} 天有流量", .{count})
            else
                std.fmt.bufPrint(&cbuf, "{d} 个月有流量", .{count}),
            .en => if (hw.view == .month)
                std.fmt.bufPrint(&cbuf, "{d} {s} with traffic", .{ count, if (count == 1) "day" else "days" })
            else
                std.fmt.bufPrint(&cbuf, "{d} {s} with traffic", .{ count, if (count == 1) "month" else "months" }),
        } catch "";
        c.text(counted, hw.small_font, r, c.col.dim, .far);
    }

    // --- Month ---------------------------------------------------------------------

    fn month(c: Canvas) void {
        const hw = c.hw;
        const v = hw.monthView();
        const today = hw.today();

        for (0..7) |col| {
            const wd: cal.Weekday = @fromBackingInt(@intCast((@as(u4, @backingInt(hw.week_start)) + col) % 7));
            const cr = c.geo.cell(v.rows, 0, col);
            const weekend = wd == .saturday or wd == .sunday;
            c.text(weekdayName(c.lang(), wd), hw.small_font, .{ .x = cr.x, .y = c.geo.weekdays.y, .w = cr.w, .h = c.geo.weekdays.h }, if (weekend) c.col.faint else c.col.dim, .center);
        }

        const radius = c.s(6);
        const ipad = c.s(6);
        var num: [4]u8 = undefined;
        var val: [32]u8 = undefined;
        for (0..v.rows) |row| for (0..7) |col| {
            const i = row * 7 + col;
            const cell = v.cells[i];
            const r = c.geo.cell(v.rows, row, col);
            const is_today = cell.date.eql(today);
            const hover = c.hovered(.{ .cell = @intCast(i) });

            c.fill(r, radius, if (hover) c.col.hover else c.col.surface);
            if (cell.level > 0 and !cell.future) {
                // Neighbouring months stay plain so this month stands out.
                if (cell.in_month) c.fill(r, radius, c.col.heat(cell.level));
            }
            if (is_today) {
                c.outline(r, radius, c.col.accent, c.s(1.6));
            } else if (hover) {
                c.outline(r, radius, c.col.dim, c.s(1));
            }

            const strong = cell.in_month and cell.level >= 3;
            const fg = if (!cell.in_month or cell.future) c.col.faint else if (strong) c.col.on_accent else c.col.text;
            const day = std.fmt.bufPrint(&num, "{d}", .{cell.date.day}) catch "";
            const top: g.RectF = .{ .x = r.x + ipad, .y = r.y + c.s(3), .w = r.w - ipad * 2, .h = c.s(20) };
            c.text(day, if (is_today) hw.day_bold else hw.day_font, top, fg, .near);

            if (cell.in_month and cell.totals.total() > 0) {
                const bottom: g.RectF = .{ .x = r.x + c.s(3), .y = r.y + r.h - c.s(20), .w = r.w - c.s(6), .h = c.s(18) };
                const vc = if (strong) c.col.on_accent else c.col.dim;
                c.text(units.formatSize(&val, cell.totals.total(), .{ .short = cell.totals.total() >= 1000 << 30 }), hw.small_font, bottom, vc, .far);
            }
        };

        c.monthStatus(&v);
    }

    fn monthStatus(c: Canvas, v: *const cal.MonthView) void {
        const hw = c.hw;
        var date_buf: [48]u8 = undefined;
        switch (hw.hover) {
            .cell => |i| {
                const cell = v.cells[i];
                const label = dayTitle(&date_buf, c.lang(), cell.date);
                if (cell.future) return c.statusLine(label, null, false);
                return c.statusLine(label, cell.totals, cell.mixed);
            },
            else => {},
        }
        if (v.busiest == 0) {
            return c.text(i18n.utf8(c.lang(), .history_no_data), c.hw.text_font, c.geo.status, c.col.dim, .near);
        }
        // Busiest day of the month.
        var best: ?cal.Cell = null;
        for (v.cells) |cell| {
            if (cell.in_month and cell.totals.total() == v.busiest) {
                best = cell;
                break;
            }
        }
        const b = best orelse return;
        var line: [96]u8 = undefined;
        var size: [32]u8 = undefined;
        const text_ = std.fmt.bufPrint(&line, "{s}{s} {s}  ·  {s}", .{
            i18n.utf8(c.lang(), .history_busiest),
            if (c.lang() == .zh) "：" else ":",
            shortDay(&date_buf, c.lang(), b.date),
            units.formatSize(&size, b.totals.total(), .{}),
        }) catch return;
        c.text(text_, hw.text_font, c.geo.status, c.col.dim, .near);
    }

    /// "<label>   ↑ x   ↓ y   Total z" in the status area.
    fn statusLine(c: Canvas, label: []const u8, t: ?core.history.Totals, mixed: bool) void {
        const hw = c.hw;
        const r = c.geo.status;
        c.fill(r, c.s(8), c.col.surface);
        const inner: g.RectF = .{ .x = r.x + c.s(12), .y = r.y, .w = r.w - c.s(24), .h = r.h };
        c.text(label, hw.text_font, inner, c.col.text, .near);
        const totals = t orelse return;
        var a: [32]u8 = undefined;
        var b: [32]u8 = undefined;
        var tt: [32]u8 = undefined;
        var line: [64]u8 = undefined;
        const tot = std.fmt.bufPrint(&line, "{s}  {s}", .{ i18n.utf8(c.lang(), .history_total), units.formatSize(&tt, totals.total(), .{}) }) catch "";
        // Right-aligned columns: total, then down and up to its left.
        const col_w = c.s(96);
        const aw = c.s(14);
        var x = inner.x + inner.w - c.s(116);
        c.text(tot, hw.text_font, .{ .x = x, .y = r.y, .w = c.s(116), .h = r.h }, c.col.text, .far);
        if (mixed) return;
        x -= col_w + c.s(6);
        c.arrow(.{ .x = x, .y = r.y, .w = aw, .h = r.h }, false, c.col.down);
        c.text(units.formatSize(&b, totals.down_bytes, .{}), hw.text_font, .{ .x = x + aw, .y = r.y, .w = col_w - aw, .h = r.h }, c.col.text, .near);
        x -= col_w;
        c.arrow(.{ .x = x, .y = r.y, .w = aw, .h = r.h }, true, c.col.up);
        c.text(units.formatSize(&a, totals.up_bytes, .{}), hw.text_font, .{ .x = x + aw, .y = r.y, .w = col_w - aw, .h = r.h }, c.col.text, .near);
    }

    // --- Year ----------------------------------------------------------------------

    fn year(c: Canvas) void {
        const hw = c.hw;
        const v = cal.yearView(&hw.app.model.history, hw.year);
        const latest = hw.latest();
        const label_h = c.s(22);
        const value_h = c.s(18);
        var val: [32]u8 = undefined;
        var lbl: [16]u8 = undefined;

        for (0..12) |i| {
            const col = c.geo.bar(i);
            const m: Month = .{ .year = hw.year, .month = @intCast(i + 1) };
            const future = m.order(latest) == .gt;
            const current = m.order(latest) == .eq;
            if (c.hovered(.{ .bar = @intCast(i) }) and !future) c.fill(col, c.s(8), c.col.hover);

            const track_w = @min(col.w * 0.46, c.s(22));
            const track: g.RectF = .{
                .x = col.x + (col.w - track_w) / 2,
                .y = col.y + value_h + c.s(6),
                .w = track_w,
                .h = col.h - value_h - label_h - c.s(12),
            };
            c.fill(track, track_w / 2, c.col.surface);

            const t = v.months[i];
            if (t.total() > 0 and v.busiest > 0) {
                const frac: f32 = @floatCast(@as(f64, @floatFromInt(t.total())) / @as(f64, @floatFromInt(v.busiest)));
                const h = @max(track.h * frac, track_w);
                const bar: g.RectF = .{ .x = track.x, .y = track.y + track.h - h, .w = track.w, .h = h };
                // Download from the bottom, upload stacked on top, clipped
                // to the bar's rounded shape.
                if (rounded(bar, track_w / 2)) |clip| {
                    defer _ = g.GdipDeletePath(clip);
                    _ = g.GdipSetClipPath(c.g, clip, 0);
                    defer _ = g.GdipResetClip(c.g);
                    const up_h = h * @as(f32, @floatCast(@as(f64, @floatFromInt(t.up_bytes)) / @as(f64, @floatFromInt(t.total()))));
                    c.fill(.{ .x = bar.x, .y = bar.y + up_h, .w = bar.w, .h = h - up_h }, 0, c.col.down);
                    c.fill(.{ .x = bar.x, .y = bar.y, .w = bar.w, .h = up_h }, 0, c.col.up);
                }
                c.text(units.formatSize(&val, t.total(), .{ .short = true }), hw.small_font, .{ .x = col.x, .y = bar.y - value_h - c.s(2), .w = col.w, .h = value_h }, c.col.dim, .center);
            }

            const name = monthShort(&lbl, c.lang(), m.month);
            const label_color = if (future) c.col.faint else if (current) c.col.accent else c.col.text;
            c.text(name, if (current) hw.day_bold else hw.text_font, .{ .x = col.x, .y = col.y + col.h - label_h, .w = col.w, .h = label_h }, label_color, .center);
        }

        var buf: [48]u8 = undefined;
        switch (hw.hover) {
            .bar => |i| {
                const m: Month = .{ .year = hw.year, .month = i + 1 };
                if (m.order(latest) != .gt) return c.statusLine(monthTitle(&buf, c.lang(), m), v.months[i], false);
            },
            else => {},
        }
        if (v.busiest == 0) return c.text(i18n.utf8(c.lang(), .history_no_data), hw.text_font, c.geo.status, c.col.dim, .near);
        for (v.months, 0..) |t, i| {
            if (t.total() != v.busiest) continue;
            var line: [96]u8 = undefined;
            var size: [32]u8 = undefined;
            const text_ = std.fmt.bufPrint(&line, "{s}{s} {s}  ·  {s}", .{
                i18n.utf8(c.lang(), .history_busiest),
                if (c.lang() == .zh) "：" else ":",
                monthTitle(&buf, c.lang(), .{ .year = hw.year, .month = @intCast(i + 1) }),
                units.formatSize(&size, t.total(), .{}),
            }) catch return;
            return c.text(text_, hw.text_font, c.geo.status, c.col.dim, .near);
        }
    }
};

// --- Names and dates ----------------------------------------------------------------

const month_names = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
const weekday_zh = [_][]const u8{ "一", "二", "三", "四", "五", "六", "日" };
const weekday_en = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };

pub fn weekdayName(lang: i18n.Lang, d: cal.Weekday) []const u8 {
    return switch (lang) {
        .zh => weekday_zh[@backingInt(d)],
        .en => weekday_en[@backingInt(d)],
    };
}

pub fn monthTitle(buf: []u8, lang: i18n.Lang, m: Month) []const u8 {
    return switch (lang) {
        .zh => std.fmt.bufPrint(buf, "{d} 年 {d} 月", .{ m.year, m.month }),
        .en => std.fmt.bufPrint(buf, "{s} {d}", .{ month_names[m.month - 1], m.year }),
    } catch "";
}

fn yearTitle(buf: []u8, lang: i18n.Lang, y: u16) []const u8 {
    return switch (lang) {
        .zh => std.fmt.bufPrint(buf, "{d} 年", .{y}),
        .en => std.fmt.bufPrint(buf, "{d}", .{y}),
    } catch "";
}

fn monthShort(buf: []u8, lang: i18n.Lang, m: u8) []const u8 {
    return switch (lang) {
        .zh => std.fmt.bufPrint(buf, "{d}月", .{m}),
        .en => std.fmt.bufPrint(buf, "{s}", .{month_names[m - 1][0..3]}),
    } catch "";
}

fn shortDay(buf: []u8, lang: i18n.Lang, d: Date) []const u8 {
    return switch (lang) {
        .zh => std.fmt.bufPrint(buf, "{d}月{d}日", .{ d.month, d.day }),
        .en => std.fmt.bufPrint(buf, "{s} {d}", .{ month_names[d.month - 1][0..3], d.day }),
    } catch "";
}

/// "2026年12月2日 星期三" / "Wed, Dec 2, 2026".
pub fn dayTitle(buf: []u8, lang: i18n.Lang, d: Date) []const u8 {
    const wd = cal.Weekday.of(d);
    return switch (lang) {
        .zh => std.fmt.bufPrint(buf, "{d}年{d}月{d}日  星期{s}", .{ d.year, d.month, d.day, weekday_zh[@backingInt(wd)] }),
        .en => std.fmt.bufPrint(buf, "{s}, {s} {d}, {d}", .{ weekday_en[@backingInt(wd)], month_names[d.month - 1][0..3], d.day, d.year }),
    } catch "";
}

// --- Windows plumbing -----------------------------------------------------------------

fn todayOf(app: *const App) Date {
    return app.model.today orelse sys.localDate();
}

/// First day of the week from the user's regional settings; Chinese
/// calendars start on Monday, so that is also the fallback.
fn weekStart(lang: i18n.Lang) cal.Weekday {
    _ = lang;
    var buf: [4]u16 = undefined;
    const n = w.GetLocaleInfoEx(null, w.LOCALE_IFIRSTDAYOFWEEK, &buf, buf.len);
    // "0" is Monday ... "6" is Sunday, the same order as `Weekday`.
    if (n >= 2 and buf[0] >= '0' and buf[0] <= '6') return @fromBackingInt(@intCast(buf[0] - '0'));
    return .monday;
}

fn monitorWork(hwnd: ?w.HWND) w.RECT {
    var mi: w.MONITORINFO = .{};
    if (hwnd) |h| {
        if (w.MonitorFromWindow(h, w.MONITOR_DEFAULTTONEAREST)) |mon| {
            if (w.GetMonitorInfoW(mon, &mi) != 0) return mi.rcWork;
        }
    }
    if (w.MonitorFromPoint(.{}, 1)) |mon| { // MONITOR_DEFAULTTOPRIMARY
        if (w.GetMonitorInfoW(mon, &mi) != 0) return mi.rcWork;
    }
    return .{ .left = 0, .top = 0, .right = 1280, .bottom = 720 };
}

fn windowDpi(app: *const App, hwnd: w.HWND) u32 {
    if (app.get_dpi_for_window) |f| {
        const d = f(hwnd);
        if (d != 0) return d;
    }
    return app.dpi;
}

const AdjustWindowRectExForDpiFn = *const fn (*w.RECT, u32, w.BOOL, u32, u32) callconv(.winapi) w.BOOL;

fn adjustForDpi(rc: *w.RECT, dpi: u32) void {
    if (w.LoadLibraryW(L("user32.dll"))) |user32| {
        if (w.GetProcAddress(user32, "AdjustWindowRectExForDpi")) |p| {
            const f: AdjustWindowRectExForDpiFn = @ptrCast(p);
            if (f(rc, style, w.FALSE, 0, dpi) != 0) return;
        }
    }
    _ = w.AdjustWindowRectEx(rc, style, w.FALSE, 0);
}

var class_registered = false;

fn registerClass(hinst: w.HINSTANCE) !void {
    if (class_registered) return;
    const wc: w.WNDCLASSEXW = .{
        .lpfnWndProc = wndProc,
        .hInstance = hinst,
        .hIcon = @ptrCast(w.LoadImageW(hinst, 1, w.IMAGE_ICON, 0, 0, w.LR_DEFAULTCOLOR | w.LR_SHARED)),
        .hCursor = w.LoadCursorW(null, w.IDC_ARROW),
        .lpszClassName = class_name,
    };
    if (w.RegisterClassExW(&wc) == 0) return error.RegisterClass;
    class_registered = true;
}

fn handle(hw: *HistoryWindow, msg: u32, wp: w.WPARAM, lp: w.LPARAM) ?w.LRESULT {
    switch (msg) {
        w.WM_PAINT => hw.paint(),
        w.WM_ERASEBKGND => return 1,
        w.WM_MOUSEMOVE => hw.onMouseMove(lp),
        w.WM_MOUSELEAVE => {
            hw.tracking_leave = false;
            if (hw.hover != .none) {
                hw.hover = .none;
                hw.refresh();
            }
        },
        w.WM_LBUTTONUP => {
            const t = hw.hitTest(@floatFromInt(w.xParam(lp)), @floatFromInt(w.yParam(lp)));
            if (hw.clickable(t)) hw.activate(t);
        },
        w.WM_SETCURSOR => {
            if (w.loword(lp) == 1 and hw.clickable(hw.hover)) { // HTCLIENT
                _ = w.SetCursor(w.LoadCursorW(null, w.IDC_HAND));
                return 1;
            }
            return null;
        },
        w.WM_MOUSEWHEEL => {
            const delta: i16 = @bitCast(w.hiword(wp));
            hw.step(if (delta > 0) -1 else 1);
        },
        w.WM_KEYDOWN => if (!hw.onKey(wp)) return null,
        w.WM_DPICHANGED => {
            hw.dpi = w.hiword(wp);
            hw.setFonts() catch {};
            const r: *const w.RECT = @ptrFromInt(@as(usize, @bitCast(lp)));
            _ = w.SetWindowPos(hw.hwnd.?, null, r.left, r.top, r.right - r.left, r.bottom - r.top, w.SWP_NOZORDER | w.SWP_NOACTIVATE);
            hw.refresh();
        },
        else => return null,
    }
    return 0;
}

fn wndProc(hwnd: w.HWND, msg: u32, wp: w.WPARAM, lp: w.LPARAM) callconv(.winapi) w.LRESULT {
    if (msg == 0x0081) { // WM_NCCREATE
        const cs: *const ?*HistoryWindow = @ptrFromInt(@as(usize, @bitCast(lp)));
        if (cs.*) |hw| {
            hw.hwnd = hwnd;
            _ = w.SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(hw)));
        }
        return w.DefWindowProcW(hwnd, msg, wp, lp);
    }
    const ptr: usize = @bitCast(w.GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (ptr == 0) return w.DefWindowProcW(hwnd, msg, wp, lp);
    const hw: *HistoryWindow = @ptrFromInt(ptr);
    if (msg == w.WM_NCDESTROY) {
        _ = w.SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        hw.hwnd = null;
        // Before `open` returned, its own error path cleans up.
        if (hw.owned_by_window) {
            const app = hw.app;
            if (app.history_win == hw) app.history_win = null;
            hw.releaseGdi();
            app.gpa.destroy(hw);
        }
        return w.DefWindowProcW(hwnd, msg, wp, lp);
    }
    if (handle(hw, msg, wp, lp)) |r| return r;
    return w.DefWindowProcW(hwnd, msg, wp, lp);
}

const testing = std.testing;

test "names and titles" {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("2026 年 12 月", monthTitle(&buf, .zh, .{ .year = 2026, .month = 12 }));
    try testing.expectEqualStrings("December 2026", monthTitle(&buf, .en, .{ .year = 2026, .month = 12 }));
    try testing.expectEqualStrings("Thu, Dec 3, 2026", dayTitle(&buf, .en, .{ .year = 2026, .month = 12, .day = 3 }));
    try testing.expectEqualStrings("2026年12月3日  星期四", dayTitle(&buf, .zh, .{ .year = 2026, .month = 12, .day = 3 }));
    try testing.expectEqualStrings("日", weekdayName(.zh, .sunday));
}

test "layout fits the window at 100% and 150%" {
    inline for (.{ 1.0, 1.5 }) |s| {
        const geo: HistoryWindow.Geo = .init(s, D.width * s);
        try testing.expect(geo.prev.x > geo.title.x + 100 * s);
        try testing.expect(geo.seg_year.x + geo.seg_year.w <= geo.w);
        const last = geo.cell(6, 5, 6);
        try testing.expect(last.x + last.w <= geo.grid.x + geo.grid.w + 0.01);
        try testing.expect(last.y + last.h <= geo.grid.y + geo.grid.h + 0.01);
        try testing.expect(geo.status.y >= geo.grid.y + geo.grid.h);
        try testing.expect(geo.status.y + geo.status.h <= D.height * s);
    }
}
