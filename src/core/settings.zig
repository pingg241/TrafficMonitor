//! User settings and their mapping to config.ini.
//!
//! Every field of `Settings` must have an entry in `keys`; this is checked
//! at compile time, and loading/saving is generated from that table, so a
//! new setting cannot be forgotten in one of the two directions. Keys that
//! existed in the C++ version keep their old section and name so existing
//! config files carry over.

const std = @import("std");
const Ini = @import("ini.zig").Ini;
const SpeedUnit = @import("units.zig").SpeedUnit;

pub fn FixedString(comptime n: usize) type {
    return struct {
        const Self = @This();
        buf: [n]u8 = undefined,
        len: usize = 0,

        pub fn init(s: []const u8) Self {
            var r: Self = .{};
            r.set(s);
            return r;
        }

        /// Stores `s`, truncated at a UTF-8 boundary if it is too long.
        pub fn set(r: *Self, s: []const u8) void {
            var len = @min(s.len, n);
            while (len > 0 and len < s.len and (s[len] & 0xC0) == 0x80) len -= 1;
            @memcpy(r.buf[0..len], s[0..len]);
            r.len = len;
        }

        pub fn slice(r: *const Self) []const u8 {
            return r.buf[0..r.len];
        }

        /// Treating the string as a comma-separated set (the old
        /// `StringSet` format): whether `item` is in it.
        pub fn contains(r: *const Self, item: []const u8) bool {
            var it = std.mem.splitScalar(u8, r.slice(), ',');
            while (it.next()) |e| if (e.len > 0 and std.mem.eql(u8, e, item)) return true;
            return false;
        }

        /// Adds or removes `item` from the comma-separated set. Returns
        /// false (and changes nothing) if adding would not fit.
        pub fn setContained(r: *Self, item: []const u8, on: bool) bool {
            if (item.len == 0 or std.mem.indexOfScalar(u8, item, ',') != null) return false;
            if (r.contains(item) == on) return true;
            var out: Self = .{};
            var it = std.mem.splitScalar(u8, r.slice(), ',');
            while (it.next()) |e| {
                if (e.len == 0 or std.mem.eql(u8, e, item)) continue;
                if (!out.append(e)) return false;
            }
            if (on and !out.append(item)) return false;
            r.* = out;
            return true;
        }

        fn append(r: *Self, e: []const u8) bool {
            const extra = e.len + @intFromBool(r.len > 0);
            if (r.len + extra > n) return false;
            if (r.len > 0) {
                r.buf[r.len] = ',';
                r.len += 1;
            }
            @memcpy(r.buf[r.len..][0..e.len], e);
            r.len += e.len;
            return true;
        }
    };
}

pub const Theme = enum(u8) { system = 0, dark = 1, light = 2 };

/// Matches the old `double_click_action` values.
pub const DoubleClick = enum(u8) {
    connection_info = 0,
    history = 1,
    toggle_details = 2,
    options = 3,
    task_manager = 4,
    run_program = 5,
    change_skin = 6,
    none = 7,
};

/// Matches the old `memory_display` values.
pub const MemoryDisplay = enum(u8) { percent = 0, used = 1, available = 2 };

pub const Edge = enum(u8) { none = 0, left = 1, right = 2, top = 3, bottom = 4 };

pub const Settings = struct {
    // Window
    transparency: u8 = 95,
    always_on_top: bool = true,
    lock_window_pos: bool = false,
    mouse_penetrate: bool = false,
    position_x: i32 = std.math.minInt(i32),
    position_y: i32 = std.math.minInt(i32),
    hide_main_window: bool = false,
    allow_out_of_border: bool = false,
    hide_when_fullscreen: bool = true,
    show_notify_icon: bool = true,
    show_tool_tip: bool = true,
    double_click_action: DoubleClick = .toggle_details,
    double_click_exe: FixedString(260) = .{},

    // Content
    show_details: bool = false,
    swap_up_down: bool = false,
    memory_display: MemoryDisplay = .percent,

    // Units
    unit_byte: bool = true,
    speed_unit: SpeedUnit = .auto,
    speed_short_mode: bool = false,
    separate_value_unit_with_space: bool = true,
    hide_unit: bool = false,
    hide_percent: bool = false,

    // Sampling
    monitor_time_span: u32 = 1000,

    // Connection
    auto_select: bool = true,
    select_all: bool = false,
    connection_name: FixedString(256) = .{},

    // New in the Zig version
    theme: Theme = .system,
    show_graph: bool = true,
    edge_auto_hide: bool = true,
    docked_edge: Edge = .none,
    snap_to_edges: bool = true,

    // Plugins
    /// DLL file names not to load, comma-separated (shared with the old version).
    plugin_disabled: FixedString(1024) = .{},
    /// Ids of plugin items not shown in the window, comma-separated. New
    /// plugins' items are shown until hidden.
    plugin_hidden_items: FixedString(1024) = .{},

    // Taskbar window (old keys)
    show_taskbar_wnd: bool = false,
    /// Bit mask of built-in items (`taskbar_layout.Builtin`).
    tbar_display_item: u32 = 0b11,
    /// Plugin item ids shown in the taskbar window, comma-separated.
    tbar_plugin_items: FixedString(1024) = .{},
    tbar_wnd_on_left: bool = false,
    tbar_wnd_snap: bool = false,
    tbar_horizontal_arrange: bool = false,
    tbar_speed_short_mode: bool = true,
    tbar_item_space: u8 = 8,
    tbar_offset_x: i16 = 0,
    tbar_offset_y: i16 = 0,
    tbar_left_space_win11: u16 = 160,
    tbar_right_space_win11: u16 = 280,
    tbar_avoid_widgets: bool = false,
    tbar_double_click_action: DoubleClick = .connection_info,

    // Temperature
    /// Which sensors are on (old bits: 1 CPU, 2 GPU, 4 disk, 8 board);
    /// only the CPU is read.
    hardware_monitor_item: u32 = 0,
    cpu_temp_tip_enable: bool = false,
    cpu_temp_tip_value: u8 = 80,
    /// The program the sensor task was registered for: when the program
    /// has been moved, the task must be registered again.
    sensor_task_exe: FixedString(1024) = .{},

    // Updates
    check_update_when_start: bool = true,
    /// Unix seconds of the last automatic check (at most one a day).
    update_last_check: i64 = 0,
    /// The newest release the tray has already told about.
    update_notified: FixedString(40) = .{},

    pub const hw_cpu: u32 = 1;

    pub fn cpuTempOn(s: *const Settings) bool {
        return s.hardware_monitor_item & hw_cpu != 0;
    }

    pub const Key = struct { section: []const u8, name: []const u8 };

    pub const keys = .{
        .transparency = Key{ .section = "config", .name = "transparency" },
        .always_on_top = Key{ .section = "config", .name = "always_on_top" },
        .lock_window_pos = Key{ .section = "config", .name = "lock_window_pos" },
        .mouse_penetrate = Key{ .section = "config", .name = "mouse_penetrate" },
        .position_x = Key{ .section = "config", .name = "position_x" },
        .position_y = Key{ .section = "config", .name = "position_y" },
        .hide_main_window = Key{ .section = "config", .name = "hide_main_window" },
        .allow_out_of_border = Key{ .section = "config", .name = "alow_out_of_border" },
        .hide_when_fullscreen = Key{ .section = "config", .name = "hide_main_wnd_when_fullscreen" },
        .show_notify_icon = Key{ .section = "config", .name = "show_notify_icon" },
        .show_tool_tip = Key{ .section = "config", .name = "show_tool_tip" },
        .double_click_action = Key{ .section = "config", .name = "double_click_action" },
        .double_click_exe = Key{ .section = "config", .name = "double_click_exe" },
        .show_details = Key{ .section = "config", .name = "show_cpu_memory" },
        .swap_up_down = Key{ .section = "config", .name = "swap_up_down" },
        .memory_display = Key{ .section = "config", .name = "memory_display" },
        .unit_byte = Key{ .section = "config", .name = "unit_byte" },
        .speed_unit = Key{ .section = "config", .name = "speed_unit" },
        .speed_short_mode = Key{ .section = "config", .name = "speed_short_mode" },
        .separate_value_unit_with_space = Key{ .section = "config", .name = "separate_value_unit_with_space" },
        .hide_unit = Key{ .section = "config", .name = "hide_unit" },
        .hide_percent = Key{ .section = "config", .name = "hide_percent" },
        .monitor_time_span = Key{ .section = "general", .name = "monitor_time_span" },
        .auto_select = Key{ .section = "connection", .name = "auto_select" },
        .select_all = Key{ .section = "connection", .name = "select_all" },
        .connection_name = Key{ .section = "connection", .name = "connection_name" },
        .theme = Key{ .section = "zig", .name = "theme" },
        .show_graph = Key{ .section = "zig", .name = "show_graph" },
        .edge_auto_hide = Key{ .section = "zig", .name = "edge_auto_hide" },
        .docked_edge = Key{ .section = "zig", .name = "docked_edge" },
        .snap_to_edges = Key{ .section = "zig", .name = "snap_to_edges" },
        .plugin_disabled = Key{ .section = "config", .name = "plugin_disabled" },
        .plugin_hidden_items = Key{ .section = "zig", .name = "plugin_hidden_items" },
        .show_taskbar_wnd = Key{ .section = "config", .name = "show_task_bar_wnd" },
        .tbar_display_item = Key{ .section = "task_bar", .name = "tbar_display_item" },
        .tbar_plugin_items = Key{ .section = "task_bar", .name = "plugin_display_item" },
        .tbar_wnd_on_left = Key{ .section = "task_bar", .name = "task_bar_wnd_on_left" },
        .tbar_wnd_snap = Key{ .section = "task_bar", .name = "task_bar_wnd_snap" },
        .tbar_horizontal_arrange = Key{ .section = "task_bar", .name = "horizontal_arrange" },
        .tbar_speed_short_mode = Key{ .section = "task_bar", .name = "task_bar_speed_short_mode" },
        .tbar_item_space = Key{ .section = "task_bar", .name = "item_space" },
        .tbar_offset_x = Key{ .section = "task_bar", .name = "window_offset_left" },
        .tbar_offset_y = Key{ .section = "task_bar", .name = "window_offset_top" },
        .tbar_left_space_win11 = Key{ .section = "task_bar", .name = "taskbar_left_space_win11" },
        .tbar_right_space_win11 = Key{ .section = "task_bar", .name = "taskbar_right_space_win11" },
        .tbar_avoid_widgets = Key{ .section = "task_bar", .name = "avoid_overlap_with_widgets" },
        .tbar_double_click_action = Key{ .section = "task_bar", .name = "double_click_action" },
        .hardware_monitor_item = Key{ .section = "general", .name = "hardware_monitor_item" },
        .cpu_temp_tip_enable = Key{ .section = "notify_tip", .name = "cpu_temperature_tip_enable" },
        .cpu_temp_tip_value = Key{ .section = "notify_tip", .name = "cpu_temperature_tip_value" },
        .sensor_task_exe = Key{ .section = "zig", .name = "sensor_task_exe" },
        .check_update_when_start = Key{ .section = "general", .name = "check_update_when_start" },
        .update_last_check = Key{ .section = "zig", .name = "update_last_check" },
        .update_notified = Key{ .section = "zig", .name = "update_notified" },
    };

    comptime {
        // Every field needs a key, and every key a field.
        for (@typeInfo(Settings).@"struct".field_names) |name| {
            if (!@hasField(@TypeOf(keys), name)) @compileError("settings field '" ++ name ++ "' has no config.ini key");
        }
        for (@typeInfo(@TypeOf(keys)).@"struct".field_names) |name| {
            if (!@hasField(Settings, name)) @compileError("config.ini key for unknown field '" ++ name ++ "'");
        }
    }

    /// Reads every known key; missing or malformed values keep their
    /// defaults. Values are clamped into sensible ranges afterwards.
    pub fn load(ini: *const Ini) Settings {
        var s: Settings = .{};
        inline for (@typeInfo(Settings).@"struct".field_names) |name| {
            const key: Key = @field(keys, name);
            if (ini.get(key.section, key.name)) |text| {
                if (parseValue(@FieldType(Settings, name), text)) |v| @field(s, name) = v;
            }
        }
        s.normalize();
        return s;
    }

    pub fn save(s: *const Settings, ini: *Ini) error{OutOfMemory}!void {
        inline for (@typeInfo(Settings).@"struct".field_names) |name| {
            const key: Key = @field(keys, name);
            var buf: [32]u8 = undefined;
            try ini.set(key.section, key.name, formatValue(@FieldType(Settings, name), @field(s, name), &buf));
        }
    }

    pub fn normalize(s: *Settings) void {
        s.transparency = std.math.clamp(s.transparency, 20, 100);
        s.monitor_time_span = std.math.clamp(s.monitor_time_span, 200, 10_000);
        s.tbar_item_space = @min(s.tbar_item_space, 32);
        s.cpu_temp_tip_value = std.math.clamp(s.cpu_temp_tip_value, 40, 120);
        s.tbar_offset_x = std.math.clamp(s.tbar_offset_x, -500, 500);
        s.tbar_offset_y = std.math.clamp(s.tbar_offset_y, -50, 50);
        s.tbar_left_space_win11 = @min(s.tbar_left_space_win11, 2000);
        s.tbar_right_space_win11 = @min(s.tbar_right_space_win11, 2000);
        // "All connections" used to sum duplicated filter rows; it now means
        // the same as automatic selection.
        if (s.select_all) {
            s.auto_select = true;
            s.select_all = false;
        }
        if (!s.auto_select and s.connection_name.len == 0) s.auto_select = true;
    }
};

fn parseValue(comptime T: type, text: []const u8) ?T {
    switch (@typeInfo(T)) {
        .bool => {
            if (std.ascii.eqlIgnoreCase(text, "true") or std.mem.eql(u8, text, "1")) return true;
            if (std.ascii.eqlIgnoreCase(text, "false") or std.mem.eql(u8, text, "0")) return false;
            return null;
        },
        .int => {
            // Old versions sometimes wrote larger types; parse wide, then
            // clamp into the field's range instead of rejecting.
            const wide = std.fmt.parseInt(i64, text, 10) catch return null;
            return std.math.cast(T, wide) orelse
                if (wide < 0) std.math.minInt(T) else std.math.maxInt(T);
        },
        .@"enum" => |info| {
            if (std.fmt.parseInt(info.tag_type, text, 10)) |n| {
                return std.enums.fromInt(T, n);
            } else |_| {
                return std.meta.stringToEnum(T, text);
            }
        },
        .@"struct" => {
            if (@hasDecl(T, "init")) return T.init(text);
            @compileError("unsupported settings type " ++ @typeName(T));
        },
        else => @compileError("unsupported settings type " ++ @typeName(T)),
    }
}

fn formatValue(comptime T: type, v: T, buf: []u8) []const u8 {
    return switch (@typeInfo(T)) {
        .bool => if (v) "true" else "false",
        .int => std.fmt.bufPrint(buf, "{d}", .{v}) catch unreachable,
        .@"enum" => std.fmt.bufPrint(buf, "{d}", .{@backingInt(v)}) catch unreachable,
        .@"struct" => v.slice(),
        else => @compileError("unsupported settings type " ++ @typeName(T)),
    };
}

const testing = std.testing;

test "old config.ini values are picked up" {
    var ini = try Ini.parse(testing.allocator,
        \\[config]
        \\transparency = 80
        \\always_on_top = false
        \\speed_unit = 2
        \\unit_byte = false
        \\double_click_action = 4
        \\[connection]
        \\auto_select = false
        \\connection_name = Realtek PCIe GbE Family Controller
        \\[general]
        \\monitor_time_span = 50
    );
    defer ini.deinit();
    const s = Settings.load(&ini);
    try testing.expectEqual(@as(u8, 80), s.transparency);
    try testing.expectEqual(false, s.always_on_top);
    try testing.expectEqual(SpeedUnit.mega, s.speed_unit);
    try testing.expectEqual(false, s.unit_byte);
    try testing.expectEqual(DoubleClick.task_manager, s.double_click_action);
    try testing.expectEqual(false, s.auto_select);
    try testing.expectEqualStrings("Realtek PCIe GbE Family Controller", s.connection_name.slice());
    // Clamped from 50.
    try testing.expectEqual(@as(u32, 200), s.monitor_time_span);
}

test "old taskbar window keys" {
    var ini = try Ini.parse(testing.allocator,
        \\[config]
        \\show_task_bar_wnd = true
        \\[task_bar]
        \\tbar_display_item = 13
        \\plugin_display_item = tm_test.count,other.item
        \\task_bar_wnd_on_left = true
        \\window_offset_left = -9000
        \\window_offset_top = 3
        \\taskbar_right_space_win11 = 300
        \\double_click_action = 1
    );
    defer ini.deinit();
    const s = Settings.load(&ini);
    try testing.expect(s.show_taskbar_wnd);
    try testing.expectEqual(@as(u32, 13), s.tbar_display_item);
    try testing.expect(s.tbar_plugin_items.contains("other.item"));
    try testing.expect(s.tbar_wnd_on_left);
    try testing.expectEqual(@as(i16, -500), s.tbar_offset_x);
    try testing.expectEqual(@as(i16, 3), s.tbar_offset_y);
    try testing.expectEqual(@as(u16, 300), s.tbar_right_space_win11);
    try testing.expectEqual(@as(u16, 160), s.tbar_left_space_win11);
    try testing.expectEqual(DoubleClick.history, s.tbar_double_click_action);
    try testing.expect(s.tbar_speed_short_mode);
}

test "bad values fall back to defaults" {
    var ini = try Ini.parse(testing.allocator,
        \\[config]
        \\transparency = abc
        \\always_on_top = maybe
        \\speed_unit = 9
        \\position_x = -99999999999
    );
    defer ini.deinit();
    const s = Settings.load(&ini);
    const d: Settings = .{};
    try testing.expectEqual(d.transparency, s.transparency);
    try testing.expectEqual(d.always_on_top, s.always_on_top);
    try testing.expectEqual(d.speed_unit, s.speed_unit);
    try testing.expectEqual(@as(i32, std.math.minInt(i32)), s.position_x);
}

test "select_all is folded into automatic selection" {
    var ini = try Ini.parse(testing.allocator, "[connection]\nauto_select = false\nselect_all = true\n");
    defer ini.deinit();
    const s = Settings.load(&ini);
    try testing.expect(s.auto_select);
    try testing.expect(!s.select_all);
}

test "save then load round-trips and keeps foreign keys" {
    var ini = try Ini.parse(testing.allocator, "[task_bar]\ntask_bar_back_color = 123\n");
    defer ini.deinit();
    var s: Settings = .{};
    s.transparency = 70;
    s.theme = .light;
    s.auto_select = false;
    s.connection_name = .init("以太网");
    s.position_x = -1200;
    try s.save(&ini);

    const back = Settings.load(&ini);
    try testing.expectEqual(@as(u8, 70), back.transparency);
    try testing.expectEqual(Theme.light, back.theme);
    try testing.expectEqualStrings("以太网", back.connection_name.slice());
    try testing.expectEqual(@as(i32, -1200), back.position_x);
    try testing.expectEqualStrings("123", ini.get("task_bar", "task_bar_back_color").?);
}

test "fixed strings truncate on a UTF-8 boundary" {
    const S = FixedString(4);
    const s = S.init("a网b"); // 'a' + 3-byte char + 'b' = 5 bytes
    try testing.expectEqualStrings("a网", s.slice());
}

test "comma-separated sets" {
    var s: FixedString(20) = .init("a.dll,b.dll");
    try testing.expect(s.contains("b.dll"));
    try testing.expect(!s.contains("b"));
    try testing.expect(s.setContained("c.dll", true));
    try testing.expectEqualStrings("a.dll,b.dll,c.dll", s.slice());
    try testing.expect(s.setContained("a.dll", false));
    try testing.expectEqualStrings("b.dll,c.dll", s.slice());
    // Too long to add: unchanged.
    try testing.expect(!s.setContained("long-name.dll", true));
    try testing.expectEqualStrings("b.dll,c.dll", s.slice());
    try testing.expect(!s.setContained("x,y", true));
    var e: FixedString(8) = .init(",,a,,");
    try testing.expect(e.setContained("a", false));
    try testing.expectEqualStrings("", e.slice());
}
