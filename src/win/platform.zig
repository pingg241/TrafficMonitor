//! Locations, autostart and system theme.

const std = @import("std");
const w = @import("w32.zig");
const L = w.L;

const run_key = L("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
const app_value = L("TrafficMonitor");

/// Full path of the running executable, UTF-16.
pub fn exePath(buf: *[1024]u16) ?[:0]const u16 {
    const n = w.GetModuleFileNameW(null, buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    buf[n] = 0;
    return buf[0..n :0];
}

/// Where config.ini and history_traffic.dat live, as WTF-8. Same rules as
/// the C++ version so existing data is found:
/// - `global_cfg.ini` next to the exe decides (`[config] portable_mode`);
/// - without it, AppData is used if a config is already there, otherwise
///   the exe's folder (portable).
pub fn configDir(gpa: std.mem.Allocator, io: std.Io) ![]u8 {
    var exe_buf: [1024]u16 = undefined;
    const exe = exePath(&exe_buf) orelse return error.NoExePath;
    const exe_utf8 = try std.unicode.wtf16LeToWtf8Alloc(gpa, exe);
    defer gpa.free(exe_utf8);
    const exe_dir = std.fs.path.dirname(exe_utf8) orelse return error.NoExePath;

    const appdata = try appDataDir(gpa);
    defer if (appdata) |a| gpa.free(a);

    const portable = blk: {
        const global = try std.fs.path.join(gpa, &.{ exe_dir, "global_cfg.ini" });
        defer gpa.free(global);
        if (std.Io.Dir.cwd().readFileAlloc(io, global, gpa, .limited(64 * 1024))) |text| {
            defer gpa.free(text);
            var ini = try @import("core").ini.Ini.parse(gpa, text);
            defer ini.deinit();
            if (ini.get("config", "portable_mode")) |v| break :blk std.ascii.eqlIgnoreCase(v, "true");
        } else |_| {}
        const a = appdata orelse break :blk true;
        const cfg = try std.fs.path.join(gpa, &.{ a, "config.ini" });
        defer gpa.free(cfg);
        std.Io.Dir.cwd().access(io, cfg, .{}) catch break :blk true;
        break :blk false;
    };

    if (portable or appdata == null) {
        // The exe's folder may not be writable (e.g. Program Files).
        if (std.Io.Dir.openDirAbsolute(io, exe_dir, .{})) |d| {
            var dir = d;
            defer dir.close(io);
            if (dir.createFile(io, ".write_test", .{})) |f| {
                f.close(io);
                dir.deleteFile(io, ".write_test") catch {};
                return gpa.dupe(u8, exe_dir);
            } else |_| {}
        } else |_| {}
    }
    const a = appdata orelse return gpa.dupe(u8, exe_dir);
    return gpa.dupe(u8, a);
}

fn appDataDir(gpa: std.mem.Allocator) !?[]u8 {
    var buf: [1024]u16 = undefined;
    const n = w.GetEnvironmentVariableW(L("APPDATA"), &buf, buf.len);
    if (n == 0 or n >= buf.len) return null;
    const base = try std.unicode.wtf16LeToWtf8Alloc(gpa, buf[0..n]);
    defer gpa.free(base);
    return try std.fs.path.join(gpa, &.{ base, "TrafficMonitor" });
}

pub fn autostartEnabled() bool {
    var exe_buf: [1024]u16 = undefined;
    const exe = exePath(&exe_buf) orelse return false;
    var val: [1100]u16 = undefined;
    var size: u32 = @sizeOf(@TypeOf(val));
    if (w.RegGetValueW(w.HKEY_CURRENT_USER, run_key, app_value, w.RRF_RT_REG_SZ, null, &val, &size) != w.ERROR_SUCCESS) return false;
    const stored = std.mem.sliceTo(&val, 0);
    const trimmed = std.mem.trim(u16, stored, &[_]u16{'"'});
    return std.mem.eql(u16, trimmed, exe);
}

pub fn setAutostart(enable: bool) bool {
    if (!enable) {
        const rc = w.RegDeleteKeyValueW(w.HKEY_CURRENT_USER, run_key, app_value);
        return rc == w.ERROR_SUCCESS or rc == 2; // ERROR_FILE_NOT_FOUND
    }
    var exe_buf: [1024]u16 = undefined;
    const exe = exePath(&exe_buf) orelse return false;
    var val: [1100]u16 = undefined;
    val[0] = '"';
    @memcpy(val[1 .. 1 + exe.len], exe);
    val[1 + exe.len] = '"';
    val[2 + exe.len] = 0;
    const bytes: u32 = @intCast((exe.len + 3) * 2);
    return w.RegSetKeyValueW(w.HKEY_CURRENT_USER, run_key, app_value, w.REG_SZ, &val, bytes) == w.ERROR_SUCCESS;
}

/// True when Windows apps use the dark theme.
pub fn systemDark() bool {
    var v: u32 = 1;
    var size: u32 = @sizeOf(u32);
    const rc = w.RegGetValueW(
        w.HKEY_CURRENT_USER,
        L("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
        L("AppsUseLightTheme"),
        w.RRF_RT_REG_DWORD,
        null,
        &v,
        &size,
    );
    // Without the value (Windows 7/8, Wine) default to dark, like the
    // classic look of the old version.
    return rc != w.ERROR_SUCCESS or v == 0;
}

/// The accent colour as opaque ARGB, with a fallback blue.
pub fn accentColor() u32 {
    var c: u32 = 0;
    var opaque_blend: w.BOOL = 0;
    if (w.DwmGetColorizationColor(&c, &opaque_blend) >= 0 and c != 0) return c | 0xFF000000;
    return 0xFF2F80ED;
}

/// True while a full-screen game, video or presentation is running.
pub fn fullscreenAppRunning() bool {
    var state: i32 = 0;
    if (w.SHQueryUserNotificationState(&state) != 0) return false;
    return state == w.QUNS_BUSY or state == w.QUNS_RUNNING_D3D_FULL_SCREEN or state == w.QUNS_PRESENTATION_MODE;
}

fn userDword(subkey: [:0]const u16, value: [:0]const u16) ?u32 {
    var v: u32 = 0;
    var size: u32 = @sizeOf(u32);
    if (w.RegGetValueW(w.HKEY_CURRENT_USER, subkey, value, w.RRF_RT_REG_DWORD, null, &v, &size) != w.ERROR_SUCCESS) return null;
    return v;
}

/// True when the taskbar is dark. It follows the "Windows mode", which
/// can differ from the apps' mode; without the value it is dark.
pub fn taskbarDark() bool {
    const v = userDword(L("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"), L("SystemUsesLightTheme")) orelse return true;
    return v == 0;
}

const explorer_advanced = L("Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Advanced");

/// Windows 11: taskbar icons centred (the default).
pub fn taskbarCentered() bool {
    return (userDword(explorer_advanced, L("TaskbarAl")) orelse 1) != 0;
}

/// Windows 11: the widgets button is shown (the default).
pub fn taskbarWidgets() bool {
    return (userDword(explorer_advanced, L("TaskbarDa")) orelse 1) != 0;
}

/// The Windows build number (22000 and up is Windows 11).
pub fn windowsBuild() u32 {
    var info: w.OSVERSIONINFOW = .{};
    if (w.RtlGetVersion(&info) != 0) return 0;
    return info.dwBuildNumber;
}
