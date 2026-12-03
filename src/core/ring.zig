//! Fixed-size ring buffer for the recent-history graph.

const std = @import("std");

pub fn Ring(comptime T: type, comptime capacity: usize) type {
    comptime std.debug.assert(capacity > 0);
    return struct {
        const Self = @This();
        pub const cap = capacity;

        items: [capacity]T = undefined,
        /// Index where the next value is written.
        head: usize = 0,
        len: usize = 0,

        pub fn push(r: *Self, v: T) void {
            r.items[r.head] = v;
            r.head = (r.head + 1) % capacity;
            if (r.len < capacity) r.len += 1;
        }

        /// `i` counts from the oldest value (0) to the newest (len - 1).
        pub fn get(r: *const Self, i: usize) T {
            std.debug.assert(i < r.len);
            const start = (r.head + capacity - r.len) % capacity;
            return r.items[(start + i) % capacity];
        }

        pub fn last(r: *const Self) ?T {
            return if (r.len == 0) null else r.get(r.len - 1);
        }

        pub fn clear(r: *Self) void {
            r.len = 0;
            r.head = 0;
        }

        pub fn max(r: *const Self) ?T {
            if (r.len == 0) return null;
            var m = r.get(0);
            for (1..r.len) |i| m = @max(m, r.get(i));
            return m;
        }
    };
}

const testing = std.testing;

test "ring keeps the newest values in order" {
    var r: Ring(u32, 3) = .{};
    try testing.expectEqual(@as(?u32, null), r.last());
    r.push(1);
    r.push(2);
    try testing.expectEqual(@as(usize, 2), r.len);
    try testing.expectEqual(@as(u32, 1), r.get(0));
    r.push(3);
    r.push(4);
    try testing.expectEqual(@as(usize, 3), r.len);
    try testing.expectEqual(@as(u32, 2), r.get(0));
    try testing.expectEqual(@as(u32, 4), r.get(2));
    try testing.expectEqual(@as(?u32, 4), r.max());
    r.clear();
    try testing.expectEqual(@as(?u32, null), r.max());
}
