//! Geometry of the taskbar window: how its items are arranged, and where
//! it goes inside the taskbar. Pure arithmetic on rectangles, so every rule
//! is tested without a taskbar.
//!
//! Two kinds of taskbar exist:
//! - The classic one (Windows 7-10, Windows 11 with an old shell): the
//!   window becomes a child of the band (`ReBarWindow32`), and the task
//!   list (`MSTaskSwWClass`) is shrunk to make room for it.
//! - The Windows 11 one: the task list is drawn by XAML and cannot be
//!   shrunk, so the window sits in free space next to the notification area
//!   (or at the left end when the icons are centred).

const std = @import("std");
const Rect = @import("snap.zig").Rect;

/// The built-in items, with their bit in the old `tbar_display_item` mask.
pub const Builtin = enum(u5) {
    up = 0,
    down = 1,
    cpu = 2,
    memory = 3,
    cpu_temp = 5,
    total = 10,
    today = 12,

    /// The order they are shown in.
    pub const order = [_]Builtin{ .up, .down, .total, .cpu, .cpu_temp, .memory, .today };

    pub fn bit(b: Builtin) u32 {
        return @as(u32, 1) << @backingInt(b);
    }
};

/// The items in `mask`, in display order.
pub fn builtinsFromMask(mask: u32, buf: *[Builtin.order.len]Builtin) []Builtin {
    var n: usize = 0;
    for (Builtin.order) |b| {
        if (mask & b.bit() != 0) {
            buf[n] = b;
            n += 1;
        }
    }
    return buf[0..n];
}

pub const Arrange = enum {
    /// Two rows, filled column by column (a horizontal taskbar).
    two_rows,
    /// One row (`horizontal_arrange`).
    one_row,
    /// One item per row (a vertical taskbar).
    column,
};

pub const Metrics = struct {
    /// Height of one item row.
    row_h: i32,
    /// Space between columns.
    gap: i32,
    /// Margin around everything.
    pad: i32,
};

/// Places items of the given widths. `out` receives each item's cell,
/// relative to the window; returns the window size. In a column the cells
/// are all as wide as the widest item.
pub fn arrange(widths: []const i32, mode: Arrange, m: Metrics, out: []Rect) [2]i32 {
    std.debug.assert(out.len >= widths.len);
    if (widths.len == 0) return .{ 0, 0 };
    switch (mode) {
        .column => {
            var widest: i32 = 0;
            for (widths) |wd| widest = @max(widest, wd);
            for (widths, 0..) |_, i| {
                const y = m.pad + m.row_h * @as(i32, @intCast(i));
                out[i] = .{ .left = m.pad, .top = y, .right = m.pad + widest, .bottom = y + m.row_h };
            }
            return .{ widest + m.pad * 2, m.row_h * @as(i32, @intCast(widths.len)) + m.pad * 2 };
        },
        .one_row => {
            var x = m.pad;
            for (widths, 0..) |wd, i| {
                if (i > 0) x += m.gap;
                out[i] = .{ .left = x, .top = m.pad, .right = x + wd, .bottom = m.pad + m.row_h };
                x += wd;
            }
            return .{ x + m.pad, m.row_h + m.pad * 2 };
        },
        .two_rows => {
            var x = m.pad;
            var i: usize = 0;
            while (i < widths.len) : (i += 2) {
                if (i > 0) x += m.gap;
                const pair = widths[i..@min(i + 2, widths.len)];
                var col: i32 = 0;
                for (pair) |wd| col = @max(col, wd);
                for (pair, 0..) |_, k| {
                    const y = m.pad + m.row_h * @as(i32, @intCast(k));
                    out[i + k] = .{ .left = x, .top = y, .right = x + col, .bottom = y + m.row_h };
                }
                x += col;
            }
            return .{ x + m.pad, m.row_h * 2 + m.pad * 2 };
        },
    }
}

fn rel(r: Rect, origin: Rect) Rect {
    return r.moveTo(r.left - origin.left, r.top - origin.top);
}

/// A classic taskbar: where the task list and the window go, relative to
/// the band they share.
pub const Classic = struct {
    /// The task list, shrunk.
    list: Rect,
    window: Rect,

    pub const Input = struct {
        /// Screen rectangles of the band and the (unshrunk) task list.
        band: Rect,
        list: Rect,
        /// The window's size.
        size: [2]i32,
        /// Show the window before the task list instead of after it.
        on_left: bool = false,
        /// A horizontal taskbar (top or bottom of the screen).
        horizontal: bool = true,
        offset_x: i32 = 0,
        offset_y: i32 = 0,
        /// Gap between the task list and the window.
        gap: i32 = 2,
    };

    /// Null when the task list is too small to give up the room.
    pub fn place(in: Input) ?Classic {
        const list = rel(in.list, in.band);
        const ww = in.size[0];
        const wh = in.size[1];
        if (in.horizontal) {
            const keep = list.width() - ww - in.gap;
            if (keep < 0) return null;
            const y = @divTrunc(in.band.height() - wh, 2) + in.offset_y;
            if (in.on_left) {
                return .{
                    .list = .{ .left = list.left + ww + in.gap, .top = list.top, .right = list.right, .bottom = list.bottom },
                    .window = .{ .left = list.left + in.offset_x, .top = y, .right = list.left + ww + in.offset_x, .bottom = y + wh },
                };
            }
            const x = list.left + keep + in.gap;
            return .{
                .list = .{ .left = list.left, .top = list.top, .right = list.left + keep, .bottom = list.bottom },
                .window = .{ .left = x + in.offset_x, .top = y, .right = x + ww + in.offset_x, .bottom = y + wh },
            };
        }
        const keep = list.height() - wh - in.gap;
        if (keep < 0) return null;
        const x = @max(@divTrunc(list.width() - ww, 2), 0) + list.left + in.offset_x;
        if (in.on_left) {
            return .{
                .list = .{ .left = list.left, .top = list.top + wh + in.gap, .right = list.right, .bottom = list.bottom },
                .window = .{ .left = x, .top = list.top + in.offset_y, .right = x + ww, .bottom = list.top + wh + in.offset_y },
            };
        }
        const y = list.top + keep + in.gap;
        return .{
            .list = .{ .left = list.left, .top = list.top, .right = list.right, .bottom = list.top + keep },
            .window = .{ .left = x, .top = y + in.offset_y, .right = x + ww, .bottom = y + wh + in.offset_y },
        };
    }
};

/// A Windows 11 taskbar: where the window goes, relative to the taskbar.
pub const Win11 = struct {
    pub const Input = struct {
        /// Screen rectangles. `notify` (the clock and tray) and `start` are
        /// null when they were not found.
        taskbar: Rect,
        notify: ?Rect,
        start: ?Rect,
        size: [2]i32,
        /// Icons centred (the default) or at the left.
        centered: bool = true,
        widgets: bool = false,
        /// The user wants the window at the left end. Only possible with
        /// centred icons; otherwise the icons are there.
        on_left: bool = false,
        /// With `on_left`: right next to the Start button instead of at
        /// the far left.
        next_to_start: bool = false,
        /// Room left free for the widgets button when it shares the side,
        /// and for the clock when the notification area is not found.
        widgets_space: i32,
        clock_space: i32,
        offset_x: i32 = 0,
        offset_y: i32 = 0,
        gap: i32 = 2,
    };

    pub fn place(in: Win11.Input) Rect {
        const tb = in.taskbar;
        const ww = in.size[0];
        const wh = in.size[1];
        var x: i32 = undefined;
        if (in.on_left and in.centered) {
            if (in.next_to_start and in.start != null) {
                x = rel(in.start.?, tb).left - ww - in.gap;
            } else {
                x = in.gap + (if (in.widgets) in.widgets_space else 0);
            }
        } else {
            const notify_left = if (in.notify) |n| (if (n.width() > 0) rel(n, tb).left else null) else null;
            const right = notify_left orelse tb.width() - in.clock_space;
            x = right - ww - in.gap;
            // Left-aligned icons put the widgets button at the right end.
            if (in.widgets and !in.centered) x -= in.widgets_space;
        }
        x += in.offset_x;
        // Centre on the Start button's row: on touch devices the taskbar
        // can be taller than the row of icons, which is at its bottom.
        var y: i32 = undefined;
        if (in.start) |s| {
            if (s.height() > 0) {
                y = @divTrunc(s.height() - wh, 2) + (tb.height() - s.height());
            } else y = @divTrunc(tb.height() - wh, 2);
        } else y = @divTrunc(tb.height() - wh, 2);
        y += in.offset_y;
        x = std.math.clamp(x, 0, @max(tb.width() - ww, 0));
        return .{ .left = x, .top = y, .right = x + ww, .bottom = y + wh };
    }
};

const testing = std.testing;

fn rc(l: i32, t: i32, rt: i32, b: i32) Rect {
    return .{ .left = l, .top = t, .right = rt, .bottom = b };
}

test "display items from the old mask" {
    var buf: [Builtin.order.len]Builtin = undefined;
    try testing.expectEqualSlices(Builtin, &.{ .up, .down }, builtinsFromMask(0b11, &buf));
    try testing.expectEqualSlices(Builtin, &.{ .up, .down, .total, .cpu, .cpu_temp, .memory, .today }, builtinsFromMask(0xFFFF_FFFF, &buf));
    // GPU (4) and temperatures (5-8) are not built in yet.
    try testing.expectEqualSlices(Builtin, &.{.cpu}, builtinsFromMask(Builtin.cpu.bit() | (1 << 4) | (1 << 6), &buf));
    // Bit 5 is the old TDI_CPU_TEMP.
    try testing.expectEqualSlices(Builtin, &.{.cpu_temp}, builtinsFromMask(1 << 5, &buf));
    try testing.expectEqual(0, builtinsFromMask(0, &buf).len);
}

test "two rows fill column by column" {
    var cells: [5]Rect = undefined;
    const m: Metrics = .{ .row_h = 15, .gap = 8, .pad = 2 };
    const size = arrange(&.{ 60, 70, 40, 30, 50 }, .two_rows, m, &cells);
    try testing.expectEqual([2]i32{ 2 + 70 + 8 + 40 + 8 + 50 + 2, 2 * 15 + 4 }, size);
    try testing.expectEqual(rc(2, 2, 72, 17), cells[0]);
    try testing.expectEqual(rc(2, 17, 72, 32), cells[1]);
    try testing.expectEqual(rc(80, 2, 120, 17), cells[2]);
    try testing.expectEqual(rc(80, 17, 120, 32), cells[3]);
    // A last item alone keeps its own width.
    try testing.expectEqual(rc(128, 2, 178, 17), cells[4]);
}

test "one row and column" {
    var cells: [3]Rect = undefined;
    const m: Metrics = .{ .row_h = 15, .gap = 8, .pad = 2 };
    try testing.expectEqual([2]i32{ 2 + 60 + 8 + 70 + 8 + 40 + 2, 19 }, arrange(&.{ 60, 70, 40 }, .one_row, m, &cells));
    try testing.expectEqual(rc(148, 2, 188, 17), cells[2]);
    try testing.expectEqual([2]i32{ 74, 49 }, arrange(&.{ 60, 70, 40 }, .column, m, &cells));
    try testing.expectEqual(rc(2, 32, 72, 47), cells[2]);
    try testing.expectEqual([2]i32{ 0, 0 }, arrange(&.{}, .two_rows, m, &cells));
}

test "classic taskbar at the bottom: the task list makes room" {
    // Band from x=60 on a 1920-wide taskbar 40 high; the task list starts
    // 10 px into the band.
    const band = rc(60, 1040, 1700, 1080);
    const list = rc(70, 1040, 1690, 1080);
    const right = Classic.place(.{ .band = band, .list = list, .size = .{ 100, 34 } }).?;
    try testing.expectEqual(rc(10, 0, 10 + 1620 - 102, 40), right.list);
    try testing.expectEqual(rc(10 + 1518 + 2, 3, 10 + 1520 + 100, 37), right.window);
    // The window ends where the task list ended.
    try testing.expectEqual(list.right - band.left, right.window.right);

    const left = Classic.place(.{ .band = band, .list = list, .size = .{ 100, 34 }, .on_left = true }).?;
    try testing.expectEqual(rc(10, 3, 110, 37), left.window);
    try testing.expectEqual(rc(112, 0, 1630, 40), left.list);

    // Offsets move only the window.
    const moved = Classic.place(.{ .band = band, .list = list, .size = .{ 100, 34 }, .offset_x = -5, .offset_y = 1 }).?;
    try testing.expectEqual(right.list, moved.list);
    try testing.expectEqual(right.window.moveTo(right.window.left - 5, right.window.top + 1), moved.window);

    // Too little room: no change.
    try testing.expectEqual(null, Classic.place(.{ .band = band, .list = rc(70, 1040, 150, 1080), .size = .{ 100, 34 } }));
}

test "classic taskbar on the side" {
    const band = rc(0, 0, 62, 1040);
    const list = rc(0, 40, 62, 1000);
    const p = Classic.place(.{ .band = band, .list = list, .size = .{ 56, 45 }, .horizontal = false }).?;
    try testing.expectEqual(rc(0, 40, 62, 40 + 960 - 47), p.list);
    try testing.expectEqual(rc(3, 953 + 2, 59, 955 + 45), p.window);
    const top = Classic.place(.{ .band = band, .list = list, .size = .{ 56, 45 }, .horizontal = false, .on_left = true }).?;
    try testing.expectEqual(rc(3, 40, 59, 85), top.window);
    try testing.expectEqual(rc(0, 87, 62, 1000), top.list);
    // Wider than the taskbar: pinned to its left edge.
    const wide = Classic.place(.{ .band = band, .list = list, .size = .{ 80, 45 }, .horizontal = false }).?;
    try testing.expectEqual(0, wide.window.left);
}

test "windows 11: next to the notification area" {
    const tb = rc(0, 1032, 1920, 1080);
    const base: Win11.Input = .{
        .taskbar = tb,
        .notify = rc(1700, 1032, 1920, 1080),
        .start = rc(700, 1032, 748, 1080),
        .size = .{ 100, 36 },
        .widgets_space = 160,
        .clock_space = 280,
    };
    try testing.expectEqual(rc(1598, 6, 1698, 42), Win11.place(base));

    // No notification area found: leave room for the clock.
    var in = base;
    in.notify = null;
    try testing.expectEqual(rc(1538, 6, 1638, 42), Win11.place(in));
    in.notify = rc(0, 0, 0, 0);
    try testing.expectEqual(rc(1538, 6, 1638, 42), Win11.place(in));

    // Left-aligned icons with widgets: the widgets button is on the right.
    in = base;
    in.centered = false;
    in.widgets = true;
    try testing.expectEqual(rc(1438, 6, 1538, 42), Win11.place(in));
    // Left-aligned icons ignore "on the left".
    in.widgets = false;
    in.on_left = true;
    try testing.expectEqual(Win11.place(base), Win11.place(in));
}

test "windows 11: at the left end" {
    const tb = rc(0, 1032, 1920, 1080);
    var in: Win11.Input = .{
        .taskbar = tb,
        .notify = rc(1700, 1032, 1920, 1080),
        .start = rc(700, 1032, 748, 1080),
        .size = .{ 100, 36 },
        .on_left = true,
        .widgets_space = 160,
        .clock_space = 280,
    };
    try testing.expectEqual(rc(2, 6, 102, 42), Win11.place(in));
    in.widgets = true;
    try testing.expectEqual(rc(162, 6, 262, 42), Win11.place(in));
    in.next_to_start = true;
    try testing.expectEqual(rc(598, 6, 698, 42), Win11.place(in));
}

test "windows 11: vertical position and limits" {
    // A touch taskbar taller than the icon row: centred on the row, which
    // is at the bottom.
    const in: Win11.Input = .{
        .taskbar = rc(0, 1000, 1920, 1080),
        .notify = rc(1700, 1032, 1920, 1080),
        .start = rc(700, 1032, 748, 1080),
        .size = .{ 100, 36 },
        .widgets_space = 160,
        .clock_space = 280,
        .offset_y = -1,
    };
    try testing.expectEqual(6 + 32 - 1, Win11.place(in).top);
    // A huge offset cannot push it off the taskbar sideways.
    var far = in;
    far.offset_x = 5000;
    try testing.expectEqual(1820, Win11.place(far).left);
    far.offset_x = -5000;
    try testing.expectEqual(0, Win11.place(far).left);
}
