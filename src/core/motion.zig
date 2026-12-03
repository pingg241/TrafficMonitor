//! Motion curves for the floating window: springy easing, the rubber band
//! felt when dragging past a screen edge, and a bounce that never leaves
//! the screen. Everything is a pure function of elapsed time, so a late
//! timer tick (Windows timers run at about 15.6 ms) only skips a frame and
//! never slows the animation down.

const std = @import("std");

/// A rectangle in physical pixels with fractional positions, so motion is
/// drawn with sub-pixel anti-aliasing instead of jumping whole pixels.
pub const FRect = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn right(r: FRect) f32 {
        return r.x + r.w;
    }
    pub fn bottom(r: FRect) f32 {
        return r.y + r.h;
    }
    pub fn lerp(a: FRect, b: FRect, k: f32) FRect {
        return .{ .x = mix(a.x, b.x, k), .y = mix(a.y, b.y, k), .w = mix(a.w, b.w, k), .h = mix(a.h, b.h, k) };
    }
    /// Grows by `f` around the point at fractions (`ax`, `ay`) of the size.
    pub fn scaled(r: FRect, f: f32, ax: f32, ay: f32) FRect {
        const nw = r.w * f;
        const nh = r.h * f;
        return .{ .x = r.x - (nw - r.w) * ax, .y = r.y - (nh - r.h) * ay, .w = nw, .h = nh };
    }
};

pub fn mix(a: f32, b: f32, k: f32) f32 {
    return a + (b - a) * k;
}

/// 0..1 → 0..1 with gentle ends (smoothstep), for fades.
pub fn smooth(x: f32) f32 {
    const t = std.math.clamp(x, 0, 1);
    return t * t * (3 - 2 * t);
}

/// A fade that runs while `t` goes from `from` to `to`.
pub fn window(t: f32, from: f32, to: f32) f32 {
    if (to <= from) return if (t >= to) 1 else 0;
    return smooth((t - from) / (to - from));
}

/// Ease-out that passes the end by `overshoot` (a fraction of the
/// distance, 0 for none) and settles back, like a stiff spring:
/// f(t) = 1 + (s+1)(t-1)^3 + s(t-1)^2. Exactly 0 at t=0 and 1 at t=1.
pub fn spring(t: f32, overshoot: f32) f32 {
    const u = std.math.clamp(t, 0, 1) - 1;
    const s = backParam(overshoot);
    return 1 + (s + 1) * u * u * u + s * u * u;
}

/// The `s` of `spring` that peaks at 1 + `overshoot`. The peak is at
/// u = -2s/(3(s+1)) and is 4s^3 / (27(s+1)^2) above 1, which grows with
/// s, so a bisection finds it.
pub fn backParam(overshoot: f32) f32 {
    if (overshoot <= 0) return 0;
    var lo: f32 = 0;
    var hi: f32 = 20;
    for (0..40) |_| {
        const s = (lo + hi) / 2;
        if (peak(s) < overshoot) lo = s else hi = s;
    }
    return (lo + hi) / 2;
}

fn peak(s: f32) f32 {
    return 4 * s * s * s / (27 * (s + 1) * (s + 1));
}

/// How far a window dragged `d` pixels past an edge appears to go: it
/// follows at `factor` at first and never gets further than `limit`.
pub fn rubber(d: f32, limit: f32, factor: f32) f32 {
    if (d <= 0 or limit <= 0) return 0;
    return limit * (1 - 1 / (d * factor / limit + 1));
}

/// Keeps a moving rectangle inside `area` by mirroring whatever passes an
/// edge back inside, so a spring that overshoots towards a screen edge
/// bounces off it instead of poking out. Only used when the target itself
/// is inside `area`.
pub fn reflectInto(r: FRect, area: FRect) FRect {
    var o = r;
    if (o.w <= area.w) {
        if (o.x < area.x) o.x = area.x + (area.x - o.x);
        if (o.right() > area.right()) o.x = area.right() - o.w - (o.right() - area.right());
        o.x = std.math.clamp(o.x, area.x, area.right() - o.w);
    }
    if (o.h <= area.h) {
        if (o.y < area.y) o.y = area.y + (area.y - o.y);
        if (o.bottom() > area.bottom()) o.y = area.bottom() - o.h - (o.bottom() - area.bottom());
        o.y = std.math.clamp(o.y, area.y, area.bottom() - o.h);
    }
    return o;
}

const testing = std.testing;

test "spring ends exactly and overshoots by the asked amount" {
    for ([_]f32{ 0, 0.03, 0.06, 0.1 }) |o| {
        try testing.expectEqual(@as(f32, 0), spring(0, o));
        try testing.expectApproxEqAbs(@as(f32, 1), spring(1, o), 1e-6);
        var top: f32 = 0;
        var i: usize = 0;
        while (i <= 1000) : (i += 1) top = @max(top, spring(@as(f32, @floatFromInt(i)) / 1000, o));
        try testing.expectApproxEqAbs(1 + o, top, 0.002);
    }
    // Past the ends it holds still.
    try testing.expectEqual(spring(1, 0.06), spring(3, 0.06));
    try testing.expectEqual(@as(f32, 0), spring(-1, 0.06));
    // The classic easeOutBack constant gives 10 %.
    try testing.expectApproxEqAbs(@as(f32, 1.70158), backParam(0.1), 0.001);
}

test "fades" {
    try testing.expectEqual(@as(f32, 0), window(0.1, 0.2, 0.5));
    try testing.expectEqual(@as(f32, 1), window(0.6, 0.2, 0.5));
    try testing.expectApproxEqAbs(@as(f32, 0.5), window(0.35, 0.2, 0.5), 1e-6);
    try testing.expectEqual(@as(f32, 1), window(0.5, 0.5, 0.5));
}

test "rubber band follows slowly and stops at the limit" {
    try testing.expectEqual(@as(f32, 0), rubber(-5, 24, 0.35));
    const near = rubber(2, 24, 0.35);
    try testing.expect(near > 0.6 and near < 0.7); // about 0.35 of 2
    try testing.expect(rubber(100, 24, 0.35) < rubber(1000, 24, 0.35));
    try testing.expect(rubber(1e6, 24, 0.35) < 24);
}

test "a bounce towards an edge comes back inside" {
    const area: FRect = .{ .x = 0, .y = 0, .w = 1920, .h = 1040 };
    const past: FRect = .{ .x = -6, .y = 300, .w = 152, .h = 60 };
    const back = reflectInto(past, area);
    try testing.expectEqual(@as(f32, 6), back.x);
    const right: FRect = .{ .x = 1920 - 150, .y = 1000, .w = 152, .h = 60 };
    const r2 = reflectInto(right, area);
    try testing.expectEqual(@as(f32, 1920 - 154), r2.x);
    try testing.expectEqual(@as(f32, 1040 - 80), r2.y);
    const inside: FRect = .{ .x = 10, .y = 10, .w = 10, .h = 10 };
    try testing.expectEqual(inside, reflectInto(inside, area));
}

test "rect helpers" {
    const a: FRect = .{ .x = 0, .y = 0, .w = 100, .h = 50 };
    const b: FRect = .{ .x = -7, .y = 7, .w = 14, .h = 36 };
    try testing.expectEqual(b, FRect.lerp(a, b, 1));
    const s = b.scaled(1.15, 1, 0.5);
    try testing.expectApproxEqAbs(b.right(), s.right(), 1e-4);
    try testing.expectApproxEqAbs(b.y + b.h / 2, s.y + s.h / 2, 1e-4);
}
