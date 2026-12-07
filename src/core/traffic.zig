//! Network rate measurement.
//!
//! The old C++ code produced wrong numbers for four reasons, each of which
//! is handled here:
//!
//! 1. It read 32-bit octet counters (`GetIfTable`), which wrap every 4 GiB.
//!    Samples are now 64-bit (`GetIfTable2`).
//! 2. The same adapter appears several times in the interface table (the
//!    NIC itself plus WFP / QoS / native Wi-Fi filter layers, all with the
//!    same counters). "All connections" summed them, multiplying the rate.
//!    `Sample.kind` lets the caller mark filter / virtual rows, and the
//!    automatic selection only counts physical adapters.
//! 3. Counters were summed before being compared with the previous sum, so a
//!    single adapter resetting (driver restart, resume from sleep) threw
//!    away the sample for every adapter. Deltas are now taken per adapter.
//! 4. Elapsed time came from the wall clock, which jumps when the clock is
//!    corrected. The caller passes a monotonic timestamp instead.

const std = @import("std");

pub const Kind = enum {
    /// A real network adapter (Ethernet, Wi-Fi, mobile broadband).
    physical,
    /// Software adapters: VPN tunnels, Hyper-V switches, TAP devices...
    virtual,
    /// Filter-driver layers stacked on top of an adapter. They mirror its
    /// counters and must never be added to anything.
    filter,
    loopback,
};

/// One interface's cumulative counters at one point in time.
pub const Sample = struct {
    /// Stable identifier of the interface (the Windows LUID).
    id: u64,
    rx_bytes: u64,
    tx_bytes: u64,
    kind: Kind,
    up: bool = true,
};

/// Which interfaces the rate is computed over.
pub const Selection = union(enum) {
    /// Every connected physical adapter. Traffic through a VPN is counted
    /// once, on the adapter that carries it.
    auto,
    /// Exactly one interface.
    one: u64,

    pub fn includes(sel: Selection, s: Sample) bool {
        return switch (sel) {
            .auto => s.kind == .physical,
            .one => |id| s.id == id,
        };
    }
};

pub const Reading = struct {
    /// Bytes per second over the last interval.
    rx_rate: u64 = 0,
    tx_rate: u64 = 0,
    /// Bytes transferred during the interval (for daily totals).
    rx_bytes: u64 = 0,
    tx_bytes: u64 = 0,
    /// Length of the interval in nanoseconds; 0 when there was no previous
    /// sample to compare against.
    elapsed_ns: u64 = 0,
};

const Prev = struct { rx: u64, tx: u64 };

/// Keeps the previous counters of every interface between calls.
pub const Meter = struct {
    prev: std.AutoHashMapUnmanaged(u64, Prev) = .empty,
    /// Scratch map reused on every update so steady-state sampling does not
    /// allocate.
    next: std.AutoHashMapUnmanaged(u64, Prev) = .empty,
    last_ns: ?u64 = null,

    pub fn deinit(m: *Meter, gpa: std.mem.Allocator) void {
        m.prev.deinit(gpa);
        m.next.deinit(gpa);
        m.* = undefined;
    }

    /// Forget everything, e.g. after the machine resumed from sleep.
    pub fn reset(m: *Meter) void {
        m.prev.clearRetainingCapacity();
        m.last_ns = null;
    }

    /// Feeds the counters read at `now_ns` (monotonic clock) and returns
    /// the rate since the previous call.
    pub fn update(
        m: *Meter,
        gpa: std.mem.Allocator,
        now_ns: u64,
        samples: []const Sample,
        sel: Selection,
    ) error{OutOfMemory}!Reading {
        m.next.clearRetainingCapacity();
        try m.next.ensureTotalCapacity(gpa, @intCast(samples.len));

        var reading: Reading = .{};
        for (samples) |s| {
            // Duplicated rows for the same LUID are ignored.
            const gop = m.next.getOrPutAssumeCapacity(s.id);
            if (gop.found_existing) continue;
            gop.value_ptr.* = .{ .rx = s.rx_bytes, .tx = s.tx_bytes };

            if (!sel.includes(s)) continue;
            const old = m.prev.get(s.id) orelse continue; // new interface
            reading.rx_bytes += delta(old.rx, s.rx_bytes);
            reading.tx_bytes += delta(old.tx, s.tx_bytes);
        }

        // Interfaces that vanished are dropped; when they come back their
        // counters start a fresh baseline instead of producing a spike.
        std.mem.swap(std.AutoHashMapUnmanaged(u64, Prev), &m.prev, &m.next);

        const last = m.last_ns;
        m.last_ns = now_ns;
        const prev_ns = last orelse return .{};
        // The counters have already moved on to this sample, so the bytes
        // must be reported even when no time passed (or the clock stepped
        // back); otherwise they would be missing from the day's total.
        if (now_ns <= prev_ns) return .{ .rx_bytes = reading.rx_bytes, .tx_bytes = reading.tx_bytes };

        reading.elapsed_ns = now_ns - prev_ns;
        reading.rx_rate = perSecond(reading.rx_bytes, reading.elapsed_ns);
        reading.tx_rate = perSecond(reading.tx_bytes, reading.elapsed_ns);
        return reading;
    }
};

/// A counter that went backwards was reset (the adapter restarted); the
/// traffic since the reset is unknown, so it counts as nothing rather than
/// as an absurd wrap-around value.
fn delta(old: u64, new: u64) u64 {
    return if (new >= old) new - old else 0;
}

fn perSecond(bytes: u64, elapsed_ns: u64) u64 {
    const r = @as(u128, bytes) * std.time.ns_per_s / elapsed_ns;
    return std.math.cast(u64, r) orelse std.math.maxInt(u64);
}

/// Smooths a displayed rate so a single timer hiccup does not make the
/// number jump. `alpha` is the weight of the newest value (1 = no
/// smoothing).
pub fn smooth(previous: u64, current: u64, alpha: f32) u64 {
    const a = std.math.clamp(alpha, 0, 1);
    const p: f64 = @floatFromInt(previous);
    const c: f64 = @floatFromInt(current);
    return @intFromFloat(@round(p + (c - p) * a));
}

const testing = std.testing;
const s_per = std.time.ns_per_s;

test "first sample has no rate, second one does" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    const a = [_]Sample{.{ .id = 1, .rx_bytes = 1000, .tx_bytes = 500, .kind = .physical }};
    try testing.expectEqual(@as(u64, 0), (try m.update(testing.allocator, 1 * s_per, &a, .auto)).rx_rate);

    const b = [_]Sample{.{ .id = 1, .rx_bytes = 3000, .tx_bytes = 1500, .kind = .physical }};
    const r = try m.update(testing.allocator, 2 * s_per, &b, .auto);
    try testing.expectEqual(@as(u64, 2000), r.rx_rate);
    try testing.expectEqual(@as(u64, 1000), r.tx_rate);
    try testing.expectEqual(@as(u64, 2000), r.rx_bytes);
}

test "rate uses the real elapsed time, not the timer period" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    _ = try m.update(testing.allocator, 0 + 1, &.{.{ .id = 7, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical }}, .auto);
    // The timer fired late: 1.5 s instead of 1 s.
    const r = try m.update(testing.allocator, 1 + s_per * 3 / 2, &.{.{ .id = 7, .rx_bytes = 3_000_000, .tx_bytes = 0, .kind = .physical }}, .auto);
    try testing.expectEqual(@as(u64, 2_000_000), r.rx_rate);
}

test "filter layers mirroring an adapter are not double counted" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    const before = [_]Sample{
        .{ .id = 1, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical },
        .{ .id = 2, .rx_bytes = 0, .tx_bytes = 0, .kind = .filter },
        .{ .id = 3, .rx_bytes = 0, .tx_bytes = 0, .kind = .filter },
        .{ .id = 4, .rx_bytes = 0, .tx_bytes = 0, .kind = .virtual },
    };
    const after = [_]Sample{
        .{ .id = 1, .rx_bytes = 100, .tx_bytes = 10, .kind = .physical },
        .{ .id = 2, .rx_bytes = 100, .tx_bytes = 10, .kind = .filter },
        .{ .id = 3, .rx_bytes = 100, .tx_bytes = 10, .kind = .filter },
        .{ .id = 4, .rx_bytes = 90, .tx_bytes = 9, .kind = .virtual }, // VPN tunnel inside adapter 1
    };
    _ = try m.update(testing.allocator, 1, &before, .auto);
    const r = try m.update(testing.allocator, 1 + s_per, &after, .auto);
    try testing.expectEqual(@as(u64, 100), r.rx_rate);
    try testing.expectEqual(@as(u64, 10), r.tx_rate);
}

test "one adapter resetting does not zero the others" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    _ = try m.update(testing.allocator, 1, &.{
        .{ .id = 1, .rx_bytes = 5_000, .tx_bytes = 0, .kind = .physical },
        .{ .id = 2, .rx_bytes = 9_000_000, .tx_bytes = 0, .kind = .physical },
    }, .auto);
    const r = try m.update(testing.allocator, 1 + s_per, &.{
        .{ .id = 1, .rx_bytes = 6_000, .tx_bytes = 0, .kind = .physical },
        .{ .id = 2, .rx_bytes = 10, .tx_bytes = 0, .kind = .physical }, // driver restarted
    }, .auto);
    try testing.expectEqual(@as(u64, 1_000), r.rx_rate);
}

test "64-bit counters past 4 GiB keep working" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    const four_gib: u64 = 1 << 32;
    _ = try m.update(testing.allocator, 1, &.{.{ .id = 1, .rx_bytes = four_gib - 100, .tx_bytes = 0, .kind = .physical }}, .auto);
    const r = try m.update(testing.allocator, 1 + s_per, &.{.{ .id = 1, .rx_bytes = four_gib + 900, .tx_bytes = 0, .kind = .physical }}, .auto);
    try testing.expectEqual(@as(u64, 1000), r.rx_rate);
}

test "selecting one interface, including a virtual one" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    _ = try m.update(testing.allocator, 1, &.{
        .{ .id = 1, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical },
        .{ .id = 4, .rx_bytes = 0, .tx_bytes = 0, .kind = .virtual },
    }, .{ .one = 4 });
    const r = try m.update(testing.allocator, 1 + s_per, &.{
        .{ .id = 1, .rx_bytes = 500, .tx_bytes = 0, .kind = .physical },
        .{ .id = 4, .rx_bytes = 70, .tx_bytes = 0, .kind = .virtual },
    }, .{ .one = 4 });
    try testing.expectEqual(@as(u64, 70), r.rx_rate);
}

test "an interface that disappears and returns starts a new baseline" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    _ = try m.update(testing.allocator, 1, &.{.{ .id = 1, .rx_bytes = 100, .tx_bytes = 0, .kind = .physical }}, .auto);
    _ = try m.update(testing.allocator, 1 + s_per, &.{}, .auto);
    const r = try m.update(testing.allocator, 1 + 2 * s_per, &.{.{ .id = 1, .rx_bytes = 1_000_000, .tx_bytes = 0, .kind = .physical }}, .auto);
    try testing.expectEqual(@as(u64, 0), r.rx_rate);
}

test "clock not advancing yields no rate but keeps the bytes" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    const a = [_]Sample{.{ .id = 1, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical }};
    const b = [_]Sample{.{ .id = 1, .rx_bytes = 700, .tx_bytes = 300, .kind = .physical }};
    const c = [_]Sample{.{ .id = 1, .rx_bytes = 1700, .tx_bytes = 800, .kind = .physical }};
    _ = try m.update(testing.allocator, 5, &a, .auto);
    const r = try m.update(testing.allocator, 5, &b, .auto);
    try testing.expectEqual(@as(u64, 0), r.elapsed_ns);
    try testing.expectEqual(@as(u64, 0), r.rx_rate);
    try testing.expectEqual(@as(u64, 700), r.rx_bytes);
    try testing.expectEqual(@as(u64, 300), r.tx_bytes);
    // The next sample counts only what came after, so nothing is lost or
    // counted twice.
    const r2 = try m.update(testing.allocator, 5 + s_per, &c, .auto);
    try testing.expectEqual(@as(u64, 1000), r2.rx_bytes);
    try testing.expectEqual(@as(u64, 1000), r2.rx_rate);
    try testing.expectEqual(@as(u64, 500), r2.tx_bytes);
}

test "smoothing" {
    try testing.expectEqual(@as(u64, 150), smooth(100, 200, 0.5));
    try testing.expectEqual(@as(u64, 200), smooth(100, 200, 1));
}

test "steady state does not allocate" {
    var m: Meter = .{};
    defer m.deinit(testing.allocator);
    const a = [_]Sample{
        .{ .id = 1, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical },
        .{ .id = 2, .rx_bytes = 0, .tx_bytes = 0, .kind = .filter },
    };
    _ = try m.update(testing.allocator, 1, &a, .auto);
    _ = try m.update(testing.allocator, 2, &a, .auto);
    // After warm-up, a failing allocator must be enough.
    _ = try m.update(testing.failing_allocator, 3, &a, .auto);
}
