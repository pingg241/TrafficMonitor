//! Drawing the floating window with GDI+ into a 32-bit premultiplied DIB,
//! shown with UpdateLayeredWindow. Per-pixel alpha gives real rounded,
//! anti-aliased corners on every Windows version (not only Windows 11).

const std = @import("std");
const w = @import("w32.zig");
const g = w.gdip;
const core = @import("core");
const Ring = core.ring.Ring;

pub const Palette = struct {
    bg: u32,
    border: u32,
    text: u32,
    dim: u32,
    up: u32,
    down: u32,
    track: u32,
    accent: u32,
    /// The faint inner edge of the glass.
    highlight: u32,
    /// How dark the drop shadow is right under the body (0..1).
    shadow: f32,

    pub fn get(dark: bool, accent: u32) Palette {
        return if (dark) .{
            .bg = 0xF2202125,
            .border = 0x26FFFFFF,
            .text = 0xFFF3F4F6,
            .dim = 0xFF9CA3AF,
            .up = 0xFFF5A524,
            .down = 0xFF3DB8F5,
            .track = 0x33FFFFFF,
            .accent = accent,
            .highlight = 0x12FFFFFF,
            .shadow = 0.34,
        } else .{
            .bg = 0xF5FBFBFC,
            .border = 0x1F000000,
            .text = 0xFF1F2328,
            .dim = 0xFF6B7280,
            .up = 0xFFD97706,
            .down = 0xFF0A84C6,
            .track = 0x1F000000,
            .accent = accent,
            .highlight = 0xB3FFFFFF,
            .shadow = 0.18,
        };
    }
};

fn withAlpha(argb: u32, alpha: u8) u32 {
    return (argb & 0x00FFFFFF) | (@as(u32, alpha) << 24);
}

/// Layout in device-independent pixels (96 DPI); multiplied by the scale.
pub const Layout = struct {
    pub const width = 152;
    pub const pad_x = 11;
    pub const pad_y = 7;
    pub const row_h = 18;
    pub const details_h = 22;
    pub const radius = 10;
    /// Room around the panel for its soft shadow.
    pub const shadow = 8;
    /// The ↑/↓ chip in front of each speed.
    pub const chip_w = 16;
    pub const chip_h = 14;
    /// The capsule a docked panel shrinks into, across the edge, and how
    /// much of it stays on screen.
    pub const handle_long = 36;
    pub const handle_thick = 14;
    pub const handle_visible = 7;
    pub const value_size = 13;
    pub const label_size = 11;
    /// Plugin item rows under the speeds.
    pub const item_h = 18;
    pub const items_gap = 4;

    /// Top of the first plugin item row.
    pub fn itemsTop(details: bool) i32 {
        return pad_y + row_h * 2 + (if (details) @as(i32, details_h) else 0) + items_gap;
    }

    pub fn height(details: bool, items: usize) i32 {
        var extra: i32 = if (details) details_h else 0;
        if (items > 0) extra += items_gap + item_h * @as(i32, @intCast(items));
        return pad_y * 2 + row_h * 2 + extra;
    }
};

/// One plugin item row: a label and a value, or a custom-drawn area.
pub const Row = struct {
    label: []const u8 = "",
    value: []const u8 = "",
    custom: bool = false,
};

/// Where a custom-drawn row may draw, in device pixels of the surface.
pub const Target = struct {
    graphics: *g.Graphics,
    /// The surface's GDI device context, for plugins that draw with GDI.
    dc: w.HDC,
    /// The surface's pixels (premultiplied BGRA, top-down) and width.
    bits: [*]u32,
    stride: usize,
    /// Rows in `bits`.
    rows: usize,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    palette: Palette,
    dark: bool,
    scale: f32,
    /// The label font, for text drawn through the drawer interface.
    font: *g.Font,
    gdi_font: ?w.HGDIOBJ,
};

pub const CustomDraw = struct {
    ctx: *anyopaque,
    draw: *const fn (ctx: *anyopaque, row: usize, t: *const Target) void,
};

/// Everything a frame needs, already formatted.
pub const Frame = struct {
    up_text: []const u8,
    down_text: []const u8,
    swap: bool = false,
    details: bool = false,
    cpu_text: []const u8 = "",
    cpu_frac: f32 = 0,
    mem_label: []const u8 = "",
    mem_text: []const u8 = "",
    mem_frac: f32 = 0,
    cpu_label: []const u8 = "CPU",
    graph: ?struct {
        rx: *const Ring(u64, core.model.graph_points),
        tx: *const Ring(u64, core.model.graph_points),
        max: u64,
    } = null,
    /// The body (panel, capsule, or anything between while morphing) in
    /// surface pixels. Null: the surface less `margin` on each side.
    body: ?Box = null,
    /// Pixels around the body left for its shadow.
    margin: f32 = 0,
    /// Where the panel's own layout lies, in surface pixels. It stays put
    /// while the body shrinks around it. Null: same as the body.
    content: ?Box = null,
    /// 0 hides the panel's text and graph (while it is a capsule).
    content_alpha: f32 = 1,
    handle: ?Handle = null,
    palette: Palette,
    dark: bool = true,
    rows: []const Row = &.{},
    custom: ?CustomDraw = null,
};

pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

/// The docked capsule's look.
pub const Handle = struct {
    /// The screen edge it sits on; its mark is drawn on the visible half.
    edge: core.snap.Edge,
    alpha: f32 = 1,
    level: Level = .idle,
    /// 0..1, a short glow when the traffic level changes.
    pulse: f32 = 0,

    pub const Level = enum { idle, down, up };
};

/// One item of the taskbar window, in pixels of the window.
pub const TaskbarCell = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    kind: enum { up, down, text, custom },
    label: []const u8 = "",
    value: []const u8 = "",
};

pub const TaskbarFrame = struct {
    cells: []const TaskbarCell,
    /// Colours for a dark or light taskbar.
    dark: bool,
    /// A floating window away from the taskbar draws its own background.
    panel: bool = false,
    palette: Palette,
    /// Called with the cell's index for `.custom` cells.
    custom: ?CustomDraw = null,
};

pub const Error = error{GdiFailed};

fn check(s: g.Status) Error!void {
    if (s != g.Ok) return error.GdiFailed;
}

/// Font sizes in DIP.
pub const Sizes = struct {
    value: f32 = Layout.value_size,
    label: f32 = Layout.label_size,
    value_bold: bool = true,
};

pub const Renderer = struct {
    token: usize = 0,
    sizes: Sizes = .{},
    /// A GDI font like the label font, selected into `dc` for plugins that
    /// draw text with GDI.
    gdi_font: ?w.HGDIOBJ = null,
    font_name: [*:0]const u16 = &[_:0]u16{},
    family: ?*g.FontFamily = null,
    value_font: ?*g.Font = null,
    label_font: ?*g.Font = null,
    right: ?*g.StringFormat = null,
    left: ?*g.StringFormat = null,
    scale: f32 = 1,

    dc: ?w.HDC = null,
    bmp: ?w.HBITMAP = null,
    old_bmp: ?w.HGDIOBJ = null,
    bits: ?*anyopaque = null,
    width: i32 = 0,
    height: i32 = 0,

    pub fn init(font_name: [:0]const u16, scale: f32) Error!Renderer {
        return initSized(font_name, scale, .{});
    }

    pub fn initSized(font_name: [:0]const u16, scale: f32, sizes: Sizes) Error!Renderer {
        var r: Renderer = .{ .font_name = font_name, .sizes = sizes };
        errdefer r.deinit();
        try check(g.GdiplusStartup(&r.token, &.{}, null));
        if (g.GdipCreateFontFamilyFromName(font_name, null, &r.family) != g.Ok) {
            try check(g.GdipGetGenericFontFamilySansSerif(&r.family));
        }
        try check(g.GdipCreateStringFormat(g.StringFormatFlagsNoWrap, 0, &r.right));
        try check(g.GdipSetStringFormatAlign(r.right.?, g.StringAlignmentFar));
        try check(g.GdipSetStringFormatLineAlign(r.right.?, g.StringAlignmentCenter));
        try check(g.GdipCreateStringFormat(g.StringFormatFlagsNoWrap, 0, &r.left));
        try check(g.GdipSetStringFormatLineAlign(r.left.?, g.StringAlignmentCenter));
        try r.setScale(scale);
        return r;
    }

    pub fn deinit(r: *Renderer) void {
        r.releaseSurface();
        if (r.value_font) |f| _ = g.GdipDeleteFont(f);
        if (r.label_font) |f| _ = g.GdipDeleteFont(f);
        if (r.right) |f| _ = g.GdipDeleteStringFormat(f);
        if (r.left) |f| _ = g.GdipDeleteStringFormat(f);
        if (r.family) |f| _ = g.GdipDeleteFontFamily(f);
        if (r.gdi_font) |f| _ = w.DeleteObject(f);
        if (r.token != 0) g.GdiplusShutdown(r.token);
        r.* = .{};
    }

    pub fn setScale(r: *Renderer, scale: f32) Error!void {
        if (r.value_font) |f| _ = g.GdipDeleteFont(f);
        if (r.label_font) |f| _ = g.GdipDeleteFont(f);
        r.value_font = null;
        r.label_font = null;
        r.scale = scale;
        const style = if (r.sizes.value_bold) g.FontStyleBold else g.FontStyleRegular;
        try check(g.GdipCreateFont(r.family.?, r.sizes.value * scale, style, g.UnitPixel, &r.value_font));
        try check(g.GdipCreateFont(r.family.?, r.sizes.label * scale, g.FontStyleRegular, g.UnitPixel, &r.label_font));
        if (r.gdi_font) |f| _ = w.DeleteObject(f);
        const px_h: i32 = @intFromFloat(@round(r.sizes.label * scale));
        r.gdi_font = w.CreateFontW(-px_h, 0, 0, 0, w.FW_NORMAL, 0, 0, 0, w.DEFAULT_CHARSET, 0, 0, w.CLEARTYPE_QUALITY, 0, r.font_name);
    }

    pub fn px(r: *const Renderer, dip: anytype) i32 {
        return @intFromFloat(@round(@as(f32, @floatFromInt(dip)) * r.scale));
    }

    fn releaseSurface(r: *Renderer) void {
        if (r.dc) |dc| {
            if (r.old_bmp) |o| _ = w.SelectObject(dc, o);
            _ = w.DeleteDC(dc);
        }
        if (r.bmp) |b| _ = w.DeleteObject(@ptrCast(b));
        r.dc = null;
        r.bmp = null;
        r.old_bmp = null;
        r.bits = null;
        r.width = 0;
        r.height = 0;
    }

    fn ensureSurface(r: *Renderer, width: i32, height: i32) Error!void {
        if (r.dc != null and r.width == width and r.height == height) return;
        r.releaseSurface();
        const info: w.BITMAPINFO = .{ .bmiHeader = .{ .biWidth = width, .biHeight = -height } };
        // Build the new surface in locals and store it only once complete,
        // so a failure leaves the renderer empty rather than half set up.
        const dc = w.CreateCompatibleDC(null) orelse return error.GdiFailed;
        errdefer _ = w.DeleteDC(dc);
        var bits: ?*anyopaque = null;
        const bmp = w.CreateDIBSection(null, &info, w.DIB_RGB_COLORS, &bits, null, 0) orelse return error.GdiFailed;
        r.old_bmp = w.SelectObject(dc, @ptrCast(bmp));
        r.dc = dc;
        r.bmp = bmp;
        r.bits = bits;
        r.width = width;
        r.height = height;
    }

    /// Draws `f` into the off-screen surface of the given size.
    pub fn draw(r: *Renderer, width: i32, height: i32, f: *const Frame) Error!void {
        try r.ensureSurface(width, height);
        var bitmap: ?*g.Bitmap = null;
        try check(g.GdipCreateBitmapFromScan0(width, height, width * 4, g.PixelFormat32bppPARGB, r.bits, &bitmap));
        defer _ = g.GdipDisposeImage(@ptrCast(bitmap.?));
        var gr: ?*g.Graphics = null;
        try check(g.GdipGetImageGraphicsContext(@ptrCast(bitmap.?), &gr));
        defer _ = g.GdipDeleteGraphics(gr.?);
        const ctx: Ctx = .{ .g = gr.?, .r = r, .w = @floatFromInt(width), .h = @floatFromInt(height) };
        _ = g.GdipSetSmoothingMode(ctx.g, g.SmoothingModeAntiAlias);
        _ = g.GdipSetPixelOffsetMode(ctx.g, g.PixelOffsetModeHalf);
        _ = g.GdipSetTextRenderingHint(ctx.g, g.TextRenderingHintAntiAliasGridFit);
        try check(g.GdipGraphicsClear(ctx.g, 0));

        const body = f.body orelse Box{ .x = f.margin, .y = f.margin, .w = ctx.w - f.margin * 2, .h = ctx.h - f.margin * 2 };
        if (body.w < 1 or body.h < 1) return;
        ctx.shadow(body, f.margin, f.palette.shadow);
        const fill_path = try Ctx.roundedPath(body.x, body.y, body.w, body.h, ctx.radiusFor(body));
        defer _ = g.GdipDeletePath(fill_path);
        ctx.fill(fill_path, f.palette.bg);
        if (f.content_alpha > 0.004) try ctx.drawContent(f, body, f.content orelse body);
        ctx.outline(body, f.palette);
        if (f.handle) |hd| if (hd.alpha > 0.004) ctx.drawHandle(f.palette, body, hd);
    }

    pub const FontKind = enum { value, label };

    /// Width in pixels of `utf8` in one of the fonts, rounded up.
    pub fn measure(r: *Renderer, utf8: []const u8, kind: FontKind) i32 {
        const dc = w.CreateCompatibleDC(null) orelse return 0;
        defer _ = w.DeleteDC(dc);
        var gr: ?*g.Graphics = null;
        if (g.GdipCreateFromHDC(dc, &gr) != g.Ok) return 0;
        defer _ = g.GdipDeleteGraphics(gr.?);
        _ = g.GdipSetTextRenderingHint(gr.?, g.TextRenderingHintAntiAliasGridFit);
        var buf: [128]u16 = undefined;
        const n = toUtf16(utf8, &buf) orelse return 0;
        const font = if (kind == .value) r.value_font.? else r.label_font.?;
        const layout: g.RectF = .{ .x = 0, .y = 0, .w = 10000, .h = 1000 };
        var box: g.RectF = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        if (g.GdipMeasureString(gr.?, &buf, @intCast(n), font, &layout, r.left.?, &box, null, null) != g.Ok) return 0;
        return @intFromFloat(@ceil(box.w));
    }

    /// Draws the taskbar window's items into the off-screen surface.
    pub fn drawTaskbar(r: *Renderer, width: i32, height: i32, f: *const TaskbarFrame) Error!void {
        try r.ensureSurface(width, height);
        var bitmap: ?*g.Bitmap = null;
        try check(g.GdipCreateBitmapFromScan0(width, height, width * 4, g.PixelFormat32bppPARGB, r.bits, &bitmap));
        defer _ = g.GdipDisposeImage(@ptrCast(bitmap.?));
        var gr: ?*g.Graphics = null;
        try check(g.GdipGetImageGraphicsContext(@ptrCast(bitmap.?), &gr));
        defer _ = g.GdipDeleteGraphics(gr.?);
        const ctx: Ctx = .{ .g = gr.?, .r = r, .w = @floatFromInt(width), .h = @floatFromInt(height) };
        _ = g.GdipSetSmoothingMode(ctx.g, g.SmoothingModeAntiAlias);
        _ = g.GdipSetPixelOffsetMode(ctx.g, g.PixelOffsetModeHalf);
        _ = g.GdipSetTextRenderingHint(ctx.g, g.TextRenderingHintAntiAliasGridFit);
        try ctx.drawTaskbar(f);
    }

    /// Shows the last drawn surface without moving the window (which is
    /// placed separately, also when it is a child window).
    pub fn presentInPlace(r: *Renderer, hwnd: w.HWND) bool {
        if (r.dc == null) return false;
        const size: w.SIZE = .{ .cx = r.width, .cy = r.height };
        const src: w.POINT = .{};
        const blend: w.BLENDFUNCTION = .{ .SourceConstantAlpha = 255 };
        return w.UpdateLayeredWindow(hwnd, null, null, &size, r.dc, &src, 0, &blend, w.ULW_ALPHA) != 0;
    }

    /// Shows the last drawn surface at `pos` with the given opacity.
    pub fn present(r: *Renderer, hwnd: w.HWND, pos: w.POINT, opacity: u8) void {
        if (r.dc == null) return;
        const size: w.SIZE = .{ .cx = r.width, .cy = r.height };
        const src: w.POINT = .{};
        const blend: w.BLENDFUNCTION = .{ .SourceConstantAlpha = opacity };
        _ = w.UpdateLayeredWindow(hwnd, null, &pos, &size, r.dc, &src, 0, &blend, w.ULW_ALPHA);
    }
};

const Ctx = struct {
    g: *g.Graphics,
    r: *Renderer,
    w: f32,
    h: f32,
    /// Multiplies the alpha of content colours (fading in and out).
    fade: f32 = 1,

    fn s(c: Ctx, dip: f32) f32 {
        return dip * c.r.scale;
    }

    fn roundedPath(x: f32, y: f32, width: f32, height: f32, radius: f32) Error!*g.Path {
        var p: ?*g.Path = null;
        try check(g.GdipCreatePath(g.FillModeAlternate, &p));
        const d = @min(radius * 2, @min(width, height));
        _ = g.GdipAddPathArc(p.?, x, y, d, d, 180, 90);
        _ = g.GdipAddPathArc(p.?, x + width - d, y, d, d, 270, 90);
        _ = g.GdipAddPathArc(p.?, x + width - d, y + height - d, d, d, 0, 90);
        _ = g.GdipAddPathArc(p.?, x, y + height - d, d, d, 90, 90);
        _ = g.GdipClosePathFigure(p.?);
        return p.?;
    }

    fn fill(c: Ctx, path: *g.Path, argb: u32) void {
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(c.col(argb), &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        _ = g.GdipFillPath(c.g, b.?, path);
    }

    fn fillRounded(c: Ctx, x: f32, y: f32, width: f32, height: f32, radius: f32, argb: u32) void {
        const p = roundedPath(x, y, width, height, radius) catch return;
        defer _ = g.GdipDeletePath(p);
        c.fill(p, argb);
    }

    fn radiusFor(c: Ctx, b: Box) f32 {
        return @min(c.s(Layout.radius), @min(b.w, b.h) / 2);
    }

    /// A soft drop shadow: rings growing outwards, each faint, adding up
    /// to `strength` right under the body and fading to nothing at the
    /// edge of the margin (so the margin's outer pixels stay fully
    /// transparent and do not catch clicks).
    fn shadow(c: Ctx, b: Box, margin: f32, strength: f32) void {
        if (margin < 2 or strength <= 0) return;
        const steps: usize = @intFromFloat(@min(@floor(margin), 24));
        const dy = c.s(1.5);
        const radius = c.radiusFor(b);
        const n: f32 = @floatFromInt(steps);
        var prev: f32 = 0;
        for (0..steps) |i| {
            // Outermost ring first; `depth` counts rings from the outside.
            const depth: f32 = @floatFromInt(i + 1);
            const grow = n - depth + 1;
            const want = strength * (depth / n) * (depth / n);
            const a = 1 - (1 - want) / (1 - prev);
            prev = want;
            const byte: u32 = @intFromFloat(@round(std.math.clamp(a, 0, 1) * 255));
            if (byte == 0) continue;
            c.fillRounded(b.x - grow, b.y - grow + dy, b.w + grow * 2, b.h + grow * 2, radius + grow, byte << 24);
        }
    }

    fn outline(c: Ctx, b: Box, pal: Palette) void {
        const radius = c.radiusFor(b);
        const edge = roundedPath(b.x + 0.5, b.y + 0.5, b.w - 1, b.h - 1, radius) catch return;
        defer _ = g.GdipDeletePath(edge);
        c.stroke(edge, pal.border, 1);
        if (b.w > 4 and b.h > 4) {
            // A faint inner highlight gives the glass edge.
            const inner = roundedPath(b.x + 1.5, b.y + 1.5, b.w - 3, b.h - 3, @max(radius - 1, 0)) catch return;
            defer _ = g.GdipDeletePath(inner);
            c.stroke(inner, pal.highlight, 1);
        }
    }

    fn stroke(c: Ctx, path: *g.Path, argb: u32, width: f32) void {
        var pen: ?*g.Pen = null;
        if (g.GdipCreatePen1(c.col(argb), width, g.UnitPixel, &pen) != g.Ok) return;
        defer _ = g.GdipDeletePen(pen.?);
        _ = g.GdipDrawPath(c.g, pen.?, path);
    }

    /// `argb` with its alpha scaled by the content fade.
    fn col(c: Ctx, argb: u32) u32 {
        if (c.fade >= 1) return argb;
        const a: f32 = @floatFromInt(argb >> 24);
        return withAlpha(argb, @intFromFloat(@round(a * std.math.clamp(c.fade, 0, 1))));
    }

    /// The mark on the capsule's visible half: a short pill coloured by
    /// what the network is doing.
    fn drawHandle(c: Ctx, pal: Palette, b: Box, hd: Handle) void {
        var cc = c;
        cc.fade = hd.alpha;
        const base: u32 = switch (hd.level) {
            .idle => withAlpha(pal.dim, 0xC0),
            .down => pal.down,
            .up => pal.up,
        };
        const thick = c.s(3) + c.s(1.5) * hd.pulse;
        const vertical = hd.edge == .left or hd.edge == .right;
        const long = (if (vertical) b.h else b.w) * 0.42;
        // Centre of the visible half.
        const cx, const cy = switch (hd.edge) {
            .left => .{ b.x + b.w * 0.75, b.y + b.h / 2 },
            .right => .{ b.x + b.w * 0.25, b.y + b.h / 2 },
            .top => .{ b.x + b.w / 2, b.y + b.h * 0.75 },
            .bottom => .{ b.x + b.w / 2, b.y + b.h * 0.25 },
            .none => .{ b.x + b.w / 2, b.y + b.h / 2 },
        };
        const mw = if (vertical) thick else long;
        const mh = if (vertical) long else thick;
        if (hd.pulse > 0.01) {
            const glow = c.s(3) * hd.pulse;
            const ga: u8 = @intFromFloat(@round(0x55 * hd.pulse));
            cc.fillRounded(cx - mw / 2 - glow, cy - mh / 2 - glow, mw + glow * 2, mh + glow * 2, (@min(mw, mh) / 2) + glow, withAlpha(base, ga));
        }
        cc.fillRounded(cx - mw / 2, cy - mh / 2, mw, mh, @min(mw, mh) / 2, base);
    }

    /// The panel's speeds, meters, graph and plugin rows, laid out in a
    /// box of the panel's size at `box` and clipped to the body.
    fn drawContent(c0: Ctx, f: *const Frame, body: Box, box: Box) Error!void {
        const c: Ctx = .{ .g = c0.g, .r = c0.r, .w = box.w, .h = box.h, .fade = f.content_alpha };
        const pal = f.palette;
        _ = g.GdipTranslateWorldTransform(c.g, box.x, box.y, g.MatrixOrderPrepend);
        defer _ = g.GdipResetWorldTransform(c.g);
        const clip = try roundedPath(body.x - box.x, body.y - box.y, body.w, body.h, c0.radiusFor(body));
        defer _ = g.GdipDeletePath(clip);
        _ = g.GdipSetClipPath(c.g, clip, g.CombineModeReplace);
        defer _ = g.GdipResetClip(c.g);

        const pad_x = c.s(Layout.pad_x);
        const pad_y = c.s(Layout.pad_y);
        const row_h = c.s(Layout.row_h);
        const rows_bottom = pad_y + row_h * 2;

        if (f.graph) |gr| {
            c.drawGraph(gr.rx, gr.max, pal.down, true, rows_bottom + pad_y * 0.4);
            c.drawGraph(gr.tx, gr.max, pal.up, false, rows_bottom + pad_y * 0.4);
        }

        const first_up = !f.swap;
        const chip_w = c.s(Layout.chip_w);
        for (0..2) |i| {
            const is_up = (i == 0) == first_up;
            const y = pad_y + row_h * @as(f32, @floatFromInt(i));
            c.chip(pad_x, y, row_h, is_up, if (is_up) pal.up else pal.down, f.dark);
            const tx = pad_x + chip_w + c.s(4);
            const value = if (is_up) f.up_text else f.down_text;
            // The graph runs behind the numbers: a halo in the panel's
            // colour keeps them readable over any curve.
            if (f.graph != null) c.halo(value, c.r.value_font.?, c.r.right.?, tx, y, c.w - pad_x - tx, row_h, pal.bg);
            c.text(value, c.r.value_font.?, c.r.right.?, tx, y, c.w - pad_x - tx, row_h, pal.text);
        }

        if (f.details) {
            const y = rows_bottom + c.s(2);
            const h = c.s(Layout.details_h) - c.s(4);
            const half = (c.w - pad_x * 2 - c.s(10)) / 2;
            c.meter(pad_x, y, half, h, f.cpu_label, f.cpu_text, f.cpu_frac, pal);
            c.meter(pad_x + half + c.s(10), y, half, h, f.mem_label, f.mem_text, f.mem_frac, pal);
        }

        if (f.rows.len > 0) {
            var y = rows_bottom + (if (f.details) c.s(Layout.details_h) else 0) + c.s(Layout.items_gap);
            // A hairline between the speeds and the plugin items.
            var line: ?*g.Pen = null;
            if (g.GdipCreatePen1(c.col(pal.track), 1, g.UnitPixel, &line) == g.Ok) {
                defer _ = g.GdipDeletePen(line.?);
                const pts = [2]g.PointF{ .{ .x = pad_x, .y = y - c.s(2) }, .{ .x = c.w - pad_x, .y = y - c.s(2) } };
                _ = g.GdipDrawLines(c.g, line.?, &pts, 2);
            }
            const item_h = c.s(Layout.item_h);
            for (f.rows, 0..) |row, i| {
                if (row.custom) {
                    // Plugins draw straight into the surface, without our
                    // fade, so they only appear on the settled panel.
                    if (f.custom != null and c.fade >= 0.999) {
                        const cd = f.custom.?;
                        const t: Target = .{
                            .graphics = c.g,
                            .dc = c.r.dc.?,
                            .bits = @ptrCast(@alignCast(c.r.bits.?)),
                            .stride = @intCast(c.r.width),
                            .rows = @intCast(c.r.height),
                            .x = @intFromFloat(@round(box.x + pad_x)),
                            .y = @intFromFloat(@round(box.y + y)),
                            .w = @intFromFloat(@round(c.w - pad_x * 2)),
                            .h = @intFromFloat(@round(item_h)),
                            .palette = pal,
                            .dark = f.dark,
                            .scale = c.r.scale,
                            .font = c.r.label_font.?,
                            .gdi_font = c.r.gdi_font,
                        };
                        _ = g.GdipResetWorldTransform(c.g);
                        _ = g.GdipResetClip(c.g);
                        cd.draw(cd.ctx, i, &t);
                        _ = g.GdipResetClip(c.g);
                        _ = g.GdipResetWorldTransform(c.g);
                        _ = g.GdipTranslateWorldTransform(c.g, box.x, box.y, g.MatrixOrderPrepend);
                        _ = g.GdipSetClipPath(c.g, clip, g.CombineModeReplace);
                    }
                } else {
                    c.text(row.label, c.r.label_font.?, c.r.left.?, pad_x, y, c.w - pad_x * 2, item_h, pal.dim);
                    c.text(row.value, c.r.label_font.?, c.r.right.?, pad_x, y, c.w - pad_x * 2, item_h, pal.text);
                }
                y += item_h;
            }
        }
    }

    /// The text drawn in `color` around its own outline (eight small
    /// offsets), so lines and fills behind it stop short of the glyphs.
    fn halo(c: Ctx, utf8: []const u8, font: *g.Font, fmt: *g.StringFormat, x: f32, y: f32, width: f32, h: f32, color: u32) void {
        const d = c.s(1.6);
        const k = d * 0.7071;
        const offsets = [_][2]f32{ .{ d, 0 }, .{ -d, 0 }, .{ 0, d }, .{ 0, -d }, .{ k, k }, .{ -k, k }, .{ k, -k }, .{ -k, -k } };
        const ring = withAlpha(color, 0xE6);
        for (offsets) |o| c.text(utf8, font, fmt, x + o[0], y + o[1], width, h, ring);
    }

    /// A small tinted capsule with an arrow, in front of a speed.
    fn chip(c: Ctx, x: f32, y: f32, row_h: f32, up: bool, color: u32, dark: bool) void {
        const cw = c.s(Layout.chip_w);
        const ch = c.s(Layout.chip_h);
        const cy = y + (row_h - ch) / 2;
        c.fillRounded(x, cy, cw, ch, ch / 2, withAlpha(color, if (dark) 0x30 else 0x24));
        c.drawArrow(x + (cw - c.s(7)) / 2, y, row_h, up, color);
    }

    fn drawTaskbar(c: Ctx, f: *const TaskbarFrame) Error!void {
        const pal = f.palette;
        if (f.panel) {
            const panel = try roundedPath(0.5, 0.5, c.w - 1, c.h - 1, c.s(6));
            defer _ = g.GdipDeletePath(panel);
            c.fill(panel, pal.bg);
        } else {
            // Nearly invisible, but it makes the whole window take clicks
            // (fully transparent pixels of a layered window do not).
            try check(g.GdipGraphicsClear(c.g, 0x01000000));
        }
        // The taskbar's own colours, not the app theme.
        const text_c: u32 = if (f.dark) 0xFFFFFFFF else 0xFF1A1A1A;
        const dim_c: u32 = if (f.dark) 0xFFC5C5C5 else 0xFF5C5C5C;
        const up_c: u32 = if (f.dark) 0xFFFFB648 else 0xFFC25E00;
        const down_c: u32 = if (f.dark) 0xFF63CCFF else 0xFF0067B8;
        for (f.cells, 0..) |cell, i| {
            const x: f32 = @floatFromInt(cell.x);
            const y: f32 = @floatFromInt(cell.y);
            const cw: f32 = @floatFromInt(cell.w);
            const ch: f32 = @floatFromInt(cell.h);
            switch (cell.kind) {
                .up, .down => {
                    const is_up = cell.kind == .up;
                    c.drawArrow(x, y, ch, is_up, if (is_up) up_c else down_c);
                    c.text(cell.value, c.r.value_font.?, c.r.right.?, x, y, cw, ch, text_c);
                },
                .text => {
                    c.text(cell.label, c.r.label_font.?, c.r.left.?, x, y, cw, ch, dim_c);
                    c.text(cell.value, c.r.value_font.?, c.r.right.?, x, y, cw, ch, text_c);
                },
                .custom => if (f.custom) |cd| {
                    var p = pal;
                    p.text = text_c;
                    p.dim = dim_c;
                    // Old plugins draw with GDI on an opaque background.
                    p.bg = if (f.panel) pal.bg else if (f.dark) 0xFF1C1C1C else 0xFFEEEEEE;
                    const t: Target = .{
                        .graphics = c.g,
                        .dc = c.r.dc.?,
                        .bits = @ptrCast(@alignCast(c.r.bits.?)),
                        .stride = @intCast(c.r.width),
                        .rows = @intCast(c.r.height),
                        .x = cell.x,
                        .y = cell.y,
                        .w = cell.w,
                        .h = cell.h,
                        .palette = p,
                        .dark = f.dark,
                        .scale = c.r.scale,
                        .font = c.r.label_font.?,
                        .gdi_font = c.r.gdi_font,
                    };
                    _ = g.GdipResetClip(c.g);
                    cd.draw(cd.ctx, i, &t);
                    _ = g.GdipResetClip(c.g);
                },
            }
        }
    }

    /// A small label + value with a thin usage bar underneath.
    fn meter(c: Ctx, x: f32, y: f32, width: f32, h: f32, label: []const u8, value: []const u8, frac: f32, pal: Palette) void {
        const text_h = h - c.s(4);
        c.text(label, c.r.label_font.?, c.r.left.?, x, y, width, text_h, pal.dim);
        c.text(value, c.r.label_font.?, c.r.right.?, x, y, width, text_h, pal.text);
        const bar_h = c.s(3);
        const bar_y = y + h - bar_h;
        c.fillRounded(x, bar_y, width, bar_h, bar_h / 2, pal.track);
        const fr = std.math.clamp(frac, 0, 1);
        if (fr > 0.01) {
            const color = if (fr >= 0.9) @as(u32, 0xFFEF4444) else if (fr >= 0.7) @as(u32, 0xFFF59E0B) else pal.accent;
            c.fillRounded(x, bar_y, @max(width * fr, bar_h), bar_h, bar_h / 2, color);
        }
    }

    fn drawArrow(c: Ctx, x: f32, y: f32, row_h: f32, up: bool, color: u32) void {
        const size = c.s(7);
        const cx = x + size / 2;
        const cy = y + row_h / 2;
        const half = size / 2;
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
        if (g.GdipCreateSolidFill(c.col(color), &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        _ = g.GdipFillPolygon(c.g, b.?, &pts, 3, g.FillModeAlternate);
    }

    fn text(c: Ctx, utf8: []const u8, font: *g.Font, fmt: *g.StringFormat, x: f32, y: f32, width: f32, h: f32, color: u32) void {
        var buf: [128]u16 = undefined;
        const n = toUtf16(utf8, &buf) orelse return;
        var b: ?*g.Brush = null;
        if (g.GdipCreateSolidFill(c.col(color), &b) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(b.?);
        const rect: g.RectF = .{ .x = x, .y = y, .w = width, .h = h };
        _ = g.GdipDrawString(c.g, &buf, @intCast(n), font, &rect, fmt, b.?);
    }

    /// Recent-history graph behind the two speed rows: download as a soft
    /// filled area, upload as a line, both smoothed into curves.
    fn drawGraph(c: Ctx, ring: *const Ring(u64, core.model.graph_points), max: u64, color: u32, filled: bool, bottom: f32) void {
        if (ring.len < 2) return;
        const top = c.s(4);
        const height = bottom - top;
        const scale_max: f64 = @floatFromInt(@max(max, 64 * 1024));
        const step = c.w / @as(f32, @floatFromInt(core.model.graph_points - 1));
        var pts: [core.model.graph_points]g.PointF = undefined;
        const n = ring.len;
        const x0 = c.w - step * @as(f32, @floatFromInt(n - 1));
        for (0..n) |i| {
            const v: f64 = @floatFromInt(ring.get(i));
            const frac: f32 = @floatCast(@sqrt(v / scale_max)); // sqrt keeps small traffic visible
            pts[i] = .{ .x = x0 + step * @as(f32, @floatFromInt(i)), .y = bottom - height * std.math.clamp(frac, 0, 1) };
        }
        var path: ?*g.Path = null;
        if (g.GdipCreatePath(g.FillModeAlternate, &path) != g.Ok) return;
        defer _ = g.GdipDeletePath(path.?);
        // A gentle tension keeps the curve from swinging past the points.
        _ = g.GdipAddPathCurve2(path.?, &pts, @intCast(n), 0.35);
        if (filled) {
            _ = g.GdipAddPathLine(path.?, pts[n - 1].x, pts[n - 1].y, c.w, bottom);
            _ = g.GdipAddPathLine(path.?, c.w, bottom, x0, bottom);
            _ = g.GdipClosePathFigure(path.?);
            var brush: ?*g.Brush = null;
            const p1: g.PointF = .{ .x = 0, .y = top };
            const p2: g.PointF = .{ .x = 0, .y = bottom };
            if (g.GdipCreateLineBrush(&p1, &p2, c.col(withAlpha(color, 0x44)), c.col(withAlpha(color, 0x04)), g.WrapModeTileFlipXY, &brush) != g.Ok) return;
            defer _ = g.GdipDeleteBrush(brush.?);
            _ = g.GdipFillPath(c.g, brush.?, path.?);
        } else {
            c.stroke(path.?, withAlpha(color, 0xA0), c.s(1.25));
        }
    }
};

/// `utf8` as UTF-16 in `buf`, cut at a character boundary if too long.
fn toUtf16(utf8: []const u8, buf: []u16) ?usize {
    // A UTF-16 string never has more units than its UTF-8 form has bytes.
    var len = @min(utf8.len, buf.len);
    while (len < utf8.len and len > 0 and (utf8[len] & 0xC0) == 0x80) len -= 1;
    return std.unicode.wtf8ToWtf16Le(buf, utf8[0..len]) catch null;
}
