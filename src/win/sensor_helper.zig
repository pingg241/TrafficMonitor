//! The elevated half of temperature reading: `TrafficMonitor.exe
//! --sensor-helper`, started by the scheduled task the user approved once.
//! It owns the PawnIO handle and answers one fixed request on a named pipe
//! that only the same user can open. It exits a minute after the last
//! client leaves.
//!
//! `--fake-sensor` answers with a made-up reading instead (CI), and
//! `--sensor-probe <SID>` connects as a client and reports how that went
//! (CI checks that another user is refused).

const std = @import("std");
const core = @import("core");
const w = @import("w32.zig");
const pawnio = @import("pawnio.zig");
const sensor = core.sensor;

const log = std.log.scoped(.sensor);

pub const fake_celsius: f32 = 42.5;
const idle_exit_ms = 60_000;
/// The fake helper (self-tests) should not outlive the test by much.
const fake_idle_exit_ms = 5_000;
const client_silence_ms = 30_000;

// --- Who we are ---------------------------------------------------------------

/// The current user's SID as text ("S-1-5-21-...").
pub fn userSid(buf: []u8) ?[]const u8 {
    var token: w.HANDLE = undefined;
    if (w.OpenProcessToken(w.GetCurrentProcess(), w.TOKEN_QUERY, &token) == 0) return null;
    defer _ = w.CloseHandle(token);
    var info: [256]u8 align(8) = undefined;
    var len: u32 = 0;
    if (w.GetTokenInformation(token, w.TokenUser, &info, info.len, &len) == 0) return null;
    const user: *const w.SID_AND_ATTRIBUTES = @ptrCast(&info);
    var str: ?[*:0]u16 = null;
    if (w.ConvertSidToStringSidW(user.Sid, &str) == 0) return null;
    defer _ = w.LocalFree(str);
    const s = std.mem.span(str.?);
    if (s.len > buf.len) return null;
    for (s, 0..) |c, i| {
        if (c > 0x7F) return null;
        buf[i] = @intCast(c);
    }
    return buf[0..s.len];
}

pub fn isElevated() bool {
    var token: w.HANDLE = undefined;
    if (w.OpenProcessToken(w.GetCurrentProcess(), w.TOKEN_QUERY, &token) == 0) return false;
    defer _ = w.CloseHandle(token);
    var elevated: u32 = 0;
    var len: u32 = 0;
    if (w.GetTokenInformation(token, w.TokenElevation, &elevated, 4, &len) == 0) return false;
    return elevated != 0;
}

/// `\\.\pipe\TrafficMonitorSensor-<SID>` for this user (or `sid`).
pub fn pipeName(buf: *[200]u16, sid_override: ?[]const u8) ?[:0]const u16 {
    var sid_buf: [184]u8 = undefined;
    const sid = sid_override orelse (userSid(&sid_buf) orelse return null);
    var name_buf: [200]u8 = undefined;
    const name = sensor.pipeName(&name_buf, sid) catch return null;
    const n = std.unicode.utf8ToUtf16Le(buf[0 .. buf.len - 1], name) catch return null;
    buf[n] = 0;
    return buf[0..n :0];
}

// --- Server --------------------------------------------------------------------

const Backend = union(enum) {
    fake,
    real: struct { dir: []const u16, reader: ?pawnio.Reader = null, failed: ?sensor.Status = null },

    fn read(b: *Backend) sensor.Reply {
        switch (b.*) {
            .fake => return .withTemp(.fake, fake_celsius),
            .real => |*r| {
                if (r.reader == null and r.failed == null) {
                    r.reader = pawnio.Reader.open(r.dir) catch |e| blk: {
                        r.failed = switch (e) {
                            error.Unsupported => .unsupported_cpu,
                            error.NoDriver => .no_driver,
                            error.ModuleMissing => .module_missing,
                            error.ModuleBadHash => .module_bad_hash,
                            error.ModuleRefused => .module_refused,
                        };
                        log.warn("no temperature: {t}", .{r.failed.?});
                        break :blk null;
                    };
                }
                if (r.reader) |*rd| return rd.read();
                return .failed(r.failed.?);
            },
        }
    }

    fn deinit(b: *Backend) void {
        switch (b.*) {
            .fake => {},
            .real => |*r| if (r.reader) |*rd| rd.close(),
        }
    }
};

/// Runs the helper until it has been idle for a minute. `dir` is the
/// program's folder. Returns the process exit code.
pub fn run(dir: []const u16, fake: bool) u8 {
    if (!fake and !isElevated()) {
        log.err("the sensor helper must run elevated", .{});
        return 5;
    }
    var name_buf: [200]u16 = undefined;
    const name = pipeName(&name_buf, null) orelse return 3;
    var sid_buf: [184]u8 = undefined;
    const sid = userSid(&sid_buf) orelse return 3;

    // Only this user (and SYSTEM) may open it; the label lets the user's
    // normal, non-elevated processes write to an elevated helper's pipe.
    var sddl_buf: [320]u8 = undefined;
    const sddl = std.fmt.bufPrint(&sddl_buf, "D:P(A;;GA;;;SY)(A;;GRGW;;;{s})S:(ML;;NW;;;ME)", .{sid}) catch return 3;
    var sddl_w: [320:0]u16 = undefined;
    const sn = std.unicode.utf8ToUtf16Le(&sddl_w, sddl) catch return 3;
    sddl_w[sn] = 0;
    var sd: ?*anyopaque = null;
    if (w.ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl_w[0..sn :0], w.SDDL_REVISION_1, &sd, null) == 0) {
        log.err("security descriptor: error {d}", .{w.GetLastError()});
        return 3;
    }
    defer _ = w.LocalFree(sd);
    var sa: w.SECURITY_ATTRIBUTES = .{ .lpSecurityDescriptor = sd };

    // One instance, created first: if anyone else already holds the name
    // this fails instead of sharing it.
    const pipe = w.CreateNamedPipeW(
        name,
        w.PIPE_ACCESS_DUPLEX | w.FILE_FLAG_FIRST_PIPE_INSTANCE | w.FILE_FLAG_OVERLAPPED,
        w.PIPE_TYPE_MESSAGE | w.PIPE_READMODE_MESSAGE | w.PIPE_REJECT_REMOTE_CLIENTS,
        1,
        @sizeOf(sensor.Reply),
        @sizeOf(sensor.Request),
        0,
        &sa,
    );
    if (pipe == w.INVALID_HANDLE_VALUE) {
        const err = w.GetLastError();
        log.info("sensor pipe not created (error {d}); another helper is running?", .{err});
        return if (err == w.ERROR_ACCESS_DENIED) 0 else 3;
    }
    defer _ = w.CloseHandle(pipe);
    const event = w.CreateEventW(null, w.TRUE, w.FALSE, null) orelse return 3;
    defer _ = w.CloseHandle(event);

    var backend: Backend = if (fake) .fake else .{ .real = .{ .dir = dir } };
    defer backend.deinit();
    log.info("sensor helper ready ({s})", .{if (fake) "fake" else "PawnIO"});

    while (true) {
        if (!waitForClient(pipe, event, if (fake) fake_idle_exit_ms else idle_exit_ms)) break;
        serve(pipe, event, &backend);
        _ = w.DisconnectNamedPipe(pipe);
    }
    log.info("sensor helper idle, exiting", .{});
    return 0;
}

fn waitForClient(pipe: w.HANDLE, event: w.HANDLE, idle_ms: u32) bool {
    var ov: w.OVERLAPPED = .{ .hEvent = event };
    _ = w.ResetEvent(event);
    if (w.ConnectNamedPipe(pipe, &ov) != 0) return true;
    switch (w.GetLastError()) {
        w.ERROR_PIPE_CONNECTED => return true,
        w.ERROR_IO_PENDING => {},
        else => return false,
    }
    if (w.WaitForSingleObject(event, idle_ms) != w.WAIT_OBJECT_0) {
        _ = w.CancelIo(pipe);
        var n: u32 = 0;
        _ = w.GetOverlappedResult(pipe, &ov, &n, w.TRUE);
        return false;
    }
    var n: u32 = 0;
    return w.GetOverlappedResult(pipe, &ov, &n, w.FALSE) != 0;
}

/// Answers requests until the client leaves, goes quiet or sends anything
/// that is not exactly a request.
fn serve(pipe: w.HANDLE, event: w.HANDLE, backend: *Backend) void {
    while (true) {
        // One byte more than a request, so a longer message shows up.
        var buf: [@sizeOf(sensor.Request) + 1]u8 = undefined;
        const n = overlappedIo(pipe, event, .read, &buf, client_silence_ms) orelse return;
        const req = sensor.Request.decode(buf[0..n]) orelse {
            log.warn("sensor helper: malformed request ({d} bytes), client dropped", .{n});
            return;
        };
        _ = req;
        var reply = backend.read().encode();
        if (overlappedIo(pipe, event, .write, &reply, 5000) == null) return;
    }
}

const Dir = enum { read, write };

/// Bytes transferred, or null on error, timeout or a message too long.
fn overlappedIo(h: w.HANDLE, event: w.HANDLE, dir: Dir, buf: []u8, timeout_ms: u32) ?usize {
    var ov: w.OVERLAPPED = .{ .hEvent = event };
    _ = w.ResetEvent(event);
    var n: u32 = 0;
    const ok = switch (dir) {
        .read => w.ReadFile(h, buf.ptr, @intCast(buf.len), null, &ov),
        .write => w.WriteFile(h, buf.ptr, @intCast(buf.len), null, @ptrCast(&ov)),
    };
    if (ok == 0) {
        const err = w.GetLastError();
        if (err != w.ERROR_IO_PENDING) return null;
        if (w.WaitForSingleObject(event, timeout_ms) != w.WAIT_OBJECT_0) {
            _ = w.CancelIo(h);
            _ = w.GetOverlappedResult(h, &ov, &n, w.TRUE);
            return null;
        }
    }
    if (w.GetOverlappedResult(h, &ov, &n, w.FALSE) == 0) return null; // includes ERROR_MORE_DATA
    return n;
}

// --- Client --------------------------------------------------------------------

pub const ConnectError = error{ NotRunning, Busy, AccessDenied, NotOurs, Failed };

/// A connection to the helper, made by the app (or the probe).
pub const Connection = struct {
    pipe: w.HANDLE,
    event: w.HANDLE,

    /// Connects and checks that the other end is this very program: a
    /// pipe of the same name made by anything else is not trusted.
    pub fn open(name: [:0]const u16, own_exe: ?[]const u16) ConnectError!Connection {
        const h = w.CreateFileW(
            name,
            w.GENERIC_READ | w.GENERIC_WRITE,
            0,
            null,
            w.OPEN_EXISTING,
            w.FILE_FLAG_OVERLAPPED | w.SECURITY_SQOS_PRESENT | w.SECURITY_IDENTIFICATION,
            null,
        );
        if (h == w.INVALID_HANDLE_VALUE) return switch (w.GetLastError()) {
            w.ERROR_FILE_NOT_FOUND => error.NotRunning,
            w.ERROR_PIPE_BUSY => error.Busy,
            w.ERROR_ACCESS_DENIED => error.AccessDenied,
            else => error.Failed,
        };
        errdefer _ = w.CloseHandle(h);
        var mode: u32 = w.PIPE_READMODE_MESSAGE;
        if (w.SetNamedPipeHandleState(h, &mode, null, null) == 0) return error.Failed;
        if (own_exe) |exe| if (!serverIs(h, exe)) return error.NotOurs;
        const event = w.CreateEventW(null, w.TRUE, w.FALSE, null) orelse return error.Failed;
        return .{ .pipe = h, .event = event };
    }

    pub fn close(c: Connection) void {
        _ = w.CloseHandle(c.pipe);
        _ = w.CloseHandle(c.event);
    }

    /// One request and its reply, within `timeout_ms`.
    pub fn request(c: Connection, timeout_ms: u32) ?sensor.Reply {
        const req = (sensor.Request{}).encode();
        if (overlappedIo(c.pipe, c.event, .write, @constCast(&req), timeout_ms) == null) return null;
        var buf: [@sizeOf(sensor.Reply) + 1]u8 = undefined;
        const n = overlappedIo(c.pipe, c.event, .read, &buf, timeout_ms) orelse return null;
        return sensor.Reply.decode(buf[0..n]);
    }

    /// Sends raw bytes (tests: a malformed request must cost the client
    /// its connection and nothing else).
    pub fn sendRaw(c: Connection, bytes: []const u8) bool {
        return overlappedIo(c.pipe, c.event, .write, @constCast(bytes), 2000) != null;
    }
};

fn serverIs(pipe: w.HANDLE, exe: []const u16) bool {
    var pid: u32 = 0;
    if (w.GetNamedPipeServerProcessId(pipe, &pid) == 0) return false;
    const p = w.OpenProcess(w.PROCESS_QUERY_LIMITED_INFORMATION, w.FALSE, pid) orelse return false;
    defer _ = w.CloseHandle(p);
    var buf: [1024]u16 = undefined;
    var len: u32 = buf.len;
    if (w.QueryFullProcessImageNameW(p, 0, &buf, &len) == 0) return false;
    return pathEql(buf[0..len], exe);
}

/// Windows paths compare without regard to ASCII case.
pub fn pathEql(a: []const u16, b: []const u16) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        const lx = if (x >= 'A' and x <= 'Z') x + 32 else x;
        const ly = if (y >= 'A' and y <= 'Z') y + 32 else y;
        if (lx != ly) return false;
    }
    return true;
}

/// `--sensor-probe <SID>`: 0 got a reading, 2 no helper, 5 refused,
/// 3 anything else.
pub fn probe(sid: []const u8) u8 {
    var name_buf: [200]u16 = undefined;
    const name = pipeName(&name_buf, sid) orelse return 3;
    const conn = Connection.open(name, null) catch |e| {
        log.info("probe: {t}", .{e});
        return switch (e) {
            error.NotRunning => 2,
            error.AccessDenied => 5,
            else => 3,
        };
    };
    defer conn.close();
    const r = conn.request(3000) orelse return 3;
    log.info("probe: reply {t} {d} source {t}", .{ r.status, r.cpu_centi, r.source });
    return if (r.status == .ok) 0 else 3;
}

test "path comparison ignores case" {
    const L = std.unicode.utf8ToUtf16LeStringLiteral;
    try std.testing.expect(pathEql(L("C:\\Tools\\TM.exe"), L("c:\\tools\\tm.EXE")));
    try std.testing.expect(!pathEql(L("C:\\Tools\\TM.exe"), L("C:\\Tool\\TM.exe")));
}

test "pipe name for an explicit SID" {
    var buf: [200]u16 = undefined;
    const n = pipeName(&buf, "S-1-5-21-7").?;
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("\\\\.\\pipe\\TrafficMonitorSensor-S-1-5-21-7"), n);
}
