//! Window geometry: snapping to screen edges, and the "dock and hide"
//! behaviour where a window flush with an outer screen edge slides away
//! leaving a thin strip.
//!
//! All coordinates are physical pixels in the virtual-screen space, as the
//! Windows API reports them for a per-monitor-DPI-aware process.

const std = @import("std");
pub const Edge = @import("settings.zig").Edge;
const motion = @import("motion.zig");

pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn width(r: Rect) i32 {
        return r.right - r.left;
    }
    pub fn height(r: Rect) i32 {
        return r.bottom - r.top;
    }
    pub fn moveTo(r: Rect, x: i32, y: i32) Rect {
        return .{ .left = x, .top = y, .right = x + r.width(), .bottom = y + r.height() };
    }
    pub fn intersectArea(a: Rect, b: Rect) i64 {
        const w = @min(a.right, b.right) - @max(a.left, b.left);
        const h = @min(a.bottom, b.bottom) - @max(a.top, b.top);
        if (w <= 0 or h <= 0) return 0;
        return @as(i64, w) * h;
    }
    pub fn containsPoint(r: Rect, x: i32, y: i32) bool {
        return x >= r.left and x < r.right and y >= r.top and y < r.bottom;
    }
    pub fn eql(a: Rect, b: Rect) bool {
        return std.meta.eql(a, b);
    }
};

pub const Monitor = struct {
    /// The whole screen.
    full: Rect,
    /// The screen minus taskbars and app bars.
    work: Rect,
};

/// The monitor the window mostly lies on; if it is on none, the nearest.
pub fn monitorFor(win: Rect, monitors: []const Monitor) usize {
    std.debug.assert(monitors.len > 0);
    var best: usize = 0;
    var best_area: i64 = -1;
    for (monitors, 0..) |m, i| {
        const a = win.intersectArea(m.full);
        if (a > best_area) {
            best_area = a;
            best = i;
        }
    }
    if (best_area > 0) return best;
    const cx = @divFloor(win.left + win.right, 2);
    const cy = @divFloor(win.top + win.bottom, 2);
    var best_d: i64 = std.math.maxInt(i64);
    for (monitors, 0..) |m, i| {
        const dx: i64 = @max(m.full.left - cx, 0, cx - m.full.right);
        const dy: i64 = @max(m.full.top - cy, 0, cy - m.full.bottom);
        const d = dx * dx + dy * dy;
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}

/// Keeps `win` inside `area`; a window larger than the area is aligned to
/// its top-left corner.
pub fn clampInto(win: Rect, area: Rect) Rect {
    const x = if (win.width() >= area.width()) area.left else std.math.clamp(win.left, area.left, area.right - win.width());
    const y = if (win.height() >= area.height()) area.top else std.math.clamp(win.top, area.top, area.bottom - win.height());
    return win.moveTo(x, y);
}

/// Where a window being dragged to `win` should go: edges within
/// `threshold` pixels of the work area's edges stick to them.
pub fn snapMove(win: Rect, monitors: []const Monitor, threshold: i32, keep_inside: bool) Rect {
    const work = monitors[monitorFor(win, monitors)].work;
    var x = win.left;
    var y = win.top;
    if (@abs(win.left - work.left) <= threshold) {
        x = work.left;
    } else if (@abs(win.right - work.right) <= threshold) {
        x = work.right - win.width();
    }
    if (@abs(win.top - work.top) <= threshold) {
        y = work.top;
    } else if (@abs(win.bottom - work.bottom) <= threshold) {
        y = work.bottom - win.height();
    }
    const moved = win.moveTo(x, y);
    return if (keep_inside) clampInto(moved, work) else moved;
}

/// Returns true when another monitor touches `m` along `edge` within the
/// span [lo, hi) of the window. Hiding there would slide the window onto
/// the neighbouring screen instead of off-screen.
fn sharedEdge(m: Monitor, edge: Edge, lo: i32, hi: i32, monitors: []const Monitor) bool {
    for (monitors) |o| {
        if (std.meta.eql(o, m)) continue;
        const overlap = switch (edge) {
            .left, .right => @min(hi, o.full.bottom) > @max(lo, o.full.top),
            .top, .bottom => @min(hi, o.full.right) > @max(lo, o.full.left),
            .none => false,
        };
        if (!overlap) continue;
        const touches = switch (edge) {
            .left => o.full.right >= m.full.left and o.full.left < m.full.left,
            .right => o.full.left <= m.full.right and o.full.right > m.full.right,
            .top => o.full.bottom >= m.full.top and o.full.top < m.full.top,
            .bottom => o.full.top <= m.full.bottom and o.full.bottom > m.full.bottom,
            .none => false,
        };
        if (touches) return true;
    }
    return false;
}

/// The edge the window may hide behind, or `.none`. Allowed edges are
/// outer edges of the desktop with no taskbar on them, and the window has
/// to be flush with that edge (as left by `snapMove`).
pub fn hideEdge(win: Rect, monitors: []const Monitor) Edge {
    const m = monitors[monitorFor(win, monitors)];
    const candidates = [_]Edge{ .left, .right, .top, .bottom };
    for (candidates) |e| {
        const flush, const free = switch (e) {
            .left => .{ win.left == m.work.left, m.work.left == m.full.left },
            .right => .{ win.right == m.work.right, m.work.right == m.full.right },
            .top => .{ win.top == m.work.top, m.work.top == m.full.top },
            .bottom => .{ win.bottom == m.work.bottom, m.work.bottom == m.full.bottom },
            .none => unreachable,
        };
        if (!flush or !free) continue;
        const lo, const hi = switch (e) {
            .left, .right => .{ win.top, win.bottom },
            else => .{ win.left, win.right },
        };
        if (sharedEdge(m, e, lo, hi, monitors)) continue;
        return e;
    }
    return .none;
}

/// The window's position while hidden: moved past `edge` so only
/// `visible` pixels remain on screen. `win` is the shown position.
pub fn hiddenRect(win: Rect, edge: Edge, visible: i32) Rect {
    return switch (edge) {
        .none => win,
        .left => win.moveTo(win.left - win.width() + visible, win.top),
        .right => win.moveTo(win.right - visible, win.top),
        .top => win.moveTo(win.left, win.top - win.height() + visible),
        .bottom => win.moveTo(win.left, win.bottom - visible),
    };
}

/// The small capsule a docked window shrinks into: `long` x `thick`
/// pixels across the edge, centred on the window, with only `visible`
/// pixels on screen (half a dot peeking out).
pub fn handleRect(win: Rect, edge: Edge, long: i32, thick: i32, visible: i32) Rect {
    const cy = win.top + @divFloor(win.height() - long, 2);
    const cx = win.left + @divFloor(win.width() - long, 2);
    const hide = thick - visible;
    return switch (edge) {
        .none => win,
        .left => .{ .left = win.left - hide, .top = cy, .right = win.left + visible, .bottom = cy + long },
        .right => .{ .left = win.right - visible, .top = cy, .right = win.right + hide, .bottom = cy + long },
        .top => .{ .left = cx, .top = win.top - hide, .right = cx + long, .bottom = win.top + visible },
        .bottom => .{ .left = cx, .top = win.bottom - visible, .right = cx + long, .bottom = win.bottom + hide },
    };
}

/// While dragging, a window pushed past an edge of `area` only goes a
/// little way past it and resists more the further it is pushed.
pub fn rubberBand(win: Rect, area: Rect, limit: f32, factor: f32) Rect {
    const band = struct {
        fn f(d: i32, l: f32, k: f32) i32 {
            return @intFromFloat(@round(motion.rubber(@floatFromInt(d), l, k)));
        }
    }.f;
    var x = win.left;
    var y = win.top;
    if (win.width() <= area.width()) {
        if (win.left < area.left) x = area.left - band(area.left - win.left, limit, factor);
        if (win.right > area.right) x = area.right - win.width() + band(win.right - area.right, limit, factor);
    }
    if (win.height() <= area.height()) {
        if (win.top < area.top) y = area.top - band(area.top - win.top, limit, factor);
        if (win.bottom > area.bottom) y = area.bottom - win.height() + band(win.bottom - area.bottom, limit, factor);
    }
    return win.moveTo(x, y);
}

pub fn toF(r: Rect) motion.FRect {
    return .{ .x = @floatFromInt(r.left), .y = @floatFromInt(r.top), .w = @floatFromInt(r.width()), .h = @floatFromInt(r.height()) };
}

pub fn fromF(r: motion.FRect) Rect {
    const l: i32 = @intFromFloat(@round(r.x));
    const t: i32 = @intFromFloat(@round(r.y));
    return .{ .left = l, .top = t, .right = l + @as(i32, @intFromFloat(@round(r.w))), .bottom = t + @as(i32, @intFromFloat(@round(r.h))) };
}

/// Puts a (possibly resized) window back against `edge` of the monitor it
/// is on, e.g. after a DPI change. Returns null if hiding is no longer
/// possible there (the monitor layout changed).
pub fn reattach(win: Rect, edge: Edge, monitors: []const Monitor) ?Rect {
    if (edge == .none) return null;
    const m = monitors[monitorFor(win, monitors)];
    var r = clampInto(win, m.work);
    r = switch (edge) {
        .left => r.moveTo(m.work.left, r.top),
        .right => r.moveTo(m.work.right - r.width(), r.top),
        .top => r.moveTo(r.left, m.work.top),
        .bottom => r.moveTo(r.left, m.work.bottom - r.height()),
        .none => unreachable,
    };
    return if (hideEdge(r, monitors) == edge) r else null;
}

/// Makes sure a restored position is on some screen; otherwise places the
/// window near the bottom-right of the first (primary) monitor.
pub fn ensureVisible(win: Rect, monitors: []const Monitor, margin: i32) Rect {
    for (monitors) |m| {
        // At least a 16x16 corner must be reachable to drag it back.
        if (win.intersectArea(m.work) >= 16 * 16) return clampInto(win, m.work);
    }
    const w = monitors[0].work;
    return win.moveTo(w.right - win.width() - margin, w.bottom - win.height() - margin);
}

/// Ease-out interpolation between two positions, `t` in [0, 1].
pub fn animate(from: Rect, to: Rect, t: f32) Rect {
    const k = 1 - std.math.pow(f32, 1 - std.math.clamp(t, 0, 1), 3);
    const lerp = struct {
        fn f(a: i32, b: i32, s: f32) i32 {
            return a + @as(i32, @intFromFloat(@round(@as(f32, @floatFromInt(b - a)) * s)));
        }
    }.f;
    return from.moveTo(lerp(from.left, to.left, k), lerp(from.top, to.top, k));
}

const testing = std.testing;

fn rect(l: i32, t: i32, rr: i32, b: i32) Rect {
    return .{ .left = l, .top = t, .right = rr, .bottom = b };
}

// One 1920x1080 screen, taskbar at the bottom (40 px).
const single = [_]Monitor{.{ .full = rect(0, 0, 1920, 1080), .work = rect(0, 0, 1920, 1040) }};
// Two screens side by side; the second one is to the right.
const dual = [_]Monitor{
    .{ .full = rect(0, 0, 1920, 1080), .work = rect(0, 0, 1920, 1040) },
    .{ .full = rect(1920, 0, 3840, 1080), .work = rect(1920, 0, 3840, 1080) },
};

test "snapping to nearby edges" {
    const win = rect(5, 300, 205, 360);
    try testing.expect(snapMove(win, &single, 12, false).eql(rect(0, 300, 200, 360)));
    const near_bottom_right = rect(1700, 975, 1910, 1035);
    try testing.expect(snapMove(near_bottom_right, &single, 12, false).eql(rect(1710, 980, 1920, 1040)));
    const far = rect(500, 500, 700, 560);
    try testing.expect(snapMove(far, &single, 12, false).eql(far));
}

test "keep inside clamps to the work area" {
    try testing.expect(snapMove(rect(-100, -50, 100, 10), &single, 12, true).eql(rect(0, 0, 200, 60)));
    try testing.expect(snapMove(rect(-100, -50, 100, 10), &single, 12, false).eql(rect(-100, -50, 100, 10)));
}

test "hide edge: outer edges only, not the taskbar side" {
    try testing.expectEqual(Edge.left, hideEdge(rect(0, 300, 200, 360), &single));
    try testing.expectEqual(Edge.right, hideEdge(rect(1720, 300, 1920, 360), &single));
    try testing.expectEqual(Edge.top, hideEdge(rect(800, 0, 1000, 60), &single));
    // Bottom of the work area is the taskbar: no hiding there.
    try testing.expectEqual(Edge.none, hideEdge(rect(800, 980, 1000, 1040), &single));
    // Not flush.
    try testing.expectEqual(Edge.none, hideEdge(rect(10, 300, 210, 360), &single));
}

test "no hiding into the neighbouring screen" {
    // Flush with the right edge of the left screen, which touches screen 2.
    try testing.expectEqual(Edge.none, hideEdge(rect(1720, 300, 1920, 360), &dual));
    // The outer right edge of the right screen is fine.
    try testing.expectEqual(Edge.right, hideEdge(rect(3640, 300, 3840, 360), &dual));
    // The left screen's top edge is still outer.
    try testing.expectEqual(Edge.top, hideEdge(rect(1500, 0, 1700, 60), &dual));
}

test "shared edge only counts where the screens overlap" {
    // A smaller second screen that only covers y in [0, 600).
    const offset = [_]Monitor{
        .{ .full = rect(0, 0, 1920, 1080), .work = rect(0, 0, 1920, 1080) },
        .{ .full = rect(1920, 0, 2720, 600), .work = rect(1920, 0, 2720, 600) },
    };
    try testing.expectEqual(Edge.none, hideEdge(rect(1720, 100, 1920, 160), &offset));
    try testing.expectEqual(Edge.right, hideEdge(rect(1720, 800, 1920, 860), &offset));
}

test "hidden rect leaves a strip" {
    const win = rect(0, 300, 200, 360);
    try testing.expect(hiddenRect(win, .left, 4).eql(rect(-196, 300, 4, 360)));
    const rw = rect(1720, 300, 1920, 360);
    try testing.expect(hiddenRect(rw, .right, 4).eql(rect(1916, 300, 2116, 360)));
    const tw = rect(800, 0, 1000, 60);
    try testing.expect(hiddenRect(tw, .top, 4).eql(rect(800, -56, 1000, 4)));
}

test "reattach after a DPI change resizes the window" {
    // Window grew from 200 to 300 wide on the right edge.
    const grown = rect(1720, 300, 2020, 390);
    try testing.expect(reattach(grown, .right, &single).?.eql(rect(1620, 300, 1920, 390)));
    // The right edge is now shared: hiding is no longer allowed.
    try testing.expectEqual(@as(?Rect, null), reattach(rect(1720, 300, 1920, 360), .right, &dual));
}

test "restored positions off every screen are brought back" {
    const lost = rect(5000, 5000, 5200, 5060);
    try testing.expect(ensureVisible(lost, &single, 10).eql(rect(1710, 970, 1910, 1030)));
    const ok = rect(100, 100, 300, 160);
    try testing.expect(ensureVisible(ok, &single, 10).eql(ok));
}

test "monitor choice falls back to the nearest screen" {
    try testing.expectEqual(@as(usize, 1), monitorFor(rect(4000, 100, 4100, 160), &dual));
    try testing.expectEqual(@as(usize, 0), monitorFor(rect(-500, 100, -400, 160), &dual));
}

test "animation ends at the target" {
    const a = rect(0, 0, 100, 50);
    const b = a.moveTo(-96, 0);
    try testing.expect(animate(a, b, 0).eql(a));
    try testing.expect(animate(a, b, 1).eql(b));
    const mid = animate(a, b, 0.5);
    try testing.expect(mid.left < 0 and mid.left > -96);
}

test "handle peeks out half way, centred on the window" {
    const win = rect(0, 300, 152, 360);
    try testing.expect(handleRect(win, .left, 36, 14, 7).eql(rect(-7, 312, 7, 348)));
    const rw = rect(1768, 300, 1920, 360);
    try testing.expect(handleRect(rw, .right, 36, 14, 7).eql(rect(1913, 312, 1927, 348)));
    const tw = rect(800, 0, 952, 60);
    try testing.expect(handleRect(tw, .top, 36, 14, 7).eql(rect(858, -7, 894, 7)));
}

test "rubber band past the work area" {
    const area = rect(0, 0, 1920, 1040);
    const pushed = rubberBand(rect(-100, 300, 52, 360), area, 24, 0.35);
    try testing.expect(pushed.left < 0 and pushed.left > -24);
    try testing.expect(rubberBand(rect(10, 10, 60, 60), area, 24, 0.35).eql(rect(10, 10, 60, 60)));
    const low = rubberBand(rect(100, 1030, 200, 1090), area, 24, 0.35);
    try testing.expect(low.bottom > 1040 and low.bottom < 1064);
    try testing.expect(fromF(toF(low)).eql(low));
}
