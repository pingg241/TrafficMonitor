//! Binary layout of the TrafficMonitor plugin interface
//! (include/PluginInterface.h, API version 8).
//!
//! The C++ classes have no data members, no virtual destructors and no
//! overloads, so an object is a pointer to a table of function pointers in
//! declaration order, and every method takes `this` as its first argument.
//! That is the same for MSVC and MinGW on x64, so existing plugin DLLs load
//! unchanged.
//!
//! Older plugins have shorter tables: a slot added in a later API version
//! does not exist in them and must never be read. `item_slots` and
//! `plugin_slots` say how many slots a given version has.

const std = @import("std");

/// x64 member functions use the Windows x64 convention with `this` in RCX.
pub const cc: std.builtin.CallingConvention = .winapi;

pub const WStr = ?[*:0]const u16;
pub const Hwnd = ?*anyopaque;

/// The newest interface version this host understands.
pub const api_version = 8;

pub const MouseEvent = enum(i32) { left_click = 0, right_click = 1, double_click = 2, wheel_up = 3, wheel_down = 4, _ };
pub const mouse_flag_taskbar: i32 = 1;

pub const OptionResult = enum(i32) { changed = 0, unchanged = 1, not_provided = 2, _ };

pub const InfoIndex = enum(i32) { name = 0, description, author, copyright, version, url, _ };
pub const info_count = 6;

pub const ExtendedInfo = enum(i32) {
    label_text_color = 0,
    value_text_color,
    draw_taskbar_wnd,
    main_short_mode,
    main_separate_with_space,
    main_unit_byte,
    main_unit_select,
    main_hide_unit,
    main_hide_percent,
    taskbar_short_mode,
    taskbar_separate_with_space,
    taskbar_value_right_align,
    taskbar_net_speed_width,
    taskbar_unit_byte,
    taskbar_unit_select,
    taskbar_hide_unit,
    taskbar_hide_percent,
    config_dir,
    _,
};

/// ITMPlugin::MonitorInfo, passed by reference.
pub const MonitorInfo = extern struct {
    up_speed: u64 = 0,
    down_speed: u64 = 0,
    cpu_usage: i32 = 0,
    memory_usage: i32 = 0,
    gpu_usage: i32 = 0,
    hdd_usage: i32 = 0,
    cpu_temperature: i32 = 0,
    gpu_temperature: i32 = 0,
    hdd_temperature: i32 = 0,
    main_board_temperature: i32 = 0,
    cpu_freq: i32 = 0,
};

/// IPluginItem.
pub const Item = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        // version 1
        GetItemName: *const fn (*const Item) callconv(cc) WStr,
        GetItemId: *const fn (*const Item) callconv(cc) WStr,
        GetItemLableText: *const fn (*const Item) callconv(cc) WStr,
        GetItemValueText: *const fn (*const Item) callconv(cc) WStr,
        GetItemValueSampleText: *const fn (*const Item) callconv(cc) WStr,
        IsCustomDraw: *const fn (*const Item) callconv(cc) bool,
        GetItemWidth: *const fn (*const Item) callconv(cc) i32,
        DrawItem: *const fn (*Item, hdc: ?*anyopaque, x: i32, y: i32, w: i32, h: i32, dark: bool) callconv(cc) void,
        // version 3
        GetItemWidthEx: *const fn (*const Item, hdc: ?*anyopaque) callconv(cc) i32,
        OnMouseEvent: *const fn (*Item, MouseEvent, x: i32, y: i32, hwnd: Hwnd, flag: i32) callconv(cc) i32,
        // version 4
        OnKeboardEvent: *const fn (*Item, key: i32, ctrl: bool, shift: bool, alt: bool, hwnd: Hwnd, flag: i32) callconv(cc) i32,
        OnItemInfo: *const fn (*Item, kind: i32, p1: ?*anyopaque, p2: ?*anyopaque) callconv(cc) ?*anyopaque,
        // version 6
        IsDrawResourceUsageGraph: *const fn (*const Item) callconv(cc) i32,
        GetResourceUsageGraphValue: *const fn (*const Item) callconv(cc) f32,
        // version 8
        DrawItemEx: *const fn (*Item, drawer: *Drawer, x: i32, y: i32, w: i32, h: i32, dark: bool) callconv(cc) bool,
        IsDoubleLineExclusive: *const fn (*const Item) callconv(cc) i32,
    };
};

/// ITMPlugin.
pub const Plugin = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        // version 1
        GetAPIVersion: *const fn (*const Plugin) callconv(cc) i32,
        GetItem: *const fn (*Plugin, index: i32) callconv(cc) ?*Item,
        DataRequired: *const fn (*Plugin) callconv(cc) void,
        ShowOptionsDialog: *const fn (*Plugin, parent: Hwnd) callconv(cc) OptionResult,
        GetInfo: *const fn (*Plugin, InfoIndex) callconv(cc) WStr,
        OnMonitorInfo: *const fn (*Plugin, *const MonitorInfo) callconv(cc) void,
        // version 2
        GetTooltipInfo: *const fn (*Plugin) callconv(cc) WStr,
        OnExtenedInfo: *const fn (*Plugin, ExtendedInfo, data: WStr) callconv(cc) void,
        // version 5
        GetPluginIcon: *const fn (*Plugin) callconv(cc) ?*anyopaque,
        GetCommandCount: *const fn (*Plugin) callconv(cc) i32,
        GetCommandName: *const fn (*Plugin, index: i32) callconv(cc) WStr,
        GetCommandIcon: *const fn (*Plugin, index: i32) callconv(cc) ?*anyopaque,
        OnPluginCommand: *const fn (*Plugin, index: i32, hwnd: Hwnd, para: ?*anyopaque) callconv(cc) void,
        IsCommandChecked: *const fn (*Plugin, index: i32) callconv(cc) i32,
        // version 7
        OnInitialize: *const fn (*Plugin, app: *Host) callconv(cc) void,
    };
};

/// `ITMPlugin* TMPluginGetInstance()`, the one export a plugin DLL has.
pub const GetInstanceFn = *const fn () callconv(.c) ?*Plugin;
pub const entry_point = "TMPluginGetInstance";

pub const MonitorItem = enum(i32) {
    up = 0,
    down,
    cpu,
    memory,
    gpu_usage,
    cpu_temp,
    gpu_temp,
    hdd_temp,
    main_board_temp,
    hdd_usage,
    cpu_freq,
    today_up,
    today_down,
    _,
};

pub const DpiType = enum(i32) { main_wnd = 0, taskbar = 1, _ };

/// ITrafficMonitor, implemented by the host and handed to plugins.
pub const Host = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        GetAPIVersion: *const fn (*Host) callconv(cc) i32,
        GetVersion: *const fn (*Host) callconv(cc) WStr,
        GetMonitorValue: *const fn (*Host, MonitorItem) callconv(cc) f64,
        GetMonitorValueString: *const fn (*Host, MonitorItem, is_main_window: i32) callconv(cc) WStr,
        ShowNotifyMessage: *const fn (*Host, msg: WStr) callconv(cc) void,
        GetLanguageId: *const fn (*const Host) callconv(cc) u16,
        GetPluginConfigDir: *const fn (*const Host) callconv(cc) WStr,
        GetDPI: *const fn (*const Host, DpiType) callconv(cc) i32,
        GetThemeColor: *const fn (*const Host) callconv(cc) u32,
        GetStringRes: *const fn (*Host, key: WStr, section: WStr) callconv(cc) WStr,
        GetMainWindowHwnd: *const fn (*Host) callconv(cc) Hwnd,
        GetTaskbarWindowHwnd: *const fn (*Host) callconv(cc) Hwnd,
    };

    pub const version = 1;
};

pub const StretchMode = enum(i32) { stretch = 0, fill, fit, _ };
pub const Alignment = enum(i32) { left = 0, right, center, _ };

/// IPluginDrawer, implemented by the host for DrawItemEx. Colours are
/// COLORREF (0x00BBGGRR).
pub const Drawer = extern struct {
    vtable: *const VTable,

    pub const VTable = extern struct {
        GetAPIVersion: *const fn (*Drawer) callconv(cc) i32,
        DrawWindowText: *const fn (*Drawer, x: i32, y: i32, w: i32, h: i32, text: WStr, color: u32, al: Alignment, multi_line: bool, alpha: u8) callconv(cc) void,
        SetDrawRect: *const fn (*Drawer, x: i32, y: i32, w: i32, h: i32) callconv(cc) void,
        FillRect: *const fn (*Drawer, x: i32, y: i32, w: i32, h: i32, color: u32, alpha: u8) callconv(cc) void,
        DrawRectOutLine: *const fn (*Drawer, x: i32, y: i32, w: i32, h: i32, color: u32, width: i32, dot_line: bool, alpha: u8, radius: i32) callconv(cc) void,
        DrawBitmap: *const fn (*Drawer, hbitmap: ?*anyopaque, x: i32, y: i32, w: i32, h: i32, mode: StretchMode, alpha: u8) callconv(cc) void,
        DrawIcon: *const fn (*Drawer, hicon: ?*anyopaque, x: i32, y: i32, w: i32, h: i32) callconv(cc) void,
        GetTextExtent: *const fn (*Drawer, text: WStr, w: *i32, h: *i32) callconv(cc) void,
        DrawLine: *const fn (*Drawer, x1: i32, y1: i32, x2: i32, y2: i32, color: u32, width: i32, dot_line: bool, alpha: u8) callconv(cc) void,
        GetHDC: *const fn (*Drawer) callconv(cc) ?*anyopaque,
    };

    pub const version = 1;
};

fn slotIndex(comptime VT: type, comptime name: []const u8) usize {
    comptime for (@typeInfo(VT).@"struct".field_names, 0..) |f, i| {
        if (std.mem.eql(u8, f, name)) return i;
    };
    @compileError("no slot " ++ name);
}

/// Number of IPluginItem slots a plugin of `version` provides.
pub fn itemSlots(version: i32) usize {
    const VT = Item.VTable;
    return if (version >= 8) @typeInfo(VT).@"struct".field_names.len else if (version >= 6) comptime slotIndex(VT, "DrawItemEx") else if (version >= 4) comptime slotIndex(VT, "IsDrawResourceUsageGraph") else if (version >= 3) comptime slotIndex(VT, "OnKeboardEvent") else comptime slotIndex(VT, "GetItemWidthEx");
}

/// Number of ITMPlugin slots a plugin of `version` provides.
pub fn pluginSlots(version: i32) usize {
    const VT = Plugin.VTable;
    return if (version >= 7) @typeInfo(VT).@"struct".field_names.len else if (version >= 5) comptime slotIndex(VT, "OnInitialize") else if (version >= 2) comptime slotIndex(VT, "GetPluginIcon") else comptime slotIndex(VT, "GetTooltipInfo");
}

/// True when a plugin of `version` has the slot named `name` in its
/// IPluginItem (or ITMPlugin, by `VT`) table.
pub fn has(comptime VT: type, comptime name: []const u8, version: i32) bool {
    const i = comptime slotIndex(VT, name);
    const n = if (VT == Item.VTable) itemSlots(version) else pluginSlots(version);
    return i < n;
}

const testing = std.testing;

test "tables have the slot counts of the C++ header" {
    try testing.expectEqual(16, @typeInfo(Item.VTable).@"struct".field_names.len);
    try testing.expectEqual(15, @typeInfo(Plugin.VTable).@"struct".field_names.len);
    try testing.expectEqual(12, @typeInfo(Host.VTable).@"struct".field_names.len);
    try testing.expectEqual(10, @typeInfo(Drawer.VTable).@"struct".field_names.len);
    try testing.expectEqual(16 * @sizeOf(usize), @sizeOf(Item.VTable));
    // MonitorInfo: two u64 then nine int, padded to 8.
    try testing.expectEqual(56, @sizeOf(MonitorInfo));
    try testing.expectEqual(16, @offsetOf(MonitorInfo, "cpu_usage"));
}

test "slots by API version" {
    try testing.expectEqual(8, itemSlots(1));
    try testing.expectEqual(10, itemSlots(3));
    try testing.expectEqual(12, itemSlots(5));
    try testing.expectEqual(14, itemSlots(7));
    try testing.expectEqual(16, itemSlots(8));
    try testing.expectEqual(16, itemSlots(9));
    try testing.expectEqual(6, pluginSlots(1));
    try testing.expectEqual(8, pluginSlots(4));
    try testing.expectEqual(14, pluginSlots(6));
    try testing.expectEqual(15, pluginSlots(7));
    try testing.expect(!has(Plugin.VTable, "OnInitialize", 6));
    try testing.expect(has(Plugin.VTable, "OnInitialize", 7));
    try testing.expect(!has(Item.VTable, "DrawItemEx", 7));
    try testing.expect(has(Item.VTable, "OnMouseEvent", 3));
}
