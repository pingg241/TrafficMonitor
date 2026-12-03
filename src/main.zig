//! TrafficMonitor: a small floating network speed meter for Windows.

const std = @import("std");
const builtin = @import("builtin");
const w = @import("win/w32.zig");
const app_mod = @import("win/app.zig");
const L = w.L;

pub const std_options: std.Options = .{
    .log_level = if (builtin.mode == .debug) .debug else .warn,
};

pub fn main(init: std.process.Init) !void {
    // Per-monitor DPI awareness is also declared in the manifest; this call
    // covers being started without it (e.g. `zig build run`).
    if (w.LoadLibraryW(L("user32.dll"))) |user32| {
        if (w.GetProcAddress(user32, "SetProcessDpiAwarenessContext")) |p| {
            const f: w.SetProcessDpiAwarenessContextFn = @ptrCast(p);
            _ = f(w.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        }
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
        return;
    }

    const app = try app_mod.App.init(init.gpa, init.io);
    defer app.deinit();
    try app.createWindow();

    var msg: w.MSG = .{};
    while (w.GetMessageW(&msg, null, 0, 0) > 0) {
        _ = w.TranslateMessage(&msg);
        _ = w.DispatchMessageW(&msg);
    }
    std.log.debug("message loop ended, cleaning up", .{});
}

test {
    _ = app_mod;
}
