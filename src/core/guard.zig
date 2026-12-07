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
        // The overflow used up the stack's guard page; without a new one
        // the next overflow on this thread would end the process.
        if (code == stack_overflow) _ = rearmStackGuard();
        return error.Fault;
    }
    return fr.r;
}

pub const stack_overflow: u32 = 0xC00000FD;

const MemoryInfo = extern struct {
    base: usize,
    allocation_base: usize,
    allocation_protect: u32,
    partition_id: u16,
    region_size: usize,
    state: u32,
    protect: u32,
    type: u32,
};
const MEM_COMMIT = 0x1000;
const PAGE_READWRITE = 0x04;
const PAGE_GUARD = 0x100;
const page_size = 4096;

extern "kernel32" fn VirtualQuery(addr: usize, info: *MemoryInfo, len: usize) callconv(.winapi) usize;
extern "kernel32" fn VirtualProtect(addr: usize, size: usize, protect: u32, old: *u32) callconv(.winapi) i32;
extern "kernel32" fn VirtualAlloc(addr: usize, size: usize, kind: u32, protect: u32) callconv(.winapi) ?*anyopaque;
extern "kernel32" fn SetThreadStackGuarantee(size: *u32) callconv(.winapi) i32;

/// Stack kept free for handling a stack overflow. Without it the guard
/// region is a single page; after one overflow that page is all there is
/// below a re-armed guard, too little to dispatch the next exception, and
/// the process dies.
pub const stack_guarantee: u32 = 64 * 1024;

/// Call once on each thread that calls into plugins.
pub fn prepareThread() void {
    if (!enabled) return;
    var g: u32 = stack_guarantee;
    if (SetThreadStackGuarantee(&g) == 0) std.log.scoped(.guard).warn("no stack guarantee", .{});
}

/// What the CRT's `_resetstkoflw` does: puts the guard region (as large as
/// the thread's stack guarantee) back on the lowest committed pages of this
/// thread's stack. Called once the stack has unwound, so the current frame
/// is far above them.
fn rearmStackGuard() bool {
    var probe: u8 = 0;
    const sp = @intFromPtr(&probe);
    var mi: MemoryInfo = undefined;
    if (VirtualQuery(sp, &mi, @sizeOf(MemoryInfo)) == 0) return false;
    const bottom = mi.allocation_base;

    var guarantee: u32 = 0; // 0 only asks for the current value
    _ = SetThreadStackGuarantee(&guarantee);
    const region = @max(std.mem.alignForward(usize, guarantee, page_size), page_size);
    // The highest place for the guard: below the current page.
    const highest = std.mem.alignBackward(usize, sp, page_size) -| region;
    if (highest < bottom + page_size) return false;

    var p = bottom;
    while (p < highest) {
        if (VirtualQuery(p, &mi, @sizeOf(MemoryInfo)) == 0) return false;
        if (mi.state == MEM_COMMIT) break;
        p = mi.base + mi.region_size;
    }
    if (mi.state == MEM_COMMIT and mi.protect & PAGE_GUARD != 0) return true;
    if (p > highest) return false;
    _ = VirtualAlloc(p, region, MEM_COMMIT, PAGE_READWRITE);
    var old: u32 = 0;
    const ok = VirtualProtect(p, region, PAGE_READWRITE | PAGE_GUARD, &old) != 0;
    std.log.scoped(.guard).info("stack guard re-armed ({d} KB at stack base + {d} KB): {}", .{ region / 1024, (p - bottom) / 1024, ok });
    return ok;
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

// Faults themselves are tested by the app's self-test (smoke.zig) with the
// self-test plugins: the test runner keeps Zig's own handler on, which
// would see a fault before the guard does.
