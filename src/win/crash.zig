//! Crash reports for faults in our own code.
//!
//! Zig's debug segfault handler is off (plugin calls are guarded by
//! structured exception handlers, see core/guard.zig), so an unhandled
//! fault would otherwise end the process without a word. Instead:
//! - an unhandled exception appends a line to `crash.log` in the config
//!   folder (code, address as module+offset, time) and writes
//!   `TrafficMonitor.dmp` there, a minidump for the debugger;
//! - a Zig panic (safety check) appends its message to `crash.log` before
//!   the usual panic handling.
//!
//! Everything the filter needs is set up by `install`, so it allocates
//! nothing and takes no locks of ours while the process is falling over.

const std = @import("std");
const w = @import("w32.zig");
const L = w.L;

var dir_buf: [600]u16 = undefined;
var dir_len: usize = 0;
var write_dump: ?w.MiniDumpWriteDumpFn = null;
var in_filter: std.atomic.Value(bool) = .init(false);

/// Starts reporting crashes into `dir` (the config folder, WTF-8).
pub fn install(dir: []const u8) void {
    dir_len = 0;
    if (dir.len < dir_buf.len / 2) {
        dir_len = std.unicode.wtf8ToWtf16Le(&dir_buf, dir) catch 0;
    }
    if (w.LoadLibraryW(L("dbghelp.dll"))) |dbghelp| {
        write_dump = @ptrCast(w.GetProcAddress(dbghelp, "MiniDumpWriteDump"));
    }
    _ = w.SetUnhandledExceptionFilter(filter);
}

fn path(name: []const u8, buf: *[700]u16) ?[*:0]const u16 {
    if (dir_len == 0) return null;
    @memcpy(buf[0..dir_len], dir_buf[0..dir_len]);
    var n = dir_len;
    if (buf[n - 1] != '\\' and buf[n - 1] != '/') {
        buf[n] = '\\';
        n += 1;
    }
    for (name) |c| {
        buf[n] = c;
        n += 1;
    }
    buf[n] = 0;
    return @ptrCast(buf);
}

/// Appends one line to crash.log (and the log output).
fn appendLine(line: []const u8) void {
    std.log.scoped(.crash).err("{s}", .{line});
    var pb: [700]u16 = undefined;
    const p = path("crash.log", &pb) orelse return;
    const h = w.CreateFileW(p, w.FILE_APPEND_DATA, w.FILE_SHARE_READ, null, w.OPEN_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h == w.INVALID_HANDLE_VALUE) return;
    defer _ = w.CloseHandle(h);
    _ = w.WriteFile(h, line.ptr, @intCast(line.len), null, null);
    _ = w.WriteFile(h, "\r\n", 2, null, null);
}

/// "2026-12-03 13:05:09 " into `buf`.
fn stamp(buf: []u8) []const u8 {
    var t: w.SYSTEMTIME = undefined;
    w.GetLocalTime(&t);
    return std.fmt.bufPrint(buf, "{d}-{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}:{d:0>2} ", .{ t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond }) catch "";
}

/// "TrafficMonitor.exe+0x1a2b" for a code address.
fn where(addr: usize, buf: []u8) []const u8 {
    var module: ?w.HINSTANCE = null;
    const flags = w.GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | w.GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT;
    if (addr == 0 or w.GetModuleHandleExW(flags, @ptrFromInt(addr), &module) == 0 or module == null) {
        return std.fmt.bufPrint(buf, "0x{x}", .{addr}) catch "";
    }
    var name: [260]u16 = undefined;
    const n = w.GetModuleFileNameW(module, &name, name.len);
    var base = name[0..@min(n, name.len)];
    if (std.mem.lastIndexOfScalar(u16, base, '\\')) |i| base = base[i + 1 ..];
    var utf8: [400]u8 = undefined;
    const len = std.unicode.wtf16LeToWtf8(&utf8, base[0..@min(base.len, utf8.len / 3)]);
    return std.fmt.bufPrint(buf, "{s}+0x{x}", .{ utf8[0..len], addr - @intFromPtr(module.?) }) catch "";
}

fn filter(info: *w.EXCEPTION_POINTERS) callconv(.winapi) i32 {
    // A second fault while reporting the first: give up quietly.
    if (in_filter.swap(true, .acq_rel)) return w.EXCEPTION_EXECUTE_HANDLER;
    const rec = info.ExceptionRecord;
    var line: [512]u8 = undefined;
    var ts: [32]u8 = undefined;
    var wb: [480]u8 = undefined;
    const addr = @intFromPtr(rec.ExceptionAddress);
    const text = std.fmt.bufPrint(&line, "{s}crash: exception 0x{X:0>8} ({s}) at {s}", .{
        stamp(&ts), rec.ExceptionCode, @import("core").guard.describe(rec.ExceptionCode), where(addr, &wb),
    }) catch "crash";
    appendLine(text);
    writeDump(info);
    // End the process with the exception code; the report is written.
    return w.EXCEPTION_EXECUTE_HANDLER;
}

fn writeDump(info: *w.EXCEPTION_POINTERS) void {
    const dump = write_dump orelse return;
    var pb: [700]u16 = undefined;
    const p = path("TrafficMonitor.dmp", &pb) orelse return;
    const h = w.CreateFileW(p, w.GENERIC_WRITE, 0, null, w.CREATE_ALWAYS, w.FILE_ATTRIBUTE_NORMAL, null);
    if (h == w.INVALID_HANDLE_VALUE) return;
    defer _ = w.CloseHandle(h);
    const exc: w.MINIDUMP_EXCEPTION_INFORMATION = .{ .ThreadId = w.GetCurrentThreadId(), .ExceptionPointers = info, .ClientPointers = 0 };
    const kind = w.MiniDumpWithThreadInfo | w.MiniDumpWithIndirectlyReferencedMemory;
    if (dump(w.GetCurrentProcess(), w.GetCurrentProcessId(), h, kind, &exc, null, null) == 0) {
        appendLine("crash: writing TrafficMonitor.dmp failed");
    }
}

/// The program's panic handler: records the message, then does the usual.
pub fn panic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    if (!in_filter.swap(true, .acq_rel)) {
        var line: [512]u8 = undefined;
        var ts: [32]u8 = undefined;
        var wb: [480]u8 = undefined;
        const addr = first_trace_addr orelse @returnAddress();
        const text = std.fmt.bufPrint(&line, "{s}panic: {s} at {s}", .{ stamp(&ts), msg[0..@min(msg.len, 200)], where(addr, &wb) }) catch "panic";
        appendLine(text);
    }
    std.debug.defaultPanic(msg, first_trace_addr);
}

/// `TrafficMonitor.exe --crash-test <dir>`: crashes on purpose after
/// `install(dir)`, so CI can check that a report and a dump appear.
pub fn crashOnPurpose() noreturn {
    const p: *volatile u32 = @ptrFromInt(16);
    p.* = 1;
    unreachable;
}
