//! Platform-independent application state: everything the windows show
//! is computed here from raw samples, so it can be tested on any OS and
//! shared by several views (the floating window today, a taskbar window or
//! a history view later).

const std = @import("std");
const traffic = @import("traffic.zig");
const cpu = @import("cpu.zig");
const history = @import("history.zig");
const Ring = @import("ring.zig").Ring;
const Settings = @import("settings.zig").Settings;

pub const graph_points = 60;

/// Interface sample plus its human-readable description, used to resolve
/// the configured connection name.
pub const Interface = struct {
    sample: traffic.Sample,
    /// Adapter description (e.g. "Intel(R) Wi-Fi 6 AX201"), UTF-8.
    description: []const u8,
    /// Connection name (e.g. "WLAN"), UTF-8.
    alias: []const u8,
    link_speed_bps: u64 = 0,
};

pub const Input = struct {
    now_ns: u64,
    date: history.Date,
    interfaces: []const Interface,
    cpu_times: ?cpu.Times = null,
    memory: ?cpu.Memory = null,
};

pub const Model = struct {
    meter: traffic.Meter = .{},
    cpu_meter: cpu.CpuMeter = .{},
    history: history.History = .{},
    samples: std.ArrayList(traffic.Sample) = .empty,

    rx_rate: u64 = 0,
    tx_rate: u64 = 0,
    cpu_percent: ?f32 = null,
    memory: ?cpu.Memory = null,
    rx_graph: Ring(u64, graph_points) = .{},
    tx_graph: Ring(u64, graph_points) = .{},
    today: ?history.Date = null,
    /// The configured connection was not found; automatic selection is used
    /// until it shows up again.
    selection_missing: bool = false,
    selection: traffic.Selection = .auto,

    pub fn deinit(m: *Model, gpa: std.mem.Allocator) void {
        m.meter.deinit(gpa);
        m.history.deinit(gpa);
        m.samples.deinit(gpa);
        m.* = undefined;
    }

    /// Finds the configured connection among `ifaces`.
    pub fn resolve(settings: *const Settings, ifaces: []const Interface) struct { traffic.Selection, bool } {
        if (settings.auto_select) return .{ .auto, false };
        const name = settings.connection_name.slice();
        // Filter layers (WFP, QoS, ...) repeat their adapter's name with a
        // suffix or even verbatim, and loopback has no real traffic; neither
        // is offered in the menu, so a saved name never resolves to one.
        for (ifaces) |i| {
            if (!selectable(i)) continue;
            if (std.mem.eql(u8, i.description, name) or std.mem.eql(u8, i.alias, name))
                return .{ .{ .one = i.sample.id }, false };
        }
        for (ifaces) |i| {
            if (!selectable(i)) continue;
            if (std.ascii.eqlIgnoreCase(i.description, name) or std.ascii.eqlIgnoreCase(i.alias, name))
                return .{ .{ .one = i.sample.id }, false };
        }
        return .{ .auto, true };
    }

    /// Interfaces a user can pick as their connection.
    pub fn selectable(i: Interface) bool {
        return i.sample.kind == .physical or i.sample.kind == .virtual;
    }

    pub fn tick(m: *Model, gpa: std.mem.Allocator, settings: *const Settings, in: Input) error{OutOfMemory}!void {
        m.samples.clearRetainingCapacity();
        try m.samples.ensureTotalCapacity(gpa, in.interfaces.len);
        for (in.interfaces) |i| m.samples.appendAssumeCapacity(i.sample);

        const sel, const missing = resolve(settings, in.interfaces);
        if (!std.meta.eql(sel, m.selection)) {
            // A different set of interfaces: the previous counters do not
            // describe it, so start over rather than report a bogus delta.
            m.meter.reset();
            m.selection = sel;
        }
        m.selection_missing = missing;

        const r = try m.meter.update(gpa, in.now_ns, m.samples.items, sel);
        m.today = in.date;
        try m.history.add(gpa, in.date, r.tx_bytes, r.rx_bytes);
        if (r.elapsed_ns > 0) {
            m.rx_rate = r.rx_rate;
            m.tx_rate = r.tx_rate;
            m.rx_graph.push(r.rx_rate);
            m.tx_graph.push(r.tx_rate);
        }

        if (in.cpu_times) |t| {
            if (m.cpu_meter.update(t)) |p| m.cpu_percent = p;
        }
        if (in.memory) |mem| m.memory = mem;
    }

    pub fn todayTotals(m: *const Model) history.Totals {
        const d = m.today orelse return .{};
        return m.history.sum(d, d);
    }

    pub fn monthTotals(m: *const Model) history.Totals {
        const d = m.today orelse return .{};
        return m.history.month(d);
    }

    /// Largest value in either graph, for scaling.
    pub fn graphMax(m: *const Model) u64 {
        return @max(m.rx_graph.max() orelse 0, m.tx_graph.max() orelse 0);
    }
};

const testing = std.testing;
const day: history.Date = .{ .year = 2026, .month = 12, .day = 3 };

fn iface(id: u64, rx: u64, tx: u64, kind: traffic.Kind, desc: []const u8) Interface {
    return .{ .sample = .{ .id = id, .rx_bytes = rx, .tx_bytes = tx, .kind = kind }, .description = desc, .alias = "" };
}

test "tick computes rates, graph and today's traffic" {
    var m: Model = .{};
    defer m.deinit(testing.allocator);
    const s: Settings = .{};
    try m.tick(testing.allocator, &s, .{ .now_ns = 1, .date = day, .interfaces = &.{iface(1, 0, 0, .physical, "eth")} });
    try testing.expectEqual(@as(usize, 0), m.rx_graph.len);
    try m.tick(testing.allocator, &s, .{
        .now_ns = 1 + std.time.ns_per_s,
        .date = day,
        .interfaces = &.{ iface(1, 4096, 2048, .physical, "eth"), iface(2, 4096, 2048, .filter, "eth-WFP") },
        .cpu_times = .{ .idle = 0, .kernel = 0, .user = 0 },
        .memory = .{ .total = 100, .available = 40 },
    });
    try testing.expectEqual(@as(u64, 4096), m.rx_rate);
    try testing.expectEqual(@as(u64, 2048), m.tx_rate);
    try testing.expectEqual(@as(usize, 1), m.rx_graph.len);
    const t = m.todayTotals();
    try testing.expectEqual(@as(u64, 4096), t.down_bytes);
    try testing.expectEqual(@as(u64, 2048), t.up_bytes);
    try testing.expectApproxEqAbs(@as(f32, 60), m.memory.?.percent(), 0.01);
}

test "a named connection is selected by description or alias" {
    var s: Settings = .{};
    s.auto_select = false;
    s.connection_name = .init("wlan");
    const ifaces = [_]Interface{
        iface(1, 0, 0, .physical, "Ethernet"),
        .{ .sample = .{ .id = 2, .rx_bytes = 0, .tx_bytes = 0, .kind = .physical }, .description = "Wi-Fi 6", .alias = "WLAN" },
    };
    const sel, const missing = Model.resolve(&s, &ifaces);
    try testing.expectEqual(traffic.Selection{ .one = 2 }, sel);
    try testing.expect(!missing);

    s.connection_name = .init("gone");
    const sel2, const missing2 = Model.resolve(&s, &ifaces);
    try testing.expectEqual(traffic.Selection.auto, sel2);
    try testing.expect(missing2);
}

test "a saved name never resolves to a filter layer or loopback" {
    var s: Settings = .{};
    s.auto_select = false;
    s.connection_name = .init("Intel(R) Ethernet");
    const ifaces = [_]Interface{
        iface(9, 0, 0, .loopback, "Intel(R) Ethernet"),
        iface(7, 0, 0, .filter, "Intel(R) Ethernet"),
        iface(8, 0, 0, .filter, "intel(r) ethernet"),
        iface(3, 0, 0, .physical, "Intel(R) Ethernet"),
    };
    const sel, const missing = Model.resolve(&s, &ifaces);
    try testing.expectEqual(traffic.Selection{ .one = 3 }, sel);
    try testing.expect(!missing);

    // With only the filter layer left, the name counts as missing.
    const sel2, const missing2 = Model.resolve(&s, ifaces[0..3]);
    try testing.expectEqual(traffic.Selection.auto, sel2);
    try testing.expect(missing2);
}

test "changing the selection does not produce a spike" {
    var m: Model = .{};
    defer m.deinit(testing.allocator);
    var s: Settings = .{};
    const ns = std.time.ns_per_s;
    try m.tick(testing.allocator, &s, .{ .now_ns = 1, .date = day, .interfaces = &.{ iface(1, 0, 0, .physical, "a"), iface(2, 0, 0, .virtual, "vpn") } });
    try m.tick(testing.allocator, &s, .{ .now_ns = 1 + ns, .date = day, .interfaces = &.{ iface(1, 10, 0, .physical, "a"), iface(2, 1_000_000, 0, .virtual, "vpn") } });
    try testing.expectEqual(@as(u64, 10), m.rx_rate);
    s.auto_select = false;
    s.connection_name = .init("vpn");
    try m.tick(testing.allocator, &s, .{ .now_ns = 1 + 2 * ns, .date = day, .interfaces = &.{ iface(1, 20, 0, .physical, "a"), iface(2, 2_000_000, 0, .virtual, "vpn") } });
    // No reading on the switch itself; the next one is for the VPN only.
    try m.tick(testing.allocator, &s, .{ .now_ns = 1 + 3 * ns, .date = day, .interfaces = &.{ iface(1, 30, 0, .physical, "a"), iface(2, 2_000_500, 0, .virtual, "vpn") } });
    try testing.expectEqual(@as(u64, 500), m.rx_rate);
}

test "model has no leaks under allocation failure" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn f(a: std.mem.Allocator) !void {
            var m: Model = .{};
            defer m.deinit(a);
            const s: Settings = .{};
            const ifs = [_]Interface{ iface(1, 0, 0, .physical, "a"), iface(2, 0, 0, .filter, "b") };
            try m.tick(a, &s, .{ .now_ns = 1, .date = day, .interfaces = &ifs });
            const ifs2 = [_]Interface{ iface(1, 5000, 5000, .physical, "a"), iface(2, 0, 0, .filter, "b") };
            try m.tick(a, &s, .{ .now_ns = 2, .date = day, .interfaces = &ifs2 });
        }
    }.f, .{});
}
