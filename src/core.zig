//! Platform-independent part of TrafficMonitor. Nothing in here calls the
//! operating system, so all of it is unit-tested on any host.

pub const units = @import("core/units.zig");
pub const traffic = @import("core/traffic.zig");
pub const cpu = @import("core/cpu.zig");
pub const ring = @import("core/ring.zig");
pub const history = @import("core/history.zig");
pub const ini = @import("core/ini.zig");
pub const settings = @import("core/settings.zig");
pub const snap = @import("core/snap.zig");
pub const i18n = @import("core/i18n.zig");
pub const model = @import("core/model.zig");
pub const store = @import("core/store.zig");
pub const calendar = @import("core/calendar.zig");
pub const plugin_abi = @import("core/plugin_abi.zig");
pub const guard = @import("core/guard.zig");
pub const plugin_host = @import("core/plugin_host.zig");
pub const taskbar_layout = @import("core/taskbar_layout.zig");
pub const sensor = @import("core/sensor.zig");
pub const update = @import("core/update.zig");
pub const motion = @import("core/motion.zig");
