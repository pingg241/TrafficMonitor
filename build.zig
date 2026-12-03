const std = @import("std");

/// Each of these files gets its own test executable and run step, so a
/// compile error, failed assertion or crash in one module never stops the
/// others from being built and run. `zig build test --summary all` shows the
/// result of every module.
const core_test_files = [_][]const u8{
    "src/core/units.zig",
    "src/core/traffic.zig",
    "src/core/cpu.zig",
    "src/core/ring.zig",
    "src/core/history.zig",
    "src/core/ini.zig",
    "src/core/settings.zig",
    "src/core/snap.zig",
    "src/core/i18n.zig",
    "src/core/model.zig",
    "src/core/store.zig",
    "src/core/calendar.zig",
    "src/core/plugin_abi.zig",
    "src/core/guard.zig",
    "src/core/plugin_host.zig",
    "src/core/taskbar_layout.zig",
    "src/core/sensor.zig",
    "src/core/update.zig",
    "src/core/motion.zig",
};

/// Windows-only modules; their tests only build for a Windows target and
/// run under `-fwine` when cross-compiling.
const win_test_files = [_][]const u8{
    "src/win/w32.zig",
    "src/win/sys.zig",
    "src/win/history_window.zig",
    "src/win/plugins.zig",
    "src/win/pawnio.zig",
    "src/win/sensor_helper.zig",
};

pub fn build(b: *std.Build) void {
    // The app is a Windows program, so that is the default target even when
    // building on Linux or macOS.
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .x86_64, .os_tag = .windows, .abi = .gnu },
    });
    const optimize = b.standardOptimizeOption(.{});
    const test_filters = b.option([]const []const u8, "test-filter", "Only run tests whose name contains this") orelse &.{};

    const core = b.createModule(.{
        .root_source_file = b.path("src/core.zig"),
        .target = target,
        .optimize = optimize,
    });
    addGuard(b, core, target);

    // --- Application -----------------------------------------------------
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "core", .module = core }},
    });
    if (target.result.os.tag == .windows) {
        for ([_][]const u8{ "user32", "gdi32", "gdiplus", "shell32", "iphlpapi", "advapi32", "dwmapi", "kernel32", "pdh", "winhttp" }) |lib|
            exe_mod.linkSystemLibrary(lib, .{});
    }
    // `-Dversion=2.1.0` (the release workflow passes the tag's version)
    // overrides build.zig.zon's. It goes into the program, where the update
    // check compares it with the newest release, and into the file's
    // version resource.
    const version = b.option([]const u8, "version", "Version to build in (default: build.zig.zon's)") orelse @import("build.zig.zon").version;
    const fixed = fileVersion(version) orelse std.debug.panic("bad -Dversion '{s}': want 1 to 4 numbers up to 65535, like 2.1.0 or 2.1.0-beta.1", .{version});
    if (target.result.os.tag == .windows) {
        const gen = b.addWriteFiles();
        _ = gen.add("version.rch", b.fmt(
            \\#define TM_VERSION_NUM {d},{d},{d},{d}
            \\#define TM_VERSION_STR "{s}"
            \\
        , .{ fixed[0], fixed[1], fixed[2], fixed[3], version }));
        exe_mod.addWin32ResourceFile(.{ .file = b.path("res/app.rc"), .include_paths = &.{gen.getDirectory()} });
    }
    const build_options = b.addOptions();
    build_options.addOption([]const u8, "version", version);
    exe_mod.addOptions("build_options", build_options);
    const exe = b.addExecutable(.{ .name = "TrafficMonitor", .root_module = exe_mod });
    exe.subsystem = .windows;
    b.installArtifact(exe);
    // The signed PawnIO modules the temperature helper loads (bin\pawnio).
    for ([_][]const u8{ "IntelMSR.bin", "AMDFamily17.bin", "Echo.bin", "COPYING", "README.md" }) |f|
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(b.path(b.fmt("third_party/pawnio-modules/{s}", .{f})), .bin, b.fmt("pawnio/{s}", .{f})).step);

    // Self-test plugins (tests/plugins), built into bin/plugins. CI builds
    // the same sources with MSVC instead.
    if (b.option(bool, "test-plugins", "Also build the self-test plugin DLLs") orelse false) {
        const Variant = struct { name: []const u8, src: []const u8, define: ?[]const u8 };
        const variants = [_]Variant{
            .{ .name = "tm_test", .src = "tests/plugins/test_plugin.cpp", .define = null },
            .{ .name = "tm_test_crash_av", .src = "tests/plugins/test_plugin.cpp", .define = "TM_CRASH_AV" },
            .{ .name = "tm_test_crash_throw", .src = "tests/plugins/test_plugin.cpp", .define = "TM_CRASH_THROW" },
            .{ .name = "tm_test_crash_stack", .src = "tests/plugins/test_plugin.cpp", .define = "TM_CRASH_STACK" },
            .{ .name = "tm_test_crash_stack2", .src = "tests/plugins/test_plugin.cpp", .define = "TM_CRASH_STACK" },
            .{ .name = "tm_test_v1", .src = "tests/plugins/test_plugin_v1.c", .define = null },
        };
        for (variants) |v| {
            const m = b.createModule(.{ .target = target, .optimize = optimize });
            const cpp = std.mem.endsWith(u8, v.src, ".cpp");
            if (cpp) m.link_libcpp = true else m.link_libc = true;
            m.linkSystemLibrary("gdi32", .{});
            if (v.define) |d| m.addCMacro(d, "1");
            m.addCSourceFile(.{ .file = b.path(v.src), .flags = &.{"-fms-extensions"} });
            const lib = b.addLibrary(.{ .name = v.name, .linkage = .dynamic, .root_module = m });
            const inst = b.addInstallArtifact(lib, .{ .dest_dir = .{ .override = .{ .custom = "bin/plugins" } }, .implib_dir = .disabled, .pdb_dir = .disabled });
            b.getInstallStep().dependOn(&inst.step);
        }
    }

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run TrafficMonitor (on Windows, or under -fwine)").dependOn(&run_cmd.step);

    // --- Tests -----------------------------------------------------------
    // Core tests run on the build machine by default; pass
    // -Dtest-target=x86_64-windows -fwine to run them as Windows binaries.
    const test_target_query = b.option([]const u8, "test-target", "Target for tests (default: host)");
    const test_target = if (test_target_query) |q|
        b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = q }) catch @panic("bad -Dtest-target"))
    else
        b.graph.host;

    const test_step = b.step("test", "Run all unit tests (one binary per module)");
    for (core_test_files) |path| addModuleTest(b, test_step, path, test_target, optimize, test_filters, null);

    if (test_target.result.os.tag == .windows) {
        const test_core = b.createModule(.{ .root_source_file = b.path("src/core.zig"), .target = test_target, .optimize = optimize });
        addGuard(b, test_core, test_target);
        for (win_test_files) |path| addModuleTest(b, test_step, path, test_target, optimize, test_filters, .{ .core = test_core, .options = build_options });
    }
}

fn addModuleTest(
    b: *std.Build,
    step: *std.Build.Step,
    path: []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    filters: []const []const u8,
    win: ?struct { core: *std.Build.Module, options: *std.Build.Step.Options },
) void {
    const mod = b.createModule(.{ .root_source_file = b.path(path), .target = target, .optimize = optimize });
    if (win) |x| {
        mod.addImport("core", x.core);
        mod.addOptions("build_options", x.options);
    } else addGuard(b, mod, target);
    if (target.result.os.tag == .windows) {
        for ([_][]const u8{ "user32", "gdi32", "gdiplus", "shell32", "iphlpapi", "advapi32", "dwmapi", "pdh", "winhttp" }) |lib|
            mod.linkSystemLibrary(lib, .{});
    }
    const t = b.addTest(.{
        .name = std.fs.path.stem(path),
        .root_module = mod,
        .filters = filters,
    });
    const run = b.addRunArtifact(t);
    // Report every test, not just failures.
    run.has_side_effects = true;
    step.dependOn(&run.step);
}

/// The four numbers of a version for the resource file, or null when the
/// text is not one the update check can compare (core/update.zig's
/// Version.parse): an optional v, 1 to 4 dot-separated numbers and an
/// optional -suffix of letters, digits and dots. The resource keeps each
/// number in 16 bits.
fn fileVersion(text: []const u8) ?[4]u16 {
    var s = text;
    if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) s = s[1..];
    if (s.len == 0 or s.len > 40) return null;
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-') return null;
    const dash = std.mem.indexOfScalar(u8, s, '-');
    if (dash) |d| {
        const tail = s[d + 1 ..];
        if (tail.len == 0 or std.mem.indexOfScalar(u8, tail, '-') != null) return null;
    }
    var out: [4]u16 = .{ 0, 0, 0, 0 };
    var it = std.mem.splitScalar(u8, s[0 .. dash orelse s.len], '.');
    var n: usize = 0;
    while (it.next()) |p| : (n += 1) {
        if (n == out.len or p.len == 0) return null;
        for (p) |c| if (!std.ascii.isDigit(c)) return null;
        out[n] = std.fmt.parseInt(u16, p, 10) catch return null;
    }
    return out;
}

/// The structured exception handler that plugin calls run under
/// (src/core/guard.c). Only Windows has it; elsewhere guard.zig calls
/// directly.
fn addGuard(b: *std.Build, mod: *std.Build.Module, target: std.Build.ResolvedTarget) void {
    if (target.result.os.tag != .windows) return;
    mod.addCSourceFile(.{ .file = b.path("src/core/guard.c"), .flags = &.{"-fms-extensions"} });
}
