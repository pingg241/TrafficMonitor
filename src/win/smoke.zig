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
const sensor_helper = @import("sensor_helper.zig");
const App = app_mod.App;

const log = std.log.scoped(.smoke);

pub const step_ms = 400;

pub const Smoke = struct {
    n: u8 = 0,
    /// Counts steps, for the watchdog (crash.startWatchdog).
    beats: std.atomic.Value(u32) = .init(0),
    last_logged: u8 = 255,
    failures: u32 = 0,
    checks: u32 = 0,
    docked_target: ?snap.Rect = null,
    // Taskbar window.
    tb_list_full: ?snap.Rect = null,
    tb_list: ?w.HWND = null,
    old_shell: ?w.HWND = null,
    restart_wait: u8 = 0,
    explorer_launched: bool = false,
    // CPU temperature.
    temp_wait: u8 = 0,
    update_wait: u8 = 0,
    // Docking.
    dock_edge: core.settings.Edge = .none,
    drop_target: ?snap.Rect = null,
    wait: u8 = 0,
    flashes: u32 = 0,
    cpu_start: CpuMark = .{},

    fn check(s: *Smoke, ok: bool, comptime what: []const u8, args: anytype) void {
        s.checks += 1;
        if (ok) {
            log.info("ok   " ++ what, args);
        } else {
            s.failures += 1;
            log.err("FAIL " ++ what, args);
        }
    }

    /// Checks the self-test plugins that are present in bin\plugins (CI
    /// puts them there; the workflow checks that they were all found).
    fn checkPlugins(s: *Smoke, app: *App) void {
        const p = app.plugins orelse {
            log.info("no plugin support", .{});
            return;
        };
        const mgr = &p.mgr;
        for (mgr.plugins.items) |*pl| {
            log.info("plugin {s}: state={t} version={d} items={d} fault={s} 0x{X:0>8} error={d}", .{ pl.file_name, pl.state, pl.version, pl.items.items.len, pl.fault_in, pl.fault_code, pl.os_error });
        }
        log.info("plugin rows={d} draws_ex={d} draws_legacy={d}", .{ app.plugin_rows, p.draws_ex, p.draws_legacy });

        if (mgr.byFileName("tm_test.dll")) |pl| {
            s.check(pl.state == .loaded and pl.version == 8 and pl.items.items.len == 3, "plugin tm_test loaded with 3 items", .{});
            var buf: [64]u16 = undefined;
            if (mgr.findItem("tm_test.count")) |ref| {
                const v = mgr.text(ref, .value, &buf) orelse &.{};
                s.check(v.len > 0 and !(v.len == 1 and v[0] == '0'), "plugin tm_test sampled (count {f})", .{std.unicode.fmtUtf16Le(v)});
                s.check(!mgr.mouse(ref, .left_click, 1, 1, null, 0), "plugin mouse event delivered", .{});
            } else s.check(false, "plugin tm_test count item found", .{});
            if (mgr.findItem("tm_test.host")) |ref| {
                const v = mgr.text(ref, .value, &buf) orelse &.{};
                s.check(v.len > 0 and v[0] != '(', "plugin read a value from the host ({f})", .{std.unicode.fmtUtf16Le(v)});
            } else s.check(false, "plugin tm_test host item found", .{});
            s.check(p.draws_ex > 0, "custom item drawn through the drawer ({d} times)", .{p.draws_ex});

            // Hide one of its items and show it again.
            // Counted right before and after, with no drawing in between:
            // drawing can switch off a crashing plugin and drop its rows.
            // Rebuilt first: crashed plugins' rows give way to items that
            // were past the row limit.
            p.refreshShown(app.settings.plugin_hidden_items.slice());
            const before = p.rowCount();
            _ = app.settings.plugin_hidden_items.setContained("tm_test.host", true);
            p.refreshShown(app.settings.plugin_hidden_items.slice());
            const after = p.rowCount();
            s.check(after + 1 == before, "hiding a plugin item removes its row ({d} -> {d})", .{ before, after });
            app.plugin_rows = after;
            app.relayout();
            _ = app.settings.plugin_hidden_items.setContained("tm_test.host", false);
            p.refreshShown(app.settings.plugin_hidden_items.slice());
            app.plugin_rows = p.rowCount();
            app.relayout();
            const pi = for (mgr.plugins.items, 0..) |*x, i| {
                if (x == pl) break i;
            } else 0;
            s.check(mgr.commandCount(pi) == 1, "plugin command listed", .{});
            mgr.runCommand(pi, 0, null);
        }
        if (mgr.byFileName("tm_test_crash_av.dll")) |pl| {
            s.check(pl.state == .faulted and pl.fault_code == 0xC0000005, "crashing plugin switched off ({t} in {s})", .{ pl.state, pl.fault_in });
        }
        if (mgr.byFileName("tm_test_crash_throw.dll")) |pl| {
            s.check(pl.state == .faulted, "plugin throwing a C++ exception switched off ({t} in {s}, 0x{X:0>8})", .{ pl.state, pl.fault_in, pl.fault_code });
        }
        // Two plugins overflow the stack one after the other on this thread;
        // still being here means the guard page was put back after the first.
        inline for (.{ "tm_test_crash_stack.dll", "tm_test_crash_stack2.dll" }) |name| {
            if (mgr.byFileName(name)) |pl| {
                s.check(pl.state == .faulted and pl.fault_code == 0xC00000FD, "stack overflow in " ++ name ++ " switched it off ({t} in {s}, 0x{X:0>8})", .{ pl.state, pl.fault_in, pl.fault_code });
            }
        }
        if (mgr.byFileName("tm_test_v1.dll")) |pl| {
            s.check(pl.state == .loaded and pl.version == 1 and pl.items.items.len == 2, "API 1 plugin loaded and never asked for newer methods ({t})", .{pl.state});
        }
        if (mgr.byFileName("tm_test_v1.dll") != null) {
            s.check(p.draws_legacy > 0, "old plugin drew with GDI ({d} times)", .{p.draws_legacy});
        }
        if (mgr.byFileName("PluginDemo.dll")) |pl| {
            s.check(pl.state == .loaded and pl.items.items.len >= 3, "PluginDemo loaded ({t}, {d} items, error {d})", .{ pl.state, pl.items.items.len, pl.os_error });
        }
        // Rows: every item of the plugins still running.
        var expected: usize = 0;
        for (mgr.plugins.items) |*pl| {
            if (pl.active()) expected += pl.items.items.len;
        }
        s.check(app.plugin_rows == @min(expected, @import("plugins.zig").max_rows), "window has a row per running plugin item ({d})", .{app.plugin_rows});
        const want = app.sizeForDpi(app.dpi);
        s.check(app.current.height() == want[1] or app.hidden, "window height includes plugin rows", .{});
        // The menu is built (and thrown away) without crashing.
        if (app.pluginMenu()) |m| _ = w.DestroyMenu(m);
    }

    fn checkTaskbar(s: *Smoke, app: *App) void {
        const tb = app.taskbar orelse return;
        const hwnd = tb.hwnd.?;
        const r = tb.screenRect();
        log.info("taskbar window mode={t} reason={t} at {any} size {d}x{d} cells={d} arrange={t} presents={d} dpi={d}", .{ tb.mode, tb.float_reason, r, tb.size[0], tb.size[1], tb.n_cells, tb.arrange, tb.presents, tb.dpi });
        s.check(w.IsWindowVisible(hwnd) != 0, "taskbar window is visible", .{});
        s.check(tb.presents > 0, "taskbar window drawn ({d} frames)", .{tb.presents});
        s.check(r.width() == tb.size[0] and r.height() == tb.size[1], "taskbar window has its size ({d}x{d})", .{ r.width(), r.height() });
        // Wine has a Shell_TrayWnd for its tray, but no task band.
        const shell = w.FindWindowW(w.L("Shell_TrayWnd"), null);
        const real_taskbar = if (shell) |sh|
            w.FindWindowExW(sh, null, w.L("ReBarWindow32"), null) != null or
                w.FindWindowExW(sh, null, w.L("WorkerW"), null) != null or
                w.FindWindowExW(sh, null, w.L("Windows.UI.Composition.DesktopWindowContentBridge"), null) != null
        else
            false;
        if (shell != null and real_taskbar) {
            const sh = shell.?;
            var sr: w.RECT = .{};
            _ = w.GetWindowRect(sh, &sr);
            log.info("Shell_TrayWnd at {any}", .{sr});
            s.check(tb.mode != .floating, "embedded in the taskbar ({t}, {t})", .{ tb.mode, tb.float_reason });
            s.check(r.left >= sr.left and r.right <= sr.right and r.top >= sr.top and r.bottom <= sr.bottom, "taskbar window lies inside the taskbar", .{});
            if (tb.mode == .classic) {
                s.check(w.GetParent(hwnd) == tb.band, "taskbar window is a child of the task band", .{});
                const list = tb.listScreenRect().?;
                const apart = list.right <= r.left or r.right <= list.left or list.bottom <= r.top or r.bottom <= list.top;
                s.check(apart, "task list makes room ({any})", .{list});
                s.tb_list = tb.list;
                s.tb_list_full = tb.list_full;

                // Explorer widens the list when buttons change; the next
                // tick shrinks it again.
                const full = tb.list_full.?;
                _ = w.MoveWindow(tb.list.?, full.left, full.top, full.width(), full.height(), 1);
                _ = tb.tick();
                const again = tb.listScreenRect().?;
                const r2 = tb.screenRect();
                s.check(again.right <= r2.left or r2.right <= again.left or again.bottom <= r2.top or r2.bottom <= again.top, "task list shrunk again after explorer widened it", .{});

                // On the left, then back.
                app.settings.tbar_wnd_on_left = true;
                tb.rebuild();
                const l = tb.screenRect();
                const ll = tb.listScreenRect().?;
                s.check(l.left < ll.left or l.top < ll.top, "on the left: before the task list", .{});
                app.settings.tbar_wnd_on_left = false;
                tb.rebuild();
            } else if (tb.mode == .win11) {
                s.check(w.GetParent(hwnd) == sh, "taskbar window is a child of the taskbar", .{});
            }
        } else {
            s.check(tb.mode == .floating, "no task band: floating", .{});
            var buf: [16]snap.Monitor = undefined;
            const mons = app_mod.monitors(&buf);
            var inside = false;
            for (mons) |m| inside = inside or (r.left >= m.work.left and r.right <= m.work.right and r.top >= m.work.top and r.bottom <= m.work.bottom);
            s.check(inside, "floating taskbar window lies in a work area", .{});
        }
        // One row is lower than two.
        if (tb.arrange == .two_rows) {
            const h2 = tb.size[1];
            const was = tb.mode;
            app.settings.tbar_horizontal_arrange = true;
            tb.settingsChanged();
            s.check(tb.size[1] < h2, "one row is lower ({d} < {d})", .{ tb.size[1], h2 });
            // A small screen may have no room for one long row: then it
            // floats, and goes back in once two rows are chosen again.
            if (tb.mode == .floating) log.info("one row: floating ({t})", .{tb.float_reason});
            app.settings.tbar_horizontal_arrange = false;
            tb.settingsChanged();
            if (was != .floating) s.check(tb.mode == was, "back in the taskbar with two rows ({t}, {t})", .{ tb.mode, tb.float_reason });
        }
        // Every theme, and the menu.
        tb.redraw();
        if (app.taskbarMenu()) |m| _ = w.DestroyMenu(m);
    }

    /// CI only (TM_SMOKE_RESTART_EXPLORER=1): ends explorer, as a crash or
    /// an update would, to check that the window finds the new taskbar.
    fn restartExplorer(s: *Smoke, app: *App) void {
        var env: [8]u16 = undefined;
        const n = w.GetEnvironmentVariableW(w.L("TM_SMOKE_RESTART_EXPLORER"), &env, env.len);
        if (n != 1 or env[0] != '1') return;
        const tb = app.taskbar orelse return;
        if (tb.mode == .floating) return;
        const shell = w.FindWindowW(w.L("Shell_TrayWnd"), null) orelse return;
        var pid: u32 = 0;
        _ = w.GetWindowThreadProcessId(shell, &pid);
        const h = w.OpenProcess(w.PROCESS_TERMINATE | w.SYNCHRONIZE, 0, pid) orelse {
            s.check(false, "could open explorer ({d})", .{w.GetLastError()});
            return;
        };
        defer _ = w.CloseHandle(h);
        _ = w.TerminateProcess(h, 1);
        _ = w.WaitForSingleObject(h, 5000);
        s.old_shell = shell;
        log.info("explorer (pid {d}) ended", .{pid});
    }

    fn waitForReattach(s: *Smoke, app: *App) void {
        const old = s.old_shell orelse return;
        const shell = w.FindWindowW(w.L("Shell_TrayWnd"), null);
        const attached = if (app.taskbar) |tb| tb.mode != .floating and tb.shell == shell and tb.presents > 0 else false;
        if (shell != null and shell != old and attached) {
            s.check(true, "taskbar window back in the new taskbar after explorer restarted ({d} steps)", .{s.restart_wait});
            if (app.taskbar.?.mode == .classic) {
                s.tb_list = app.taskbar.?.list;
                s.tb_list_full = app.taskbar.?.list_full;
            }
            return;
        }
        s.restart_wait += 1;
        // Usually Windows starts it again by itself.
        if (s.restart_wait == 10 and shell == null and !s.explorer_launched) {
            s.explorer_launched = true;
            var si: w.STARTUPINFOW = .{};
            var pi: w.PROCESS_INFORMATION = .{};
            // CreateProcessW may write to the command line.
            var cmd: [16:0]u16 = undefined;
            const exe = w.L("explorer.exe");
            @memcpy(cmd[0..exe.len], exe);
            cmd[exe.len] = 0;
            if (w.CreateProcessW(null, &cmd, null, null, 0, 0, null, null, &si, &pi) != 0) {
                if (pi.hProcess) |h| _ = w.CloseHandle(h);
                if (pi.hThread) |h| _ = w.CloseHandle(h);
                log.info("started explorer", .{});
            }
        }
        if (s.restart_wait >= 75) {
            s.check(false, "taskbar window back after explorer restarted (shell={?}, mode={?t})", .{ shell, if (app.taskbar) |tb| tb.mode else null });
            return;
        }
        s.n -= 1; // wait another step
    }

    /// The app starts the fake helper (`--sensor-helper --fake-sensor`)
    /// and reads 42.5 °C from it through the pipe.
    fn waitForTemp(s: *Smoke, app: *App) void {
        if (app.temps) |t| if (t.state == .ok) {
            var buf: [16]u8 = undefined;
            const c = app.cpuTemp();
            s.check(c != null and c.? == sensor_helper.fake_celsius and t.source == .fake, "CPU temperature read from the helper ({s}, {d} steps)", .{ core.sensor.format(&buf, c, false), s.temp_wait });
            return;
        };
        s.temp_wait += 1;
        if (s.temp_wait >= 40) {
            const t = app.temps;
            s.check(false, "CPU temperature read from the helper (state={?t}, failure={?t})", .{ if (t) |x| x.state else null, if (t) |x| x.failure else null });
            return;
        }
        s.n -= 1;
    }

    fn helperPipe(buf: *[200]u16) ?[:0]const u16 {
        return sensor_helper.pipeName(buf, null);
    }

    /// Opens the helper's pipe as the app would, waiting a few steps while
    /// it is busy (it serves one client at a time).
    fn openHelper(s: *Smoke, what: []const u8) ?sensor_helper.Connection {
        var nb: [200]u16 = undefined;
        var eb: [1024]u16 = undefined;
        const name = helperPipe(&nb) orelse {
            s.check(false, "{s}: no pipe name", .{what});
            return null;
        };
        const exe = platform.exePath(&eb);
        if (sensor_helper.Connection.open(name, exe)) |c| {
            return c;
        } else |e| {
            s.temp_wait += 1;
            if (s.temp_wait >= 15 or (e != error.Busy and e != error.NotRunning)) {
                s.check(false, "{s}: could not connect to the helper ({t})", .{ what, e });
                return null;
            }
            s.n -= 1;
            return null;
        }
    }

    /// Anything but a well-formed request costs the client its connection.
    fn badRequest(s: *Smoke, app: *App) void {
        if (s.temp_wait == 0 or app.temps != null) {
            // Let go of the app's own connection first.
            app.settings.hardware_monitor_item &= ~core.settings.Settings.hw_cpu;
            app.stopTemps();
            s.temp_wait = 0;
        }
        const c = s.openHelper("malformed request") orelse return;
        defer c.close();
        s.temp_wait = 0;
        const sent = c.sendRaw("not a sensor request");
        const reply = c.request(1500);
        s.check(sent and reply == null, "helper drops a client that sends a malformed request (sent={}, reply={})", .{ sent, reply != null });
    }

    /// ...and goes on serving the next one.
    fn reconnect(s: *Smoke) void {
        const c = s.openHelper("after a malformed request") orelse return;
        defer c.close();
        s.temp_wait = 0;
        const r = c.request(1500);
        s.check(r != null and r.?.status == .ok and r.?.celsius().? == sensor_helper.fake_celsius, "helper serves the next client after dropping one", .{});
    }

    /// What the app does with each kind of answer, without the network.
    fn updateOutcomes(s: *Smoke, app: *App) void {
        var arena: std.heap.ArenaAllocator = .init(app.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const cur = core.update.Version.parse(App.version).?;
        const newer =
            \\{"tag_name":"v99.0.0","html_url":"https://github.com/pingg241/TrafficMonitor/releases/tag/v99.0.0"}
        ;
        app.settings.update_notified.set("");
        app.onUpdateOutcome(core.update.decide(a, cur, 200, newer, core.update.owner, core.update.repo), false);
        s.check(std.mem.eql(u8, app.update_tag.slice(), "v99.0.0"), "a newer release is offered in the menu ({s})", .{app.update_tag.slice()});
        s.check(std.mem.eql(u8, app.settings.update_notified.slice(), "v99.0.0"), "the tray tells about it once", .{});
        app.balloon = .none;
        app.onUpdateOutcome(core.update.decide(a, cur, 200, newer, core.update.owner, core.update.repo), false);
        s.check(app.balloon == .none, "the same release is not told about again", .{});
        app.openUpdatePage();

        const evil =
            \\{"tag_name":"v99.0.1","html_url":"https://evil.example/pingg241/TrafficMonitor/releases/tag/v99.0.1"}
        ;
        const out = core.update.decide(a, cur, 200, evil, core.update.owner, core.update.repo);
        s.check(out == .failed and out.failed == .untrusted_page, "a release page off github.com is refused", .{});
        app.onUpdateOutcome(out, false);
        s.check(std.mem.eql(u8, app.update_tag.slice(), "v99.0.0"), "a refused answer leaves the menu as it was", .{});

        app.onUpdateOutcome(core.update.decide(a, cur, 404, "{}", core.update.owner, core.update.repo), true);
        s.check(app.update_tag.slice().len == 0, "no release: nothing offered", .{});
    }

    /// A real check against api.github.com (no network under Wine: then
    /// it must come back as failed, not hang).
    fn waitForUpdate(s: *Smoke, app: *App) void {
        if (app.update_check == null and app.update_last != null) {
            s.check(true, "update check reported back ({t}, {d} steps)", .{ app.update_last.?, s.update_wait });
            return;
        }
        s.update_wait += 1;
        if (s.update_wait >= 75) {
            s.check(false, "update check reported back within 30 s", .{});
            return;
        }
        s.n -= 1;
    }

    /// Released a little way from the edge it docked to earlier, the
    /// window springs onto the edge.
    fn dropNearEdge(s: *Smoke, app: *App) void {
        if (s.dock_edge == .none) return;
        if (app.hidden) app.expand();
        app.stopAnim();
        var buf: [16]snap.Monitor = undefined;
        const mons = app_mod.monitors(&buf);
        const away: i32 = @intFromFloat(14 * app.scale());
        const r = switch (s.dock_edge) {
            .left => app.shown.moveTo(app.shown.left + away, app.shown.top),
            .right => app.shown.moveTo(app.shown.left - away, app.shown.top),
            else => app.shown,
        };
        app.setWindowRect(r);
        app.dropAt(r);
        s.check(app.anim != null and app.anim.?.kind == .move, "released near the edge, it springs over", .{});
        s.drop_target = snap.snapMove(r, mons, @intFromFloat(24 * app.scale()), true);
    }

    fn checkLanding(s: *Smoke, app: *App) void {
        const t = s.drop_target orelse return;
        s.check(app.anim == null or app.anim.?.kind != .move, "the spring has settled", .{});
        s.check(app.shown.eql(t), "landed flush with the edge ({any}, want {any})", .{ app.shown, t });
        s.check(app.dock_edge == s.dock_edge, "dropped on the edge, it docks ({t})", .{app.dock_edge});
        s.wait = 0;
    }

    fn waitCollapsed(s: *Smoke, app: *App) void {
        if (s.drop_target == null) return;
        if (app.hidden and app.anim == null) {
            const want = app.windowRectFor(app.handleRect());
            const wr = windowRect(app.hwnd.?);
            s.check(wr.eql(want), "dropped on the edge, it shrinks into half a dot ({any}, want {any})", .{ wr, want });
            return;
        }
        s.wait += 1;
        if (s.wait >= 10) {
            s.check(false, "dropped on the edge, it collapses within 4 s (hidden={} anim={})", .{ app.hidden, app.anim != null });
            return;
        }
        s.n -= 1;
    }

    /// After the last glow no timer keeps drawing. The app's own sampling
    /// (once a second) puts the real traffic back, which can change the
    /// level once more and start one last glow, so this waits up to 2 s
    /// for the capsule to go still rather than looking at one moment.
    fn waitStill(s: *Smoke, app: *App) void {
        if (app.anim == null) {
            s.check(true, "no animation left running while collapsed", .{});
            s.cpu_start = .now();
            return;
        }
        s.wait += 1;
        if (s.wait >= 5) {
            s.check(false, "no animation left running while collapsed (still a {t} after 2 s)", .{app.anim.?.kind});
            s.cpu_start = .now();
            return;
        }
        s.n -= 1;
    }

    fn trafficFlash(s: *Smoke, app: *App) void {
        if (!app.hidden) return;
        const before = app.handle_level;
        const busy = before == .idle;
        app.model.rx_rate = if (busy) 4 * 1024 * 1024 else 0;
        app.model.tx_rate = if (busy) 64 * 1024 else 0;
        app.updateHandle();
        if (app.handle_level != before and app.anim != null and app.anim.?.kind == .flash) s.flashes += 1;
    }

    /// With "animate controls" off in Windows, everything jumps to its end.
    fn animationsOff(s: *Smoke, app: *App) void {
        if (s.dock_edge == .none) return;
        app.animations_override = false;
        defer app.animations_override = null;
        app.expand();
        s.check(!app.hidden and app.anim == null and app.current.eql(app.shown), "animations off: the panel comes out at once", .{});
        app.collapse(true);
        const want = app.windowRectFor(app.handleRect());
        s.check(app.hidden and app.anim == null and windowRect(app.hwnd.?).eql(want), "animations off: it collapses at once", .{});
        app.expand();
    }

    pub fn step(s: *Smoke, app: *App) void {
        const hwnd = app.hwnd.?;
        defer s.n += 1;
        _ = s.beats.fetchAdd(1, .release);
        if (s.n != s.last_logged) log.info("step {d}", .{s.n});
        s.last_logged = s.n;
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
                s.check(app.renderer.width == want[0] + 2 * app.marginPx(), "surface follows DPI (panel and its shadow)", .{});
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
                s.dock_edge = edge;
                // Animated whatever the machine's visual-effects setting.
                app.animations_override = true;
                app.collapse(true);
                s.check(app.hidden and app.anim != null, "collapsing is animated", .{});
                s.docked_target = app.windowRectFor(app.handleRect());
            },
            5 => {
                if (s.docked_target) |t| {
                    const wr = windowRect(hwnd);
                    s.check(app.anim == null and wr.eql(t), "collapsed into the capsule on the edge (at {any}, want {any})", .{ wr, t });
                    s.check(app.renderer.width == t.width() and app.renderer.height == t.height(), "the capsule's surface is its own size ({d}x{d})", .{ app.renderer.width, app.renderer.height });
                    app.expand();
                    s.check(!app.hidden and app.anim != null, "coming back out is animated", .{});
                }
            },
            6 => {
                if (s.docked_target != null) {
                    const wr = windowRect(hwnd);
                    const want = app.windowRectFor(app.shown);
                    s.check(!app.hidden and app.anim == null and wr.eql(want), "grew back into the panel (at {any}, want {any})", .{ wr, want });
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
            9 => s.checkPlugins(app),
            10 => {
                const st = &app.settings;
                st.show_taskbar_wnd = true;
                const B = core.taskbar_layout.Builtin;
                st.tbar_display_item = B.up.bit() | B.down.bit() | B.cpu.bit() | B.memory.bit();
                _ = st.tbar_plugin_items.setContained("tm_test.count", true);
                _ = st.tbar_plugin_items.setContained("tm_test.drawn", true);
                app.updateTaskbar();
                s.check(app.taskbar != null, "taskbar window created", .{});
            },
            11 => s.checkTaskbar(app),
            12 => s.restartExplorer(app),
            13 => s.waitForReattach(app),
            14 => {
                const tb = app.taskbar;
                // What the window last saw as the list's full size: explorer
                // keeps laying the taskbar out after a restart (tray icons
                // come back), so the size seen when it re-attached is stale.
                if (tb) |t| if (t.mode == .classic and t.list_full != null) {
                    s.tb_list = t.list;
                    s.tb_list_full = t.list_full;
                };
                app.settings.show_taskbar_wnd = false;
                app.updateTaskbar();
                s.check(app.taskbar == null, "taskbar window closed", .{});
                if (tb != null) if (s.tb_list) |list| {
                    if (w.IsWindow(list) != 0) {
                        const now = clientRectIn(list);
                        s.check(std.meta.eql(now, s.tb_list_full.?), "task list has its full size back ({any}, want {any})", .{ now, s.tb_list_full.? });
                    }
                };
            },
            15 => {
                app.settings.hardware_monitor_item |= core.settings.Settings.hw_cpu;
                s.temp_wait = 0;
            },
            16 => s.waitForTemp(app),
            17 => s.badRequest(app),
            18 => s.reconnect(),
            19 => s.updateOutcomes(app),
            20 => {
                app.update_last = null;
                app.startUpdateCheck(true);
                s.check(app.update_check != null, "update check started on a worker thread", .{});
                s.update_wait = 0;
            },
            21 => s.waitForUpdate(app),
            22 => {
                app.startUpdateCheck(false);
                app.cancelUpdateCheck();
                s.check(app.update_check == null, "an update check still running can be cancelled", .{});
                // ...and left running at exit, it is cancelled there.
                app.startUpdateCheck(false);
            },
            23 => s.dropNearEdge(app),
            24 => s.checkLanding(app),
            25 => s.waitCollapsed(app),
            26 => {
                s.flashes = 0;
                s.cpu_start = .now();
            },
            // Ten steps (4 s) of traffic changing every step: the worst case
            // for the capsule, one glow each time.
            27...36 => s.trafficFlash(app),
            37 => {
                const busy = s.cpu_start.percentSince();
                log.info("cpu while collapsed with traffic changing every {d} ms: {d:.2}% of one core ({d} glows)", .{ step_ms, busy, s.flashes });
                s.check(busy < 10, "collapsed with traffic: {d:.2}% CPU", .{busy});
                s.check(s.flashes >= 8, "the capsule lit up on traffic changes ({d})", .{s.flashes});
                s.wait = 0;
            },
            38 => s.waitStill(app),
            39...43 => {},
            44 => {
                const idle = s.cpu_start.percentSince();
                log.info("cpu while collapsed and idle: {d:.2}% of one core", .{idle});
                s.check(idle < 5, "collapsed and idle: {d:.2}% CPU", .{idle});
                s.animationsOff(app);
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

fn windowRect(hwnd: w.HWND) snap.Rect {
    var r: w.RECT = .{};
    _ = w.GetWindowRect(hwnd, &r);
    return .{ .left = r.left, .top = r.top, .right = r.right, .bottom = r.bottom };
}

/// This process's CPU time against the wall clock.
const CpuMark = struct {
    cpu: u64 = 0,
    wall: u64 = 0,

    fn now() CpuMark {
        var c: w.FILETIME = .{};
        var e: w.FILETIME = .{};
        var k: w.FILETIME = .{};
        var u: w.FILETIME = .{};
        _ = w.GetProcessTimes(w.GetCurrentProcess(), &c, &e, &k, &u);
        var wall: w.FILETIME = .{};
        w.GetSystemTimeAsFileTime(&wall);
        return .{ .cpu = k.toU64() + u.toU64(), .wall = wall.toU64() };
    }

    fn percentSince(start: CpuMark) f64 {
        const end = now();
        const wall = end.wall -| start.wall;
        if (wall == 0) return 0;
        return @as(f64, @floatFromInt(end.cpu -| start.cpu)) * 100 / @as(f64, @floatFromInt(wall));
    }
};

/// A window's rectangle in its parent's client coordinates.
fn clientRectIn(hwnd: w.HWND) snap.Rect {
    var r: w.RECT = .{};
    _ = w.GetWindowRect(hwnd, &r);
    var a: w.POINT = .{ .x = r.left, .y = r.top };
    var b: w.POINT = .{ .x = r.right, .y = r.bottom };
    if (w.GetParent(hwnd)) |p| {
        _ = w.ScreenToClient(p, &a);
        _ = w.ScreenToClient(p, &b);
    }
    return .{ .left = a.x, .top = a.y, .right = b.x, .bottom = b.y };
}
