//! Loading and saving config.ini and history_traffic.dat.
//!
//! Files are written to a temporary file first and then moved over the
//! old one, so a crash or power loss in the middle of a save can no longer
//! leave a truncated history file behind.

const std = @import("std");
const Io = std.Io;
const History = @import("history.zig").History;
const Date = @import("history.zig").Date;
const Ini = @import("ini.zig").Ini;

pub const config_file = "config.ini";
pub const history_file = "history_traffic.dat";

/// Generous upper bound: ~30 years of daily records is about 1 MB.
const max_file_size: Io.Limit = .limited(16 * 1024 * 1024);

/// Reads a whole file; `null` when it does not exist.
pub fn readOptional(io: Io, dir: Io.Dir, name: []const u8, gpa: std.mem.Allocator) !?[]u8 {
    return dir.readFileAlloc(io, name, gpa, max_file_size) catch |err| switch (err) {
        error.FileNotFound => null,
        else => |e| e,
    };
}

pub fn writeAtomic(io: Io, dir: Io.Dir, name: []const u8, bytes: []const u8) !void {
    var af = try dir.createFileAtomic(io, name, .{ .replace = true });
    defer af.deinit(io);
    try af.file.writeStreamingAll(io, bytes);
    try af.replace(io);
}

pub fn loadHistory(io: Io, dir: Io.Dir, gpa: std.mem.Allocator, today: Date) !History {
    const text = try readOptional(io, dir, history_file, gpa) orelse return .{};
    defer gpa.free(text);
    return History.parse(gpa, text, today);
}

pub fn saveHistory(io: Io, dir: Io.Dir, gpa: std.mem.Allocator, h: *History) !void {
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    h.write(&out.writer) catch return error.OutOfMemory;
    try writeAtomic(io, dir, history_file, out.written());
    h.dirty = false;
}

pub fn loadIni(io: Io, dir: Io.Dir, gpa: std.mem.Allocator) !Ini {
    const text = try readOptional(io, dir, config_file, gpa) orelse return .init(gpa);
    defer gpa.free(text);
    return Ini.parse(gpa, text);
}

pub fn saveIni(io: Io, dir: Io.Dir, gpa: std.mem.Allocator, ini: *const Ini) !void {
    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    ini.write(&out.writer) catch return error.OutOfMemory;
    try writeAtomic(io, dir, config_file, out.written());
}

const testing = std.testing;

test "history survives a save and load" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const today: Date = .{ .year = 2026, .month = 12, .day = 3 };

    var h = try loadHistory(testing.io, tmp.dir, testing.allocator, today);
    defer h.deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), h.records.items.len);

    try h.add(testing.allocator, today, 10 * 1024, 20 * 1024);
    try saveHistory(testing.io, tmp.dir, testing.allocator, &h);
    try testing.expect(!h.dirty);
    // Saving twice replaces the file.
    try h.add(testing.allocator, today, 1024, 0);
    try saveHistory(testing.io, tmp.dir, testing.allocator, &h);

    var back = try loadHistory(testing.io, tmp.dir, testing.allocator, today);
    defer back.deinit(testing.allocator);
    try testing.expectEqual(@as(u64, 11), back.get(today).?.up_kib);
    try testing.expectEqual(@as(u64, 20), back.get(today).?.down_kib);
}

test "config survives a save and load" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var ini = try loadIni(testing.io, tmp.dir, testing.allocator);
    defer ini.deinit();
    try ini.set("config", "transparency", "77");
    try saveIni(testing.io, tmp.dir, testing.allocator, &ini);

    var back = try loadIni(testing.io, tmp.dir, testing.allocator);
    defer back.deinit();
    try testing.expectEqualStrings("77", back.get("config", "transparency").?);
}
