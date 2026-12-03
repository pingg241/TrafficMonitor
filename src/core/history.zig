//! Daily traffic totals, stored in the same text format as the old
//! `history_traffic.dat` so existing history carries over:
//!
//!     lines: "3"
//!     2026/12/03 1024/20480      <- up/down in KiB
//!     2026/12/02 5000/90000
//!     2019/01/01 123456          <- very old files: one combined total
//!
//! Records are kept unique per date, newest first.

const std = @import("std");

pub const Date = struct {
    year: u16,
    month: u8,
    day: u8,

    pub fn key(d: Date) u32 {
        return @as(u32, d.year) * 10000 + @as(u32, d.month) * 100 + d.day;
    }

    pub fn eql(a: Date, b: Date) bool {
        return a.key() == b.key();
    }

    pub fn valid(d: Date) bool {
        return d.year >= 1900 and d.year <= 3000 and d.month >= 1 and d.month <= 12 and
            d.day >= 1 and d.day <= daysInMonth(d.year, d.month);
    }

    /// Days since 1970-01-01 (proleptic Gregorian calendar).
    pub fn toDays(d: Date) i32 {
        const y: i32 = @as(i32, d.year) - @intFromBool(d.month <= 2);
        const era = @divFloor(y, 400);
        const yoe = y - era * 400;
        const m: i32 = d.month;
        const doy = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + @as(i32, d.day) - 1;
        const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
        return era * 146097 + doe - 719468;
    }

    pub fn fromDays(days: i32) Date {
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe = z - era * 146097;
        const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
        const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
        const mp = @divFloor(5 * doy + 2, 153);
        const day = doy - @divFloor(153 * mp + 2, 5) + 1;
        const month = if (mp < 10) mp + 3 else mp - 9;
        const year = yoe + era * 400 + @intFromBool(month <= 2);
        return .{ .year = @intCast(year), .month = @intCast(month), .day = @intCast(day) };
    }

    pub fn addDays(d: Date, n: i32) Date {
        return fromDays(d.toDays() + n);
    }
};

pub fn daysInMonth(year: u16, month: u8) u8 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if ((year % 4 == 0 and year % 100 != 0) or year % 400 == 0) 29 else 28,
        else => 0,
    };
}

pub const Record = struct {
    date: Date,
    up_kib: u64 = 0,
    down_kib: u64 = 0,
    /// Very old files did not separate upload and download; the combined
    /// value is kept in `down_kib`.
    mixed: bool = false,

    pub fn totalKib(r: Record) u64 {
        return r.up_kib + r.down_kib;
    }
};

pub const Totals = struct {
    up_bytes: u64 = 0,
    down_bytes: u64 = 0,

    pub fn total(t: Totals) u64 {
        return t.up_bytes + t.down_bytes;
    }
};

pub const History = struct {
    /// Sorted by date, newest first, unique dates.
    records: std.ArrayList(Record) = .empty,
    /// Bytes counted today that do not yet make up a whole KiB. Keeping
    /// them avoids losing up to 1 KiB per sample to integer division.
    up_rem: u64 = 0,
    down_rem: u64 = 0,
    dirty: bool = false,

    pub fn deinit(h: *History, gpa: std.mem.Allocator) void {
        h.records.deinit(gpa);
        h.* = undefined;
    }

    /// Parses the file contents. Malformed lines are skipped, duplicate
    /// dates are merged (keeping the larger value so nothing is counted
    /// twice), and records dated after `today` are dropped, which happens
    /// when the system clock was once set into the future.
    pub fn parse(gpa: std.mem.Allocator, text: []const u8, today: Date) error{OutOfMemory}!History {
        var h: History = .{};
        errdefer h.deinit(gpa);
        var it = std.mem.tokenizeAny(u8, text, "\r\n");
        while (it.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t\xEF\xBB\xBF");
            const rec = parseLine(line) orelse continue;
            if (rec.date.key() > today.key()) continue;
            if (rec.totalKib() == 0) continue;
            try h.merge(gpa, rec);
        }
        return h;
    }

    fn merge(h: *History, gpa: std.mem.Allocator, rec: Record) !void {
        const idx = h.find(rec.date);
        if (idx.found) {
            const r = &h.records.items[idx.index];
            r.up_kib = @max(r.up_kib, rec.up_kib);
            r.down_kib = @max(r.down_kib, rec.down_kib);
            r.mixed = r.mixed and rec.mixed;
        } else {
            try h.records.insert(gpa, idx.index, rec);
        }
    }

    const Found = struct { found: bool, index: usize };

    fn find(h: *const History, date: Date) Found {
        // Newest first: binary search on descending keys.
        const k = date.key();
        var lo: usize = 0;
        var hi: usize = h.records.items.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const mk = h.records.items[mid].date.key();
            if (mk == k) return .{ .found = true, .index = mid };
            if (mk > k) lo = mid + 1 else hi = mid;
        }
        return .{ .found = false, .index = lo };
    }

    pub fn get(h: *const History, date: Date) ?Record {
        const f = h.find(date);
        return if (f.found) h.records.items[f.index] else null;
    }

    /// Adds traffic to `date` (normally today), creating the record if
    /// needed. A new date also resets the sub-KiB remainders.
    pub fn add(h: *History, gpa: std.mem.Allocator, date: Date, up_bytes: u64, down_bytes: u64) error{OutOfMemory}!void {
        if (up_bytes == 0 and down_bytes == 0) return;
        var f = h.find(date);
        if (!f.found) {
            try h.records.insert(gpa, f.index, .{ .date = date });
            h.up_rem = 0;
            h.down_rem = 0;
            f.found = true;
        }
        const r = &h.records.items[f.index];
        const up = h.up_rem + up_bytes;
        const down = h.down_rem + down_bytes;
        r.up_kib += up / 1024;
        r.down_kib += down / 1024;
        h.up_rem = up % 1024;
        h.down_rem = down % 1024;
        h.dirty = true;
    }

    /// Sum of all records in [first, last], inclusive.
    pub fn sum(h: *const History, first: Date, last: Date) Totals {
        var t: Totals = .{};
        for (h.records.items) |r| {
            const k = r.date.key();
            if (k < first.key() or k > last.key()) continue;
            t.up_bytes += r.up_kib * 1024;
            t.down_bytes += r.down_kib * 1024;
        }
        return t;
    }

    pub fn month(h: *const History, today: Date) Totals {
        return h.sum(.{ .year = today.year, .month = today.month, .day = 1 }, today);
    }

    pub fn write(h: *const History, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("lines: \"{d}\"\n", .{h.records.items.len});
        for (h.records.items) |r| {
            const d = r.date;
            if (r.mixed) {
                try w.print("{d:0>4}/{d:0>2}/{d:0>2} {d}\n", .{ d.year, d.month, d.day, r.down_kib });
            } else {
                try w.print("{d:0>4}/{d:0>2}/{d:0>2} {d}/{d}\n", .{ d.year, d.month, d.day, r.up_kib, r.down_kib });
            }
        }
    }
};

fn parseLine(line: []const u8) ?Record {
    // "YYYY/MM/DD <up>/<down>" or "YYYY/MM/DD <total>"
    if (line.len < 12 or line[4] != '/' or line[7] != '/' or line[10] != ' ') return null;
    const date: Date = .{
        .year = std.fmt.parseInt(u16, line[0..4], 10) catch return null,
        .month = std.fmt.parseInt(u8, line[5..7], 10) catch return null,
        .day = std.fmt.parseInt(u8, line[8..10], 10) catch return null,
    };
    if (!date.valid()) return null;
    const rest = std.mem.trim(u8, line[11..], " \t");
    if (std.mem.indexOfScalar(u8, rest, '/')) |slash| {
        return .{
            .date = date,
            .up_kib = std.fmt.parseInt(u64, rest[0..slash], 10) catch return null,
            .down_kib = std.fmt.parseInt(u64, rest[slash + 1 ..], 10) catch return null,
        };
    }
    return .{
        .date = date,
        .down_kib = std.fmt.parseInt(u64, rest, 10) catch return null,
        .mixed = true,
    };
}

const testing = std.testing;
const test_today: Date = .{ .year = 2026, .month = 12, .day = 3 };

test "date arithmetic round-trips" {
    try testing.expectEqual(@as(i32, 0), (Date{ .year = 1970, .month = 1, .day = 1 }).toDays());
    const d: Date = .{ .year = 2024, .month = 2, .day = 29 };
    try testing.expect(Date.fromDays(d.toDays()).eql(d));
    try testing.expect(d.addDays(1).eql(.{ .year = 2024, .month = 3, .day = 1 }));
    try testing.expect(test_today.addDays(-3).eql(.{ .year = 2026, .month = 11, .day = 30 }));
    try testing.expect(!(Date{ .year = 2023, .month = 2, .day = 29 }).valid());
}

test "parse the old file format" {
    const text =
        "lines: \"4\"\r\n" ++
        "2026/12/03 1024/2048\r\n" ++
        "2026/12/01 10/20\r\n" ++
        "garbage line\n" ++
        "2026/13/01 1/1\n" ++ // invalid month
        "2019/01/01 777\n" ++ // combined total
        "2027/01/01 5/5\n"; // in the future
    var h = try History.parse(testing.allocator, text, test_today);
    defer h.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), h.records.items.len);
    try testing.expectEqual(@as(u64, 2048), h.get(test_today).?.down_kib);
    try testing.expect(h.get(.{ .year = 2019, .month = 1, .day = 1 }).?.mixed);
    try testing.expectEqual(@as(?Record, null), h.get(.{ .year = 2027, .month = 1, .day = 1 }));
}

test "unsorted input and duplicate dates are normalised" {
    const text =
        "2026/11/01 1/1\n" ++
        "2026/12/02 5/5\n" ++
        "2026/11/01 3/0\n" ++
        "2026/11/15 2/2\n";
    var h = try History.parse(testing.allocator, text, test_today);
    defer h.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 3), h.records.items.len);
    try testing.expect(h.records.items[0].date.eql(.{ .year = 2026, .month = 12, .day = 2 }));
    try testing.expect(h.records.items[2].date.eql(.{ .year = 2026, .month = 11, .day = 1 }));
    try testing.expectEqual(@as(u64, 3), h.records.items[2].up_kib);
    try testing.expectEqual(@as(u64, 1), h.records.items[2].down_kib);
}

test "adding traffic keeps sub-KiB remainders" {
    var h: History = .{};
    defer h.deinit(testing.allocator);
    for (0..4) |_| try h.add(testing.allocator, test_today, 512, 256);
    const r = h.get(test_today).?;
    try testing.expectEqual(@as(u64, 2), r.up_kib);
    try testing.expectEqual(@as(u64, 1), r.down_kib);
    try testing.expect(h.dirty);
}

test "a new day starts a new record" {
    var h: History = .{};
    defer h.deinit(testing.allocator);
    try h.add(testing.allocator, test_today, 4096, 4096);
    try h.add(testing.allocator, test_today.addDays(1), 1024, 0);
    try testing.expectEqual(@as(usize, 2), h.records.items.len);
    try testing.expect(h.records.items[0].date.eql(test_today.addDays(1)));
}

test "write and read back" {
    var h: History = .{};
    defer h.deinit(testing.allocator);
    try h.add(testing.allocator, test_today, 2048, 4096);
    try h.add(testing.allocator, test_today.addDays(-40), 1024, 1024);
    try h.records.append(testing.allocator, .{ .date = .{ .year = 2019, .month = 1, .day = 1 }, .down_kib = 9, .mixed = true });

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try h.write(&out.writer);
    try testing.expectEqualStrings(
        "lines: \"3\"\n2026/12/03 2/4\n2026/10/24 1/1\n2019/01/01 9\n",
        out.written(),
    );

    var back = try History.parse(testing.allocator, out.written(), test_today);
    defer back.deinit(testing.allocator);
    try testing.expectEqual(h.records.items.len, back.records.items.len);
}

test "monthly sum" {
    var h: History = .{};
    defer h.deinit(testing.allocator);
    try h.add(testing.allocator, test_today, 1024, 2048);
    try h.add(testing.allocator, .{ .year = 2026, .month = 12, .day = 1 }, 1024, 0);
    try h.add(testing.allocator, .{ .year = 2026, .month = 11, .day = 30 }, 1024 * 1024, 0);
    const t = h.month(test_today);
    try testing.expectEqual(@as(u64, 2048), t.up_bytes);
    try testing.expectEqual(@as(u64, 2048), t.down_bytes);
}

test "parse survives allocation failure without leaking" {
    const text = "2026/12/03 1/1\n2026/12/02 1/1\n2026/12/01 1/1\n";
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn f(a: std.mem.Allocator, t: []const u8) !void {
            var h = try History.parse(a, t, test_today);
            h.deinit(a);
        }
    }.f, .{text});
}
