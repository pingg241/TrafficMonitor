//! The PawnIO driver (https://pawnio.eu), spoken to only through its
//! device-control interface: open the device, load a signed module, call
//! the module's functions. PawnIO itself is installed by the user; this
//! program neither links its library nor ships the driver.
//!
//! Needs an elevated process. Only the sensor helper uses it.

const std = @import("std");
const core = @import("core");
const w = @import("w32.zig");
const sensor = core.sensor;

const log = std.log.scoped(.pawnio);

const device_type: u32 = 41394;
const ioctl_load_binary = w.ctlCode(device_type, 0x821);
const ioctl_execute_fn = w.ctlCode(device_type, 0x841);

/// Function names are passed in a zero-padded field of this size.
const fn_name_len = 32;
/// Modules are a few KB; anything larger is not one of ours.
const max_module_size = 256 * 1024;

pub const Error = error{ NoDriver, ModuleMissing, ModuleBadHash, ModuleRefused, CallFailed };

/// One handle holds one loaded module.
pub const Device = struct {
    h: w.HANDLE,

    pub fn open() Error!Device {
        const h = w.CreateFileW(
            w.L("\\\\?\\GLOBALROOT\\Device\\PawnIO"),
            w.GENERIC_READ | w.GENERIC_WRITE,
            w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE,
            null,
            w.OPEN_EXISTING,
            0,
            null,
        );
        if (h == w.INVALID_HANDLE_VALUE) {
            log.info("PawnIO device not available (error {d})", .{w.GetLastError()});
            return error.NoDriver;
        }
        return .{ .h = h };
    }

    pub fn close(d: Device) void {
        _ = w.CloseHandle(d.h);
    }

    pub fn load(d: Device, blob: []const u8) Error!void {
        if (w.DeviceIoControl(d.h, ioctl_load_binary, blob.ptr, @intCast(blob.len), null, 0, null, null) == 0) {
            log.warn("PawnIO refused the module (error {d})", .{w.GetLastError()});
            return error.ModuleRefused;
        }
    }

    /// Calls `name` in the loaded module; returns how many values it wrote.
    pub fn execute(d: Device, comptime name: []const u8, in: []const u64, out: []u64) Error!usize {
        comptime std.debug.assert(name.len < fn_name_len);
        var buf: [fn_name_len + 8 * 4]u8 align(8) = @splat(0);
        std.debug.assert(in.len <= 4);
        @memcpy(buf[0..name.len], name);
        @memcpy(buf[fn_name_len..][0 .. in.len * 8], std.mem.sliceAsBytes(in));
        var got: u32 = 0;
        const in_len: u32 = @intCast(fn_name_len + in.len * 8);
        if (w.DeviceIoControl(d.h, ioctl_execute_fn, &buf, in_len, out.ptr, @intCast(out.len * 8), &got, null) == 0)
            return error.CallFailed;
        return got / 8;
    }
};

/// Reads `<dir>\pawnio\<file>` into `buf`, refusing it unless its SHA-256
/// is `want`: an elevated process must not load whatever sits next to it.
pub fn readModule(dir: []const u16, file: []const u8, want: [32]u8, buf: *[max_module_size]u8) Error![]const u8 {
    var path: [1100]u16 = undefined;
    const p = modulePath(&path, dir, file) orelse return error.ModuleMissing;
    const h = w.CreateFileW(p, w.GENERIC_READ, w.FILE_SHARE_READ, null, w.OPEN_EXISTING, 0, null);
    if (h == w.INVALID_HANDLE_VALUE) return error.ModuleMissing;
    defer _ = w.CloseHandle(h);
    var size: i64 = 0;
    if (w.GetFileSizeEx(h, &size) == 0 or size <= 0 or size > max_module_size) return error.ModuleBadHash;
    const n: u32 = @intCast(size);
    var got: u32 = 0;
    if (w.ReadFile(h, buf, n, &got, null) == 0 or got != n) return error.ModuleMissing;
    const blob = buf[0..n];
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(blob, &digest, .{});
    if (!std.mem.eql(u8, &digest, &want)) {
        log.warn("{s}: unexpected SHA-256, not loaded", .{file});
        return error.ModuleBadHash;
    }
    return blob;
}

fn modulePath(buf: *[1100]u16, dir: []const u16, file: []const u8) ?[:0]const u16 {
    const sub = "\\pawnio\\";
    if (dir.len + sub.len + file.len + 1 > buf.len) return null;
    var i: usize = 0;
    for (dir) |c| {
        buf[i] = c;
        i += 1;
    }
    for (sub ++ "") |c| {
        buf[i] = c;
        i += 1;
    }
    for (file) |c| {
        buf[i] = c;
        i += 1;
    }
    buf[i] = 0;
    return buf[0..i :0];
}

/// Opens the device and loads a module checked against `want`.
pub fn openModule(dir: []const u16, file: []const u8, want: [32]u8) Error!Device {
    const blob_buf = std.heap.page_allocator.create([max_module_size]u8) catch return error.ModuleMissing;
    defer std.heap.page_allocator.destroy(blob_buf);
    const blob = try readModule(dir, file, want, blob_buf);
    const d = try Device.open();
    errdefer d.close();
    try d.load(blob);
    return d;
}

// --- CPU identification ------------------------------------------------------

const Cpuid = struct { a: u32, b: u32, c: u32, d: u32 };

fn cpuid(leaf: u32, sub: u32) Cpuid {
    var a: u32 = undefined;
    var b: u32 = undefined;
    var c: u32 = undefined;
    var d: u32 = undefined;
    asm volatile ("cpuid"
        : [a] "={eax}" (a),
          [b] "={ebx}" (b),
          [c] "={ecx}" (c),
          [d] "={edx}" (d),
        : [leaf] "{eax}" (leaf),
          [sub] "{ecx}" (sub),
    );
    return .{ .a = a, .b = b, .c = c, .d = d };
}

pub const Cpu = struct {
    vendor: sensor.Vendor,
    family: u32,
    brand: [48]u8,
    /// CPUID.06H:EAX[6]: package thermal status MSR exists.
    package_thermal: bool,

    pub fn detect() Cpu {
        const v = cpuid(0, 0);
        var id: [12]u8 = undefined;
        std.mem.writeInt(u32, id[0..4], v.b, .little);
        std.mem.writeInt(u32, id[4..8], v.d, .little);
        std.mem.writeInt(u32, id[8..12], v.c, .little);
        var cpu: Cpu = .{
            .vendor = sensor.vendorFromId(&id),
            .family = sensor.cpuFamily(cpuid(1, 0).a),
            .brand = @splat(0),
            .package_thermal = v.a >= 6 and cpuid(6, 0).a & (1 << 6) != 0,
        };
        if (cpuid(0x8000_0000, 0).a >= 0x8000_0004) {
            for (0..3) |i| {
                const r = cpuid(0x8000_0002 + @as(u32, @intCast(i)), 0);
                for ([_]u32{ r.a, r.b, r.c, r.d }, 0..) |word, j|
                    std.mem.writeInt(u32, cpu.brand[i * 16 + j * 4 ..][0..4], word, .little);
            }
        }
        return cpu;
    }

    pub fn brandName(c: *const Cpu) []const u8 {
        return std.mem.trim(u8, std.mem.sliceTo(&c.brand, 0), " ");
    }
};

// --- Reading -----------------------------------------------------------------

/// A loaded CPU module and what is needed to turn its registers into
/// degrees. `read` gives the reply the helper sends.
pub const Reader = struct {
    dev: Device,
    cpu: Cpu,
    module: sensor.Module,
    tjmax: u8 = 100,

    /// `dir` is the program's folder (holding `pawnio\`).
    pub fn open(dir: []const u16) error{ Unsupported, NoDriver, ModuleMissing, ModuleBadHash, ModuleRefused }!Reader {
        const cpu = Cpu.detect();
        const m = sensor.moduleFor(cpu.vendor, cpu.family) orelse return error.Unsupported;
        const dev = openModule(dir, m.file(), m.sha256()) catch |e| return switch (e) {
            error.CallFailed => error.ModuleRefused,
            else => |x| x,
        };
        var r: Reader = .{ .dev = dev, .cpu = cpu, .module = m };
        if (m == .intel_msr) {
            var out: [1]u64 = undefined;
            if (dev.execute("ioctl_read_msr", &.{sensor.msr_temperature_target}, &out)) |n| {
                if (n == 1) r.tjmax = sensor.intelTjMax(out[0]);
            } else |_| {}
        }
        log.info("{s}: module {s}, family {x}, TjMax {d}", .{ cpu.brandName(), m.file(), cpu.family, r.tjmax });
        return r;
    }

    pub fn close(r: *Reader) void {
        r.dev.close();
    }

    pub fn read(r: *Reader) sensor.Reply {
        return switch (r.module) {
            .amd_family17 => r.readAmd(),
            .intel_msr => r.readIntel(),
        };
    }

    fn readAmd(r: *Reader) sensor.Reply {
        var out: [1]u64 = undefined;
        const n = r.dev.execute("ioctl_read_smn", &.{sensor.amd_smn_cur_tmp}, &out) catch return .failed(.read_failed);
        if (n != 1) return .failed(.read_failed);
        return .withTemp(.amd_tctl, sensor.amdTemp(@truncate(out[0]), r.cpu.brandName()));
    }

    fn readIntel(r: *Reader) sensor.Reply {
        var out: [1]u64 = undefined;
        if (r.cpu.package_thermal) {
            if (r.dev.execute("ioctl_read_msr", &.{sensor.msr_package_therm_status}, &out)) |n| {
                if (n == 1) if (sensor.intelTemp(out[0], r.tjmax)) |t| return .withTemp(.intel_package, t);
            } else |_| {}
        }
        // No package sensor: the hottest core. The MSR belongs to the core
        // the call runs on, so the thread visits each one.
        const thread = w.GetCurrentThread();
        const count = @min(w.GetActiveProcessorCount(0), 64);
        var hottest: ?f32 = null;
        var i: u32 = 0;
        while (i < count) : (i += 1) {
            const old = w.SetThreadAffinityMask(thread, @as(usize, 1) << @intCast(i));
            defer if (old != 0) {
                _ = w.SetThreadAffinityMask(thread, old);
            };
            if (old == 0) continue;
            const n = r.dev.execute("ioctl_read_msr", &.{sensor.msr_therm_status}, &out) catch continue;
            if (n != 1) continue;
            if (sensor.intelTemp(out[0], r.tjmax)) |t| hottest = if (hottest) |h| @max(h, t) else t;
        }
        return if (hottest) |t| .withTemp(.intel_core, t) else .failed(.read_failed);
    }
};

/// `--pawnio-test` (CI, elevated, PawnIO installed): the Echo module must
/// load and answer; the CPU module is tried and its result logged (virtual
/// machines often give no temperature). 0 when Echo works.
pub fn selfTest(dir: []const u16) u8 {
    const d = openModule(dir, sensor.echo_file, sensor.echo_sha256) catch |e| {
        log.err("pawnio test: Echo module: {t}", .{e});
        return 1;
    };
    defer d.close();
    const v: u64 = 0x1234_5678_9ABC_DEF0;
    var out: [1]u64 = undefined;
    const n = d.execute("ioctl_not", &.{v}, &out) catch {
        log.err("pawnio test: ioctl_not failed (error {d})", .{w.GetLastError()});
        return 1;
    };
    if (n != 1 or out[0] != ~v) {
        log.err("pawnio test: ioctl_not gave {d} values, {x}", .{ n, out[0] });
        return 1;
    }
    log.info("pawnio test: Echo module answered correctly", .{});
    // A module with a wrong hash must be refused before the driver sees it.
    const buf = std.heap.page_allocator.create([max_module_size]u8) catch return 1;
    defer std.heap.page_allocator.destroy(buf);
    if (readModule(dir, sensor.echo_file, sensor.Module.intel_msr.sha256(), buf)) |_| {
        log.err("pawnio test: a module with the wrong hash was accepted", .{});
        return 1;
    } else |_| log.info("pawnio test: module with the wrong hash refused", .{});

    const cpu = Cpu.detect();
    log.info("pawnio test: CPU {s}, vendor {t}, family {x}", .{ cpu.brandName(), cpu.vendor, cpu.family });
    var r = Reader.open(dir) catch |e| {
        log.info("pawnio test: CPU module not usable here: {t}", .{e});
        return 0;
    };
    defer r.close();
    const reply = r.read();
    log.info("pawnio test: CPU reading {t} source {t} {d} centi-degrees", .{ reply.status, reply.source, reply.cpu_centi });
    return 0;
}

test "module path" {
    var buf: [1100]u16 = undefined;
    const dir = std.unicode.utf8ToUtf16LeStringLiteral("C:\\TM");
    const p = modulePath(&buf, dir, "IntelMSR.bin").?;
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("C:\\TM\\pawnio\\IntelMSR.bin"), p);
}

test "a module with the wrong hash is not loaded" {
    // Without the file at all it is missing; the hash check itself is
    // covered by the smoke test with a planted file.
    const buf: *[max_module_size]u8 = try std.testing.allocator.create([max_module_size]u8);
    defer std.testing.allocator.destroy(buf);
    const dir = std.unicode.utf8ToUtf16LeStringLiteral("Z:\\no\\such\\dir");
    try std.testing.expectError(error.ModuleMissing, readModule(dir, "IntelMSR.bin", sensor.Module.intel_msr.sha256(), buf));
}

test "cpuid gives a vendor and a brand" {
    const c = Cpu.detect();
    try std.testing.expect(c.family > 0);
    _ = c.brandName();
}
