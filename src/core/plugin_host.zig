//! The plugin manager: everything about plugins that does not depend on
//! how a DLL is loaded. The Windows layer loads each DLL, gets its
//! `ITMPlugin*` and hands it to `Manager.add`; from then on every call into
//! the plugin goes through here, which
//!
//! - only calls methods the plugin's API version has (older plugins have
//!   shorter function tables),
//! - runs each call under `guard`, so a plugin that crashes is switched off
//!   instead of taking the app down, and is never called again,
//! - copies every string a plugin returns before using it, inside the same
//!   guard, since a bad pointer from a plugin would fault on reading.

const std = @import("std");
const abi = @import("plugin_abi.zig");
const guard = @import("guard.zig");

const log = std.log.scoped(.plugins);

pub const State = enum {
    loaded,
    /// Turned off by the user (config.ini `plugin_disabled`).
    disabled,
    load_failed,
    no_entry_point,
    no_instance,
    unsupported_version,
    /// Crashed in one of its methods; no longer called.
    faulted,
};

pub const Item = struct {
    ptr: *abi.Item,
    /// Stable id the plugin gives the item; used in config.ini.
    id: []u8,
    name: []u8,
    custom_draw: bool,
    /// Width at 96 DPI the plugin asks for when it draws itself.
    width_dip: i32,
};

pub const Plugin = struct {
    /// File name, e.g. "PluginDemo.dll".
    file_name: []u8,
    /// The DLL handle, owned by the platform layer.
    module: ?*anyopaque = null,
    instance: ?*abi.Plugin = null,
    version: i32 = 0,
    state: State,
    /// GetLastError() for load_failed / no_entry_point.
    os_error: u32 = 0,
    fault_code: u32 = 0,
    /// The method that crashed.
    fault_in: []const u8 = "",
    info: [abi.info_count][]u8 = @splat(&.{}),
    items: std.ArrayList(Item) = .empty,

    pub fn name(p: *const Plugin) []const u8 {
        const n = p.info[@backingInt(abi.InfoIndex.name)];
        return if (n.len > 0) n else p.file_name;
    }

    pub fn infoText(p: *const Plugin, i: abi.InfoIndex) []const u8 {
        return p.info[@intCast(@backingInt(i))];
    }

    pub fn active(p: *const Plugin) bool {
        return p.state == .loaded;
    }

    fn has(p: *const Plugin, comptime VT: type, comptime method: []const u8) bool {
        return p.active() and abi.has(VT, method, p.version);
    }

    fn deinit(p: *Plugin, gpa: std.mem.Allocator) void {
        for (p.items.items) |it| {
            gpa.free(it.id);
            gpa.free(it.name);
        }
        p.items.deinit(gpa);
        for (p.info) |s| gpa.free(s);
        gpa.free(p.file_name);
    }
};

/// Index of a plugin and of one of its items.
pub const ItemRef = struct { plugin: u16, item: u16 };

pub const TextKind = enum { label, value, sample, name };

/// Plugins that keep returning items are cut off here.
pub const max_items_per_plugin = 64;

/// Longest string copied from a plugin, in UTF-16 units.
const max_string = 512;

pub const Manager = struct {
    gpa: std.mem.Allocator,
    plugins: std.ArrayList(Plugin) = .empty,
    host: *abi.Host,
    /// "<config dir>\plugins\", NUL-terminated, passed to plugins.
    config_dir: [:0]const u16,

    pub fn init(gpa: std.mem.Allocator, host: *abi.Host, config_dir: []const u16) !Manager {
        return .{ .gpa = gpa, .host = host, .config_dir = try gpa.dupeSentinel(u16, config_dir, 0) };
    }

    /// Frees what the manager owns. Unloading the DLLs is the platform's
    /// job: see `unloadable`.
    pub fn deinit(m: *Manager) void {
        for (m.plugins.items) |*p| p.deinit(m.gpa);
        m.plugins.deinit(m.gpa);
        m.gpa.free(m.config_dir);
        m.* = undefined;
    }

    /// Whether the DLL of `p` may be unloaded at exit. A plugin that
    /// crashed may have left threads or hooks behind, so it stays loaded.
    pub fn unloadable(p: *const Plugin) bool {
        return p.module != null and p.state != .faulted;
    }

    /// Records a plugin that could not be loaded (or is disabled).
    pub fn addFailed(m: *Manager, file_name: []const u8, state: State, os_error: u32) !void {
        const name = try m.gpa.dupe(u8, file_name);
        errdefer m.gpa.free(name);
        try m.plugins.append(m.gpa, .{ .file_name = name, .state = state, .os_error = os_error });
    }

    /// Takes over a loaded plugin: checks its version, initialises it and
    /// reads its information and items. The plugin is kept in the list
    /// whatever happens, so the user can see why it does not work.
    pub fn add(m: *Manager, file_name: []const u8, module: ?*anyopaque, instance: ?*abi.Plugin) !void {
        const name = try m.gpa.dupe(u8, file_name);
        errdefer m.gpa.free(name);
        try m.plugins.ensureUnusedCapacity(m.gpa, 1);
        m.plugins.appendAssumeCapacity(.{ .file_name = name, .module = module, .instance = instance, .state = if (instance == null) .no_instance else .loaded });
        const pi = m.plugins.items.len - 1;
        if (instance == null) return;
        const p = &m.plugins.items[pi];

        p.version = m.guarded(pi, "GetAPIVersion", i32, p.instance.?, struct {
            fn f(pl: *abi.Plugin) i32 {
                return pl.vtable.GetAPIVersion(pl);
            }
        }.f) orelse return;
        if (p.version <= 0) {
            p.state = .unsupported_version;
            return;
        }

        if (p.has(abi.Plugin.VTable, "OnInitialize")) {
            _ = m.guarded(pi, "OnInitialize", void, .{ p.instance.?, m.host }, struct {
                fn f(a: struct { *abi.Plugin, *abi.Host }) void {
                    a[0].vtable.OnInitialize(a[0], a[1]);
                }
            }.f) orelse return;
        }
        if (p.has(abi.Plugin.VTable, "OnExtenedInfo")) {
            m.extendedOne(pi, .config_dir, m.config_dir);
            if (!p.active()) return;
        }

        for (0..abi.info_count) |i| {
            var buf: [max_string]u16 = undefined;
            const s = m.guarded(pi, "GetInfo", []const u16, .{ p.instance.?, @as(abi.InfoIndex, @fromBackingInt(@intCast(i))), &buf }, struct {
                fn f(a: struct { *abi.Plugin, abi.InfoIndex, *[max_string]u16 }) []const u16 {
                    return copyW(a[0].vtable.GetInfo(a[0], a[1]), a[2]);
                }
            }.f) orelse return;
            p.info[i] = try toUtf8(m.gpa, s);
        }

        var index: i32 = 0;
        while (index < max_items_per_plugin) : (index += 1) {
            const got = m.guarded(pi, "GetItem", ?*abi.Item, .{ p.instance.?, index }, struct {
                fn f(a: struct { *abi.Plugin, i32 }) ?*abi.Item {
                    return a[0].vtable.GetItem(a[0], a[1]);
                }
            }.f) orelse return;
            const it = got orelse break;
            try m.addItem(pi, it);
            if (!p.active()) return;
        }
    }

    fn addItem(m: *Manager, pi: usize, it: *abi.Item) !void {
        const p = &m.plugins.items[pi];
        const Facts = struct { id: [max_string]u16, id_len: usize, name: [max_string]u16, name_len: usize, custom: bool, width: i32 };
        var facts: Facts = undefined;
        _ = m.guarded(pi, "item properties", void, .{ it, &facts }, struct {
            fn f(a: struct { *abi.Item, *Facts }) void {
                const ip, const out = a;
                out.id_len = copyW(ip.vtable.GetItemId(ip), &out.id).len;
                out.name_len = copyW(ip.vtable.GetItemName(ip), &out.name).len;
                out.custom = ip.vtable.IsCustomDraw(ip);
                out.width = if (out.custom) ip.vtable.GetItemWidth(ip) else 0;
            }
        }.f) orelse return;
        const id = try toUtf8(m.gpa, facts.id[0..facts.id_len]);
        errdefer m.gpa.free(id);
        const nm = try toUtf8(m.gpa, facts.name[0..facts.name_len]);
        errdefer m.gpa.free(nm);
        try p.items.append(m.gpa, .{ .ptr = it, .id = id, .name = nm, .custom_draw = facts.custom, .width_dip = facts.width });
    }

    /// Runs one call into plugin `pi` under the guard. On a fault the plugin
    /// is switched off for good and null is returned.
    fn guarded(m: *Manager, pi: usize, comptime what: []const u8, comptime R: type, context: anytype, comptime f: fn (@TypeOf(context)) R) ?R {
        // A plugin that crashed may have left its own state broken: none
        // of its code runs again, whichever path asks.
        if (m.plugins.items[pi].state == .faulted) return null;
        return guard.call(R, context, f) catch {
            const p = &m.plugins.items[pi];
            p.state = .faulted;
            p.fault_code = guard.last_code;
            p.fault_in = what;
            log.err("plugin {s} crashed in {s} ({s}, 0x{X:0>8}); it has been switched off", .{ p.file_name, what, guard.describe(p.fault_code), p.fault_code });
            return null;
        };
    }

    fn extendedOne(m: *Manager, pi: usize, index: abi.ExtendedInfo, data: [:0]const u16) void {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "OnExtenedInfo")) return;
        _ = m.guarded(pi, "OnExtenedInfo", void, .{ p.instance.?, index, data.ptr }, struct {
            fn f(a: struct { *abi.Plugin, abi.ExtendedInfo, [*:0]const u16 }) void {
                a[0].vtable.OnExtenedInfo(a[0], a[1], a[2]);
            }
        }.f);
    }

    /// Passes a setting to every plugin that takes them.
    pub fn extended(m: *Manager, index: abi.ExtendedInfo, data: [:0]const u16) void {
        for (0..m.plugins.items.len) |pi| m.extendedOne(pi, index, data);
    }

    /// Once per sample: lets every plugin read its data and tells it ours.
    pub fn sample(m: *Manager, info: *const abi.MonitorInfo) void {
        for (m.plugins.items, 0..) |*p, pi| {
            if (!p.active()) continue;
            _ = m.guarded(pi, "DataRequired", void, p.instance.?, struct {
                fn f(pl: *abi.Plugin) void {
                    pl.vtable.DataRequired(pl);
                }
            }.f) orelse continue;
            _ = m.guarded(pi, "OnMonitorInfo", void, .{ p.instance.?, info }, struct {
                fn f(a: struct { *abi.Plugin, *const abi.MonitorInfo }) void {
                    a[0].vtable.OnMonitorInfo(a[0], a[1]);
                }
            }.f);
        }
    }

    pub fn item(m: *const Manager, ref: ItemRef) *const Item {
        return &m.plugins.items[ref.plugin].items.items[ref.item];
    }

    /// The item with this id in an active plugin.
    pub fn findItem(m: *const Manager, id: []const u8) ?ItemRef {
        for (m.plugins.items, 0..) |*p, pi| {
            if (!p.active()) continue;
            for (p.items.items, 0..) |it, ii| {
                if (std.mem.eql(u8, it.id, id)) return .{ .plugin = @intCast(pi), .item = @intCast(ii) };
            }
        }
        return null;
    }

    pub fn itemActive(m: *const Manager, ref: ItemRef) bool {
        return ref.plugin < m.plugins.items.len and m.plugins.items[ref.plugin].active();
    }

    /// Copies one of an item's strings into `buf` (UTF-16, not terminated).
    pub fn text(m: *Manager, ref: ItemRef, kind: TextKind, buf: []u16) ?[]const u16 {
        if (!m.itemActive(ref)) return null;
        const it = m.item(ref).ptr;
        return m.guarded(ref.plugin, "item text", []const u16, .{ it, kind, buf }, struct {
            fn f(a: struct { *abi.Item, TextKind, []u16 }) []const u16 {
                const i = a[0];
                const s = switch (a[1]) {
                    .label => i.vtable.GetItemLableText(i),
                    .value => i.vtable.GetItemValueText(i),
                    .sample => i.vtable.GetItemValueSampleText(i),
                    .name => i.vtable.GetItemName(i),
                };
                return copyW(s, a[2]);
            }
        }.f);
    }

    pub fn tooltip(m: *Manager, pi: usize, buf: []u16) ?[]const u16 {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "GetTooltipInfo")) return null;
        return m.guarded(pi, "GetTooltipInfo", []const u16, .{ p.instance.?, buf }, struct {
            fn f(a: struct { *abi.Plugin, []u16 }) []const u16 {
                return copyW(a[0].vtable.GetTooltipInfo(a[0]), a[1]);
            }
        }.f);
    }

    /// Opens the plugin's own settings dialog. Null if it has none (or
    /// crashed).
    pub fn showOptions(m: *Manager, pi: usize, parent: abi.Hwnd) ?abi.OptionResult {
        const p = &m.plugins.items[pi];
        if (!p.active()) return null;
        const r = m.guarded(pi, "ShowOptionsDialog", abi.OptionResult, .{ p.instance.?, parent }, struct {
            fn f(a: struct { *abi.Plugin, abi.Hwnd }) abi.OptionResult {
                return a[0].vtable.ShowOptionsDialog(a[0], a[1]);
            }
        }.f) orelse return null;
        return if (r == .not_provided) null else r;
    }

    /// Whether the plugin has a settings dialog. There is no way to ask, so
    /// like the old version this assumes it does; `showOptions` returns
    /// null when it turns out not to.
    pub fn commandCount(m: *Manager, pi: usize) usize {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "GetCommandCount")) return 0;
        const n = m.guarded(pi, "GetCommandCount", i32, p.instance.?, struct {
            fn f(pl: *abi.Plugin) i32 {
                return pl.vtable.GetCommandCount(pl);
            }
        }.f) orelse return 0;
        return @intCast(std.math.clamp(n, 0, 32));
    }

    pub fn commandName(m: *Manager, pi: usize, index: usize, buf: []u16) ?[]const u16 {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "GetCommandName")) return null;
        return m.guarded(pi, "GetCommandName", []const u16, .{ p.instance.?, @as(i32, @intCast(index)), buf }, struct {
            fn f(a: struct { *abi.Plugin, i32, []u16 }) []const u16 {
                return copyW(a[0].vtable.GetCommandName(a[0], a[1]), a[2]);
            }
        }.f);
    }

    pub fn commandChecked(m: *Manager, pi: usize, index: usize) bool {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "IsCommandChecked")) return false;
        return (m.guarded(pi, "IsCommandChecked", i32, .{ p.instance.?, @as(i32, @intCast(index)) }, struct {
            fn f(a: struct { *abi.Plugin, i32 }) i32 {
                return a[0].vtable.IsCommandChecked(a[0], a[1]);
            }
        }.f) orelse 0) != 0;
    }

    pub fn runCommand(m: *Manager, pi: usize, index: usize, hwnd: abi.Hwnd) void {
        const p = &m.plugins.items[pi];
        if (!p.has(abi.Plugin.VTable, "OnPluginCommand")) return;
        _ = m.guarded(pi, "OnPluginCommand", void, .{ p.instance.?, @as(i32, @intCast(index)), hwnd }, struct {
            fn f(a: struct { *abi.Plugin, i32, abi.Hwnd }) void {
                a[0].vtable.OnPluginCommand(a[0], a[1], a[2], null);
            }
        }.f);
    }

    /// Passes a mouse event to an item. True when the plugin handled it
    /// and the app should do nothing more.
    pub fn mouse(m: *Manager, ref: ItemRef, ev: abi.MouseEvent, x: i32, y: i32, hwnd: abi.Hwnd, flag: i32) bool {
        if (!m.itemActive(ref)) return false;
        const p = &m.plugins.items[ref.plugin];
        if (!p.has(abi.Item.VTable, "OnMouseEvent")) return false;
        const it = m.item(ref).ptr;
        return (m.guarded(ref.plugin, "OnMouseEvent", i32, .{ it, ev, x, y, hwnd, flag }, struct {
            fn f(a: struct { *abi.Item, abi.MouseEvent, i32, i32, abi.Hwnd, i32 }) i32 {
                return a[0].vtable.OnMouseEvent(a[0], a[1], a[2], a[3], a[4], a[5]);
            }
        }.f) orelse 0) != 0;
    }

    /// Lets a custom-draw item draw through the drawer interface (API 8).
    /// False if the plugin does not support that (or crashed); the caller
    /// then falls back to `drawLegacy`.
    pub fn drawEx(m: *Manager, ref: ItemRef, drawer: *abi.Drawer, x: i32, y: i32, w: i32, h: i32, dark: bool) bool {
        if (!m.itemActive(ref)) return false;
        const p = &m.plugins.items[ref.plugin];
        if (!p.has(abi.Item.VTable, "DrawItemEx")) return false;
        const it = m.item(ref).ptr;
        return m.guarded(ref.plugin, "DrawItemEx", bool, .{ it, drawer, x, y, w, h, dark }, struct {
            fn f(a: struct { *abi.Item, *abi.Drawer, i32, i32, i32, i32, bool }) bool {
                return a[0].vtable.DrawItemEx(a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
            }
        }.f) orelse false;
    }

    /// Lets a custom-draw item draw on a GDI device context.
    pub fn drawLegacy(m: *Manager, ref: ItemRef, hdc: *anyopaque, x: i32, y: i32, w: i32, h: i32, dark: bool) void {
        if (!m.itemActive(ref)) return;
        const it = m.item(ref).ptr;
        _ = m.guarded(ref.plugin, "DrawItem", void, .{ it, hdc, x, y, w, h, dark }, struct {
            fn f(a: struct { *abi.Item, *anyopaque, i32, i32, i32, i32, bool }) void {
                a[0].vtable.DrawItem(a[0], a[1], a[2], a[3], a[4], a[5], a[6]);
            }
        }.f);
    }

    /// Number of plugins in each state, for logs and the self-test.
    pub fn count(m: *const Manager, state: State) usize {
        var n: usize = 0;
        for (m.plugins.items) |p| n += @intFromBool(p.state == state);
        return n;
    }

    pub fn byFileName(m: *const Manager, file_name: []const u8) ?*const Plugin {
        for (m.plugins.items) |*p| {
            if (std.ascii.eqlIgnoreCase(p.file_name, file_name)) return p;
        }
        return null;
    }
};

/// Copies a plugin's NUL-terminated string into `buf`, cut at its size.
fn copyW(s: abi.WStr, buf: []u16) []const u16 {
    const p = s orelse return buf[0..0];
    var n: usize = 0;
    while (n < buf.len and p[n] != 0) : (n += 1) buf[n] = p[n];
    return buf[0..n];
}

fn toUtf8(gpa: std.mem.Allocator, s: []const u16) ![]u8 {
    return std.unicode.wtf16LeToWtf8Alloc(gpa, s);
}

// --- Tests: fake plugins written in Zig with the same tables ------------------------

const testing = std.testing;
const cc = abi.cc;
const W = std.unicode.utf8ToUtf16LeStringLiteral;

const FakeItem = struct {
    base: abi.Item,
    id: [:0]const u16,
    text: [:0]const u16,

    fn self(i: *const abi.Item) *const FakeItem {
        return @fieldParentPtr("base", i);
    }
    fn name(_: *const abi.Item) callconv(cc) abi.WStr {
        return W("Fake item");
    }
    fn id_(i: *const abi.Item) callconv(cc) abi.WStr {
        return self(i).id;
    }
    fn label(_: *const abi.Item) callconv(cc) abi.WStr {
        return W("Fake:");
    }
    fn value(i: *const abi.Item) callconv(cc) abi.WStr {
        return self(i).text;
    }
    fn sample(_: *const abi.Item) callconv(cc) abi.WStr {
        return W("00:00");
    }
    fn custom(_: *const abi.Item) callconv(cc) bool {
        return false;
    }
    fn width(_: *const abi.Item) callconv(cc) i32 {
        return 0;
    }
    fn draw(_: *abi.Item, _: ?*anyopaque, _: i32, _: i32, _: i32, _: i32, _: bool) callconv(cc) void {}
};

/// Slots past a plugin's version point here; reaching one is a host bug.
var bad_calls: u32 = 0;
fn badSlot() callconv(cc) void {
    bad_calls += 1;
}

const FakePlugin = struct {
    base: abi.Plugin,
    version: i32,
    items: []FakeItem,
    data_required: u32 = 0,
    last_up: u64 = 0,
    host: ?*abi.Host = null,
    config_dir_len: usize = 0,
    /// GetItem returns the first item for every index.
    endless: bool = false,

    fn self(p: anytype) *FakePlugin {
        return @constCast(@as(*const FakePlugin, @fieldParentPtr("base", p)));
    }
    fn apiVersion(p: *const abi.Plugin) callconv(cc) i32 {
        return self(p).version;
    }
    fn getItem(p: *abi.Plugin, i: i32) callconv(cc) ?*abi.Item {
        const s = self(p);
        if (s.endless) return &s.items[0].base;
        if (i < 0 or i >= s.items.len) return null;
        return &s.items[@intCast(i)].base;
    }
    fn dataRequired(p: *abi.Plugin) callconv(cc) void {
        self(p).data_required += 1;
    }
    fn options(_: *abi.Plugin, _: abi.Hwnd) callconv(cc) abi.OptionResult {
        return .not_provided;
    }
    fn info(_: *abi.Plugin, i: abi.InfoIndex) callconv(cc) abi.WStr {
        return switch (i) {
            .name => W("Fake plugin"),
            .author => W("Tester"),
            else => null,
        };
    }
    fn monitorInfo(p: *abi.Plugin, mi: *const abi.MonitorInfo) callconv(cc) void {
        self(p).last_up = mi.up_speed;
    }
    fn tooltipInfo(_: *abi.Plugin) callconv(cc) abi.WStr {
        return W("tip");
    }
    fn extended(p: *abi.Plugin, i: abi.ExtendedInfo, data: abi.WStr) callconv(cc) void {
        if (i == .config_dir) self(p).config_dir_len = std.mem.len(data.?);
    }
    fn initialize(p: *abi.Plugin, h: *abi.Host) callconv(cc) void {
        self(p).host = h;
    }
};

/// A function table with every slot filled; slots a plugin of `version`
/// would not have point to `badSlot`.
fn allBad(comptime VT: type) VT {
    var vt: VT = undefined;
    inline for (@typeInfo(VT).@"struct".field_names) |f| @field(vt, f) = @ptrCast(&badSlot);
    return vt;
}

fn pluginTable(comptime version: i32) abi.Plugin.VTable {
    var vt: abi.Plugin.VTable = undefined;
    const n = abi.pluginSlots(version);
    inline for (@typeInfo(abi.Plugin.VTable).@"struct".field_names, 0..) |f, i| {
        @field(vt, f) = if (i < n) switch (i) {
            0 => FakePlugin.apiVersion,
            1 => FakePlugin.getItem,
            2 => FakePlugin.dataRequired,
            3 => FakePlugin.options,
            4 => FakePlugin.info,
            5 => FakePlugin.monitorInfo,
            6 => FakePlugin.tooltipInfo,
            7 => FakePlugin.extended,
            14 => FakePlugin.initialize,
            else => @ptrCast(&badSlot),
        } else @ptrCast(&badSlot);
    }
    return vt;
}

fn itemTable(comptime version: i32) abi.Item.VTable {
    var vt: abi.Item.VTable = undefined;
    const n = abi.itemSlots(version);
    inline for (@typeInfo(abi.Item.VTable).@"struct".field_names, 0..) |f, i| {
        @field(vt, f) = if (i < n) switch (i) {
            0 => FakeItem.name,
            1 => FakeItem.id_,
            2 => FakeItem.label,
            3 => FakeItem.value,
            4 => FakeItem.sample,
            5 => FakeItem.custom,
            6 => FakeItem.width,
            7 => FakeItem.draw,
            else => @ptrCast(&badSlot),
        } else @ptrCast(&badSlot);
    }
    return vt;
}

var test_host: abi.Host = .{ .vtable = undefined };

test "a current plugin is initialised, read and sampled" {
    const vt = comptime pluginTable(8);
    const ivt = comptime itemTable(8);
    var items = [_]FakeItem{
        .{ .base = .{ .vtable = &ivt }, .id = W("clock"), .text = W("12:34") },
        .{ .base = .{ .vtable = &ivt }, .id = W("date"), .text = W("2026/12/03") },
    };
    var fake: FakePlugin = .{ .base = .{ .vtable = &vt }, .version = 8, .items = &items };
    var m: Manager = try .init(testing.allocator, &test_host, W("C:\\cfg\\plugins\\"));
    defer m.deinit();
    bad_calls = 0;

    try m.add("Fake.dll", null, &fake.base);
    const p = &m.plugins.items[0];
    try testing.expectEqual(State.loaded, p.state);
    try testing.expectEqual(&test_host, fake.host.?);
    try testing.expectEqual(@as(usize, 15), fake.config_dir_len);
    try testing.expectEqualStrings("Fake plugin", p.name());
    try testing.expectEqualStrings("Tester", p.infoText(.author));
    try testing.expectEqualStrings("", p.infoText(.url));
    try testing.expectEqual(@as(usize, 2), p.items.items.len);
    try testing.expectEqualStrings("date", p.items.items[1].id);

    m.sample(&.{ .up_speed = 1234 });
    try testing.expectEqual(@as(u32, 1), fake.data_required);
    try testing.expectEqual(@as(u64, 1234), fake.last_up);

    const ref = m.findItem("date").?;
    var buf: [32]u16 = undefined;
    try testing.expectEqualSlices(u16, W("2026/12/03"), m.text(ref, .value, &buf).?);
    // Strings longer than the buffer are cut, not overrun.
    var small: [4]u16 = undefined;
    try testing.expectEqualSlices(u16, W("2026"), m.text(ref, .value, &small).?);
    try testing.expectEqualSlices(u16, W("tip"), m.tooltip(0, &buf).?);
    try testing.expect(m.showOptions(0, null) == null);
    try testing.expect(m.findItem("missing") == null);
    try testing.expectEqual(@as(u32, 0), bad_calls);
}

test "an old plugin is never asked for methods it does not have" {
    const vt = comptime pluginTable(1);
    const ivt = comptime itemTable(1);
    var items = [_]FakeItem{.{ .base = .{ .vtable = &ivt }, .id = W("old"), .text = W("1") }};
    var fake: FakePlugin = .{ .base = .{ .vtable = &vt }, .version = 1, .items = &items };
    var m: Manager = try .init(testing.allocator, &test_host, W("C:\\cfg\\plugins\\"));
    defer m.deinit();
    bad_calls = 0;

    try m.add("Old.dll", null, &fake.base);
    m.sample(&.{});
    m.extended(.main_unit_byte, W("1"));
    var buf: [8]u16 = undefined;
    const ref = m.findItem("old").?;
    try testing.expect(m.text(ref, .value, &buf) != null);
    try testing.expect(m.tooltip(0, &buf) == null);
    try testing.expectEqual(@as(usize, 0), m.commandCount(0));
    try testing.expect(!m.mouse(ref, .left_click, 0, 0, null, 0));
    try testing.expect(!m.drawEx(ref, undefined, 0, 0, 1, 1, true));
    try testing.expect(fake.host == null);
    try testing.expectEqual(@as(usize, 0), fake.config_dir_len);
    try testing.expectEqual(@as(u32, 0), bad_calls);
    try testing.expectEqual(State.loaded, m.plugins.items[0].state);
}

test "bad versions, missing instances and endless item lists" {
    const vt = comptime pluginTable(8);
    const ivt = comptime itemTable(8);
    var items = [_]FakeItem{.{ .base = .{ .vtable = &ivt }, .id = W("x"), .text = W("1") }};
    var zero: FakePlugin = .{ .base = .{ .vtable = &vt }, .version = 0, .items = &items };
    var endless: FakePlugin = .{ .base = .{ .vtable = &vt }, .version = 8, .items = &items, .endless = true };
    var m: Manager = try .init(testing.allocator, &test_host, W("C:\\p\\"));
    defer m.deinit();

    try m.add("Zero.dll", null, &zero.base);
    try m.add("Null.dll", null, null);
    try m.add("Endless.dll", null, &endless.base);
    try m.addFailed("Off.dll", .disabled, 0);
    try testing.expectEqual(State.unsupported_version, m.plugins.items[0].state);
    try testing.expectEqual(State.no_instance, m.plugins.items[1].state);
    try testing.expectEqual(@as(usize, max_items_per_plugin), m.plugins.items[2].items.items.len);
    try testing.expectEqual(@as(usize, 1), m.count(.disabled));
    try testing.expect(m.byFileName("off.DLL") != null);
    // Inactive plugins are skipped.
    m.sample(&.{});
    try testing.expectEqual(@as(u32, 0), zero.data_required);
    try testing.expectEqual(@as(u32, 1), endless.data_required);
}

test "a plugin that crashed is never called again" {
    const vt = comptime pluginTable(8);
    const ivt = comptime itemTable(8);
    var items = [_]FakeItem{.{ .base = .{ .vtable = &ivt }, .id = W("a"), .text = W("1") }};
    var fake: FakePlugin = .{ .base = .{ .vtable = &vt }, .version = 8, .items = &items };
    var m: Manager = try .init(testing.allocator, &test_host, W("C:\\cfg\\"));
    defer m.deinit();
    try m.add("Fake.dll", @ptrFromInt(0x1000), &fake.base);
    try testing.expect(Manager.unloadable(&m.plugins.items[0]));

    // As if the guard had caught a fault: from now on every slot of the
    // plugin and its items counts as a bad call.
    m.plugins.items[0].state = .faulted;
    const bad_vt = comptime allBad(abi.Plugin.VTable);
    const bad_ivt = comptime allBad(abi.Item.VTable);
    fake.base.vtable = &bad_vt;
    items[0].base.vtable = &bad_ivt;
    bad_calls = 0;

    const ref: ItemRef = .{ .plugin = 0, .item = 0 };
    var buf: [16]u16 = undefined;
    m.extended(.label_text_color, W("1"));
    m.sample(&.{});
    try testing.expect(m.text(ref, .value, &buf) == null);
    try testing.expect(m.tooltip(0, &buf) == null);
    try testing.expect(m.showOptions(0, null) == null);
    try testing.expectEqual(@as(usize, 0), m.commandCount(0));
    try testing.expect(m.commandName(0, 0, &buf) == null);
    try testing.expect(!m.commandChecked(0, 0));
    m.runCommand(0, 0, null);
    try testing.expect(!m.mouse(ref, .left_click, 0, 0, null, 0));
    var drawer: abi.Drawer = undefined;
    try testing.expect(!m.drawEx(ref, &drawer, 0, 0, 1, 1, true));
    m.drawLegacy(ref, @ptrFromInt(0x2000), 0, 0, 1, 1, true);
    try testing.expect(!m.itemActive(ref));
    try testing.expectEqual(@as(u32, 0), bad_calls);
    // Nor is its DLL unloaded (that would run its DllMain).
    try testing.expect(!Manager.unloadable(&m.plugins.items[0]));
}
