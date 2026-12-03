//! CPU temperature: decoding the raw registers read through the PawnIO
//! driver, and the fixed-size messages exchanged with the elevated helper.
//!
//! Everything here is plain arithmetic on bytes and integers, so it is
//! tested without a driver or a second process.

const std = @import("std");

// --- Intel ----------------------------------------------------------------

pub const msr_temperature_target: u32 = 0x1A2;
pub const msr_therm_status: u32 = 0x19C;
pub const msr_package_therm_status: u32 = 0x1B1;

/// TjMax from IA32_TEMPERATURE_TARGET (bits 16-23). Some CPUs report 0;
/// 100 °C is what they use in practice.
pub fn intelTjMax(temperature_target: u64) u8 {
    const t: u8 = @truncate(temperature_target >> 16);
    return if (t == 0) 100 else t;
}

/// Degrees Celsius from IA32_THERM_STATUS or IA32_PACKAGE_THERM_STATUS:
/// the digital readout (bits 16-22) counts down from TjMax. Null when the
/// reading-valid bit (31) is clear.
pub fn intelTemp(therm_status: u64, tjmax: u8) ?f32 {
    if (therm_status & (1 << 31) == 0) return null;
    const below: u8 = @as(u8, @truncate(therm_status >> 16)) & 0x7F;
    return @as(f32, @floatFromInt(tjmax)) - @as(f32, @floatFromInt(below));
}

// --- AMD (family 17h-1Ah) ---------------------------------------------------

/// SMN address of THM_TCON_CUR_TMP.
pub const amd_smn_cur_tmp: u32 = 0x0005_9800;

/// Tctl from THM_TCON_CUR_TMP: bits 21-31 in 1/8 °C. With the range-select
/// bit (19) set, or both TJ_SEL bits (16-17), the scale starts at -49 °C.
pub fn amdTctl(reg: u32) f32 {
    var t = @as(f32, @floatFromInt(reg >> 21)) * 0.125;
    if (reg & (1 << 19) != 0 or reg & (3 << 16) == (3 << 16)) t -= 49;
    return t;
}

/// Some early Ryzen parts report Tctl above the real die temperature so
/// that fans spin up sooner. The offsets are AMD's, as Linux applies them.
const tctl_offsets = [_]struct { name: []const u8, offset: f32 }{
    .{ .name = "AMD Ryzen 5 1600X", .offset = 20 },
    .{ .name = "AMD Ryzen 7 1700X", .offset = 20 },
    .{ .name = "AMD Ryzen 7 1800X", .offset = 20 },
    .{ .name = "AMD Ryzen 7 2700X", .offset = 10 },
    .{ .name = "AMD Ryzen Threadripper 19", .offset = 27 },
    .{ .name = "AMD Ryzen Threadripper 29", .offset = 27 },
};

/// The offset for a CPU, found by its brand string (from CPUID).
pub fn amdTctlOffset(brand: []const u8) f32 {
    const b = std.mem.trim(u8, brand, " \x00");
    for (tctl_offsets) |o| if (std.mem.startsWith(u8, b, o.name)) return o.offset;
    return 0;
}

/// The die temperature: Tctl less the model's offset.
pub fn amdTemp(reg: u32, brand: []const u8) f32 {
    return amdTctl(reg) - amdTctlOffset(brand);
}

// --- Which module ------------------------------------------------------------

pub const Vendor = enum { intel, amd, other };

pub fn vendorFromId(id: *const [12]u8) Vendor {
    if (std.mem.eql(u8, id, "GenuineIntel")) return .intel;
    if (std.mem.eql(u8, id, "AuthenticAMD")) return .amd;
    return .other;
}

/// Family as CPUID leaf 1 reports it: the base family, plus the extended
/// family when the base is 0xF.
pub fn cpuFamily(eax: u32) u32 {
    const base = (eax >> 8) & 0xF;
    return if (base == 0xF) base + ((eax >> 20) & 0xFF) else base;
}

pub const Module = enum {
    intel_msr,
    amd_family17,

    pub fn file(m: Module) []const u8 {
        return switch (m) {
            .intel_msr => "IntelMSR.bin",
            .amd_family17 => "AMDFamily17.bin",
        };
    }

    /// SHA-256 of the signed module from PawnIO.Modules 0.2.11, as shipped in
    /// third_party/pawnio-modules. A file with any other hash is not loaded.
    pub fn sha256(m: Module) [32]u8 {
        return switch (m) {
            .intel_msr => comptime hex32("d6ed85d65ab17a22f813ef98207d6d537155ee2ded5976a21cb48413c9b92e5f"),
            .amd_family17 => comptime hex32("dae74615761b78bdf064dfb3e136252ddcc6fc727d88f14738d0e5800d427a91"),
        };
    }
};

/// The Echo test module (CI only): `ioctl_not` returns the bitwise NOT.
pub const echo_file = "Echo.bin";
pub const echo_sha256 = hex32("96cb194cbbf1bd3ced0c0d5e2ac8ec55a5f8964b305dac005a30ac9b72787696");

/// The module for a CPU, or null when PawnIO has none that reads its
/// temperature (AMDFamily17 covers families 17h-1Ah).
pub fn moduleFor(vendor: Vendor, family: u32) ?Module {
    return switch (vendor) {
        .intel => .intel_msr,
        .amd => if (family >= 0x17 and family <= 0x1A) .amd_family17 else null,
        .other => null,
    };
}

fn hex32(comptime s: *const [64]u8) [32]u8 {
    var out: [32]u8 = undefined;
    _ = std.fmt.hexToBytes(&out, s) catch unreachable;
    return out;
}

// --- Helper protocol ---------------------------------------------------------

pub const protocol_version: u16 = 1;
pub const request_magic: u32 = 0x5153_4D54; // "TMSQ"
pub const reply_magic: u32 = 0x5253_4D54; // "TMSR"

/// What the app sends. The only request is "read the temperatures"; every
/// byte is fixed, so the helper rejects anything else outright.
pub const Request = extern struct {
    magic: u32 = request_magic,
    version: u16 = protocol_version,
    op: u16 = op_read,
    reserved: [24]u8 = @splat(0),

    pub const op_read: u16 = 1;

    pub fn encode(r: Request) [@sizeOf(Request)]u8 {
        return std.mem.toBytes(r);
    }

    /// The request in `bytes`, or null unless it is exactly a valid one.
    pub fn decode(bytes: []const u8) ?Request {
        if (bytes.len != @sizeOf(Request)) return null;
        const r = std.mem.bytesToValue(Request, bytes[0..@sizeOf(Request)]);
        if (r.magic != request_magic or r.version != protocol_version or r.op != op_read) return null;
        for (r.reserved) |b| if (b != 0) return null;
        return r;
    }
};

pub const Status = enum(u16) {
    ok = 0,
    /// PawnIO is not installed, or its device could not be opened.
    no_driver = 1,
    /// No module reads this CPU's temperature.
    unsupported_cpu = 2,
    /// The module file is missing next to the program.
    module_missing = 3,
    /// The module file is not the one this version ships.
    module_bad_hash = 4,
    /// The driver refused the module (e.g. an unsigned build).
    module_refused = 5,
    /// The registers could not be read.
    read_failed = 6,
    /// The helper is not running elevated.
    not_elevated = 7,
    _,
};

pub const Source = enum(u8) {
    none = 0,
    intel_package = 1,
    intel_core = 2,
    amd_tctl = 3,
    fake = 4,
    acpi = 5,
    _,
};

/// What the helper answers.
pub const Reply = extern struct {
    magic: u32 = reply_magic,
    version: u16 = protocol_version,
    status: Status = .ok,
    source: Source = .none,
    reserved0: [3]u8 = @splat(0),
    /// Hundredths of a degree Celsius; `no_reading` when there is none.
    cpu_centi: i32 = no_reading,
    reserved: [16]u8 = @splat(0),

    pub const no_reading: i32 = std.math.minInt(i32);

    pub fn withTemp(source: Source, deg: f32) Reply {
        return .{ .source = source, .cpu_centi = centi(deg) };
    }

    pub fn failed(status: Status) Reply {
        return .{ .status = status };
    }

    pub fn encode(r: Reply) [@sizeOf(Reply)]u8 {
        return std.mem.toBytes(r);
    }

    /// The reply in `bytes`, or null unless it is a well-formed one.
    pub fn decode(bytes: []const u8) ?Reply {
        if (bytes.len != @sizeOf(Reply)) return null;
        const r = std.mem.bytesToValue(Reply, bytes[0..@sizeOf(Reply)]);
        if (r.magic != reply_magic or r.version != protocol_version) return null;
        if (r.status == .ok) {
            if (r.cpu_centi == no_reading) return null;
            if (r.cpu_centi < -5000 or r.cpu_centi > 20000) return null;
        } else if (r.cpu_centi != no_reading) return null;
        return r;
    }

    pub fn celsius(r: Reply) ?f32 {
        if (r.status != .ok or r.cpu_centi == no_reading) return null;
        return @as(f32, @floatFromInt(r.cpu_centi)) / 100;
    }
};

fn centi(c: f32) i32 {
    const v = std.math.clamp(@round(c * 100), -5000, 20000);
    return @intFromFloat(v);
}

comptime {
    std.debug.assert(@sizeOf(Request) == 32);
    std.debug.assert(@sizeOf(Reply) == 32);
}

/// The pipe name for one user, so users on the same machine never meet:
/// `\\.\pipe\TrafficMonitorSensor-<SID>`.
pub fn pipeName(buf: []u8, sid: []const u8) ![]const u8 {
    for (sid) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return error.BadSid;
    return std.fmt.bufPrint(buf, "\\\\.\\pipe\\TrafficMonitorSensor-{s}", .{sid});
}

/// ACPI thermal zones report tenths of a kelvin... or kelvin, depending on
/// the counter; PDH gives kelvin. Readings outside a sane range are noise.
pub fn acpiCelsius(kelvin: f64) ?f32 {
    const c = kelvin - 273.15;
    if (c < 1 or c > 150) return null;
    return @floatCast(c);
}

// --- Scheduled task ------------------------------------------------------------

/// The task's name, one per user: `TrafficMonitor\SensorHelper-<SID>`.
pub fn taskName(buf: []u8, sid: []const u8) ![]const u8 {
    for (sid) |c| if (!(std.ascii.isAlphanumeric(c) or c == '-')) return error.BadSid;
    return std.fmt.bufPrint(buf, "TrafficMonitor\\SensorHelper-{s}", .{sid});
}

/// The task definition given to `schtasks /Create /XML`: no trigger (the
/// app starts it on demand), the user's own account at its highest run
/// level, and only this exact program with `--sensor-helper`.
pub fn taskXml(out: *std.Io.Writer, sid: []const u8, exe: []const u8) !void {
    try out.writeAll(
        \\<?xml version="1.0" encoding="UTF-16"?>
        \\<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
        \\  <RegistrationInfo>
        \\    <Description>TrafficMonitor: reads the CPU temperature through the PawnIO driver.</Description>
        \\  </RegistrationInfo>
        \\  <Principals>
        \\    <Principal id="Author">
        \\      <UserId>
    );
    try xmlEscape(out, sid);
    try out.writeAll(
        \\</UserId>
        \\      <LogonType>InteractiveToken</LogonType>
        \\      <RunLevel>HighestAvailable</RunLevel>
        \\    </Principal>
        \\  </Principals>
        \\  <Settings>
        \\    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
        \\    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
        \\    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
        \\    <AllowHardTerminate>true</AllowHardTerminate>
        \\    <StartWhenAvailable>false</StartWhenAvailable>
        \\    <AllowStartOnDemand>true</AllowStartOnDemand>
        \\    <Enabled>true</Enabled>
        \\    <Hidden>true</Hidden>
        \\    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
        \\    <Priority>7</Priority>
        \\    <IdleSettings>
        \\      <StopOnIdleEnd>false</StopOnIdleEnd>
        \\      <RestartOnIdle>false</RestartOnIdle>
        \\    </IdleSettings>
        \\  </Settings>
        \\  <Triggers />
        \\  <Actions Context="Author">
        \\    <Exec>
        \\      <Command>"
    );
    try xmlEscape(out, exe);
    try out.writeAll(
        \\"</Command>
        \\      <Arguments>--sensor-helper</Arguments>
        \\    </Exec>
        \\  </Actions>
        \\</Task>
        \\
    );
}

fn xmlEscape(out: *std.Io.Writer, s: []const u8) !void {
    for (s) |c| switch (c) {
        '&' => try out.writeAll("&amp;"),
        '<' => try out.writeAll("&lt;"),
        '>' => try out.writeAll("&gt;"),
        '"' => try out.writeAll("&quot;"),
        '\'' => try out.writeAll("&apos;"),
        else => try out.writeByte(c),
    };
}

// --- Display -----------------------------------------------------------------

/// "47°C", or "--" without a reading.
pub fn format(buf: []u8, celsius: ?f32, fahrenheit: bool) []const u8 {
    const c = celsius orelse return "--";
    const v = if (fahrenheit) c * 9 / 5 + 32 else c;
    return std.fmt.bufPrint(buf, "{d}°{s}", .{ @as(i32, @intFromFloat(@round(v))), if (fahrenheit) "F" else "C" }) catch "--";
}

const testing = std.testing;

test "intel: digital readout counts down from TjMax" {
    try testing.expectEqual(@as(u8, 100), intelTjMax(0x0064_0000));
    try testing.expectEqual(@as(u8, 105), intelTjMax(0x0069_0000));
    try testing.expectEqual(@as(u8, 100), intelTjMax(0)); // reported as 0
    // valid, 38 below TjMax
    try testing.expectEqual(@as(?f32, 62), intelTemp((1 << 31) | (38 << 16), 100));
    // readout field is 7 bits: bit 23 must not leak in
    try testing.expectEqual(@as(?f32, 62), intelTemp((1 << 31) | (1 << 23) | (38 << 16), 100));
    try testing.expectEqual(@as(?f32, null), intelTemp(38 << 16, 100));
}

test "amd: Tctl scale and range select" {
    // 50 °C: 400 eighths
    try testing.expectEqual(@as(f32, 50), amdTctl(400 << 21));
    try testing.expectEqual(@as(f32, 1), amdTctl((400 << 21) | (1 << 19)));
    try testing.expectEqual(@as(f32, 1), amdTctl((400 << 21) | (3 << 16)));
    try testing.expectEqual(@as(f32, 50), amdTctl((400 << 21) | (1 << 16)));
    try testing.expectEqual(@as(f32, 0.125), amdTctl(1 << 21));
}

test "amd: Tctl offsets by brand" {
    try testing.expectEqual(@as(f32, 20), amdTctlOffset("AMD Ryzen 7 1800X Eight-Core Processor  "));
    try testing.expectEqual(@as(f32, 27), amdTctlOffset("AMD Ryzen Threadripper 1950X 16-Core Processor"));
    try testing.expectEqual(@as(f32, 0), amdTctlOffset("AMD Ryzen 7 1800 Eight-Core Processor")); // no X
    try testing.expectEqual(@as(f32, 0), amdTctlOffset("AMD Ryzen 9 7950X 16-Core Processor"));
    try testing.expectEqual(@as(f32, 40), amdTemp(480 << 21, "AMD Ryzen 7 1700X Eight-Core Processor"));
}

test "module choice" {
    try testing.expectEqual(Vendor.intel, vendorFromId("GenuineIntel"));
    try testing.expectEqual(Vendor.amd, vendorFromId("AuthenticAMD"));
    try testing.expectEqual(Vendor.other, vendorFromId("CentaurHauls"));
    // Zen 4: base 0xF + ext 0x0A = 0x19
    try testing.expectEqual(@as(u32, 0x19), cpuFamily(0x00A6_0F12));
    try testing.expectEqual(@as(u32, 6), cpuFamily(0x0009_06A3));
    try testing.expectEqual(@as(?Module, .amd_family17), moduleFor(.amd, 0x19));
    try testing.expectEqual(@as(?Module, .amd_family17), moduleFor(.amd, 0x1A));
    try testing.expectEqual(@as(?Module, null), moduleFor(.amd, 0x15));
    try testing.expectEqual(@as(?Module, .intel_msr), moduleFor(.intel, 6));
    try testing.expectEqual(@as(?Module, null), moduleFor(.other, 6));
    try testing.expectEqual(@as(u8, 0xd6), Module.intel_msr.sha256()[0]);
}

test "request: only the exact request is accepted" {
    const ok = (Request{}).encode();
    try testing.expect(Request.decode(&ok) != null);
    try testing.expect(Request.decode(ok[0..31]) == null);
    var bad = ok;
    bad[31] = 1; // reserved byte
    try testing.expect(Request.decode(&bad) == null);
    bad = ok;
    bad[6] = 2; // another op
    try testing.expect(Request.decode(&bad) == null);
    bad = ok;
    bad[4] = 9; // another version
    try testing.expect(Request.decode(&bad) == null);
    var long: [64]u8 = @splat(0);
    @memcpy(long[0..32], &ok);
    try testing.expect(Request.decode(&long) == null);
}

test "reply: round trip and validation" {
    const r = Reply.withTemp(.amd_tctl, 47.256);
    const bytes = r.encode();
    const back = Reply.decode(&bytes).?;
    try testing.expectEqual(Source.amd_tctl, back.source);
    try testing.expectEqual(@as(i32, 4726), back.cpu_centi);
    try testing.expectApproxEqAbs(@as(f32, 47.26), back.celsius().?, 0.001);

    const f = Reply.failed(.no_driver).encode();
    const fb = Reply.decode(&f).?;
    try testing.expectEqual(Status.no_driver, fb.status);
    try testing.expectEqual(@as(?f32, null), fb.celsius());

    // ok without a reading, a failure with one, an absurd value: refused
    var bad = Reply{ .status = .ok };
    try testing.expect(Reply.decode(&bad.encode()) == null);
    bad = .{ .status = .read_failed, .cpu_centi = 100 };
    try testing.expect(Reply.decode(&bad.encode()) == null);
    bad = .{ .cpu_centi = 90000 };
    try testing.expect(Reply.decode(&bad.encode()) == null);
    var wrong = bytes;
    wrong[0] ^= 1;
    try testing.expect(Reply.decode(&wrong) == null);
    // An unknown status from a newer helper still decodes.
    const future = Reply{ .status = @fromBackingInt(@intCast(42)) };
    try testing.expectEqual(@as(u16, 42), @backingInt(Reply.decode(&future.encode()).?.status));
}

test "pipe name only takes a SID" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("\\\\.\\pipe\\TrafficMonitorSensor-S-1-5-21-1-2-3-1001", try pipeName(&buf, "S-1-5-21-1-2-3-1001"));
    try testing.expectError(error.BadSid, pipeName(&buf, "S-1\\..\\x"));
}

test "acpi and display" {
    try testing.expectApproxEqAbs(@as(f32, 46.85), acpiCelsius(320).?, 0.01);
    try testing.expectEqual(@as(?f32, null), acpiCelsius(0));
    try testing.expectEqual(@as(?f32, null), acpiCelsius(500));
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("47°C", format(&buf, 46.6, false));
    try testing.expectEqualStrings("116°F", format(&buf, 46.6, true));
    try testing.expectEqualStrings("--", format(&buf, null, false));
}

test "task definition" {
    var buf: [4096]u8 = undefined;
    var wr: std.Io.Writer = .fixed(&buf);
    try taskXml(&wr, "S-1-5-21-9", "C:\\Tools & Co\\TM.exe");
    const x = wr.buffered();
    try testing.expect(std.mem.indexOf(u8, x, "<UserId>S-1-5-21-9</UserId>") != null);
    try testing.expect(std.mem.indexOf(u8, x, "<Command>\"C:\\Tools &amp; Co\\TM.exe\"</Command>") != null);
    try testing.expect(std.mem.indexOf(u8, x, "<RunLevel>HighestAvailable</RunLevel>") != null);
    try testing.expect(std.mem.indexOf(u8, x, "<Arguments>--sensor-helper</Arguments>") != null);
    try testing.expect(std.mem.indexOf(u8, x, "<Triggers />") != null);
    var nb: [128]u8 = undefined;
    try testing.expectEqualStrings("TrafficMonitor\\SensorHelper-S-1-5-21-9", try taskName(&nb, "S-1-5-21-9"));
    try testing.expectError(error.BadSid, taskName(&nb, "S-1\" /x"));
}
