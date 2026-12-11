//! The rules that find a host's ssh master from the output of `ssh -G`
//! (design/011 §8). The app has the same rules in Swift
//! (`SSHControlPath`, `SSHConnections.isValidDestination`):
//! `fixtures/ssh_master.json` holds the cases, and `SSHConnectionsTests`
//! reads the same file. Change the two sides together.

const std = @import("std");

/// The `ssh -G` keys that name where a master goes, as OpenSSH's `%C`
/// (`SSHControlPath.endpointKeys`).
const endpoint_keys = [_][]const u8{ "user", "hostname", "port", "proxyjump", "proxycommand" };

/// The length of the name of Macterm's own master: 8 bytes of SHA-256, in hex.
pub const own_name_len = 16;

/// `[user@]host` and nothing that ssh could read as an option or that a
/// shell could split. Fail closed: a project path from a file must never
/// become an ssh option. The app also accepts letters that are not ASCII;
/// this side refuses them, which is the safe side.
pub fn validDestination(destination: []const u8) bool {
    if (destination.len == 0 or destination[0] == '-') return false;
    for (destination) |c| if (c <= ' ' or c >= 0x7f) return false;
    return true;
}

/// The `-F` file of `ssh -G`, as the app's `SSHConfigHosts.sshOptions`: the
/// app reads the ssh config of `$HOME`, and ssh reads the one of the
/// account's home. Null when the two homes are the same folder (or `$HOME`
/// is not set): ssh reads its own config, and the argv does not change.
/// Otherwise `$HOME/.ssh/config`, or `/dev/null` when it is missing, so that
/// ssh never reads the account's config there. Fail closed.
pub fn configFile(buf: []u8, home: ?[]const u8, account_home: ?[]const u8, exists: *const fn ([:0]const u8) bool) ?[:0]const u8 {
    const h = home orelse return null;
    if (h.len == 0) return null;
    const trimmed = std.mem.trimEnd(u8, h, "/");
    if (account_home) |a| if (std.mem.eql(u8, trimmed, std.mem.trimEnd(u8, a, "/"))) return null;
    const file = std.mem.printSentinel(buf, "{s}/.ssh/config", .{trimmed}, 0) catch return "/dev/null";
    return if (exists(file)) file else "/dev/null";
}

/// The key and the value of one line of `ssh -G`. The value is null when
/// the line has no space.
const Line = struct { key: []const u8, value: ?[]const u8 };

fn split(line: []const u8) Line {
    const at = std.mem.findScalar(u8, line, ' ') orelse return .{ .key = line, .value = null };
    return .{ .key = line[0..at], .value = line[at + 1 ..] };
}

/// The name of Macterm's own master in `<App Support>/cm/`: a hash of
/// `endpoint_keys`, so that a config that sends the host somewhere else
/// gives another name (`SSHControlPath.own`).
pub fn ownName(config: []const u8) [own_name_len]u8 {
    var values: [endpoint_keys.len]?[]const u8 = @splat(null);
    var lines = std.mem.tokenizeAny(u8, config, "\r\n");
    while (lines.next()) |raw| {
        const line = split(raw);
        for (endpoint_keys, &values) |key, *value| {
            if (value.* == null and std.ascii.eqlIgnoreCase(line.key, key)) value.* = line.value orelse "";
        }
    }
    var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
    for (endpoint_keys, values, 0..) |key, value, i| {
        if (i > 0) hash.update("\n");
        hash.update(key);
        hash.update("=");
        hash.update(value orelse "");
    }
    const digest = hash.finalResult();
    return std.fmt.bytesToHex(digest[0 .. own_name_len / 2].*, .lower);
}

/// The ControlPath that the user's ssh config gives the host (ssh expands
/// `%C`, `~` and the other tokens in `ssh -G`). Null when the config names
/// none (`SSHControlPath.userPath`).
pub fn userPath(config: []const u8) ?[]const u8 {
    var lines = std.mem.tokenizeAny(u8, config, "\r\n");
    while (lines.next()) |raw| {
        const line = split(raw);
        if (!std.ascii.eqlIgnoreCase(line.key, "controlpath")) continue;
        const value = std.mem.trim(u8, line.value orelse continue, " \t");
        if (value.len == 0 or std.ascii.eqlIgnoreCase(value, "none")) return null;
        return value;
    }
    return null;
}

/// The last line of ssh's text that is not empty, trimmed, with no control
/// characters: a host's text can go into an error.
pub fn lastLine(buf: []u8, text: []const u8) []const u8 {
    var last: []const u8 = "";
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t");
        if (trimmed.len > 0) last = trimmed;
    }
    var n: usize = 0;
    for (last) |c| {
        if (n == buf.len) break;
        if (c < ' ' or c == 0x7f) continue;
        buf[n] = c;
        n += 1;
    }
    return buf[0..n];
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

const Fixtures = struct {
    own_name: []const struct { config: []const u8, name: []const u8 },
    user_path: []const struct { config: []const u8, path: ?[]const u8 },
    destination: []const struct { destination: []const u8, valid: bool },
    config_file: []const struct { home: []const u8, account_home: ?[]const u8, exists: bool, file: ?[]const u8 },
};

fn yes(_: [:0]const u8) bool {
    return true;
}

fn no(_: [:0]const u8) bool {
    return false;
}

test "the rules pass the fixtures that the app's tests share" {
    const parsed = try std.json.parseFromSlice(Fixtures, testing.allocator, @embedFile("fixtures/ssh_master.json"), .{});
    defer parsed.deinit();
    const f = parsed.value;
    try testing.expect(f.own_name.len > 0 and f.user_path.len > 0 and f.destination.len > 0 and f.config_file.len > 0);
    for (f.config_file) |c| {
        var buf: [256]u8 = undefined;
        const got = configFile(&buf, c.home, c.account_home, if (c.exists) &yes else &no);
        if (c.file) |want| try testing.expectEqualStrings(want, got.?) else try testing.expectEqual(null, got);
    }
    for (f.own_name) |c| try testing.expectEqualStrings(c.name, &ownName(c.config));
    for (f.user_path) |c| {
        if (c.path) |want| try testing.expectEqualStrings(want, userPath(c.config).?) else try testing.expectEqual(null, userPath(c.config));
    }
    for (f.destination) |c| try testing.expectEqual(c.valid, validDestination(c.destination));
}

test "a destination with a letter that is not ASCII is refused" {
    try testing.expect(!validDestination("bob@h\xc3\xb4st"));
}

test "the last line of ssh's text has no control characters" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("Control socket connect(/x): No such file or directory", lastLine(&buf, "Warning: x\nControl socket connect(/x): No such file or directory\r\n\n"));
    try testing.expectEqualStrings("ab", lastLine(&buf, "a\x1b\x07b\n"));
    try testing.expectEqualStrings("", lastLine(&buf, ""));
}
