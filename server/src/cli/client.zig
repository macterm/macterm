//! The CLI's connection to the local server (design 011 §7): socket
//! discovery, the handshake, and one request at a time.
//!
//! - **The CLI never starts the server.** v1's wait loop
//!   (`until macterm status; do sleep 0.2; done`) needs `status` to fail
//!   while the app is not up. Only `server`, `proxy` and `connect --` start it.
//! - **Discovery.** These are the steps, in order:
//!   1. `--socket` gives one socket.
//!   2. If there is no `--socket`, `MACTERM_RUNTIME_DIR` gives the server
//!      socket of that folder. The app sets it in every pane. A test sets it,
//!      so that the test never reaches the user's server.
//!   3. If there is no `MACTERM_RUNTIME_DIR`, the CLI tries the folder of
//!      each build flavor, Release first, as `LocalServer.runtimeDirectory`
//!      makes it.
//!   The CLI does not read `MACTERM_SOCKET`, v1's variable for the app's
//!   `control.sock`, which is gone.
//! - **The first server that answers is the target.** When that server
//!   refuses the CLI, the CLI stops. It does not try the next socket.

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const lib_posix = @import("../posix.zig");
const runtime = @import("../runtime.zig");
const socket = @import("../socket.zig");
const server = @import("../server.zig");
const app_relay = @import("../app_relay.zig");
const registry = @import("../registry.zig");
const protocol = @import("../protocol/protocol.zig");
const frame = protocol.frame;
const msgpack = protocol.msgpack;
const m = protocol.messages;

/// How long the server may take to answer the handshake.
const handshake_timeout_ms = 5000;
/// How long the server may take to answer a request, as the v1 CLI.
const request_timeout_ms = 10_000;

/// The folder names of the build flavors (`LocalServer.folderName`).
const flavors = [_][]const u8{ "macterm", "macterm-debug" };

/// The sockets to try, in order.
pub fn candidates(arena: std.mem.Allocator, env: *const std.process.Environ.Map, pin: ?[]const u8) error{OutOfMemory}![]const []const u8 {
    if (pin) |path| if (path.len > 0) return arena.dupe([]const u8, &.{path});
    var paths: std.ArrayList([]const u8) = .empty;
    if (nonEmpty(env, runtime.dir_env)) |dir| {
        try paths.append(arena, try std.fs.path.join(arena, &.{ dir, server.socket_name }));
        return paths.items;
    }
    for (flavors) |name| {
        const dir = if (nonEmpty(env, "XDG_RUNTIME_DIR")) |base|
            try std.fs.path.join(arena, &.{ base, name })
        else if (builtin.os.tag.isDarwin() and nonEmpty(env, "TMPDIR") != null)
            try std.fs.path.join(arena, &.{ nonEmpty(env, "TMPDIR").?, name })
        else if (nonEmpty(env, "HOME")) |home|
            try std.fs.path.join(arena, &.{ home, ".local", "state", name, "run" })
        else
            continue;
        try paths.append(arena, try std.fs.path.join(arena, &.{ dir, server.socket_name }));
    }
    return paths.items;
}

fn nonEmpty(env: *const std.process.Environ.Map, key: []const u8) ?[]const u8 {
    const value = env.get(key) orelse return null;
    if (value.len == 0) return null;
    var v = value;
    while (v.len > 1 and v[v.len - 1] == '/') v = v[0 .. v.len - 1];
    return v;
}

/// A socket that did not lead to a server, and why. `busy`: a server runs
/// there, but it did not take this client in `busy_wait_ms`.
pub const Attempt = struct { path: []const u8, reason: []const u8, busy: bool = false };

pub const Connect = union(enum) {
    ok: Connection,
    /// No socket led to a server: exit 2.
    no_server: []const Attempt,
    /// A server answered and refused this CLI, or the peer does not speak
    /// the protocol: exit 1.
    failed: []const u8,
};

/// Connects to the first socket of `paths` whose server answers the
/// handshake, with the role `cli`.
pub fn connect(arena: std.mem.Allocator, paths: []const []const u8) error{OutOfMemory}!Connect {
    return connectAs(arena, paths, .cli);
}

/// `connect` with the role of the `hello`: `cli`, or `mcp` for `macterm mcp`.
pub fn connectAs(arena: std.mem.Allocator, paths: []const []const u8, role: m.Role) error{OutOfMemory}!Connect {
    var attempts: std.ArrayList(Attempt) = .empty;
    for (paths) |path| {
        // The refused connects, the wait for the hello and a new connect
        // after a server closed the connection share this one deadline.
        const deadline = nowMs() + busy_wait_ms;
        while (true) {
            const fd = openWhileFull(path, deadline) catch |err| {
                try attempts.append(arena, .{ .path = path, .busy = err == error.Busy, .reason = switch (err) {
                    error.NoFile => "no socket file",
                    error.NotASocket => "not a socket",
                    error.Unreadable => "cannot read the path",
                    error.Refused => "connection refused",
                    error.Busy => busy_reason,
                    error.Failed => "cannot connect",
                } });
                break;
            };
            if (!runtime.allowPeer(runtime.peerUid(fd), std.c.getuid())) {
                lib_posix.close(fd);
                try attempts.append(arena, .{ .path = path, .reason = "the socket belongs to another user" });
                break;
            }
            var c: Connection = .{ .arena = arena, .fd = fd, .path = path, .pid = runtime.peerPid(fd), .role = role };
            const result = try c.handshake(deadline);
            if (result != .ok) lib_posix.close(fd);
            switch (result) {
                .ok => return .{ .ok = c },
                .closed => {
                    // A server that stops closes the clients in its backlog,
                    // and the next server takes the socket (the app starts
                    // it again).
                    if (serverRuns(path) and nowMs() < deadline) {
                        _ = std.c.poll(undefined, 0, 50);
                        continue;
                    }
                    try attempts.append(arena, .{ .path = path, .reason = "the server closed the connection before its hello" });
                },
                .no_answer => try attempts.append(arena, .{ .path = path, .reason = "no answer to the handshake" }),
                .busy => try attempts.append(arena, .{ .path = path, .reason = busy_reason, .busy = true }),
                .failed => |message| return .{ .failed = message },
            }
            break;
        }
    }
    return .{ .no_server = attempts.items };
}

/// How long the CLI waits for its turn while the server runs: in the
/// server's backlog for the hello, and before that, while the backlog is
/// full, for a connect that is not refused. The server takes at most 64
/// clients (`peers.hasRoom`), and a client waits until one of them leaves.
/// This wait is in our own queue, so it does not count as silence of the
/// server or the app (issue 1560).
const busy_wait_ms = 30_000;

/// The reason of an attempt whose server runs but did not take the client.
/// The CLI cannot tell a busy server from a server that does not answer, so
/// the text says what happened, not why.
pub const busy_reason = "the server runs, but it did not take this command in 30 s";

/// The time of the monotonic clock, in milliseconds.
fn nowMs() i64 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1000 + @divTrunc(@as(i64, ts.nsec), 1_000_000);
}

/// `open`, again while a server runs and refuses: its backlog is full,
/// because many clients connect at the same time (issue 1554). A refused
/// socket with no server that holds its lock is a socket that a server left,
/// and it fails at once, so `until macterm status` still waits as before.
fn openWhileFull(path: []const u8, deadline: i64) error{ NoFile, NotASocket, Unreadable, Refused, Busy, Failed }!i32 {
    var step: u32 = 5;
    while (true) {
        if (open(path)) |fd| return fd else |err| {
            if (err != error.Refused or !serverRuns(path)) return err;
            if (nowMs() >= deadline) return error.Busy;
        }
        _ = std.c.poll(undefined, 0, @intCast(step));
        step = @min(step * 2, 100);
    }
}

/// A server holds the lock next to the socket `path` (`server.lock_name`).
/// Only for the server's own socket (`server.socket_name`): another socket
/// in the same folder is not the server.
fn serverRuns(path: []const u8) bool {
    if (!std.mem.eql(u8, std.fs.path.basename(path), server.socket_name)) return false;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = std.fs.path.dirname(path) orelse ".";
    const lock = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, server.lock_name }, 0) catch return false;
    const fd = std.c.open(lock.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true, .NOFOLLOW = true });
    if (fd < 0) return false;
    defer _ = std.c.close(fd);
    if (std.c.flock(fd, std.c.LOCK.SH | std.c.LOCK.NB) != 0) return true;
    _ = std.c.flock(fd, std.c.LOCK.UN);
    return false;
}

fn open(path: []const u8) error{ NoFile, NotASocket, Unreadable, Refused, Failed }!i32 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{path}, 0) catch return error.Failed;
    switch (runtime.socketFile(z)) {
        .socket => {},
        .missing => return error.NoFile,
        .not_a_socket => return error.NotASocket,
        .unreadable => return error.Unreadable,
    }
    return socket.connectSession(path) catch |err| switch (err) {
        error.ConnectionRefused => error.Refused,
        error.Unexpected => error.Failed,
    };
}

/// The `hello` of this CLI. The server refuses any other build (`negotiate`).
pub fn helloMessage(role: m.Role) m.Hello {
    return .{
        .level = m.level,
        .min_level = m.min_level,
        .build = build_options.version,
        .build_key = build_options.key,
        .role = role,
        .epoch = 0,
        .caps = &.{},
    };
}

pub const Connection = struct {
    arena: std.mem.Allocator,
    fd: i32,
    path: []const u8,
    /// The server process, from the socket.
    pid: ?std.c.pid_t,
    /// The role of its `hello`.
    role: m.Role = .cli,
    /// The server's `hello`.
    hello: m.Hello = undefined,
    in: std.ArrayList(u8) = .empty,
    consumed: usize = 0,
    next_id: u64 = 1,
    /// The server closed the connection, or a read failed.
    closed: bool = false,

    const Handshake = union(enum) { ok, no_answer, busy, closed, failed: []const u8 };

    /// The hello of both sides. While a server runs, the client waits in
    /// its backlog for the hello until `deadline` (`busy_wait_ms`). A
    /// connection that the server closed is `closed`, not a wait.
    fn handshake(c: *Connection, deadline: i64) error{OutOfMemory}!Handshake {
        const mine = helloMessage(c.role);
        c.sendControl(mine) catch return .closed;
        var first = true;
        while (true) {
            // The first read waits the usual time, also for a socket that
            // no server holds; a later one waits at most to the deadline.
            const left = @max(deadline - nowMs(), 1);
            const timeout: i32 = if (first) handshake_timeout_ms else @intCast(@min(left, handshake_timeout_ms));
            first = false;
            const body = (c.nextMessage(timeout) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Protocol => return .{ .failed = try notProtocol(c.arena, c.path) },
                error.NoReply => return .no_answer,
            }) orelse {
                if (c.closed) return .closed;
                // The client waits in the backlog of a server that runs.
                if (!serverRuns(c.path)) return .no_answer;
                if (nowMs() >= deadline) return .busy;
                continue;
            };
            switch (m.decodeControl(c.arena, body) catch return .{ .failed = try notProtocol(c.arena, c.path) }) {
                .hello => |theirs| {
                    // Its strings point into `in`, which the next read reuses.
                    c.hello = theirs;
                    c.hello.build = try c.arena.dupe(u8, theirs.build);
                    c.hello.build_key = if (theirs.build_key) |k| try c.arena.dupe(u8, k) else null;
                    c.hello.caps = &.{};
                    switch (m.negotiate(mine, theirs)) {
                        .refuse => |r| {
                            c.sendControl(r) catch {};
                            return .{ .failed = try refusal(c.arena, c.path, r, theirs) };
                        },
                        .speak => return .ok,
                    }
                },
                .refuse => |r| return .{ .failed = try refusal(c.arena, c.path, r, null) },
                else => {},
            }
        }
    }

    /// The reply to one request: the method's result, or the server's error.
    pub fn Reply(comptime M: type) type {
        return union(enum) { ok: M.Result, err: m.ErrorInfo };
    }

    pub const RequestError = error{
        OutOfMemory,
        /// The connection ended or the time ran out before the reply.
        NoReply,
        /// The reply does not decode.
        Protocol,
    };

    /// Sends one request and waits for its reply. Events are skipped. The
    /// strings of the reply stay valid as long as the arena.
    pub fn request(c: *Connection, comptime M: type, args: M.Args) RequestError!Reply(M) {
        const id = c.next_id;
        c.next_id += 1;
        var out: std.Io.Writer.Allocating = .init(c.arena);
        m.encodeRequest(&out.writer, id, M, args) catch return error.OutOfMemory;
        c.sendFrame(out.written()) catch return error.NoReply;
        while (true) {
            const body = (try c.nextMessage(replyTimeoutMs(M, args))) orelse return error.NoReply;
            switch (m.decodeControl(c.arena, body) catch return error.Protocol) {
                .response => |res| {
                    if (res.re != id) continue;
                    if (res.err) |e| return .{ .err = e };
                    return .{ .ok = m.decodeResult(M, c.arena, res) catch return error.Protocol };
                },
                else => {},
            }
        }
    }

    /// How long the client waits for the reply: as long as the server can
    /// hold the request, and then the usual time (issue 1554). A method
    /// with a `timeout_ms` (`session.wait`, `command.run`) can reply that
    /// late. An app action waits for the app (`app_relay.answerMs`, a login
    /// on a host), also behind the other requests (`app_relay.queue_ms`).
    /// Input and an inspect wait for a new pane's session
    /// (`registry.start_wait_ms`) and then for the app's view in the same
    /// queue (`app_relay.ask_ms`).
    fn replyTimeoutMs(comptime M: type, args: M.Args) i32 {
        const held: i64 = if (comptime isAppAction(M))
            app_relay.answerMs(M, args) + app_relay.queue_ms
        else if (M == m.SessionSend or M == m.SessionKey or M == m.SessionInspect)
            registry.start_wait_ms + app_relay.ask_ms + app_relay.queue_ms
        else
            0;
        if (!@hasField(M.Args, "timeout_ms")) return @intCast(held + request_timeout_ms);
        return @intCast(@min(@as(u64, @intCast(held)) + args.timeout_ms + request_timeout_ms, std.math.maxInt(i32)));
    }

    fn isAppAction(comptime M: type) bool {
        inline for (m.app_actions) |A| if (A == M) return true;
        return false;
    }

    pub fn close(c: *Connection) void {
        lib_posix.close(c.fd);
    }

    fn sendControl(c: *Connection, value: anytype) error{ OutOfMemory, Failed }!void {
        try c.sendFrame(try msgpack.encodeAlloc(c.arena, value));
    }

    fn sendFrame(c: *Connection, body: []const u8) error{Failed}!void {
        var header: [frame.header_len]u8 = undefined;
        frame.writeHeader(&header, frame.control_channel, .msg, body.len) catch return error.Failed;
        writeAll(c.fd, &header) catch return error.Failed;
        writeAll(c.fd, body) catch return error.Failed;
    }

    /// The body of the next channel 0 message, waiting at most `timeout_ms`
    /// for each read. Null on a timeout or at the end of the stream. Frames
    /// of other channels are skipped.
    fn nextMessage(c: *Connection, timeout_ms: i32) RequestError!?[]const u8 {
        while (true) {
            c.in.replaceRangeAssumeCapacity(0, c.consumed, &.{});
            c.consumed = 0;
            if (frame.parse(c.in.items) catch return error.Protocol) |p| {
                c.consumed = p.len;
                if (p.frame.channel != frame.control_channel) continue;
                // A copy: the buffer moves at the next read, and the strings
                // of a decoded reply point into the body.
                return try c.arena.dupe(u8, p.frame.body);
            }
            var fds = [_]lib_posix.pollfd{.{ .fd = c.fd, .events = lib_posix.POLL.IN, .revents = 0 }};
            const ready = lib_posix.poll(&fds, timeout_ms) catch {
                c.closed = true;
                return null;
            };
            if (ready == 0) return null;
            var buf: [64 * 1024]u8 = undefined;
            const n = lib_posix.read(c.fd, &buf) catch |err| switch (err) {
                error.WouldBlock => continue,
                else => {
                    c.closed = true;
                    return null;
                },
            };
            if (n == 0) {
                c.closed = true;
                return null;
            }
            try c.in.appendSlice(c.arena, buf[0..n]);
        }
    }
};

/// The text for a refusal. `theirs` is the server's hello when this CLI
/// refused the server, and null when the server refused this CLI.
fn refusal(arena: std.mem.Allocator, path: []const u8, r: m.Refuse, theirs: ?m.Hello) error{OutOfMemory}![]const u8 {
    if (std.mem.eql(u8, r.reason, "build_mismatch")) {
        if (theirs) |h|
            return std.fmt.allocPrint(arena, "the server at {s} runs build {s}, and this CLI is build {s}", .{ path, h.build, build_options.version });
        return std.fmt.allocPrint(arena, "the server at {s} runs another build, and this CLI is build {s}", .{ path, build_options.version });
    }
    if (std.mem.eql(u8, r.reason, "level_too_low")) {
        if (theirs) |h|
            return std.fmt.allocPrint(arena, "the server at {s} speaks protocol level {d}, and this CLI needs level {d} or later", .{ path, h.level, r.needs_level });
        return std.fmt.allocPrint(arena, "the server at {s} needs protocol level {d} or later, and this CLI speaks level {d}", .{ path, r.needs_level, m.level });
    }
    return std.fmt.allocPrint(arena, "the server at {s} refused this CLI ({s})", .{ path, r.reason });
}

fn notProtocol(arena: std.mem.Allocator, path: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "the program at {s} does not speak the protocol of the Macterm server", .{path});
}

fn writeAll(fd: i32, data: []const u8) !void {
    var rest = data;
    while (rest.len > 0) {
        const n = try lib_posix.write(fd, rest);
        rest = rest[n..];
    }
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

fn testEnv(pairs: []const [2][]const u8) !std.process.Environ.Map {
    var env: std.process.Environ.Map = .init(testing.allocator);
    for (pairs) |p| try env.put(p[0], p[1]);
    return env;
}

test "--socket pins one socket, and MACTERM_RUNTIME_DIR pins its folder" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = try testEnv(&.{ .{ "MACTERM_RUNTIME_DIR", "/run/x/" }, .{ "TMPDIR", "/tmp/u" } });
    defer env.deinit();
    const pinned = try candidates(a, &env, "/s");
    try testing.expectEqual(1, pinned.len);
    try testing.expectEqualStrings("/s", pinned[0]);
    const dir = try candidates(a, &env, null);
    try testing.expectEqual(1, dir.len);
    try testing.expectEqualStrings("/run/x/.server", dir[0]);
}

test "with no pin, each build flavor's folder is tried, Release first" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var env = try testEnv(&.{ .{ "XDG_RUNTIME_DIR", "/run/user/1" }, .{ "MACTERM_RUNTIME_DIR", "" } });
    defer env.deinit();
    const paths = try candidates(arena.allocator(), &env, null);
    try testing.expectEqual(2, paths.len);
    try testing.expectEqualStrings("/run/user/1/macterm/.server", paths[0]);
    try testing.expectEqualStrings("/run/user/1/macterm-debug/.server", paths[1]);

    var home = try testEnv(&.{.{ "HOME", "/h" }});
    defer home.deinit();
    const from_home = try candidates(arena.allocator(), &home, null);
    try testing.expectEqualStrings("/h/.local/state/macterm/run/.server", from_home[0]);
    try testing.expectEqualStrings("/h/.local/state/macterm-debug/run/.server", from_home[1]);
}

test "a missing socket is no server, with the reason" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try connect(arena.allocator(), &.{"/nonexistent/macterm/.server"});
    try testing.expectEqual(1, result.no_server.len);
    try testing.expectEqualStrings("no socket file", result.no_server[0].reason);
}
