//! The app's side of temperature reading. Each sample it asks the elevated
//! helper over the pipe; when the helper is not running it starts it
//! through the scheduled task; when there is no driver it falls back to
//! the ACPI thermal zones (often coarse or fixed, so shown as such).
//!
//! Registering the task needs administrator rights once, behind the
//! user's UAC prompt; starting it afterwards does not.

const std = @import("std");
const core = @import("core");
const w = @import("w32.zig");
const platform = @import("platform.zig");
const helper = @import("sensor_helper.zig");
const sensor = core.sensor;
const L = w.L;

const log = std.log.scoped(.sensor);

pub const State = enum {
    /// Not asked for.
    off,
    /// PawnIO is not installed.
    no_driver,
    /// PawnIO is there but reading is not allowed yet (no task).
    not_registered,
    /// The task points at another copy of the program.
    moved,
    /// The helper is being started.
    starting,
    /// Reading through the helper.
    ok,
    /// The helper answered with a failure (`failure`).
    failed,
    /// The helper could not be reached or was not this program.
    unreachable_helper,
};

pub const Mode = enum { real, fake };

const launch_every_ns = 30 * std.time.ns_per_s;
const fake_launch_every_ns = 5 * std.time.ns_per_s;

pub const Temps = struct {
    mode: Mode,
    exe_buf: [1024]u16 = undefined,
    exe_len: usize = 0,
    name_buf: [200]u16 = undefined,
    name_len: usize = 0,
    conn: ?helper.Connection = null,
    state: State = .off,
    failure: sensor.Status = .ok,
    source: sensor.Source = .none,
    celsius: ?f32 = null,
    last_launch_ns: ?u64 = null,
    launch: ?w.HANDLE = null,
    acpi: ?Acpi = null,
    acpi_tried: bool = false,
    /// From settings: the program path the task was registered for.
    registered_exe: []const u8 = "",
    replies: u32 = 0,

    pub fn init(mode: Mode) Temps {
        var t: Temps = .{ .mode = mode };
        if (platform.exePath(&t.exe_buf)) |p| t.exe_len = p.len;
        if (helper.pipeName(&t.name_buf, null)) |n| t.name_len = n.len;
        return t;
    }

    pub fn deinit(t: *Temps) void {
        t.disconnect();
        if (t.launch) |h| _ = w.CloseHandle(h);
        t.launch = null;
        if (t.acpi) |*a| a.close();
        t.acpi = null;
    }

    fn exe(t: *const Temps) []const u16 {
        return t.exe_buf[0..t.exe_len];
    }

    fn disconnect(t: *Temps) void {
        if (t.conn) |c| c.close();
        t.conn = null;
    }

    /// Once per sample while temperature is shown.
    pub fn tick(t: *Temps, now_ns: u64) void {
        t.step(now_ns);
        if (t.state != .ok) t.readAcpi();
    }

    fn step(t: *Temps, now_ns: u64) void {
        if (t.name_len == 0 or t.exe_len == 0) {
            t.state = .unreachable_helper;
            return;
        }
        t.reapLaunch();
        if (t.conn == null) {
            const name = t.name_buf[0..t.name_len :0];
            t.conn = helper.Connection.open(name, t.exe()) catch |e| blk: {
                switch (e) {
                    error.NotRunning => t.startHelper(now_ns),
                    error.Busy => {},
                    error.AccessDenied, error.NotOurs, error.Failed => {
                        log.warn("sensor helper not usable: {t}", .{e});
                        t.state = .unreachable_helper;
                    },
                }
                break :blk null;
            };
        }
        const c = t.conn orelse return;
        const r = c.request(300) orelse {
            // The helper went away (or hung): start over next time.
            t.disconnect();
            t.state = .starting;
            return;
        };
        t.replies += 1;
        if (r.celsius()) |deg| {
            t.state = .ok;
            t.celsius = deg;
            t.source = r.source;
        } else {
            t.failure = r.status;
            t.state = if (r.status == .no_driver) .no_driver else .failed;
        }
    }

    /// No reading from the helper: the ACPI zones if there are any.
    fn readAcpi(t: *Temps) void {
        if (!t.acpi_tried) {
            t.acpi_tried = true;
            t.acpi = Acpi.open();
        }
        t.celsius = if (t.acpi) |*a| a.read() else null;
        t.source = if (t.celsius != null) .acpi else .none;
    }

    fn startHelper(t: *Temps, now_ns: u64) void {
        const every: u64 = if (t.mode == .fake) fake_launch_every_ns else launch_every_ns;
        if (t.last_launch_ns) |last| if (now_ns -% last < every) return;
        if (t.launch != null) return;
        switch (t.mode) {
            .fake => {
                t.last_launch_ns = now_ns;
                t.launch = spawn(t.exe(), "--sensor-helper --fake-sensor");
                t.state = .starting;
            },
            .real => {
                if (!pawnioInstalled()) {
                    t.state = .no_driver;
                    return;
                }
                if (t.registered_exe.len == 0) {
                    t.state = .not_registered;
                    return;
                }
                if (!t.registeredHere()) {
                    t.state = .moved;
                    return;
                }
                t.last_launch_ns = now_ns;
                var sid_buf: [184]u8 = undefined;
                const sid = helper.userSid(&sid_buf) orelse return;
                var name_buf: [256]u8 = undefined;
                const task = sensor.taskName(&name_buf, sid) catch return;
                var args_buf: [320]u8 = undefined;
                const args = std.fmt.bufPrint(&args_buf, "/Run /TN \"{s}\"", .{task}) catch return;
                var sys: [300]u16 = undefined;
                const schtasks = systemTool(&sys, "schtasks.exe") orelse return;
                t.launch = spawn(schtasks, args);
                t.state = .starting;
            },
        }
    }

    /// The task runs `schtasks /Run`; a non-zero exit means it is gone.
    fn reapLaunch(t: *Temps) void {
        const h = t.launch orelse return;
        var code: u32 = 0;
        if (w.GetExitCodeProcess(h, &code) == 0 or code == w.STILL_ACTIVE) return;
        _ = w.CloseHandle(h);
        t.launch = null;
        if (t.mode == .real and code != 0) {
            log.warn("starting the sensor task failed ({d})", .{code});
            t.state = .not_registered;
        }
    }

    fn registeredHere(t: *const Temps) bool {
        var buf: [1024]u16 = undefined;
        const n = std.unicode.utf8ToUtf16Le(&buf, t.registered_exe) catch return false;
        return helper.pathEql(buf[0..n], t.exe());
    }
};

/// Whether PawnIO's installer has registered it (as its own uninstaller
/// entry says); the device itself is only opened by the helper.
pub fn pawnioInstalled() bool {
    var val: [64]u16 = undefined;
    var size: u32 = @sizeOf(@TypeOf(val));
    return w.RegGetValueW(
        w.HKEY_LOCAL_MACHINE,
        L("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\PawnIO"),
        L("DisplayVersion"),
        w.RRF_RT_REG_SZ,
        null,
        &val,
        &size,
    ) == w.ERROR_SUCCESS;
}

/// `<system32>\<name>`, never a copy found on the search path.
fn systemTool(buf: *[300]u16, comptime name: []const u8) ?[]const u16 {
    const n = w.GetSystemDirectoryW(buf, 260);
    if (n == 0 or n >= 260) return null;
    const tail = L("\\" ++ name);
    @memcpy(buf[n..][0..tail.len], tail);
    return buf[0 .. n + tail.len];
}

/// Starts `"<exe>" <args>` without a window; returns its process handle.
fn spawn(exe: []const u16, args: []const u8) ?w.HANDLE {
    var cmd: [1600:0]u16 = undefined;
    var i: usize = 0;
    cmd[i] = '"';
    i += 1;
    if (exe.len + args.len + 4 > cmd.len) return null;
    @memcpy(cmd[i..][0..exe.len], exe);
    i += exe.len;
    cmd[i] = '"';
    cmd[i + 1] = ' ';
    i += 2;
    i += std.unicode.utf8ToUtf16Le(cmd[i .. cmd.len - 1], args) catch return null;
    cmd[i] = 0;
    var app: [1100:0]u16 = undefined;
    @memcpy(app[0..exe.len], exe);
    app[exe.len] = 0;
    var si: w.STARTUPINFOW = .{};
    var pi: w.PROCESS_INFORMATION = .{};
    if (w.CreateProcessW(app[0..exe.len :0], cmd[0..i :0], null, null, w.FALSE, w.CREATE_NO_WINDOW, null, null, &si, &pi) == 0) {
        log.warn("could not start helper (error {d})", .{w.GetLastError()});
        return null;
    }
    if (pi.hThread) |t| _ = w.CloseHandle(t);
    return pi.hProcess;
}

// --- Registering the task ---------------------------------------------------------

pub const TaskResult = enum { done, cancelled, failed };

/// Creates (or replaces) the task for this program, asking for
/// administrator rights. `xml_path` is a scratch file in the config folder.
pub fn registerTask(gpa: std.mem.Allocator, xml_dir: []const u8) TaskResult {
    var exe_buf: [1024]u16 = undefined;
    const exe = platform.exePath(&exe_buf) orelse return .failed;
    var exe_utf8: [3100]u8 = undefined;
    const exe_n = std.unicode.wtf16LeToWtf8(&exe_utf8, exe);
    var sid_buf: [184]u8 = undefined;
    const sid = helper.userSid(&sid_buf) orelse return .failed;

    var xml: std.Io.Writer.Allocating = .init(gpa);
    defer xml.deinit();
    sensor.taskXml(&xml.writer, sid, exe_utf8[0..exe_n]) catch return .failed;

    const path = std.fs.path.join(gpa, &.{ xml_dir, "sensor-task.xml" }) catch return .failed;
    defer gpa.free(path);
    const path_w = std.unicode.wtf8ToWtf16LeAllocZ(gpa, path) catch return .failed;
    defer gpa.free(path_w);
    if (!writeUtf16File(gpa, path_w, xml.written())) return .failed;
    defer _ = w.DeleteFileW(path_w);

    var name_buf: [256]u8 = undefined;
    const task = sensor.taskName(&name_buf, sid) catch return .failed;
    var args_buf: [1400]u8 = undefined;
    const args = std.fmt.bufPrint(&args_buf, "/Create /F /TN \"{s}\" /XML \"{s}\"", .{ task, path }) catch return .failed;
    return runElevated(gpa, args);
}

/// Removes the task (administrator rights again).
pub fn unregisterTask(gpa: std.mem.Allocator) TaskResult {
    var sid_buf: [184]u8 = undefined;
    const sid = helper.userSid(&sid_buf) orelse return .failed;
    var name_buf: [256]u8 = undefined;
    const task = sensor.taskName(&name_buf, sid) catch return .failed;
    var args_buf: [320]u8 = undefined;
    const args = std.fmt.bufPrint(&args_buf, "/Delete /F /TN \"{s}\"", .{task}) catch return .failed;
    return runElevated(gpa, args);
}

fn runElevated(gpa: std.mem.Allocator, args: []const u8) TaskResult {
    var sys: [300]u16 = undefined;
    const tool = systemTool(&sys, "schtasks.exe") orelse return .failed;
    var tool_z: [300:0]u16 = undefined;
    @memcpy(tool_z[0..tool.len], tool);
    tool_z[tool.len] = 0;
    const args_w = std.unicode.wtf8ToWtf16LeAllocZ(gpa, args) catch return .failed;
    defer gpa.free(args_w);
    var info: w.SHELLEXECUTEINFOW = .{
        .fMask = w.SEE_MASK_NOCLOSEPROCESS | w.SEE_MASK_NOASYNC,
        .lpVerb = L("runas"),
        .lpFile = tool_z[0..tool.len :0],
        .lpParameters = args_w,
        .nShow = w.SW_HIDE,
    };
    if (w.ShellExecuteExW(&info) == 0) {
        const err = w.GetLastError();
        log.info("schtasks not run (error {d})", .{err});
        return if (err == 1223) .cancelled else .failed; // ERROR_CANCELLED
    }
    const h = info.hProcess orelse return .failed;
    defer _ = w.CloseHandle(h);
    if (w.WaitForSingleObject(h, 30_000) != w.WAIT_OBJECT_0) return .failed;
    var code: u32 = 1;
    _ = w.GetExitCodeProcess(h, &code);
    log.info("schtasks {s}: exit {d}", .{ args[0..@min(args.len, 7)], code });
    return if (code == 0) .done else .failed;
}

fn writeUtf16File(gpa: std.mem.Allocator, path: [:0]const u16, text: []const u8) bool {
    const wide = std.unicode.wtf8ToWtf16LeAlloc(gpa, text) catch return false;
    defer gpa.free(wide);
    const h = w.CreateFileW(path, w.GENERIC_WRITE, 0, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h == w.INVALID_HANDLE_VALUE) return false;
    defer _ = w.CloseHandle(h);
    const bom = [_]u8{ 0xFF, 0xFE };
    if (w.WriteFile(h, &bom, 2, null, null) == 0) return false;
    const bytes = std.mem.sliceAsBytes(wide);
    return w.WriteFile(h, bytes.ptr, @intCast(bytes.len), null, null) != 0;
}

/// Opens https://pawnio.eu, where the user installs the driver themselves.
pub fn openDriverPage() void {
    _ = w.ShellExecuteW(null, L("open"), L("https://pawnio.eu"), null, null, w.SW_SHOWNORMAL);
}

// --- ACPI thermal zones (no driver) -------------------------------------------------

const Acpi = struct {
    query: *anyopaque,
    counter: *anyopaque,

    fn open() ?Acpi {
        var q: ?*anyopaque = null;
        if (w.PdhOpenQueryW(null, 0, &q) != 0) return null;
        var c: ?*anyopaque = null;
        if (w.PdhAddEnglishCounterW(q.?, L("\\Thermal Zone Information(*)\\Temperature"), 0, &c) != 0) {
            _ = w.PdhCloseQuery(q.?);
            return null;
        }
        _ = w.PdhCollectQueryData(q.?);
        return .{ .query = q.?, .counter = c.? };
    }

    fn close(a: *Acpi) void {
        _ = w.PdhCloseQuery(a.query);
    }

    /// The hottest zone, or null.
    fn read(a: *Acpi) ?f32 {
        if (w.PdhCollectQueryData(a.query) != 0) return null;
        var buf_items: [4096]u8 align(8) = undefined;
        var size: u32 = buf_items.len;
        var count: u32 = 0;
        const arr: [*]w.PDH_FMT_COUNTERVALUE_ITEM_W = @ptrCast(&buf_items);
        if (w.PdhGetFormattedCounterArrayW(a.counter, w.PDH_FMT_DOUBLE, &size, &count, arr) != 0) return null;
        var best: ?f32 = null;
        for (arr[0..count]) |it| {
            if (it.CStatus != 0) continue;
            if (sensor.acpiCelsius(it.doubleValue)) |c| best = if (best) |b| @max(b, c) else c;
        }
        return best;
    }
};
