//! A small INI document that keeps every line it does not touch, so keys
//! written by the old C++ version (taskbar window, skins, plugins...) are
//! preserved when the new version saves its own settings.

const std = @import("std");

const Line = union(enum) {
    section: []const u8,
    pair: struct { key: []const u8, value: []const u8 },
    /// Comments, blank lines and anything unparseable, kept verbatim.
    other: []const u8,
};

pub const Ini = struct {
    arena: std.heap.ArenaAllocator,
    lines: std.ArrayList(Line) = .empty,

    pub fn init(gpa: std.mem.Allocator) Ini {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(ini: *Ini) void {
        ini.arena.deinit();
        ini.* = undefined;
    }

    /// Parses `text`. A UTF-8 byte order mark is skipped. The result owns
    /// copies of all strings.
    pub fn parse(gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!Ini {
        var ini: Ini = .init(gpa);
        errdefer ini.deinit();
        const a = ini.arena.allocator();
        const body = if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text[3..] else text;
        var it = std.mem.splitScalar(u8, body, '\n');
        while (it.next()) |raw_line| {
            const raw = std.mem.trimEnd(u8, raw_line, "\r");
            const line = std.mem.trim(u8, raw, " \t");
            const parsed: Line = blk: {
                if (line.len >= 2 and line[0] == '[' and line[line.len - 1] == ']') {
                    break :blk .{ .section = try a.dupe(u8, std.mem.trim(u8, line[1 .. line.len - 1], " \t")) };
                }
                if (line.len > 0 and line[0] != ';' and line[0] != '#') {
                    if (std.mem.indexOfScalar(u8, line, '=')) |eq| {
                        break :blk .{ .pair = .{
                            .key = try a.dupe(u8, std.mem.trim(u8, line[0..eq], " \t")),
                            .value = try a.dupe(u8, std.mem.trim(u8, line[eq + 1 ..], " \t")),
                        } };
                    }
                }
                break :blk .{ .other = try a.dupe(u8, raw) };
            };
            try ini.lines.append(a, parsed);
        }
        // `split` yields an empty last element for a trailing newline.
        if (ini.lines.items.len > 0) {
            const last = ini.lines.items[ini.lines.items.len - 1];
            if (last == .other and last.other.len == 0) _ = ini.lines.pop();
        }
        return ini;
    }

    const Span = struct {
        /// Index of the section header line, or null when absent.
        header: ?usize,
        /// One past the last line belonging to the section.
        end: usize,
    };

    fn sectionSpan(ini: *const Ini, section: []const u8) Span {
        var header: ?usize = null;
        for (ini.lines.items, 0..) |l, i| switch (l) {
            .section => |name| {
                if (header != null) return .{ .header = header, .end = i };
                if (std.ascii.eqlIgnoreCase(name, section)) header = i;
            },
            else => {},
        };
        return .{ .header = header, .end = ini.lines.items.len };
    }

    fn findPair(ini: *const Ini, section: []const u8, key: []const u8) ?usize {
        const span = ini.sectionSpan(section);
        const start = (span.header orelse return null) + 1;
        for (ini.lines.items[start..span.end], start..) |l, i| switch (l) {
            .pair => |p| if (std.ascii.eqlIgnoreCase(p.key, key)) return i,
            else => {},
        };
        return null;
    }

    pub fn get(ini: *const Ini, section: []const u8, key: []const u8) ?[]const u8 {
        const i = ini.findPair(section, key) orelse return null;
        return ini.lines.items[i].pair.value;
    }

    pub fn set(ini: *Ini, section: []const u8, key: []const u8, value: []const u8) error{OutOfMemory}!void {
        const a = ini.arena.allocator();
        if (ini.findPair(section, key)) |i| {
            const p = &ini.lines.items[i].pair;
            if (std.mem.eql(u8, p.value, value)) return;
            p.value = try a.dupe(u8, value);
            return;
        }
        const pair: Line = .{ .pair = .{ .key = try a.dupe(u8, key), .value = try a.dupe(u8, value) } };
        const span = ini.sectionSpan(section);
        if (span.header != null) {
            // Insert after the section's last key, before trailing blanks.
            var at = span.end;
            while (at > span.header.? + 1 and ini.lines.items[at - 1] == .other and
                std.mem.trim(u8, ini.lines.items[at - 1].other, " \t").len == 0) at -= 1;
            try ini.lines.insert(a, at, pair);
        } else {
            try ini.lines.append(a, .{ .section = try a.dupe(u8, section) });
            try ini.lines.append(a, pair);
        }
    }

    pub fn write(ini: *const Ini, w: *std.Io.Writer) std.Io.Writer.Error!void {
        // UTF-8 with BOM, like the old version wrote it.
        try w.writeAll("\xEF\xBB\xBF");
        for (ini.lines.items) |l| {
            switch (l) {
                .section => |s| try w.print("[{s}]", .{s}),
                .pair => |p| try w.print("{s} = {s}", .{ p.key, p.value }),
                .other => |o| try w.writeAll(o),
            }
            try w.writeAll("\r\n");
        }
    }
};

const testing = std.testing;

test "get values, ignoring case and spacing" {
    var ini = try Ini.parse(testing.allocator, "\xEF\xBB\xBF[config]\r\ntransparency = 80\r\nAlways_On_Top=false\r\n; comment\r\n[connection]\r\nconnection_name = Intel(R) Wi-Fi 6\r\n");
    defer ini.deinit();
    try testing.expectEqualStrings("80", ini.get("config", "transparency").?);
    try testing.expectEqualStrings("false", ini.get("CONFIG", "always_on_top").?);
    try testing.expectEqualStrings("Intel(R) Wi-Fi 6", ini.get("connection", "connection_name").?);
    try testing.expectEqual(@as(?[]const u8, null), ini.get("connection", "transparency"));
    try testing.expectEqual(@as(?[]const u8, null), ini.get("missing", "x"));
}

test "set keeps unknown lines and appends where it belongs" {
    var ini = try Ini.parse(testing.allocator, "[config]\na = 1\n\n[task_bar]\nkeep_me = yes\n");
    defer ini.deinit();
    try ini.set("config", "a", "2");
    try ini.set("config", "b", "3");
    try ini.set("new", "c", "4");

    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try ini.write(&out.writer);
    try testing.expectEqualStrings(
        "\xEF\xBB\xBF[config]\r\na = 2\r\nb = 3\r\n\r\n[task_bar]\r\nkeep_me = yes\r\n[new]\r\nc = 4\r\n",
        out.written(),
    );
}

test "parse failure paths do not leak" {
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn f(a: std.mem.Allocator) !void {
            var ini = try Ini.parse(a, "[s]\nk=v\nx\n");
            defer ini.deinit();
            try ini.set("s", "k2", "v2");
        }
    }.f, .{});
}
