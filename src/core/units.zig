//! Formatting of transfer rates and data sizes.
//!
//! Everything here writes into a caller-supplied buffer: the UI formats
//! several strings every second and none of them should touch the heap.

const std = @import("std");

/// Which unit a rate is shown in. The integer values match the old
/// `speed_unit` key in config.ini so existing settings carry over.
pub const SpeedUnit = enum(u8) {
    auto = 0,
    kilo = 1,
    mega = 2,
};

pub const Options = struct {
    unit: SpeedUnit = .auto,
    /// Show bits (Kb/s, Mb/s) instead of bytes. Bit rates use decimal
    /// prefixes (1 Mb = 1 000 000 b) so they line up with link speeds and
    /// ISP plans; byte sizes use binary prefixes like Windows Explorer.
    bits: bool = false,
    /// Fewer decimals and single-letter units ("1.2M").
    short: bool = false,
    /// Put a space between the value and the unit.
    space: bool = true,
    hide_unit: bool = false,
    /// Append "/s" to the unit (ignored in short mode and when the unit is
    /// hidden).
    per_second: bool = true,
};

const Bracket = struct {
    /// Divisor that converts the raw value into this unit.
    div: f64,
    /// Decimals to print for values in this bracket.
    decimals: u2,
    /// Values whose *rounded* result reaches this bound belong to the next
    /// bracket.
    upper: f64,
    prefix: u8,
};

fn brackets(bits: bool, short: bool) [5]Bracket {
    const base: f64 = if (bits) 1000 else 1024;
    const k = base;
    const m = base * base;
    const g = base * base * base;
    const t = g * base;
    return if (short) .{
        .{ .div = k, .decimals = 1, .upper = 10, .prefix = 'K' },
        .{ .div = k, .decimals = 0, .upper = 1000, .prefix = 'K' },
        .{ .div = m, .decimals = 1, .upper = 1000, .prefix = 'M' },
        .{ .div = g, .decimals = 2, .upper = 1000, .prefix = 'G' },
        .{ .div = t, .decimals = 2, .upper = std.math.inf(f64), .prefix = 'T' },
    } else .{
        .{ .div = k, .decimals = 2, .upper = 10, .prefix = 'K' },
        .{ .div = k, .decimals = 1, .upper = 1000, .prefix = 'K' },
        .{ .div = m, .decimals = 2, .upper = 1000, .prefix = 'M' },
        .{ .div = g, .decimals = 2, .upper = 1000, .prefix = 'G' },
        .{ .div = t, .decimals = 2, .upper = std.math.inf(f64), .prefix = 'T' },
    };
}

fn roundTo(v: f64, decimals: u2) f64 {
    const p: f64 = switch (decimals) {
        0 => 1,
        1 => 10,
        2 => 100,
        3 => 1000,
    };
    return @round(v * p) / p;
}

/// Picks the bracket for `v` (already in base units). The choice is made on
/// the rounded value, so 999.96 KB becomes "0.98 MB" instead of "1000.0 KB",
/// a boundary glitch the old implementation had.
fn pick(table: []const Bracket, v: f64) Bracket {
    for (table) |b| {
        if (roundTo(v / b.div, b.decimals) < b.upper) return b;
    }
    return table[table.len - 1];
}

fn fixedBracket(unit: SpeedUnit, bits: bool, short: bool, v: f64) Bracket {
    const base: f64 = if (bits) 1000 else 1024;
    return switch (unit) {
        .auto => unreachable,
        .kilo => .{
            .div = base,
            .decimals = if (v / base < 10) (if (short) 1 else 2) else (if (short) 0 else 1),
            .upper = std.math.inf(f64),
            .prefix = 'K',
        },
        .mega => .{
            .div = base * base,
            .decimals = if (short) 1 else 2,
            .upper = std.math.inf(f64),
            .prefix = 'M',
        },
    };
}

/// Formats a rate given in bytes per second, e.g. "1.25 MB/s".
pub fn formatRate(buf: []u8, bytes_per_sec: u64, opt: Options) []const u8 {
    return formatImpl(buf, bytes_per_sec, opt, opt.per_second);
}

/// Formats an amount of data given in bytes, e.g. "3.20 GB".
pub fn formatSize(buf: []u8, bytes: u64, opt: Options) []const u8 {
    var o = opt;
    o.bits = false;
    o.unit = .auto;
    return formatImpl(buf, bytes, o, false);
}

fn formatImpl(buf: []u8, raw: u64, opt: Options, per_second: bool) []const u8 {
    const v: f64 = @as(f64, @floatFromInt(raw)) * @as(f64, if (opt.bits) 8 else 1);
    const b = switch (opt.unit) {
        .auto => pick(&brackets(opt.bits, opt.short), v),
        else => fixedBracket(opt.unit, opt.bits, opt.short, v),
    };
    const value = roundTo(v / b.div, b.decimals);

    var w: std.Io.Writer = .fixed(buf);
    writeValue(&w, value, b.decimals) catch return truncated(buf);
    if (!opt.hide_unit) {
        if (opt.space) w.writeByte(' ') catch return truncated(buf);
        w.writeByte(b.prefix) catch return truncated(buf);
        if (!opt.short) {
            w.writeByte(if (opt.bits) 'b' else 'B') catch return truncated(buf);
            if (per_second) w.writeAll("/s") catch return truncated(buf);
        }
    }
    return w.buffered();
}

fn writeValue(w: *std.Io.Writer, value: f64, decimals: u2) !void {
    switch (decimals) {
        0 => try w.print("{d:.0}", .{value}),
        1 => try w.print("{d:.1}", .{value}),
        2 => try w.print("{d:.2}", .{value}),
        3 => try w.print("{d:.3}", .{value}),
    }
}

fn truncated(buf: []u8) []const u8 {
    const marker = "…";
    if (buf.len < marker.len) return buf[0..0];
    @memcpy(buf[0..marker.len], marker);
    return buf[0..marker.len];
}

/// Formats a percentage such as CPU usage: "37%".
pub fn formatPercent(buf: []u8, percent: f32, hide_sign: bool) []const u8 {
    const clamped = std.math.clamp(percent, 0, 100);
    return (if (hide_sign)
        std.fmt.bufPrint(buf, "{d:.0}", .{clamped})
    else
        std.fmt.bufPrint(buf, "{d:.0}%", .{clamped})) catch truncated(buf);
}

const testing = std.testing;

fn expectRate(expected: []const u8, bytes: u64, opt: Options) !void {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings(expected, formatRate(&buf, bytes, opt));
}

test "auto unit picks a readable bracket" {
    try expectRate("0.00 KB/s", 0, .{});
    try expectRate("0.50 KB/s", 512, .{});
    try expectRate("9.99 KB/s", 10230, .{});
    try expectRate("12.0 KB/s", 12 * 1024, .{});
    try expectRate("1.50 MB/s", 1536 * 1024, .{});
    try expectRate("2.00 GB/s", 2 * 1024 * 1024 * 1024, .{});
}

test "rounding never shows 1000 in a lower unit" {
    // 999.96 KB would print as "1000.0 KB/s" if the bracket were chosen
    // before rounding.
    try expectRate("0.98 MB/s", 1_023_959, .{});
    // 9.999 KB rounds to 10.00 so it moves to the one-decimal bracket.
    try expectRate("10.0 KB/s", 10_239, .{});
}

test "short mode" {
    try expectRate("1.0 K", 1024, .{ .short = true });
    try expectRate("120 K", 120 * 1024, .{ .short = true });
    try expectRate("3.5 M", 3584 * 1024, .{ .short = true });
    try expectRate("3.5M", 3584 * 1024, .{ .short = true, .space = false });
}

test "bits use decimal prefixes" {
    // 12.5 MB/s of payload is a 100 Mb/s link at full speed.
    try expectRate("100.00 Mb/s", 12_500_000, .{ .bits = true });
    try expectRate("100.0 M", 12_500_000, .{ .bits = true, .short = true });
}

test "fixed units and hidden unit" {
    try expectRate("0.50 MB/s", 512 * 1024, .{ .unit = .mega });
    try expectRate("2048.0 KB/s", 2 * 1024 * 1024, .{ .unit = .kilo });
    try expectRate("2048.0", 2 * 1024 * 1024, .{ .unit = .kilo, .hide_unit = true });
}

test "sizes ignore rate-only options" {
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("3.00 GB", formatSize(&buf, 3 * 1024 * 1024 * 1024, .{ .bits = true, .unit = .kilo }));
}

test "tiny buffers are truncated, not overflowed" {
    var buf: [4]u8 = undefined;
    const s = formatRate(&buf, 123456789, .{});
    try testing.expect(s.len <= buf.len);
}

test "percent" {
    var buf: [8]u8 = undefined;
    try testing.expectEqualStrings("37%", formatPercent(&buf, 37.2, false));
    try testing.expectEqualStrings("100", formatPercent(&buf, 140, true));
}
