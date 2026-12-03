//! CPU and memory usage from raw system counters.

const std = @import("std");

/// The three totals returned by `GetSystemTimes`, in 100 ns units. As on
/// Windows, `kernel` includes `idle`.
pub const Times = struct {
    idle: u64,
    kernel: u64,
    user: u64,
};

pub const CpuMeter = struct {
    prev: ?Times = null,

    /// Returns usage in percent since the previous call, or null on the
    /// first call (or if the counters went backwards).
    pub fn update(m: *CpuMeter, t: Times) ?f32 {
        const p = m.prev;
        m.prev = t;
        const old = p orelse return null;
        if (t.idle < old.idle or t.kernel < old.kernel or t.user < old.user) return null;
        const idle = t.idle - old.idle;
        const total = (t.kernel - old.kernel) + (t.user - old.user);
        if (total == 0) return null;
        const busy = total -| idle;
        const pct = @as(f64, @floatFromInt(busy)) * 100 / @as(f64, @floatFromInt(total));
        return @floatCast(std.math.clamp(pct, 0, 100));
    }
};

pub const Memory = struct {
    total: u64,
    available: u64,

    pub fn used(m: Memory) u64 {
        return m.total -| m.available;
    }

    pub fn percent(m: Memory) f32 {
        if (m.total == 0) return 0;
        return @floatCast(@as(f64, @floatFromInt(m.used())) * 100 / @as(f64, @floatFromInt(m.total)));
    }
};

const testing = std.testing;

test "cpu usage from deltas" {
    var m: CpuMeter = .{};
    try testing.expectEqual(@as(?f32, null), m.update(.{ .idle = 100, .kernel = 200, .user = 100 }));
    // 100 units passed, 25 of them idle.
    const u = m.update(.{ .idle = 125, .kernel = 260, .user = 140 }).?;
    try testing.expectApproxEqAbs(@as(f32, 75), u, 0.01);
}

test "cpu counters going backwards are ignored" {
    var m: CpuMeter = .{};
    _ = m.update(.{ .idle = 100, .kernel = 200, .user = 100 });
    try testing.expectEqual(@as(?f32, null), m.update(.{ .idle = 1, .kernel = 2, .user = 1 }));
    // ...and the next reading works again.
    try testing.expect(m.update(.{ .idle = 2, .kernel = 4, .user = 2 }) != null);
}

test "memory percent" {
    const m: Memory = .{ .total = 16, .available = 4 };
    try testing.expectEqual(@as(u64, 12), m.used());
    try testing.expectApproxEqAbs(@as(f32, 75), m.percent(), 0.001);
    try testing.expectEqual(@as(f32, 0), (Memory{ .total = 0, .available = 0 }).percent());
}
