//! Asks GitHub for the latest release on a worker thread (WinHTTP), then
//! posts a message to the window. The main thread turns the answer into an
//! outcome with `core.update.decide`. Nothing is downloaded or run: the
//! app only ever opens the release page in the browser.

const std = @import("std");
const w = @import("w32.zig");
const core = @import("core");
const update = core.update;
const L = w.L;

const log = std.log.scoped(.update);

/// GitHub's answer is a few kilobytes; anything much bigger is not it.
const max_body = 512 * 1024;

pub const Fetched = struct {
    /// 0 when no HTTP answer came.
    status: u32 = 0,
    body: std.ArrayList(u8) = .empty,
};

/// One check in flight. Created by `start`; the window gets `msg` when it
/// is done and then calls `finish`.
pub const Check = struct {
    gpa: std.mem.Allocator,
    hwnd: ?w.HWND,
    msg: u32,
    /// Shown as a message box when done (the user asked) rather than only
    /// when there is something new.
    manual: bool,
    /// Sent as wParam, so a late message from a cancelled check is not
    /// taken for a newer one that got the same address.
    id: u32,
    url_path: [200:0]u16 = undefined,
    agent: [64:0]u16 = undefined,
    thread: ?std.Thread = null,
    result: Fetched = .{},
    /// The open WinHTTP handles, closed by `cancel` to stop a slow check.
    lock: w.SRWLOCK = .{},
    handles: [3]?w.HINTERNET = .{ null, null, null },
    cancelled: bool = false,

    pub fn start(gpa: std.mem.Allocator, hwnd: ?w.HWND, msg: u32, id: u32, manual: bool, owner: []const u8, repo: []const u8, version: []const u8) !*Check {
        const c = try gpa.create(Check);
        errdefer gpa.destroy(c);
        c.* = .{ .gpa = gpa, .hwnd = hwnd, .msg = msg, .id = id, .manual = manual };
        var pb: [200]u8 = undefined;
        const path = try std.fmt.bufPrint(&pb, "/repos/{s}/{s}/releases/latest", .{ owner, repo });
        const n = try std.unicode.utf8ToUtf16Le(c.url_path[0 .. c.url_path.len - 1], path);
        c.url_path[n] = 0;
        var ab: [64]u8 = undefined;
        const agent = try std.fmt.bufPrint(&ab, "TrafficMonitor/{s}", .{version});
        const an = try std.unicode.utf8ToUtf16Le(c.agent[0 .. c.agent.len - 1], agent);
        c.agent[an] = 0;
        c.thread = try std.Thread.spawn(.{}, run, .{c});
        return c;
    }

    fn run(c: *Check) void {
        c.fetch() catch |e| log.info("update check: {t}", .{e});
        if (c.hwnd) |h| _ = w.PostMessageW(h, c.msg, c.id, @bitCast(@intFromPtr(c)));
    }

    fn keep(c: *Check, slot: usize, h: w.HINTERNET) error{Cancelled}!void {
        w.AcquireSRWLockExclusive(&c.lock);
        defer w.ReleaseSRWLockExclusive(&c.lock);
        if (c.cancelled) {
            _ = w.WinHttpCloseHandle(h);
            return error.Cancelled;
        }
        c.handles[slot] = h;
    }

    fn closeAll(c: *Check) void {
        w.AcquireSRWLockExclusive(&c.lock);
        defer w.ReleaseSRWLockExclusive(&c.lock);
        // The request first, then what it hangs off.
        for (0..c.handles.len) |i| {
            if (c.handles[2 - i]) |h| _ = w.WinHttpCloseHandle(h);
            c.handles[2 - i] = null;
        }
    }

    fn fetch(c: *Check) !void {
        defer c.closeAll();
        const session = w.WinHttpOpen(&c.agent, w.WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, null, null, 0) orelse
            w.WinHttpOpen(&c.agent, w.WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, null, null, 0) orelse return error.Open;
        try c.keep(0, session);
        _ = w.WinHttpSetTimeouts(session, 5000, 5000, 10000, 10000);
        const conn = w.WinHttpConnect(session, L("api.github.com"), w.INTERNET_DEFAULT_HTTPS_PORT, 0) orelse return error.Connect;
        try c.keep(1, conn);
        const req = w.WinHttpOpenRequest(conn, L("GET"), &c.url_path, null, null, null, w.WINHTTP_FLAG_SECURE) orelse return error.Request;
        try c.keep(2, req);
        const headers = L("Accept: application/vnd.github+json\r\nX-GitHub-Api-Version: 2022-11-28\r\n");
        if (w.WinHttpSendRequest(req, headers, @intCast(headers.len), null, 0, 0, 0) == 0) return error.Send;
        if (w.WinHttpReceiveResponse(req, null) == 0) return error.Receive;
        var status: u32 = 0;
        var len: u32 = @sizeOf(u32);
        if (w.WinHttpQueryHeaders(req, w.WINHTTP_QUERY_STATUS_CODE | w.WINHTTP_QUERY_FLAG_NUMBER, null, &status, &len, null) == 0) return error.Status;
        var buf: [8192]u8 = undefined;
        while (true) {
            var got: u32 = 0;
            if (w.WinHttpReadData(req, &buf, buf.len, &got) == 0) return error.Read;
            if (got == 0) break;
            if (c.result.body.items.len + got > max_body) return error.TooLarge;
            try c.result.body.appendSlice(c.gpa, buf[0..got]);
        }
        c.result.status = status;
    }

    /// Stops a check that is still running (closing its handles makes the
    /// blocked WinHTTP call return) and waits for its thread.
    pub fn cancel(c: *Check) void {
        {
            w.AcquireSRWLockExclusive(&c.lock);
            defer w.ReleaseSRWLockExclusive(&c.lock);
            c.cancelled = true;
        }
        c.closeAll();
        c.join();
    }

    fn join(c: *Check) void {
        if (c.thread) |t| t.join();
        c.thread = null;
    }

    /// After the window got `msg` (or after `cancel`): waits for the
    /// thread, works out the outcome and frees the check. Strings in the
    /// outcome point into `arena`.
    pub fn finish(c: *Check, arena: std.mem.Allocator, current: update.Version) update.Outcome {
        c.join();
        defer c.destroy();
        if (c.result.status == 0) return .{ .failed = .network };
        return update.decide(arena, current, c.result.status, c.result.body.items, update.owner, update.repo);
    }

    pub fn destroy(c: *Check) void {
        c.join();
        c.result.body.deinit(c.gpa);
        c.gpa.destroy(c);
    }
};

/// `--update-test <owner>/<repo>`: one check, synchronously, printed (CI).
/// 0 when GitHub answered (with a release or a 404), 3 otherwise.
pub fn selfTest(gpa: std.mem.Allocator, spec: []const u8, version: []const u8) u8 {
    const slash = std.mem.indexOfScalar(u8, spec, '/') orelse return 64;
    const o = spec[0..slash];
    const r = spec[slash + 1 ..];
    const c = Check.start(gpa, null, 0, 0, true, o, r, version) catch return 3;
    c.join();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const status = c.result.status;
    defer c.destroy();
    if (status == 0) {
        log.info("update test {s}: no answer", .{spec});
        return 3;
    }
    const cur = update.Version.parse(version) orelse return 3;
    const out = update.decide(arena.allocator(), cur, status, c.result.body.items, o, r);
    switch (out) {
        .available => |rel| log.info("update test {s}: HTTP {d}, newer release {s} at {s}", .{ spec, status, rel.tag, rel.page }),
        .up_to_date => |rel| log.info("update test {s}: HTTP {d}, latest {s} is not newer than {s} ({s})", .{ spec, status, rel.tag, version, rel.page }),
        .no_release => log.info("update test {s}: HTTP 404, no release published", .{spec}),
        .failed => |f| {
            log.info("update test {s}: HTTP {d}, {t}", .{ spec, status, f });
            return 3;
        },
    }
    return 0;
}
