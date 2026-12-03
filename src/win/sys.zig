//! Reading system counters on Windows.

const std = @import("std");
const w = @import("w32.zig");
const core = @import("core");
const model = core.model;
const traffic = core.traffic;

/// Monotonic clock in nanoseconds (QueryPerformanceCounter). Unlike the
/// wall clock it never jumps when the time is corrected.
pub const Clock = struct {
    freq: u64,

    pub fn init() Clock {
        var f: i64 = 0;
        _ = w.QueryPerformanceFrequency(&f);
        return .{ .freq = if (f > 0) @intCast(f) else 1 };
    }

    pub fn nowNs(c: Clock) u64 {
        var t: i64 = 0;
        _ = w.QueryPerformanceCounter(&t);
        const ticks: u128 = @intCast(@max(t, 0));
        return @intCast(ticks * std.time.ns_per_s / c.freq);
    }
};

pub fn classify(row: *const w.MIB_IF_ROW2) traffic.Kind {
    if (row.Type == w.IF_TYPE_SOFTWARE_LOOPBACK) return .loopback;
    const flags = row.InterfaceAndOperStatusFlags;
    if (flags.filter_interface) return .filter;
    if (flags.hardware_interface and row.Type != w.IF_TYPE_TUNNEL) return .physical;
    return .virtual;
}

/// Reads the interface table. The returned slice and its strings stay
/// valid until the next `read` or `deinit`; buffers are reused, so after
/// the first few calls sampling does not allocate.
pub const NetSampler = struct {
    ifaces: std.ArrayList(model.Interface) = .empty,
    text: std.ArrayList(u8) = .empty,
    spans: std.ArrayList([2]u32) = .empty,

    pub fn deinit(s: *NetSampler, gpa: std.mem.Allocator) void {
        s.ifaces.deinit(gpa);
        s.text.deinit(gpa);
        s.spans.deinit(gpa);
        s.* = undefined;
    }

    pub fn read(s: *NetSampler, gpa: std.mem.Allocator) error{ OutOfMemory, SystemCall }![]const model.Interface {
        var table: ?*w.MIB_IF_TABLE2 = null;
        if (w.GetIfTable2(&table) != w.ERROR_SUCCESS) return error.SystemCall;
        const t = table orelse return error.SystemCall;
        defer w.FreeMibTable(t);
        const rows = t.rows();

        s.ifaces.clearRetainingCapacity();
        s.text.clearRetainingCapacity();
        s.spans.clearRetainingCapacity();
        try s.ifaces.ensureTotalCapacity(gpa, rows.len);
        try s.spans.ensureTotalCapacity(gpa, rows.len * 2);

        // Strings are appended to one buffer first and sliced afterwards,
        // since appending may move the buffer.
        for (rows) |*row| {
            for ([_][]const u16{ &row.Description, &row.Alias }) |field| {
                const start: u32 = @intCast(s.text.items.len);
                try appendUtf16(gpa, &s.text, field);
                s.spans.appendAssumeCapacity(.{ start, @intCast(s.text.items.len) });
            }
            s.ifaces.appendAssumeCapacity(.{
                .sample = .{
                    .id = row.InterfaceLuid,
                    .rx_bytes = row.InOctets,
                    .tx_bytes = row.OutOctets,
                    .kind = classify(row),
                    .up = row.OperStatus == w.IF_OPER_STATUS_UP,
                },
                .description = "",
                .alias = "",
                .link_speed_bps = row.ReceiveLinkSpeed,
            });
        }
        for (s.ifaces.items, 0..) |*i, n| {
            const d = s.spans.items[n * 2];
            const a = s.spans.items[n * 2 + 1];
            i.description = s.text.items[d[0]..d[1]];
            i.alias = s.text.items[a[0]..a[1]];
        }
        return s.ifaces.items;
    }
};

/// Appends a NUL-terminated (or full) UTF-16 buffer as WTF-8.
fn appendUtf16(gpa: std.mem.Allocator, out: *std.ArrayList(u8), field: []const u16) !void {
    const len = std.mem.indexOfScalar(u16, field, 0) orelse field.len;
    var it = std.unicode.Wtf16LeIterator.init(field[0..len]);
    while (it.nextCodepoint()) |cp| {
        var buf: [4]u8 = undefined;
        const n = std.unicode.wtf8Encode(cp, &buf) catch continue;
        try out.appendSlice(gpa, buf[0..n]);
    }
}

pub fn cpuTimes() ?core.cpu.Times {
    var idle: w.FILETIME = .{};
    var kernel: w.FILETIME = .{};
    var user: w.FILETIME = .{};
    if (w.GetSystemTimes(&idle, &kernel, &user) == 0) return null;
    return .{ .idle = idle.toU64(), .kernel = kernel.toU64(), .user = user.toU64() };
}

pub fn memory() ?core.cpu.Memory {
    var m: w.MEMORYSTATUSEX = .{};
    if (w.GlobalMemoryStatusEx(&m) == 0) return null;
    return .{ .total = m.ullTotalPhys, .available = m.ullAvailPhys };
}

pub fn localDate() core.history.Date {
    var t: w.SYSTEMTIME = .{};
    w.GetLocalTime(&t);
    return .{ .year = t.wYear, .month = @intCast(t.wMonth), .day = @intCast(t.wDay) };
}

const testing = std.testing;

test "clock is monotonic" {
    const c = Clock.init();
    const a = c.nowNs();
    const b = c.nowNs();
    try testing.expect(b >= a);
}

test "interface table can be read repeatedly without leaking" {
    var s: NetSampler = .{};
    defer s.deinit(testing.allocator);
    for (0..3) |_| {
        const ifaces = try s.read(testing.allocator);
        for (ifaces) |i| {
            try testing.expect(std.unicode.wtf8ValidateSlice(i.description));
        }
    }
}

test "cpu, memory and date" {
    _ = cpuTimes();
    if (memory()) |m| try testing.expect(m.total >= m.available);
    try testing.expect(localDate().valid());
}

test "utf16 conversion stops at NUL" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(testing.allocator);
    const src = comptime std.unicode.utf8ToUtf16LeStringLiteral("以太网").* ++ [_]u16{ 0, 'x' };
    try appendUtf16(testing.allocator, &out, &src);
    try testing.expectEqualStrings("以太网", out.items);
}
