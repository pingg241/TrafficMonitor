//! Calls into foreign code (plugin DLLs) that may crash.
//!
//! On Windows the call runs inside a structured exception handler
//! (guard.c): an access violation, a C++ exception or any other fault in
//! the callee comes back as `error.Fault` with its exception code, and the
//! caller stops using that plugin. Unwinding back to the handler is done by
//! the OS using each frame's unwind data, which plugin code and Zig code
//! both have on x64.
//!
//! Zig's own debug segfault handler is a vectored handler that runs before
//! any frame-based one, so a program that uses this must set
//! `std_options.enable_segfault_handler = false` (main.zig does).
//!
//! Elsewhere (unit tests on Linux) the call is made directly.

const std = @import("std");
const builtin = @import("builtin");

pub const Fault = error{Fault};

const Thunk = *const fn (?*anyopaque) callconv(.c) void;
extern fn tm_guarded_call(f: Thunk, ctx: ?*anyopaque) callconv(.c) u32;

/// Exception code of the last fault on this thread.
pub threadlocal var last_code: u32 = 0;

pub const enabled = builtin.os.tag == .windows;

/// Runs `f(context)` and returns its result, or `error.Fault` if it faulted.
pub fn call(comptime R: type, context: anytype, comptime f: fn (@TypeOf(context)) R) Fault!R {
    if (!enabled) return f(context);
    const Frame = struct {
        c: @TypeOf(context),
        r: R = undefined,
        fn thunk(p: ?*anyopaque) callconv(.c) void {
            const fr: *@This() = @ptrCast(@alignCast(p.?));
            fr.r = f(fr.c);
        }
    };
    var fr: Frame = .{ .c = context };
    const code = tm_guarded_call(Frame.thunk, &fr);
    if (code != 0) {
        last_code = code;
        return error.Fault;
    }
    return fr.r;
}

/// A readable name for common exception codes.
pub fn describe(code: u32) []const u8 {
    return switch (code) {
        0xC0000005 => "access violation",
        0xC00000FD => "stack overflow",
        0xC0000094 => "integer division by zero",
        0xC000001D => "illegal instruction",
        0xC0000409 => "stack buffer overrun",
        0xE06D7363 => "C++ exception",
        0x80000003 => "breakpoint",
        else => "exception",
    };
}

test "a call that does not fault returns its value" {
    const r = try call(i32, @as(i32, 20), struct {
        fn f(x: i32) i32 {
            return x + 1;
        }
    }.f);
    try std.testing.expectEqual(21, r);
}
