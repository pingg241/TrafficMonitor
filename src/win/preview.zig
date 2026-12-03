//! `--render-preview <dir>`: draws the floating window into PNG files with
//! made-up numbers: the panel in both themes, the collapse into the capsule
//! on a screen edge frame by frame, and the capsule's states. For the
//! project's screenshots and for looking at the design without a desktop.

const std = @import("std");
const w = @import("w32.zig");
const g = w.gdip;
const core = @import("core");
const render = @import("render.zig");
const app_mod = @import("app.zig");
const motion = core.motion;
const L = w.L;

const log = std.log.scoped(.preview);

const scale: f32 = 2;
const png_clsid: w.GUID = .{ .data1 = 0x557CF406, .data2 = 0x1A04, .data3 = 0x11D3, .data4 = .{ 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E } };

const Canvas = struct {
    bmp: *g.Bitmap,
    gr: *g.Graphics,
    w: i32,
    h: i32,

    fn init(width: i32, height: i32) !Canvas {
        var bmp: ?*g.Bitmap = null;
        if (g.GdipCreateBitmapFromScan0(width, height, 0, g.PixelFormat32bppARGB, null, &bmp) != g.Ok) return error.Gdi;
        var gr: ?*g.Graphics = null;
        if (g.GdipGetImageGraphicsContext(@ptrCast(bmp.?), &gr) != g.Ok) return error.Gdi;
        _ = g.GdipSetSmoothingMode(gr.?, g.SmoothingModeAntiAlias);
        return .{ .bmp = bmp.?, .gr = gr.?, .w = width, .h = height };
    }

    fn deinit(c: *Canvas) void {
        _ = g.GdipDeleteGraphics(c.gr);
        _ = g.GdipDisposeImage(@ptrCast(c.bmp));
    }

    /// A plain two-colour wallpaper.
    fn wallpaper(c: *Canvas, x: i32, y: i32, width: i32, height: i32, top: u32, bottom: u32) void {
        var brush: ?*g.Brush = null;
        const p1: g.PointF = .{ .x = 0, .y = @floatFromInt(y) };
        const p2: g.PointF = .{ .x = @floatFromInt(width), .y = @floatFromInt(y + height) };
        if (g.GdipCreateLineBrush(&p1, &p2, top, bottom, g.WrapModeTileFlipXY, &brush) != g.Ok) return;
        defer _ = g.GdipDeleteBrush(brush.?);
        _ = g.GdipFillRectangle(c.gr, brush.?, @floatFromInt(x), @floatFromInt(y), @floatFromInt(width), @floatFromInt(height));
    }

    /// Composites the renderer's last surface at (x, y), clipped to `clip`.
    fn put(c: *Canvas, r: *render.Renderer, x: i32, y: i32, clip: ?[4]i32) void {
        var src: ?*g.Bitmap = null;
        if (g.GdipCreateBitmapFromScan0(r.width, r.height, r.width * 4, g.PixelFormat32bppPARGB, r.bits, &src) != g.Ok) return;
        defer _ = g.GdipDisposeImage(@ptrCast(src.?));
        if (clip) |cl| _ = g.GdipSetClipRectI(c.gr, cl[0], cl[1], cl[2], cl[3], g.CombineModeReplace);
        defer _ = g.GdipResetClip(c.gr);
        _ = g.GdipDrawImageRectI(c.gr, @ptrCast(src.?), x, y, r.width, r.height);
    }

    fn save(c: *Canvas, dir: []const u8, name: []const u8) bool {
        var path_buf: [600]u8 = undefined;
        const path = std.fmt.bufPrint(&path_buf, "{s}\\{s}", .{ dir, name }) catch return false;
        var wbuf: [600]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(wbuf[0 .. wbuf.len - 1], path) catch return false;
        wbuf[n] = 0;
        const ok = g.GdipSaveImageToFile(@ptrCast(c.bmp), @ptrCast(&wbuf), &png_clsid, null) == g.Ok;
        log.info("{s} {s}", .{ if (ok) "wrote" else "could not write", path });
        return ok;
    }
};

const Fake = struct {
    rx: core.ring.Ring(u64, core.model.graph_points) = .{},
    tx: core.ring.Ring(u64, core.model.graph_points) = .{},

    fn fill(f: *Fake) void {
        for (0..core.model.graph_points) |i| {
            const x: f32 = @floatFromInt(i);
            const burst: f32 = if (i > 38 and i < 50) 1_800_000 * @sin((x - 38) / 12 * std.math.pi) else 0;
            const rx = 700_000 + 400_000 * @sin(x / 7) + 150_000 * @sin(x / 2.7) + burst;
            const tx = 120_000 + 90_000 * @sin(x / 3.1 + 1);
            f.rx.push(@intFromFloat(@max(rx, 0)));
            f.tx.push(@intFromFloat(@max(tx, 0)));
        }
    }
};

fn panelFrame(fake: *const Fake, dark: bool, details: bool) render.Frame {
    return .{
        .up_text = "186.4 KB/s",
        .down_text = "2.35 MB/s",
        .details = details,
        .cpu_label = "CPU",
        .cpu_text = "23%",
        .cpu_frac = 0.23,
        .mem_label = "内存",
        .mem_text = "61%",
        .mem_frac = 0.61,
        .graph = .{ .rx = &fake.rx, .tx = &fake.tx, .max = 3_500_000 },
        .palette = .get(dark, 0xFF2F80ED),
        .dark = dark,
    };
}

fn panelSize(details: bool) [2]f32 {
    return .{ render.Layout.width * scale, @as(f32, @floatFromInt(render.Layout.height(details, 0))) * scale };
}

/// Draws `f` with its body at `body` (canvas pixels) and puts it on the
/// canvas.
fn drawAt(r: *render.Renderer, cv: *Canvas, base: render.Frame, body: motion.FRect, content: ?motion.FRect, clip: ?[4]i32) void {
    const m = render.Layout.shadow * scale;
    const wx = @floor(body.x - m);
    const wy = @floor(body.y - m);
    const ww: i32 = @intFromFloat(@ceil(body.right() + m) - wx);
    const wh: i32 = @intFromFloat(@ceil(body.bottom() + m) - wy);
    var f = base;
    f.margin = m;
    f.body = .{ .x = body.x - wx, .y = body.y - wy, .w = body.w, .h = body.h };
    if (content) |c| f.content = .{ .x = c.x - wx, .y = c.y - wy, .w = c.w, .h = c.h };
    r.draw(ww, wh, &f) catch return;
    cv.put(r, @intFromFloat(wx), @intFromFloat(wy), clip);
}

pub fn run(dir: []const u8) u8 {
    const font = L("Microsoft YaHei UI");
    var r = render.Renderer.init(font, scale) catch return 3;
    defer r.deinit();
    var fake: Fake = .{};
    fake.fill();
    var failed = false;

    // The panel in both themes, with and without the CPU/memory meters.
    for ([_]bool{ true, false }) |dark| {
        const ps = panelSize(true);
        const ps2 = panelSize(false);
        const pad: f32 = 48;
        var cv = Canvas.init(@intFromFloat(ps[0] * 2 + pad * 3), @intFromFloat(ps[1] + pad * 2)) catch return 3;
        defer cv.deinit();
        if (dark) cv.wallpaper(0, 0, cv.w, cv.h, 0xFF1E3A5F, 0xFF3B2A55) else cv.wallpaper(0, 0, cv.w, cv.h, 0xFFB9D7F0, 0xFFE9D8F2);
        drawAt(&r, &cv, panelFrame(&fake, dark, true), .{ .x = pad, .y = pad, .w = ps[0], .h = ps[1] }, null, null);
        drawAt(&r, &cv, panelFrame(&fake, dark, false), .{ .x = pad * 2 + ps[0], .y = pad, .w = ps2[0], .h = ps2[1] }, null, null);
        if (!cv.save(dir, if (dark) "panel-dark.png" else "panel-light.png")) failed = true;
    }

    // Collapsing onto the right screen edge, frame by frame, with the same
    // curve the window uses.
    {
        const ps = panelSize(false);
        const Lt = render.Layout;
        const col_w: f32 = ps[0] + 56;
        const col_h: f32 = ps[1] + 80;
        const times = [_]f32{ 0, 0.08, 0.2, 0.4, 0.7, 1 };
        var cv = Canvas.init(@intFromFloat(col_w * times.len + 8 * (times.len - 1)), @intFromFloat(col_h)) catch return 3;
        defer cv.deinit();
        cv.wallpaper(0, 0, cv.w, cv.h, 0xFF0F172A, 0xFF0F172A);
        for (times, 0..) |t, i| {
            const x0: f32 = @as(f32, @floatFromInt(i)) * (col_w + 8);
            const edge = x0 + col_w; // this column's screen edge
            cv.wallpaper(@intFromFloat(x0), 0, @intFromFloat(col_w), @intFromFloat(col_h), 0xFF1E3A5F, 0xFF3B2A55);
            const panel: motion.FRect = .{ .x = edge - ps[0], .y = 40, .w = ps[0], .h = ps[1] };
            const hl = Lt.handle_long * scale;
            const ht = Lt.handle_thick * scale;
            const handle: motion.FRect = .{ .x = edge - Lt.handle_visible * scale, .y = panel.y + (panel.h - hl) / 2, .w = ht, .h = hl };
            const tw: app_mod.Tween = .{
                .kind = .collapse,
                .from = .{ .rect = panel, .content = 1, .handle = 0 },
                .to = .{ .rect = handle, .content = 0, .handle = 1 },
                .start_ns = 0,
                .ms = app_mod.Motion.collapse_ms,
                .overshoot = app_mod.Motion.collapse_overshoot,
                .content_win = .{ 0, 0.22 },
                .handle_win = .{ 0.62, 1 },
            };
            const lk = tw.at(t);
            var f = panelFrame(&fake, true, false);
            f.content_alpha = lk.content;
            if (lk.handle > 0) f.handle = .{ .edge = .right, .alpha = lk.handle, .level = .down };
            drawAt(&r, &cv, f, lk.rect, panel, .{ @intFromFloat(x0), 0, @intFromFloat(col_w), @intFromFloat(col_h) });
        }
        if (!cv.save(dir, "edge-collapse.png")) failed = true;
    }

    // The capsule: idle, downloading, uploading, and mid-glow; on the
    // left edge, drawn four times bigger.
    {
        const big: f32 = 4;
        var r4 = render.Renderer.init(font, big) catch return 3;
        defer r4.deinit();
        const Lt = render.Layout;
        const states = [_]struct { level: render.Handle.Level, pulse: f32 }{
            .{ .level = .idle, .pulse = 0 },
            .{ .level = .down, .pulse = 0 },
            .{ .level = .up, .pulse = 0 },
            .{ .level = .down, .pulse = 1 },
        };
        const col_w: f32 = 120;
        var cv = Canvas.init(@intFromFloat(col_w * states.len), 240) catch return 3;
        defer cv.deinit();
        for (states, 0..) |st, i| {
            const x0: f32 = @as(f32, @floatFromInt(i)) * col_w;
            cv.wallpaper(@intFromFloat(x0), 0, @intFromFloat(col_w - 6), 240, 0xFF1E3A5F, 0xFF3B2A55);
            const hl = Lt.handle_long * big;
            const ht = Lt.handle_thick * big;
            const body: motion.FRect = .{ .x = x0 - (ht - Lt.handle_visible * big), .y = (240 - hl) / 2, .w = ht, .h = hl };
            var f = panelFrame(&fake, true, false);
            f.content_alpha = 0;
            f.handle = .{ .edge = .left, .level = st.level, .pulse = st.pulse };
            const m = Lt.shadow * big;
            const wx = @floor(body.x - m);
            const wy = @floor(body.y - m);
            f.margin = m;
            f.body = .{ .x = body.x - wx, .y = body.y - wy, .w = body.w, .h = body.h };
            r4.draw(@intFromFloat(@ceil(body.right() + m) - wx), @intFromFloat(@ceil(body.bottom() + m) - wy), &f) catch return 3;
            cv.put(&r4, @intFromFloat(wx), @intFromFloat(wy), .{ @intFromFloat(x0), 0, @intFromFloat(col_w - 6), 240 });
        }
        if (!cv.save(dir, "edge-handle.png")) failed = true;
    }
    return if (failed) 3 else 0;
}
