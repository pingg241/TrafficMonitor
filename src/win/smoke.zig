//! A self-test of the real window, run by `TrafficMonitor.exe --smoke-test
//! <dir>` (used by the Windows CI). It walks through the window's behaviour
//! step by step on a timer, records every check that fails, then closes the
//! window. `main` turns failures and leaks into the exit code.

const std = @import("std");
const w = @import("w32.zig");
const app_mod = @import("app.zig");
const core = @import("core");
const platform = @import("platform.zig");
const render = @import("render.zig");
const snap = core.snap;
const App = app_mod.App;

const log = std.log.scoped(.smoke);

pub const step_ms = 400;

pub const Smoke = struct {
    n: u8 = 0,
    failures: u32 = 0,
    checks: u32 = 0,
    docked_target: ?snap.Rect = null,

    fn check(s: *Smoke, ok: bool, comptime what: []const u8, args: anytype) void {
        s.checks += 1;
        if (ok) {
            log.info("ok   " ++ what, args);
        } else {
            s.failures += 1;
            log.err("FAIL " ++ what, args);
        }
    }

    pub fn step(s: *Smoke, app: *App) void {
        const hwnd = app.hwnd.?;
        defer s.n += 1;
        switch (s.n) {
            0 => {
                s.check(w.IsWindowVisible(hwnd) != 0, "window is visible", .{});
                s.check(app.renderer.dc != null, "a frame has been drawn", .{});
                const base = app.sizeForDpi(w.USER_DEFAULT_SCREEN_DPI);
                s.check(app.current.width() > 0 and app.current.height() > 0, "window has a size ({d}x{d}, {d}x{d} at 96 dpi)", .{ app.current.width(), app.current.height(), base[0], base[1] });
                var physical: usize = 0;
                for (app.sampler.ifaces.items) |i| {
                    log.info("interface kind={t} up={} rx={d} tx={d} \"{s}\"", .{ i.sample.kind, i.sample.up, i.sample.rx_bytes, i.sample.tx_bytes, i.description });
                    if (i.sample.kind == .physical) physical += 1;
                }
                s.check(app.sampler.ifaces.items.len > 0, "interface table read ({d} rows, {d} physical)", .{ app.sampler.ifaces.items.len, physical });
                var buf: [16]snap.Monitor = undefined;
                for (app_mod.monitors(&buf)) |m| log.info("monitor full={any} work={any}", .{ m.full, m.work });
                log.info("dpi={d} dark={} accent=0x{X:0>8} fullscreen_app={}", .{ app.dpi, app.dark, app.accent, platform.fullscreenAppRunning() });
            },
            1 => {
                const before = app.current.height();
                app.settings.show_details = !app.settings.show_details;
                app.relayout();
                s.check(app.current.height() != before, "toggling details resizes ({d} -> {d})", .{ before, app.current.height() });
            },
            2 => {
                app.dpi = 144;
                app.renderer.setScale(app.scale()) catch {};
                app.relayout();
                const want = app.sizeForDpi(144);
                s.check(app.current.width() == want[0] and app.current.height() == want[1], "150% DPI size {d}x{d} (want {d}x{d})", .{ app.current.width(), app.current.height(), want[0], want[1] });
                s.check(app.renderer.width == want[0], "surface follows DPI", .{});
            },
            3 => {
                app.dpi = w.USER_DEFAULT_SCREEN_DPI;
                app.renderer.setScale(1) catch {};
                app.relayout();
                const want = app.sizeForDpi(w.USER_DEFAULT_SCREEN_DPI);
                s.check(app.current.width() == want[0], "back to 100% DPI", .{});
            },
            4 => {
                // Dock to the outer edge of the primary monitor that has no
                // taskbar, then slide out of sight.
                var buf: [16]snap.Monitor = undefined;
                const mons = app_mod.monitors(&buf);
                const m = mons[0];
                const wd = app.current.width();
                const ht = app.current.height();
                const top = m.work.top + @divTrunc(m.work.height() - ht, 2);
                const candidates = [_]snap.Rect{
                    .{ .left = m.work.right - wd, .top = top, .right = m.work.right, .bottom = top + ht },
                    .{ .left = m.work.left, .top = top, .right = m.work.left + wd, .bottom = top + ht },
                };
                var edge: core.settings.Edge = .none;
                for (candidates) |r| {
                    edge = snap.hideEdge(r, mons);
                    if (edge != .none) {
                        app.shown = r;
                        app.setWindowRect(r);
                        break;
                    }
                }
                s.check(edge != .none, "found an outer edge to dock to ({t})", .{edge});
                if (edge == .none) return;
                app.dock_edge = edge;
                app.hidden = true;
                s.docked_target = snap.hiddenRect(app.shown, edge, app.stripPx());
                app.startAnim(s.docked_target.?);
            },
            5 => {
                if (s.docked_target) |t| {
                    var wr: w.RECT = .{};
                    _ = w.GetWindowRect(hwnd, &wr);
                    s.check(app.anim == null and wr.left == t.left and wr.top == t.top, "collapsed to the edge (at {d},{d}, want {d},{d})", .{ wr.left, wr.top, t.left, t.top });
                    app.expand();
                }
            },
            6 => {
                if (s.docked_target != null) {
                    var wr: w.RECT = .{};
                    _ = w.GetWindowRect(hwnd, &wr);
                    s.check(!app.hidden and wr.left == app.shown.left and wr.top == app.shown.top, "slid back out (at {d},{d})", .{ wr.left, wr.top });
                }
                for ([_]core.settings.Theme{ .light, .dark, .system }) |t| {
                    app.settings.theme = t;
                    app.refreshTheme();
                    app.redraw();
                }
                s.check(app.renderer.dc != null, "redraws in every theme", .{});
                app.showHistory();
                s.check(app.history_win != null, "history window opened", .{});
            },
            7 => {
                const hw = app.history_win orelse return;
                s.check(w.IsWindowVisible(hw.hwnd.?) != 0, "history window is visible", .{});
                s.check(hw.paints > 0, "history window painted ({d} frames)", .{hw.paints});
                // Opening it again brings back the same window.
                app.showHistory();
                s.check(app.history_win == hw, "history window is reused", .{});
                hw.paints = 0;
                hw.step(-1);
                hw.setView(.year);
                hw.hover = .{ .bar = 0 };
                _ = w.UpdateWindow(hw.hwnd.?);
                s.check(hw.view == .year and hw.paints > 0, "year view painted", .{});
                hw.setView(.month);
                hw.hover = .{ .cell = 10 };
                hw.goToday();
                s.check(!hw.canStep(1), "cannot page past the current month", .{});
                _ = w.UpdateWindow(hw.hwnd.?);
                _ = hw.onKey(w.VK_ESCAPE);
            },
            8 => {
                s.check(app.history_win == null, "Esc closed the history window", .{});
                // Left open at exit, it must still be cleaned up.
                app.showHistory();
            },
            else => {
                s.check(app.sample_count >= 3, "sampled {d} times", .{app.sample_count});
                s.check(app.model.memory != null, "memory read", .{});
                const t = app.model.todayTotals();
                log.info("selection={any} rx_rate={d} tx_rate={d} today_down={d} today_up={d} cpu={?d:.1}", .{ app.model.selection, app.model.rx_rate, app.model.tx_rate, t.down_bytes, t.up_bytes, app.model.cpu_percent });
                log.info("{d} checks, {d} failed", .{ s.checks, s.failures });
                _ = w.KillTimer(hwnd, 6);
                _ = w.DestroyWindow(hwnd);
            },
        }
    }
};
