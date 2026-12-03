//! TrafficMonitor: a small floating network speed meter for Windows.

const std = @import("std");
const builtin = @import("builtin");
const w = @import("win/w32.zig");
const app_mod = @import("win/app.zig");
const crash = @import("win/crash.zig");
const platform = @import("win/platform.zig");
const sensor_helper = @import("win/sensor_helper.zig");
const pawnio = @import("win/pawnio.zig");
const sensor_client = @import("win/sensor_client.zig");
const update_check = @import("win/update_check.zig");
const build_options = @import("build_options");
const core = @import("core");
const L = w.L;

pub const std_options: std.Options = .{
    .log_level = if (builtin.mode == .debug) .debug else .info,
    // Plugin calls run under a structured exception handler (core/guard.zig);
    // Zig's own handler would run first and end the process instead.
    .enable_segfault_handler = false,
};

/// Panics are written to crash.log too (win/crash.zig).
pub const panic = std.debug.FullPanic(crash.panic);

pub fn main(init: std.process.Init) !u8 {
    // Room to handle a plugin's stack overflow (and the next one).
    core.guard.prepareThread();
    // `--smoke-test <dir>`: self-test with config in <dir>, used by CI.
    // `--crash-test <dir>`: crash on purpose, for the crash report test.
    var smoke_dir: ?[]u8 = null;
    defer if (smoke_dir) |d| init.gpa.free(d);
    var crash_dir: ?[]u8 = null;
    defer if (crash_dir) |d| init.gpa.free(d);
    // `--sensor-helper [--fake-sensor]`: the elevated temperature helper.
    // `--sensor-probe <SID>`: connect to that user's helper (CI).
    // `--pawnio-test`: load PawnIO's Echo module and the CPU module (CI).
    var sensor_mode: enum { none, helper, fake_helper, pawnio_test } = .none;
    var probe_sid: ?[]u8 = null;
    defer if (probe_sid) |p| init.gpa.free(p);
    // `--register-sensor-task <dir>` / `--remove-sensor-task`: what the
    // temperature menu does (one UAC prompt), for CI. 0 done, 1 cancelled,
    // 2 failed.
    var task_dir: ?[]u8 = null;
    defer if (task_dir) |d| init.gpa.free(d);
    var remove_task = false;
    // `--update-test <owner>/<repo>`: ask GitHub for that project's latest
    // release and print what the update check makes of it (CI).
    var update_spec: ?[]u8 = null;
    defer if (update_spec) |d| init.gpa.free(d);
    // `--render-preview <dir>`: draw the window into PNG files.
    var preview_dir: ?[]u8 = null;
    defer if (preview_dir) |d| init.gpa.free(d);
    {
        var it = try init.minimal.args.iterateAllocator(init.gpa);
        defer it.deinit();
        _ = it.skip();
        while (it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--smoke-test")) {
                const d = it.next() orelse return 64;
                smoke_dir = try init.gpa.dupe(u8, d);
            } else if (std.mem.eql(u8, arg, "--crash-test")) {
                const d = it.next() orelse return 64;
                crash_dir = try init.gpa.dupe(u8, d);
            } else if (std.mem.eql(u8, arg, "--sensor-helper")) {
                if (sensor_mode == .none) sensor_mode = .helper;
            } else if (std.mem.eql(u8, arg, "--fake-sensor")) {
                sensor_mode = .fake_helper;
            } else if (std.mem.eql(u8, arg, "--pawnio-test")) {
                sensor_mode = .pawnio_test;
            } else if (std.mem.eql(u8, arg, "--sensor-probe")) {
                const sid = it.next() orelse return 64;
                probe_sid = try init.gpa.dupe(u8, sid);
            } else if (std.mem.eql(u8, arg, "--register-sensor-task")) {
                const d = it.next() orelse return 64;
                task_dir = try init.gpa.dupe(u8, d);
            } else if (std.mem.eql(u8, arg, "--remove-sensor-task")) {
                remove_task = true;
            } else if (std.mem.eql(u8, arg, "--render-preview")) {
                const d = it.next() orelse return 64;
                preview_dir = try init.gpa.dupe(u8, d);
            } else if (std.mem.eql(u8, arg, "--update-test")) {
                const d = it.next() orelse return 64;
                update_spec = try init.gpa.dupe(u8, d);
            }
        }
    }

    if (probe_sid) |sid| return sensor_helper.probe(sid);
    if (preview_dir) |d| return @import("win/preview.zig").run(d);
    if (update_spec) |spec| return update_check.selfTest(init.gpa, spec, build_options.version);
    if (task_dir != null or remove_task) {
        const r = if (task_dir) |d| sensor_client.registerTask(init.gpa, d) else sensor_client.unregisterTask(init.gpa);
        return switch (r) {
            .done => 0,
            .cancelled => 1,
            .failed => 2,
        };
    }
    if (sensor_mode != .none) {
        var exe_buf: [1024]u16 = undefined;
        const exe = platform.exePath(&exe_buf) orelse return 3;
        const dir = exe[0 .. std.mem.lastIndexOfScalar(u16, exe, '\\') orelse return 3];
        return switch (sensor_mode) {
            .helper => sensor_helper.run(dir, false),
            .fake_helper => sensor_helper.run(dir, true),
            .pawnio_test => pawnio.selfTest(dir),
            .none => unreachable,
        };
    }

    // Per-monitor DPI awareness is also declared in the manifest; this call
    // covers being started without it (e.g. `zig build run`).
    if (w.LoadLibraryW(L("user32.dll"))) |user32| {
        if (w.GetProcAddress(user32, "SetProcessDpiAwarenessContext")) |p| {
            const f: w.SetProcessDpiAwarenessContextFn = @ptrCast(p);
            _ = f(w.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        }
    }

    if (crash_dir) |d| {
        crash.install(d);
        crash.crashOnPurpose();
    }
    if (smoke_dir) |d| {
        crash.install(d);
        return smokeTest(init.io, d);
    }

    // One instance per user session: a second start shows the first one.
    const mutex = w.CreateMutexW(null, w.FALSE, L("Local\\TrafficMonitorZig.Instance"));
    defer if (mutex) |m| {
        _ = w.CloseHandle(m);
    };
    if (mutex != null and w.GetLastError() == w.ERROR_ALREADY_EXISTS) {
        if (w.FindWindowW(app_mod.class_name, null)) |other| {
            _ = w.PostMessageW(other, app_mod.WM_SHOW_EXISTING, 0, 0);
        }
        return 0;
    }

    const app = try app_mod.App.init(init.gpa, init.io, .{});
    defer app.deinit();
    crash.install(app.dir_path);
    try app.createWindow();

    runLoop();
    std.log.debug("message loop ended, cleaning up", .{});
    return 0;
}

fn runLoop() void {
    var msg: w.MSG = .{};
    while (w.GetMessageW(&msg, null, 0, 0) > 0) {
        _ = w.TranslateMessage(&msg);
        _ = w.DispatchMessageW(&msg);
    }
}

/// Exit codes: 0 all checks passed, 1 a check failed, 2 memory leaked,
/// 3 the app could not start.
fn smokeTest(io: std.Io, dir: []const u8) u8 {
    // Its own leak-checking allocator, so leaks show in the exit code in
    // every build mode.
    var dbg: std.heap.DebugAllocator(.{}) = .init;
    var failures: u32 = 0;
    {
        const app = app_mod.App.init(dbg.allocator(), io, .{ .config_dir = dir, .smoke_test = true }) catch |e| {
            std.log.err("smoke: start failed: {t}", .{e});
            return 3;
        };
        defer app.deinit();
        app.createWindow() catch |e| {
            std.log.err("smoke: window failed: {t}", .{e});
            return 3;
        };
        runLoop();
        failures = if (app.smoke) |s| s.failures else 1;
    }
    if (dbg.deinit() == .leak) {
        std.log.err("smoke: memory leaked", .{});
        return 2;
    }
    std.log.info("smoke: done, {d} failed checks, no leaks", .{failures});
    return if (failures == 0) 0 else 1;
}

test {
    _ = app_mod;
}
