//! The data behind the traffic history calendar: which day goes in which
//! cell, each day's totals and how strongly to shade it, and the per-month
//! totals of a year. Pure computation, so it is tested here and the window
//! only draws what it is given.

const std = @import("std");
const history = @import("history.zig");
const Date = history.Date;
const History = history.History;
const Totals = history.Totals;

pub const Weekday = enum(u3) {
    monday,
    tuesday,
    wednesday,
    thursday,
    friday,
    saturday,
    sunday,

    pub fn of(d: Date) Weekday {
        // Day 0 of `toDays` is 1970-01-01, a Thursday.
        return @fromBackingInt(@intCast(@mod(d.toDays() + 3, 7)));
    }
};

pub const Month = struct {
    year: u16,
    month: u8,

    pub fn of(d: Date) Month {
        return .{ .year = d.year, .month = d.month };
    }

    pub fn first(m: Month) Date {
        return .{ .year = m.year, .month = m.month, .day = 1 };
    }

    pub fn last(m: Month) Date {
        return .{ .year = m.year, .month = m.month, .day = history.daysInMonth(m.year, m.month) };
    }

    pub fn next(m: Month) Month {
        return if (m.month == 12) .{ .year = m.year + 1, .month = 1 } else .{ .year = m.year, .month = m.month + 1 };
    }

    pub fn prev(m: Month) Month {
        return if (m.month == 1) .{ .year = m.year - 1, .month = 12 } else .{ .year = m.year, .month = m.month - 1 };
    }

    pub fn order(a: Month, b: Month) std.math.Order {
        return std.math.order(@as(u32, a.year) * 12 + a.month, @as(u32, b.year) * 12 + b.month);
    }
};

/// Shading steps: 0 means no traffic, 4 the busiest.
pub const max_level = 4;

/// Shading for `bytes` relative to the busiest value shown. The square root
/// keeps light days visible next to one very heavy day.
pub fn level(bytes: u64, busiest: u64) u3 {
    if (bytes == 0 or busiest == 0) return 0;
    const f = @sqrt(@as(f64, @floatFromInt(bytes)) / @as(f64, @floatFromInt(busiest)));
    const l: u32 = @intFromFloat(@ceil(std.math.clamp(f, 0, 1) * max_level));
    return @intCast(std.math.clamp(l, 1, max_level));
}

pub const Cell = struct {
    date: Date,
    /// False for the leading and trailing days of the neighbouring months.
    in_month: bool,
    totals: Totals = .{},
    level: u3 = 0,
    /// After `today`: nothing can have been recorded yet.
    future: bool = false,
    /// Recorded by an old version that kept only the total (counted as
    /// download), so the split is unknown.
    mixed: bool = false,
};

pub const MonthView = struct {
    month: Month,
    /// Weeks shown (5 or 6, or 4 for a February that fits exactly).
    rows: u8,
    cells: [6 * 7]Cell,
    total: Totals,
    busiest: u64,
    days_with_traffic: u8,

    pub fn cell(v: *const MonthView, row: usize, col: usize) *const Cell {
        return &v.cells[row * 7 + col];
    }
};

pub fn monthView(h: *const History, m: Month, week_start: Weekday, today: Date) MonthView {
    const first = m.first();
    const lead: i32 = @mod(@as(i32, @backingInt(Weekday.of(first))) - @backingInt(week_start), 7);
    const dim: i32 = history.daysInMonth(m.year, m.month);
    const rows: u8 = @intCast(@divTrunc(lead + dim + 6, 7));

    var v: MonthView = .{ .month = m, .rows = rows, .cells = undefined, .total = .{}, .busiest = 0, .days_with_traffic = 0 };
    const start = first.addDays(-lead);
    for (&v.cells, 0..) |*c, n| {
        const d = start.addDays(@intCast(n));
        c.* = .{ .date = d, .in_month = d.month == m.month and d.year == m.year, .future = d.key() > today.key() };
        if (h.get(d)) |r| {
            c.totals = .{ .up_bytes = r.up_kib * 1024, .down_bytes = r.down_kib * 1024 };
            c.mixed = r.mixed;
        }
        if (!c.in_month) continue;
        v.total.up_bytes += c.totals.up_bytes;
        v.total.down_bytes += c.totals.down_bytes;
        v.busiest = @max(v.busiest, c.totals.total());
        if (c.totals.total() > 0) v.days_with_traffic += 1;
    }
    // Neighbouring months' days are shaded on this month's scale too, so
    // the colours mean the same thing everywhere in the grid.
    for (&v.cells) |*c| c.level = level(c.totals.total(), v.busiest);
    return v;
}

pub const YearView = struct {
    year: u16,
    months: [12]Totals,
    total: Totals,
    busiest: u64,
};

pub fn yearView(h: *const History, year: u16) YearView {
    var v: YearView = .{ .year = year, .months = @splat(.{}), .total = .{}, .busiest = 0 };
    for (h.records.items) |r| {
        if (r.date.year != year or r.date.month < 1 or r.date.month > 12) continue;
        const t = &v.months[r.date.month - 1];
        t.up_bytes += r.up_kib * 1024;
        t.down_bytes += r.down_kib * 1024;
    }
    for (v.months) |t| {
        v.total.up_bytes += t.up_bytes;
        v.total.down_bytes += t.down_bytes;
        v.busiest = @max(v.busiest, t.total());
    }
    return v;
}

/// The oldest month with any record, for limiting navigation.
pub fn firstMonth(h: *const History) ?Month {
    if (h.records.items.len == 0) return null;
    return Month.of(h.records.items[h.records.items.len - 1].date);
}

const testing = std.testing;

fn date(y: u16, m: u8, day: u8) Date {
    return .{ .year = y, .month = m, .day = day };
}

test "weekday of known dates" {
    try testing.expectEqual(Weekday.thursday, Weekday.of(date(1970, 1, 1)));
    try testing.expectEqual(Weekday.thursday, Weekday.of(date(2026, 12, 3)));
    try testing.expectEqual(Weekday.monday, Weekday.of(date(2024, 1, 1)));
    try testing.expectEqual(Weekday.sunday, Weekday.of(date(2000, 1, 2)));
    try testing.expectEqual(Weekday.thursday, Weekday.of(date(2024, 2, 29)));
}

test "month navigation wraps years" {
    const dec: Month = .{ .year = 2026, .month = 12 };
    try testing.expectEqual(Month{ .year = 2027, .month = 1 }, dec.next());
    try testing.expectEqual(Month{ .year = 2025, .month = 12 }, (Month{ .year = 2026, .month = 1 }).prev());
    try testing.expectEqual(std.math.Order.lt, dec.order(dec.next()));
    try testing.expectEqual(date(2024, 2, 29), (Month{ .year = 2024, .month = 2 }).last());
}

test "grid places the first day under its weekday" {
    var h: History = .{};
    const today = date(2026, 12, 3);
    // December 2026 starts on a Tuesday.
    const mon = monthView(&h, .{ .year = 2026, .month = 12 }, .monday, today);
    try testing.expectEqual(date(2026, 11, 30), mon.cells[0].date);
    try testing.expect(!mon.cells[0].in_month);
    try testing.expectEqual(date(2026, 12, 1), mon.cells[1].date);
    try testing.expectEqual(@as(u8, 5), mon.rows);

    const sun = monthView(&h, .{ .year = 2026, .month = 12 }, .sunday, today);
    try testing.expectEqual(date(2026, 11, 29), sun.cells[0].date);
    try testing.expectEqual(date(2026, 12, 1), sun.cells[2].date);

    // February 2021 starts on a Monday and has 28 days: exactly 4 weeks.
    const feb = monthView(&h, .{ .year = 2021, .month = 2 }, .monday, today);
    try testing.expectEqual(@as(u8, 4), feb.rows);
    // A 31-day month starting on Sunday needs 6 weeks.
    const aug = monthView(&h, .{ .year = 2021, .month = 8 }, .monday, today);
    try testing.expectEqual(@as(u8, 6), aug.rows);
    try testing.expect(aug.cells[6].in_month and aug.cells[6].date.day == 1);
}

test "month totals, busiest day and shading" {
    const gpa = testing.allocator;
    var h: History = .{};
    defer h.deinit(gpa);
    try h.add(gpa, date(2026, 11, 30), 0, 100 << 20); // previous month, not counted
    try h.add(gpa, date(2026, 12, 1), 1 << 20, 3 << 20);
    try h.add(gpa, date(2026, 12, 2), 0, 16 << 20);
    const v = monthView(&h, .{ .year = 2026, .month = 12 }, .monday, date(2026, 12, 3));
    try testing.expectEqual(@as(u64, 1 << 20), v.total.up_bytes);
    try testing.expectEqual(@as(u64, 19 << 20), v.total.down_bytes);
    try testing.expectEqual(@as(u64, 16 << 20), v.busiest);
    try testing.expectEqual(@as(u8, 2), v.days_with_traffic);
    try testing.expectEqual(@as(u3, max_level), v.cells[2].level);
    try testing.expectEqual(@as(u3, 2), v.cells[1].level); // sqrt(4/16) = 0.5
    try testing.expectEqual(@as(u3, max_level), v.cells[0].level); // clamped
    try testing.expect(!v.cells[3].future); // today
    try testing.expect(v.cells[4].future);
    try testing.expectEqual(@as(u3, 0), v.cells[3].level);
}

test "shading levels" {
    try testing.expectEqual(@as(u3, 0), level(0, 100));
    try testing.expectEqual(@as(u3, 0), level(5, 0));
    try testing.expectEqual(@as(u3, 1), level(1, 1 << 40));
    try testing.expectEqual(@as(u3, 4), level(100, 100));
    try testing.expectEqual(@as(u3, 4), level(200, 100));
}

test "year view sums months" {
    const gpa = testing.allocator;
    var h: History = .{};
    defer h.deinit(gpa);
    try h.add(gpa, date(2025, 12, 31), 1024, 1024);
    try h.add(gpa, date(2026, 1, 5), 2048, 4096);
    try h.add(gpa, date(2026, 1, 6), 0, 4096);
    try h.add(gpa, date(2026, 3, 1), 1024, 0);
    const y = yearView(&h, 2026);
    try testing.expectEqual(@as(u64, 2048), y.months[0].up_bytes);
    try testing.expectEqual(@as(u64, 8192), y.months[0].down_bytes);
    try testing.expectEqual(@as(u64, 1024), y.months[2].up_bytes);
    try testing.expectEqual(@as(u64, 0), y.months[1].total());
    try testing.expectEqual(@as(u64, 3072 + 8192), y.total.total());
    try testing.expectEqual(@as(u64, 10240), y.busiest);
    try testing.expectEqual(Month{ .year = 2025, .month = 12 }, firstMonth(&h).?);
}
