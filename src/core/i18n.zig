//! User-visible strings in Chinese and English.
//!
//! The table is checked and converted to UTF-16 (what Win32 wants) at
//! compile time, so a missing translation is a build error and looking a
//! string up costs nothing at run time.

const std = @import("std");

pub const Lang = enum { zh, en };

pub const Id = enum {
    app_name,
    menu_connection,
    menu_auto_select,
    menu_show_details,
    menu_show_graph,
    menu_always_on_top,
    menu_click_through,
    menu_lock_position,
    menu_snap_to_edges,
    menu_edge_auto_hide,
    menu_opacity,
    menu_units,
    menu_unit_auto,
    menu_unit_kilo,
    menu_unit_mega,
    menu_unit_bits,
    menu_unit_short,
    menu_theme,
    menu_theme_system,
    menu_theme_dark,
    menu_theme_light,
    menu_hide_when_fullscreen,
    menu_autostart,
    menu_history,
    menu_connection_info,
    menu_show_window,
    menu_hide_window,
    menu_open_config_dir,
    menu_exit,
    label_cpu,
    label_mem,
    label_today,
    label_month,
    tip_upload,
    tip_download,
    history_title,
    history_today,
    history_month,
    history_year,
    history_total,
    history_no_data,
    history_busiest,
    info_title,
    info_name,
    info_desc,
    info_speed,
    info_auto,
    no_connection,
    already_running,
    click_through_hint,
};

const Entry = struct { Id, []const u8, []const u8 };

/// id, Chinese, English
const entries = [_]Entry{
    .{ .app_name, "TrafficMonitor", "TrafficMonitor" },
    .{ .menu_connection, "选择网络连接", "Network connection" },
    .{ .menu_auto_select, "自动（所有物理网卡）", "Automatic (all physical adapters)" },
    .{ .menu_show_details, "显示 CPU 和内存", "Show CPU and memory" },
    .{ .menu_show_graph, "显示网速曲线", "Show speed graph" },
    .{ .menu_always_on_top, "总在最前", "Always on top" },
    .{ .menu_click_through, "鼠标穿透", "Click-through" },
    .{ .menu_lock_position, "锁定位置", "Lock position" },
    .{ .menu_snap_to_edges, "吸附到屏幕边缘", "Snap to screen edges" },
    .{ .menu_edge_auto_hide, "贴边时自动隐藏", "Auto-hide when docked" },
    .{ .menu_opacity, "不透明度", "Opacity" },
    .{ .menu_units, "单位", "Units" },
    .{ .menu_unit_auto, "自动", "Automatic" },
    .{ .menu_unit_kilo, "固定为 KB/s", "Always KB/s" },
    .{ .menu_unit_mega, "固定为 MB/s", "Always MB/s" },
    .{ .menu_unit_bits, "使用比特（Mb/s）", "Use bits (Mb/s)" },
    .{ .menu_unit_short, "简洁模式", "Compact numbers" },
    .{ .menu_theme, "外观", "Appearance" },
    .{ .menu_theme_system, "跟随系统", "Follow system" },
    .{ .menu_theme_dark, "深色", "Dark" },
    .{ .menu_theme_light, "浅色", "Light" },
    .{ .menu_hide_when_fullscreen, "全屏时隐藏", "Hide when an app is full screen" },
    .{ .menu_autostart, "开机自动运行", "Start with Windows" },
    .{ .menu_history, "流量统计…", "Traffic history…" },
    .{ .menu_connection_info, "连接详情…", "Connection details…" },
    .{ .menu_show_window, "显示悬浮窗", "Show window" },
    .{ .menu_hide_window, "隐藏悬浮窗", "Hide window" },
    .{ .menu_open_config_dir, "打开配置文件夹", "Open settings folder" },
    .{ .menu_exit, "退出", "Exit" },
    .{ .label_cpu, "CPU", "CPU" },
    .{ .label_mem, "内存", "MEM" },
    .{ .label_today, "今日", "Today" },
    .{ .label_month, "本月", "This month" },
    .{ .tip_upload, "上传", "Up" },
    .{ .tip_download, "下载", "Down" },
    .{ .history_title, "流量统计", "Traffic history" },
    .{ .history_today, "今天", "Today" },
    .{ .history_month, "月", "Month" },
    .{ .history_year, "年", "Year" },
    .{ .history_total, "合计", "Total" },
    .{ .history_no_data, "这段时间没有记录", "Nothing recorded in this period" },
    .{ .history_busiest, "最多", "Busiest" },
    .{ .info_title, "连接详情", "Connection details" },
    .{ .info_name, "名称", "Name" },
    .{ .info_desc, "描述", "Description" },
    .{ .info_speed, "链路速率", "Link speed" },
    .{ .info_auto, "当前统计所有物理网卡：", "Counting all physical adapters:" },
    .{ .no_connection, "（没有网络连接）", "(no network connection)" },
    .{ .already_running, "TrafficMonitor 已在运行。", "TrafficMonitor is already running." },
    .{ .click_through_hint, "鼠标穿透已开启，可从托盘图标的菜单中关闭。", "Click-through is on. Turn it off from the tray icon's menu." },
};

const Table = std.EnumArray(Id, [:0]const u16);

fn buildTable(comptime lang: Lang) Table {
    @setEvalBranchQuota(100_000);
    var t: Table = .initUndefined();
    var seen: std.EnumSet(Id) = .empty;
    for (entries) |e| {
        const id, const zh, const en = e;
        if (seen.contains(id)) @compileError("duplicate string " ++ @tagName(id));
        seen.insert(id);
        t.set(id, std.unicode.utf8ToUtf16LeStringLiteral(if (lang == .zh) zh else en));
    }
    for (@typeInfo(Id).@"enum".field_names) |name| {
        if (!seen.contains(@field(Id, name))) @compileError("missing string " ++ name);
    }
    return t;
}

const tables = std.EnumArray(Lang, Table).init(.{
    .zh = buildTable(.zh),
    .en = buildTable(.en),
});

/// UTF-16, NUL-terminated, for Win32 calls.
pub fn get(lang: Lang, id: Id) [:0]const u16 {
    return tables.get(lang).get(id);
}

/// UTF-8, for logs and tests.
pub fn utf8(lang: Lang, comptime id: Id) []const u8 {
    inline for (entries) |e| {
        if (e[0] == id) return if (lang == .zh) e[1] else e[2];
    }
    unreachable;
}

/// Primary language from a Windows LANGID.
pub fn fromLangId(langid: u16) Lang {
    return if (langid & 0x3ff == 0x04) .zh else .en;
}

const testing = std.testing;

test "every string exists in both languages" {
    inline for (@typeInfo(Id).@"enum".field_names) |name| {
        const id = @field(Id, name);
        try testing.expect(get(.zh, id).len > 0);
        try testing.expect(get(.en, id).len > 0);
    }
    try testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("退出"), get(.zh, .menu_exit));
    try testing.expectEqualStrings("Exit", utf8(.en, .menu_exit));
}

test "language from LANGID" {
    try testing.expectEqual(Lang.zh, fromLangId(0x0804)); // zh-CN
    try testing.expectEqual(Lang.zh, fromLangId(0x0404)); // zh-TW
    try testing.expectEqual(Lang.en, fromLangId(0x0409));
}
