//! Checking for a newer release: the version rules, reading GitHub's answer
//! about the latest release, and deciding what to tell the user. The
//! download itself is the user's: the app only opens the release page,
//! after checking that it is this project's own page on github.com.

const std = @import("std");

pub const owner = "pingg241";
pub const repo = "TrafficMonitor";

/// GitHub's REST endpoint for the newest release that is not a draft or a
/// pre-release.
pub fn latestUrl(buf: []u8, o: []const u8, r: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://api.github.com/repos/{s}/{s}/releases/latest", .{ o, r });
}

/// At most one automatic check a day.
pub const check_every_s: i64 = 24 * 60 * 60;

pub fn due(last_check_s: i64, now_s: i64) bool {
    if (last_check_s <= 0) return true;
    // A clock set back would otherwise stop checks for a long time.
    if (now_s < last_check_s) return true;
    return now_s - last_check_s >= check_every_s;
}

// --- Versions -------------------------------------------------------------------

/// "2.1.0", "v2.1", "V1.86" or "2.1.0-beta.1": up to four numbers and an
/// optional pre-release part, which sorts before the plain release.
pub const Version = struct {
    parts: [4]u32 = .{ 0, 0, 0, 0 },
    pre: bool = false,

    pub fn parse(text: []const u8) ?Version {
        var s = std.mem.trim(u8, text, " \t\r\n");
        if (s.len > 0 and (s[0] == 'v' or s[0] == 'V')) s = s[1..];
        if (s.len == 0 or s.len > 40) return null;
        var v: Version = .{};
        const dash = std.mem.indexOfScalar(u8, s, '-');
        const nums = if (dash) |d| s[0..d] else s;
        if (dash) |d| {
            const tail = s[d + 1 ..];
            if (tail.len == 0) return null;
            for (tail) |c| if (!std.ascii.isAlphanumeric(c) and c != '.') return null;
            v.pre = true;
        }
        var it = std.mem.splitScalar(u8, nums, '.');
        var n: usize = 0;
        while (it.next()) |p| : (n += 1) {
            if (n == v.parts.len or p.len == 0) return null;
            v.parts[n] = std.fmt.parseInt(u32, p, 10) catch return null;
        }
        return v;
    }

    pub fn order(a: Version, b: Version) std.math.Order {
        for (a.parts, b.parts) |x, y| {
            if (x != y) return std.math.order(x, y);
        }
        if (a.pre == b.pre) return .eq;
        return if (a.pre) .lt else .gt;
    }
};

// --- GitHub's answer ------------------------------------------------------------

pub const Release = struct {
    tag: []const u8,
    version: Version,
    /// The release's page on github.com, checked to belong to `o`/`r`.
    page: []const u8,
};

pub const ParseError = error{ BadJson, NotARelease, BadTag, BadPage };

const Raw = struct {
    tag_name: []const u8 = "",
    html_url: []const u8 = "",
    draft: bool = false,
    prerelease: bool = false,
};

/// Reads the answer to `latestUrl`. The strings point into `arena`.
pub fn parseRelease(arena: std.mem.Allocator, json: []const u8, o: []const u8, r: []const u8) ParseError!Release {
    const raw = std.json.parseFromSliceLeaky(Raw, arena, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch return error.BadJson;
    if (raw.draft or raw.tag_name.len == 0) return error.NotARelease;
    for (raw.tag_name) |c| if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-') return error.BadTag;
    const v = Version.parse(raw.tag_name) orelse return error.BadTag;
    if (!pageOk(raw.html_url, o, r)) return error.BadPage;
    return .{ .tag = raw.tag_name, .version = v, .page = raw.html_url };
}

/// Only `https://github.com/<o>/<r>/releases/...` is opened: an answer
/// changed on the way (or a renamed repository) must not send the user
/// anywhere else. Owner and repository compare without case, as GitHub's
/// do; the rest may only hold plain URL path characters.
pub fn pageOk(url: []const u8, o: []const u8, r: []const u8) bool {
    const prefix = "https://github.com/";
    if (url.len > 300 or !std.mem.startsWith(u8, url, prefix)) return false;
    var rest = url[prefix.len..];
    for (rest) |c| {
        const ok = std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "/-._~", c) != null;
        if (!ok) return false;
    }
    if (std.mem.indexOf(u8, rest, "..") != null) return false;
    var it = std.mem.splitScalar(u8, rest, '/');
    const ro = it.next() orelse return false;
    const rr = it.next() orelse return false;
    const rel = it.next() orelse return false;
    if (!std.ascii.eqlIgnoreCase(ro, o) or !std.ascii.eqlIgnoreCase(rr, r)) return false;
    if (!std.mem.eql(u8, rel, "releases")) return false;
    rest = it.rest();
    return rest.len > 0;
}

// --- What to tell the user --------------------------------------------------------

pub const Outcome = union(enum) {
    /// A newer release than this program.
    available: Release,
    /// The latest release is not newer.
    up_to_date: Release,
    /// The project has no published release yet (GitHub answers 404).
    no_release,
    /// No answer, or one that could not be trusted.
    failed: Failure,
};

pub const Failure = enum { network, http_status, too_large, bad_answer, untrusted_page };

/// From an HTTP status and body to an outcome.
pub fn decide(arena: std.mem.Allocator, current: Version, status: u32, body: []const u8, o: []const u8, r: []const u8) Outcome {
    if (status == 404) return .no_release;
    if (status != 200) return .{ .failed = .http_status };
    const rel = parseRelease(arena, body, o, r) catch |e| return .{ .failed = switch (e) {
        error.BadPage => .untrusted_page,
        else => .bad_answer,
    } };
    return if (rel.version.order(current) == .gt) .{ .available = rel } else .{ .up_to_date = rel };
}

/// The automatic check only speaks up once per new version.
pub fn shouldNotify(outcome: Outcome, last_notified_tag: []const u8) bool {
    return switch (outcome) {
        .available => |rel| !std.ascii.eqlIgnoreCase(rel.tag, last_notified_tag),
        else => false,
    };
}

const testing = std.testing;

test "versions: parse and order" {
    const p = Version.parse;
    try testing.expectEqual(Version{ .parts = .{ 2, 1, 0, 0 } }, p("v2.1").?);
    try testing.expectEqual(Version{ .parts = .{ 1, 86, 0, 0 } }, p("V1.86").?);
    try testing.expectEqual(Version{ .parts = .{ 2, 0, 0, 0 }, .pre = true }, p("2.0.0-beta.1").?);
    for ([_][]const u8{ "", "v", "1..2", "1.2.3.4.5", "1.x", "2.0-", "2.0-be ta", "-1", "1.2 3", "99999999999" }) |bad|
        try testing.expect(p(bad) == null);

    const o = struct {
        fn f(a: []const u8, b: []const u8) std.math.Order {
            return Version.parse(a).?.order(Version.parse(b).?);
        }
    }.f;
    try testing.expectEqual(.gt, o("2.0.1", "2.0.0"));
    try testing.expectEqual(.gt, o("2.10", "2.9"));
    try testing.expectEqual(.eq, o("v2.0", "2.0.0"));
    try testing.expectEqual(.lt, o("2.0.0-rc1", "2.0.0"));
    try testing.expectEqual(.gt, o("2.0.0", "1.86"));
}

test "checks at most once a day" {
    try testing.expect(due(0, 1_000_000));
    try testing.expect(!due(1_000_000, 1_000_000 + 3600));
    try testing.expect(due(1_000_000, 1_000_000 + check_every_s));
    try testing.expect(due(1_000_000, 10)); // clock went back
}

test "release page must be this project's on github.com" {
    try testing.expect(pageOk("https://github.com/pingg241/TrafficMonitor/releases/tag/v2.1.0", owner, repo));
    try testing.expect(pageOk("https://github.com/PINGG241/trafficmonitor/releases/tag/v2.1.0", owner, repo));
    const bad = [_][]const u8{
        "http://github.com/pingg241/TrafficMonitor/releases/tag/v2",
        "https://github.com.evil.example/pingg241/TrafficMonitor/releases/tag/v2",
        "https://github.com/someone/TrafficMonitor/releases/tag/v2",
        "https://github.com/pingg241/Other/releases/tag/v2",
        "https://github.com/pingg241/TrafficMonitor/archive/v2.zip",
        "https://github.com/pingg241/TrafficMonitor/releases/",
        "https://github.com/pingg241/TrafficMonitor/releases/tag/v2?x=https://evil",
        "https://github.com/pingg241/TrafficMonitor/releases/../../evil",
        "https://github.com/pingg241/TrafficMonitor/releases/tag/v2 ",
        "https://github.com@evil.example/pingg241/TrafficMonitor/releases/tag/v2",
        "",
    };
    for (bad) |u| try testing.expect(!pageOk(u, owner, repo));
}

test "GitHub's answer becomes an outcome" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cur = Version.parse("2.0.0").?;
    const newer =
        \\{"url":"x","html_url":"https://github.com/pingg241/TrafficMonitor/releases/tag/v2.1.0",
        \\ "tag_name":"v2.1.0","name":"2.1","draft":false,"prerelease":false,"assets":[{"name":"a.zip"}],"body":"line\nline"}
    ;
    const out = decide(a, cur, 200, newer, owner, repo);
    try testing.expect(out == .available);
    try testing.expectEqualStrings("v2.1.0", out.available.tag);
    try testing.expect(shouldNotify(out, ""));
    try testing.expect(shouldNotify(out, "v2.0.5"));
    try testing.expect(!shouldNotify(out, "V2.1.0"));

    const same =
        \\{"html_url":"https://github.com/pingg241/TrafficMonitor/releases/tag/2.0.0","tag_name":"2.0.0"}
    ;
    try testing.expect(decide(a, cur, 200, same, owner, repo) == .up_to_date);
    try testing.expect(!shouldNotify(decide(a, cur, 200, same, owner, repo), ""));

    try testing.expect(decide(a, cur, 404, "{\"message\":\"Not Found\"}", owner, repo) == .no_release);
    try testing.expectEqual(Failure.http_status, decide(a, cur, 403, "rate limited", owner, repo).failed);
    try testing.expectEqual(Failure.bad_answer, decide(a, cur, 200, "<html>", owner, repo).failed);
    try testing.expectEqual(Failure.bad_answer, decide(a, cur, 200, "{\"tag_name\":\"v9<script>\",\"html_url\":\"https://github.com/pingg241/TrafficMonitor/releases/tag/x\"}", owner, repo).failed);
    try testing.expectEqual(Failure.bad_answer, decide(a, cur, 200, "{\"tag_name\":\"v9\",\"draft\":true,\"html_url\":\"https://github.com/pingg241/TrafficMonitor/releases/tag/v9\"}", owner, repo).failed);
    try testing.expectEqual(Failure.untrusted_page, decide(a, cur, 200, "{\"tag_name\":\"v9\",\"html_url\":\"https://evil.example/pingg241/TrafficMonitor/releases/tag/v9\"}", owner, repo).failed);
}

test "URL of the latest release" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("https://api.github.com/repos/pingg241/TrafficMonitor/releases/latest", try latestUrl(&buf, owner, repo));
}
