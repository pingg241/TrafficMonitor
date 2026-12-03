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
    menu_plugins,
    menu_taskbar,
    menu_taskbar_show,
    menu_taskbar_on_left,
    menu_taskbar_one_row,
    item_up,
    item_down,
    item_total,
    item_cpu,
    item_memory,
    item_today,
    label_total,
    plugin_none,
    plugin_open_dir,
    plugin_options,
    plugin_about,
    plugin_disable,
    plugin_enable,
    plugin_restart_hint,
    plugin_no_options,
    plugin_state_disabled,
    plugin_state_failed,
    plugin_state_faulted,
    plugin_notification,
    plugin_author,
    plugin_version,
    plugin_copyright,
    plugin_url,
    plugin_file,
    plugin_status,
    plugin_status_ok,
    plugin_status_not_x64,
    plugin_status_no_entry,
    plugin_status_version,
    plugin_status_crashed,
    label_temp,
    item_cpu_temp,
    menu_temperature,
    temp_show,
    temp_tip,
    temp_get_driver,
    temp_allow,
    temp_allow_again,
    temp_remove,
    temp_state_off,
    temp_state_no_driver,
    temp_state_not_registered,
    temp_state_moved,
    temp_state_starting,
    temp_state_ok,
    temp_state_failed,
    temp_state_unreachable,
    temp_state_acpi,
    temp_allowed,
    temp_allow_failed,
    temp_removed,
    temp_alert_title,
    temp_alert,
    temp_no_driver_hint,
    menu_update,
    update_check_now,
    update_check_at_start,
    update_download,
    update_title,
    update_available,
    update_up_to_date,
    update_no_release,
    update_failed,
    update_checking,
    update_balloon,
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
    .{ .menu_plugins, "插件", "Plugins" },
    .{ .menu_taskbar, "任务栏窗口", "Taskbar window" },
    .{ .menu_taskbar_show, "在任务栏显示", "Show in the taskbar" },
    .{ .menu_taskbar_on_left, "显示在左侧", "On the left" },
    .{ .menu_taskbar_one_row, "排成一行", "In one row" },
    .{ .item_up, "上传速度", "Upload speed" },
    .{ .item_down, "下载速度", "Download speed" },
    .{ .item_total, "总速度", "Total speed" },
    .{ .item_cpu, "CPU 使用率", "CPU usage" },
    .{ .item_memory, "内存使用率", "Memory usage" },
    .{ .item_today, "今日流量", "Today's traffic" },
    .{ .label_total, "总", "TOT" },
    .{ .plugin_none, "（插件文件夹中没有插件）", "(no plugins in the plugin folder)" },
    .{ .plugin_open_dir, "打开插件文件夹", "Open plugin folder" },
    .{ .plugin_options, "选项…", "Options…" },
    .{ .plugin_about, "关于此插件…", "About this plugin…" },
    .{ .plugin_disable, "禁用此插件", "Disable this plugin" },
    .{ .plugin_enable, "启用此插件", "Enable this plugin" },
    .{ .plugin_restart_hint, "重新启动 TrafficMonitor 后生效。", "This takes effect after TrafficMonitor restarts." },
    .{ .plugin_no_options, "这个插件没有选项。", "This plugin has no options." },
    .{ .plugin_state_disabled, "（已禁用）", " (disabled)" },
    .{ .plugin_state_failed, "（无法加载）", " (could not be loaded)" },
    .{ .plugin_state_faulted, "（出错已停用）", " (stopped after an error)" },
    .{ .plugin_notification, "插件通知", "Plugin notification" },
    .{ .plugin_author, "作者", "Author" },
    .{ .plugin_version, "版本", "Version" },
    .{ .plugin_copyright, "版权", "Copyright" },
    .{ .plugin_url, "网址", "Website" },
    .{ .plugin_file, "文件", "File" },
    .{ .plugin_status, "状态", "Status" },
    .{ .plugin_status_ok, "正常运行", "Running" },
    .{ .plugin_status_not_x64, "不是 64 位插件，无法加载", "Not a 64-bit plugin, cannot be loaded" },
    .{ .plugin_status_no_entry, "不是 TrafficMonitor 插件", "Not a TrafficMonitor plugin" },
    .{ .plugin_status_version, "插件版本不受支持", "Unsupported plugin version" },
    .{ .plugin_status_crashed, "运行时崩溃，已停用", "Crashed and was switched off" },
    .{ .label_temp, "温度", "Temp" },
    .{ .item_cpu_temp, "CPU 温度", "CPU temperature" },
    .{ .menu_temperature, "CPU 温度", "CPU temperature" },
    .{ .temp_show, "显示 CPU 温度", "Show CPU temperature" },
    .{ .temp_tip, "温度过高时提醒（{d}°C）", "Warn when hotter than {d}°C" },
    .{ .temp_get_driver, "下载 PawnIO 驱动（pawnio.eu）…", "Get the PawnIO driver (pawnio.eu)…" },
    .{ .temp_allow, "允许读取温度（需要管理员权限一次）…", "Allow temperature reading (asks for admin once)…" },
    .{ .temp_allow_again, "程序已移动，重新允许读取温度…", "Program moved: allow temperature reading again…" },
    .{ .temp_remove, "停止并移除温度读取…", "Stop and remove temperature reading…" },
    .{ .temp_state_off, "未开启", "Off" },
    .{ .temp_state_no_driver, "未安装 PawnIO 驱动", "PawnIO driver not installed" },
    .{ .temp_state_not_registered, "还没有允许读取温度", "Temperature reading not allowed yet" },
    .{ .temp_state_moved, "程序位置变了，需要重新允许", "The program moved: allow again" },
    .{ .temp_state_starting, "正在启动读取…", "Starting…" },
    .{ .temp_state_ok, "正在读取", "Reading" },
    .{ .temp_state_failed, "读取失败", "Reading failed" },
    .{ .temp_state_unreachable, "温度读取程序无法连接", "Cannot reach the temperature reader" },
    .{ .temp_state_acpi, "（ACPI 热区，可能不准）", " (ACPI zone, may be inaccurate)" },
    .{ .temp_allowed, "已允许读取 CPU 温度。", "CPU temperature reading is allowed." },
    .{ .temp_allow_failed, "没有完成设置，温度读取没有开启。", "Setup did not finish; temperature reading is not on." },
    .{ .temp_removed, "已移除温度读取。", "Temperature reading has been removed." },
    .{ .temp_alert_title, "CPU 温度过高", "CPU is hot" },
    .{ .temp_alert, "CPU 温度已到 {s}。", "The CPU has reached {s}." },
    .{ .temp_no_driver_hint, "读取 CPU 温度需要先安装 PawnIO 驱动。安装完成后，再回到这个菜单选“允许读取温度”。", "Reading the CPU temperature needs the PawnIO driver. Install it, then come back to this menu and choose \"Allow temperature reading\"." },
    .{ .menu_update, "更新", "Updates" },
    .{ .update_check_now, "立即检查更新", "Check for updates now" },
    .{ .update_check_at_start, "启动时自动检查（每天一次）", "Check automatically (once a day)" },
    .{ .update_download, "下载新版本 {s}…", "Download version {s}…" },
    .{ .update_title, "TrafficMonitor 更新", "TrafficMonitor update" },
    .{ .update_available, "有新版本 {s}，当前是 {c}。\n\n要打开下载页面吗？下载和安装由你自己完成。", "Version {s} is available (this is {c}).\n\nOpen the download page? You download and install it yourself." },
    .{ .update_up_to_date, "已是最新版本（{c}）。", "You have the latest version ({c})." },
    .{ .update_no_release, "还没有发布过新版本。", "No version has been released yet." },
    .{ .update_failed, "检查更新失败，请检查网络后重试。", "Could not check for updates. Check the network and try again." },
    .{ .update_checking, "正在检查更新…", "Checking for updates…" },
    .{ .update_balloon, "新版本 {s} 已发布，点这里打开下载页面。", "Version {s} is out. Click here to open the download page." },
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
