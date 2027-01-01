//! Requests to a remote pane (design/011 §8). The session methods
//! (`Request`) always come to the local server. When the session is on a
//! host, the server sends the request to the host's server over one ssh
//! channel on the host's master, and gives the host's reply to the client.
//! Every pane has this one path: no app carries the request.
//!
//! One request, one channel, in three steps, each a child process of the
//! server that the loop reads:
//!
//! 1. `ssh -G -- <host>`: the master's path. The user's own `controlpath`
//!    first, then Macterm's own, `<App Support>/cm/<hash>` (`ssh_master`).
//!    The path is derived each time, never read from a record.
//! 2. `ssh -F /dev/null -O check -S <path> -- <host>` for each path, until a
//!    master answers. None answers: the host is not connected.
//! 3. A channel on that master (`openChannel`): `ProxyCommand=/usr/bin/false`
//!    stops the direct login that ssh tries when the master is gone between
//!    the check and the channel. The command is a constant: the proxy of the
//!    host's server of this build. It is not `attach.sh`, and it installs
//!    nothing. The server says `hello`, sends the one request, and closes
//!    the channel after the reply.
//!
//! The read-only gate (`pane.surface`) runs before the input, on the local
//! server: the host's server has no app.

const std = @import("std");
const build_options = @import("build_options");
const lib_posix = @import("posix.zig");
const session = @import("session.zig");
const conn = @import("conn.zig");
const FrameConn = conn.FrameConn;
const protocol = @import("protocol/protocol.zig");
const frame = protocol.frame;
const msgpack = protocol.msgpack;
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const registry = @import("registry.zig");
const ssh_master = @import("ssh_master.zig");
const model = @import("model/model.zig");
const tree = @import("model/tree.zig");
const Server = server.Server;
const Peer = peers.Peer;

extern "c" fn unsetenv(name: [*:0]const u8) c_int;

/// The time for `ssh -G` and for each `ssh -O check`.
pub const step_ms = 5_000;
/// The time from the start of the channel to the host's `hello`.
pub const hello_ms = 5_000;
/// The time for the forward. It comes after the app's `pane.surface`, and
/// it is less than the 10 s that the CLI waits after the server's longest
/// hold (`client.replyTimeoutMs`), so the CLI shows why it got none.
pub const total_ms = 7_000;
/// The most requests to hosts at one time.
const max_forwards = 16;
/// The most bytes of `ssh -G` output and of ssh's error text that the
/// server keeps.
const output_max = 64 * 1024;
/// The line that the channel's command writes before the protocol stream.
/// A shell rc file of the user can write to stdout first: the server drops
/// every byte up to this line, as the app does (`skipToProxy`).
const proxy_line = "macterm-host proxy\n";
/// The id of the one request on the channel.
const request_id = 1;

const Stage = enum { config, check, channel, done };

/// A child process of one step: its pid, and its stdout and stderr. In the
/// channel step, stdout is the socket of `Forward.conn`.
const Child = struct {
    pid: lib_posix.pid_t = 0,
    out_fd: i32 = -1,
    err_fd: i32 = -1,
    out: std.ArrayList(u8) = .empty,
    err: std.ArrayList(u8) = .empty,
    status: ?session.ExitStatus = null,

    fn ended(c: *const Child) bool {
        return c.out_fd < 0 and c.err_fd < 0 and (c.pid == 0 or c.status != null);
    }

    fn closeFds(c: *Child) void {
        if (c.out_fd >= 0) lib_posix.close(c.out_fd);
        if (c.err_fd >= 0) lib_posix.close(c.err_fd);
        c.out_fd = -1;
        c.err_fd = -1;
    }

    fn deinit(c: *Child, gpa: std.mem.Allocator) void {
        c.closeFds();
        c.out.deinit(gpa);
        c.err.deinit(gpa);
    }
};

/// One request on its way to a host.
pub const Forward = struct {
    peer: u64,
    re: u64,
    /// The role of the `hello` on the channel: `mcp` for an `mcp` client,
    /// so that the host's server runs the password rule; else `server`,
    /// which a host of another build accepts.
    role: m.Role,
    host: []u8,
    id: []u8,
    request: Request,
    stage: Stage = .config,
    deadline: i64,
    step_deadline: i64,
    child: Child = .{},
    /// The paths to check, the user's own first, and the next one.
    paths: [2]?[]u8 = .{ null, null },
    next_path: usize = 0,
    /// The channel step: the server's end of the socket pair.
    conn: ?FrameConn = null,
    /// The bytes up to `proxy_line` went.
    at_stream: bool = false,
    greeted: bool = false,
    /// The fds that `pollFds` gave the loop in this pass, in order, -1 for
    /// none: `handle` reads the results in the same order.
    polled: [3]i32 = @splat(-1),
    /// The text of an error that names the host.
    text: [512]u8 = undefined,

    fn deinit(f: *Forward, gpa: std.mem.Allocator) void {
        f.child.deinit(gpa);
        if (f.conn) |*c| c.deinit(gpa);
        for (f.paths) |p| if (p) |path| gpa.free(path);
        f.request.deinit(gpa);
        gpa.free(f.host);
        gpa.free(f.id);
    }
};

pub const State = struct {
    list: std.ArrayList(*Forward) = .empty,
    /// The requests that `pollFds` gave the loop. A request that starts
    /// later in the pass is after them.
    polled: usize = 0,

    pub fn deinit(st: *State, gpa: std.mem.Allocator) void {
        for (st.list.items) |f| {
            killChild(f);
            f.deinit(gpa);
            gpa.destroy(f);
        }
        st.list.deinit(gpa);
    }

    /// The next deadline of a request that waits, or null.
    pub fn deadline(st: *const State) ?i64 {
        var next: ?i64 = null;
        for (st.list.items) |f| if (f.stage != .done) {
            next = @min(next orelse f.step_deadline, f.step_deadline, f.deadline);
        };
        return next;
    }
};

/// The host of the pane of the model that shows the session `id`, or null
/// for a local pane, a session that no pane shows, or a server with no
/// model. A pane that shows a Markdown file has an empty session name, so
/// an empty `id` is no session.
pub fn hostOf(s: *const Server, id: []const u8) ?[]const u8 {
    const pane = modelPane(s, id) orelse return null;
    return pane.host;
}

/// The pane of the model that names the session `id`, or null.
pub fn modelPane(s: *const Server, id: []const u8) ?*const tree.Pane {
    if (id.len == 0) return null;
    const mo = if (s.model.model) |*x| x else return null;
    for (mo.data.projects) |*p| for (p.tabs) |*t| {
        if (findSession(&t.root, id)) |pane| return pane;
    };
    return null;
}

fn findSession(node: *const tree.SplitNode, id: []const u8) ?*const tree.Pane {
    return switch (node.*) {
        .pane => |*p| if (std.mem.eql(u8, p.session, id)) p else null,
        .split => |sp| findSession(&sp.first, id) orelse findSession(&sp.second, id),
    };
}

const Failure = struct { code: m.ErrorCode, message: []const u8 };

/// What goes to the host: one session method.
pub const Request = union(enum) {
    /// `session.send` or `session.key`.
    input: registry.Input,
    /// `session.history`. The host gets `tail_lines`, and the local server
    /// cuts the text again (`registry.tailLines`): a host of an older build
    /// ignores the field and sends all the text. A second cut of text that
    /// the host cut changes nothing.
    history: struct { scrollback: bool, tail_lines: ?u32 },
    /// `session.inspect`, with the app's view of the pane, or null. The
    /// host's server has no app, so the local server adds the view to the
    /// host's reply.
    inspect: ?m.SurfaceState,
    /// `session.wait`. The server owns `text`. The time limit is longer
    /// (`timeLimit`).
    wait: struct { text: ?[]u8, timeout_ms: u32 },
    /// `session.info`.
    info,
    /// `session.kill`.
    kill,
    /// `pane.seen`.
    seen,

    pub fn deinit(r: Request, gpa: std.mem.Allocator) void {
        switch (r) {
            .input => |i| i.deinit(gpa),
            .wait => |w| if (w.text) |t| gpa.free(t),
            .history, .inspect, .info, .kill, .seen => {},
        }
    }

    /// The time limit of the forward, in ms: `total_ms`. For a wait, also
    /// `timeout_ms` and `registry.wait_grace_ms`.
    fn timeLimit(r: Request) i64 {
        return switch (r) {
            .wait => |w| total_ms + @as(i64, w.timeout_ms) + registry.wait_grace_ms,
            else => total_ms,
        };
    }
};

/// Starts the request of `p` to the session `id` on `host`. The server owns
/// `request`; the reply goes when the host answers or the request fails.
pub fn start(s: *Server, p: *Peer, re: u64, host: []const u8, id: []const u8, request: Request) void {
    if (!ssh_master.validDestination(host)) {
        request.deinit(s.gpa);
        return peers.replyError(s, p.id, re, .invalid_args, "The pane's host is not a valid ssh destination.");
    }
    if (build_options.key == null) {
        request.deinit(s.gpa);
        return peers.replyError(s, p.id, re, .unavailable, "This server has no build key, so it cannot reach the server on a host.");
    }
    if (s.forwards.list.items.len >= max_forwards) {
        request.deinit(s.gpa);
        return peers.replyError(s, p.id, re, .busy, "Too many requests to hosts are open now.");
    }
    const f = create(s, p, re, host, id, request) catch {
        return peers.replyError(s, p.id, re, .unavailable, "The server is out of memory.");
    };
    const t = s.now();
    f.deadline = t + request.timeLimit();
    f.step_deadline = t + step_ms;
    // The config that the app's ssh reads (`ssh_master.configFile`), so that
    // the path is the one of the app's master.
    var config_buf: [1024]u8 = undefined;
    const config = ssh_master.configFile(&config_buf, lib_posix.getenv("HOME"), accountHome());
    const spawned = if (config) |file|
        spawnStep(s, f, &.{ "ssh", "-F", file, "-G", "--", f.host }, .pipe)
    else
        spawnStep(s, f, &.{ "ssh", "-G", "--", f.host }, .pipe);
    spawned catch |err| {
        std.log.warn("server: cannot run ssh for {s}: {s}", .{ f.host, @errorName(err) });
        fail(s, f, .{ .code = .start_failed, .message = "The server cannot run ssh." });
    };
}

/// The home folder of the user record, which ssh reads.
fn accountHome() ?[]const u8 {
    const pw = std.c.getpwuid(std.c.getuid()) orelse return null;
    return if (pw.dir) |d| std.mem.span(d) else null;
}

fn create(s: *Server, p: *Peer, re: u64, host: []const u8, id: []const u8, request: Request) !*Forward {
    errdefer request.deinit(s.gpa);
    const owned_host = try s.gpa.dupe(u8, host);
    errdefer s.gpa.free(owned_host);
    const owned_id = try s.gpa.dupe(u8, id);
    errdefer s.gpa.free(owned_id);
    try s.forwards.list.ensureUnusedCapacity(s.gpa, 1);
    const f = try s.gpa.create(Forward);
    f.* = .{
        .peer = p.id,
        .re = re,
        .role = if (p.role == .mcp) .mcp else .server,
        .host = owned_host,
        .id = owned_id,
        .request = request,
        .deadline = 0,
        .step_deadline = 0,
    };
    s.forwards.list.appendAssumeCapacity(f);
    return f;
}

/// Where the stdout of a step goes.
const Stdout = union(enum) {
    /// A pipe that the server reads (`ssh -G`).
    pipe,
    /// The server's stdout, `/dev/null` (`ssh -O check`).
    none,
    /// The child's end of the channel's socket pair.
    socket: i32,
};

/// Runs one step: ssh with `args`, found on PATH as the app finds it
/// (`/usr/bin/env ssh`). stdin is the socket of the channel, else the
/// server's stdin, which is `/dev/null` (`detachStdio`). stderr is a pipe
/// that the server reads. ssh gets no askpass variables: it never asks.
fn spawnStep(s: *Server, f: *Forward, args: []const []const u8, stdout: Stdout) !void {
    var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const argv = try arena.allocSentinel(?[*:0]const u8, args.len, null);
    for (args, argv) |arg, *slot| slot.* = (try arena.dupeSentinel(u8, arg, 0)).ptr;

    f.child.deinit(s.gpa);
    f.child = .{};
    const err_pipe = try lib_posix.pipe2(.{ .CLOEXEC = true });
    var out_pipe: ?[2]i32 = null;
    defer {
        lib_posix.close(err_pipe[1]);
        if (out_pipe) |o| lib_posix.close(o[1]);
    }
    errdefer lib_posix.close(err_pipe[0]);
    if (stdout == .pipe) out_pipe = try lib_posix.pipe2(.{ .CLOEXEC = true });
    errdefer if (out_pipe) |o| lib_posix.close(o[0]);
    for ([_]?i32{ err_pipe[0], if (out_pipe) |o| o[0] else null }) |fd| if (fd) |read_end| {
        const flags = try lib_posix.fcntl(read_end, lib_posix.F.GETFL, 0);
        _ = try lib_posix.fcntl(read_end, lib_posix.F.SETFL, flags | lib_posix.O_NONBLOCK);
    };

    // The child gets the default SIGPIPE, as `command.run` does (`runs.zig`).
    const dfl: lib_posix.Sigaction = .{
        .handler = .{ .handler = lib_posix.SIG.DFL },
        .mask = lib_posix.sigemptyset(),
        .flags = 0,
    };
    const pid = try lib_posix.fork();
    if (pid == 0) {
        lib_posix.sigaction(lib_posix.SIG.PIPE, &dfl, null);
        _ = std.c.setpgid(0, 0);
        _ = unsetenv("SSH_ASKPASS");
        _ = unsetenv("SSH_ASKPASS_REQUIRE");
        switch (stdout) {
            .pipe => lib_posix.dup2(out_pipe.?[1], lib_posix.STDOUT_FILENO) catch std.c._exit(127),
            .none => {},
            .socket => |fd| {
                lib_posix.dup2(fd, lib_posix.STDIN_FILENO) catch std.c._exit(127);
                lib_posix.dup2(fd, lib_posix.STDOUT_FILENO) catch std.c._exit(127);
            },
        }
        lib_posix.dup2(err_pipe[1], lib_posix.STDERR_FILENO) catch std.c._exit(127);
        lib_posix.execvpeZ(argv[0].?, argv.ptr, @ptrCast(std.c.environ)) catch {};
        std.c._exit(127);
    }
    // The parent too, so that a SIGKILL finds the group before the child
    // ran its own `setpgid`.
    _ = std.c.setpgid(pid, pid);
    f.child.pid = pid;
    f.child.err_fd = err_pipe[0];
    if (out_pipe) |o| f.child.out_fd = o[0];
}

/// The fds of each request, for the loop: the child's pipes and the channel.
pub fn pollFds(s: *Server, fds: *std.ArrayList(lib_posix.pollfd)) !void {
    s.forwards.polled = s.forwards.list.items.len;
    for (s.forwards.list.items) |f| {
        const conn_fd = if (f.conn) |c| c.fd else -1;
        f.polled = .{ f.child.out_fd, f.child.err_fd, conn_fd };
        for (f.polled, 0..) |fd, k| if (fd >= 0) {
            const events: i16 = if (k == 2) f.conn.?.events(false) else lib_posix.POLL.IN;
            try fds.append(s.gpa, .{ .fd = fd, .events = events, .revents = 0 });
        };
    }
}

/// Reads and writes what the poll found ready. `fds` are the fds that
/// `pollFds` gave, in the same order. A request that failed in this pass
/// closed its fds: their results are skipped.
pub fn handle(s: *Server, fds: []const lib_posix.pollfd) void {
    var i: usize = 0;
    for (s.forwards.list.items[0..s.forwards.polled]) |f| {
        for (f.polled, 0..) |fd, k| {
            if (fd < 0) continue;
            const revents = fds[i].revents;
            i += 1;
            if (revents == 0) continue;
            switch (k) {
                0 => if (f.child.out_fd == fd) readPipe(s, f, &f.child.out_fd),
                1 => if (f.child.err_fd == fd) readPipe(s, f, &f.child.err_fd),
                else => {
                    const c = if (f.conn) |*c| c else continue;
                    if (c.fd != fd) continue;
                    if (revents & lib_posix.POLL.OUT != 0) c.flush(s.gpa) catch c.close();
                    if (c.fd >= 0 and revents & lib_posix.POLL.IN != 0) readChannel(s, f);
                    if (f.conn != null and f.conn.?.fd >= 0 and conn.hungUp(revents)) f.conn.?.close();
                },
            }
        }
    }
}

fn readPipe(s: *Server, f: *Forward, fd: *i32) void {
    const into = if (fd == &f.child.out_fd) &f.child.out else &f.child.err;
    var buf: [16 * 1024]u8 = undefined;
    while (true) {
        const n = lib_posix.read(fd.*, &buf) catch |err| switch (err) {
            error.WouldBlock => return,
            else => 0,
        };
        if (n == 0) {
            lib_posix.close(fd.*);
            fd.* = -1;
            return;
        }
        // ssh's error text: its end counts. The config: past the limit it
        // is not a config that the server reads.
        if (into.items.len + n > output_max) {
            if (into == &f.child.out) continue;
            into.clearRetainingCapacity();
        }
        into.appendSlice(s.gpa, buf[0..n]) catch {};
    }
}

/// Reads the host's frames: its `hello`, then the reply to the request.
fn readChannel(s: *Server, f: *Forward) void {
    const c = &f.conn.?;
    if (!(c.fill(s.gpa) catch false)) return c.close();
    if (!f.at_stream) {
        const at = std.mem.find(u8, c.in.items, proxy_line) orelse {
            // Text before the line: keep the last bytes, where it can start.
            if (c.in.items.len > output_max) c.reset();
            return;
        };
        c.in.replaceRangeAssumeCapacity(0, at + proxy_line.len, &.{});
        f.at_stream = true;
    }
    while (c.fd >= 0 and f.stage == .channel) {
        const fr = (c.next() catch return fail(s, f, .{ .code = .unavailable, .message = "The host's server sent a bad frame." })) orelse return;
        if (fr.channel != frame.control_channel) continue;
        var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena_state.deinit();
        const msg = m.decodeControl(arena_state.allocator(), fr.body) catch
            return fail(s, f, .{ .code = .unavailable, .message = "The host's server sent a bad message." });
        switch (msg) {
            .hello => |theirs| greet(s, f, theirs),
            .refuse => |r| return fail(s, f, refusal(f, r.reason)),
            .response => |res| if (res.re == request_id) return answer(s, f, res),
            else => {},
        }
    }
}

fn hello(s: *const Server, f: *const Forward) m.Hello {
    var h = s.hello();
    h.role = f.role;
    h.caps = &.{};
    return h;
}

fn greet(s: *Server, f: *Forward, theirs: m.Hello) void {
    if (f.greeted) return;
    f.greeted = true;
    // The reply has the rest of the request's time.
    f.step_deadline = f.deadline;
    const c = &f.conn.?;
    const level = switch (m.negotiate(hello(s, f), theirs)) {
        .refuse => return fail(s, f, older),
        .speak => |level| level,
    };
    const since: u32 = switch (f.request) {
        .input => |i| switch (i) {
            .text => m.SessionSend.since,
            .key => m.SessionKey.since,
        },
        .history => m.SessionHistory.since,
        .inspect => m.SessionInspect.since,
        .wait => m.SessionWait.since,
        .info => m.SessionInfo.since,
        .kill => m.SessionKill.since,
        .seen => m.PaneSeen.since,
    };
    if (level < since) return fail(s, f, older);
    var out: std.Io.Writer.Allocating = .init(s.gpa);
    defer out.deinit();
    (switch (f.request) {
        .input => |i| switch (i) {
            .text => |t| m.encodeRequest(&out.writer, request_id, m.SessionSend, .{ .id = f.id, .text = .{ .bytes = t.bytes }, .submit = t.submit }),
            .key => |k| m.encodeRequest(&out.writer, request_id, m.SessionKey, .{ .id = f.id, .chord = k.chord, .option_as_alt = k.option_as_alt }),
        },
        .history => |h| m.encodeRequest(&out.writer, request_id, m.SessionHistory, .{ .id = f.id, .scrollback = h.scrollback, .tail_lines = h.tail_lines }),
        .inspect => m.encodeRequest(&out.writer, request_id, m.SessionInspect, .{ .id = f.id }),
        .wait => |w| m.encodeRequest(&out.writer, request_id, m.SessionWait, .{ .id = f.id, .text = w.text, .timeout_ms = w.timeout_ms }),
        .info => m.encodeRequest(&out.writer, request_id, m.SessionInfo, .{ .id = f.id }),
        .kill => m.encodeRequest(&out.writer, request_id, m.SessionKill, .{ .id = f.id }),
        .seen => m.encodeRequest(&out.writer, request_id, m.PaneSeen, .{ .id = f.id }),
    }) catch return fail(s, f, out_of_memory);
    c.send(s.gpa, frame.control_channel, .msg, out.written()) catch return fail(s, f, out_of_memory);
}

const not_on_host: Failure = .{ .code = .starting, .message = "The host has no session for the pane. If the pane did not connect yet, try again when it shows its shell." };
const no_ssh: Failure = .{ .code = .start_failed, .message = "The server cannot run ssh." };
const out_of_memory: Failure = .{ .code = .unavailable, .message = "The server is out of memory." };
const older: Failure = .{ .code = .unavailable, .message = "The host runs an older server. Open Macterm to update it." };

fn refusal(f: *const Forward, reason: []const u8) Failure {
    if (f.role == .mcp and std.mem.eql(u8, reason, "build_mismatch"))
        return .{ .code = .forbidden, .message = "The host's server is another build, so it cannot say if the pane reads a password. Ask the user to type it." };
    return older;
}

/// The host's reply goes to the client with the client's request id. The
/// text of a history read gets its tail here, as for a local session, and
/// an inspect gets the app's view.
fn answer(s: *Server, f: *Forward, res: m.Response) void {
    if (res.ok != null) switch (f.request) {
        .history => |h| return answerHistory(s, f, res, h.tail_lines),
        .inspect => |view| return answerInspect(s, f, res, view),
        .input, .wait, .info, .kill, .seen => {},
    };
    // The host has no session yet while the app connects the pane: the app
    // makes it after the connection (issue 1542).
    if (f.request == .input) if (res.err) |e| if (std.mem.eql(u8, e.code, @tagName(m.ErrorCode.not_found)))
        return fail(s, f, not_on_host);
    if (peers.findPeer(s, f.peer)) |p| peers.sendControl(s, p, m.Response{ .re = f.re, .ok = res.ok, .err = res.err });
    finish(s, f);
}

fn answerHistory(s: *Server, f: *Forward, res: m.Response, tail_lines: ?u32) void {
    var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena_state.deinit();
    const h = m.decodeResult(m.SessionHistory, arena_state.allocator(), res) catch
        return fail(s, f, .{ .code = .unavailable, .message = "The host's server sent a bad message." });
    const tail = if (tail_lines) |n| registry.tailLines(h.text.bytes, n) else registry.Tail{ .text = h.text.bytes, .cut = 0 };
    peers.reply(s, f.peer, f.re, m.SessionHistory, .{
        .text = .{ .bytes = tail.text },
        .truncated = h.truncated or tail.cut > 0,
        .lines_cut = h.lines_cut + tail.cut,
    });
    finish(s, f);
}

fn answerInspect(s: *Server, f: *Forward, res: m.Response, view: ?m.SurfaceState) void {
    var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
    defer arena_state.deinit();
    const i = m.decodeResult(m.SessionInspect, arena_state.allocator(), res) catch
        return fail(s, f, .{ .code = .unavailable, .message = "The host's server sent a bad message." });
    peers.reply(s, f.peer, f.re, m.SessionInspect, .{ .terminal = i.terminal, .surface = view });
    finish(s, f);
}

/// The client gets the error, and the request ends.
fn fail(s: *Server, f: *Forward, failure: Failure) void {
    if (f.stage == .done) return;
    peers.replyError(s, f.peer, f.re, failure.code, failure.message);
    finish(s, f);
}

/// Ends the request: the channel closes, and the child gets SIGKILL if it
/// still runs. The request goes when the child was reaped (`sweep`).
fn finish(s: *Server, f: *Forward) void {
    _ = s;
    f.stage = .done;
    if (f.conn) |*c| c.close();
    killChild(f);
    f.child.closeFds();
}

fn killChild(f: *Forward) void {
    if (f.child.pid != 0 and f.child.status == null) lib_posix.kill(-f.child.pid, lib_posix.SIG.KILL) catch {};
}

/// Reaps the children of the requests (SIGCHLD).
pub fn reap(s: *Server) void {
    for (s.forwards.list.items) |f| {
        if (f.child.pid == 0 or f.child.status != null) continue;
        const res = lib_posix.waitpid(f.child.pid, std.c.W.NOHANG);
        if (res.pid == f.child.pid) f.child.status = session.ExitStatus.fromWait(res.status);
    }
}

/// Moves each request on when its step ended, fails it at its deadline,
/// and frees each one that ended.
pub fn timers(s: *Server) void {
    const t = s.now();
    for (s.forwards.list.items) |f| {
        if (f.stage == .done) continue;
        if (t >= f.deadline) {
            const message = std.fmt.bufPrint(&f.text, "The host did not answer in {d} s.", .{@divTrunc(f.request.timeLimit() + 999, 1000)}) catch
                "The host did not answer in time.";
            fail(s, f, .{ .code = .timeout, .message = message });
            continue;
        }
        if (t >= f.step_deadline) {
            fail(s, f, if (f.stage == .channel) .{ .code = .timeout, .message = "The host's server did not answer in 5 s." } else .{ .code = .timeout, .message = "ssh did not answer in 5 s." });
            continue;
        }
        switch (f.stage) {
            .config => if (f.child.ended()) configEnded(s, f),
            .check => if (f.child.ended()) checkEnded(s, f),
            .channel => if (f.child.ended() and (f.conn == null or f.conn.?.fd < 0)) channelEnded(s, f),
            .done => {},
        }
    }
    var i: usize = 0;
    while (i < s.forwards.list.items.len) {
        const f = s.forwards.list.items[i];
        if (f.stage == .done and (f.child.pid == 0 or f.child.status != null)) {
            f.deinit(s.gpa);
            s.gpa.destroy(f);
            _ = s.forwards.list.orderedRemove(i);
        } else i += 1;
    }
}

/// A client left: its requests end with no reply.
pub fn peerGone(s: *Server, peer: u64) void {
    for (s.forwards.list.items) |f| if (f.peer == peer and f.stage != .done) finish(s, f);
}

fn sshError(f: *const Forward, buf: []u8) []const u8 {
    return ssh_master.lastLine(buf, f.child.err.items);
}

fn configEnded(s: *Server, f: *Forward) void {
    const st = f.child.status.?;
    if (st.code != 0) {
        const line = sshError(f, &f.text);
        std.log.warn("server: ssh -G {s} failed: {s}", .{ f.host, line });
        if (st.code == 127) return fail(s, f, no_ssh);
        // A config that ssh cannot read: ssh's own text says why.
        return fail(s, f, if (line.len > 0) .{ .code = .unavailable, .message = line } else notConnected(f));
    }
    const config = f.child.out.items;
    if (ssh_master.userPath(config)) |path| f.paths[0] = s.gpa.dupe(u8, path) catch null;
    if (ownPath(s, config)) |path| f.paths[1] = path;
    nextCheck(s, f);
}

/// `<App Support>/cm/<hash>`: the App Support folder is the model's
/// folder (`MACTERM_STATE_DIR`).
fn ownPath(s: *Server, config: []const u8) ?[]u8 {
    const file = s.model.path orelse return null;
    const dir = std.fs.path.dirname(file) orelse return null;
    const name = ssh_master.ownName(config);
    return std.fs.path.join(s.gpa, &.{ dir, "cm", &name }) catch null;
}

fn nextCheck(s: *Server, f: *Forward) void {
    while (f.next_path < f.paths.len) {
        const path = f.paths[f.next_path] orelse {
            f.next_path += 1;
            continue;
        };
        f.stage = .check;
        f.step_deadline = s.now() + step_ms;
        // `-F /dev/null`: a config that ssh cannot read must not hide a
        // master that is up.
        spawnStep(s, f, &.{ "ssh", "-F", "/dev/null", "-O", "check", "-S", path, "--", f.host }, .none) catch
            return fail(s, f, .{ .code = .start_failed, .message = "The server cannot run ssh." });
        return;
    }
    fail(s, f, notConnected(f));
}

fn notConnected(f: *Forward) Failure {
    const message = std.fmt.bufPrint(&f.text, "The host {s} is not connected. Open Macterm to connect it.", .{f.host}) catch
        "The host is not connected. Open Macterm to connect it.";
    return .{ .code = .unavailable, .message = message };
}

fn checkEnded(s: *Server, f: *Forward) void {
    const path = f.paths[f.next_path].?;
    f.next_path += 1;
    if (f.child.status.?.code == 127) return fail(s, f, no_ssh);
    if (f.child.status.?.code != 0) return nextCheck(s, f);
    openChannel(s, f, path) catch |err| {
        std.log.warn("server: cannot open a channel to {s}: {s}", .{ f.host, @errorName(err) });
        fail(s, f, .{ .code = .start_failed, .message = "The server cannot run ssh." });
    };
}

fn openChannel(s: *Server, f: *Forward, path: []const u8) !void {
    // No SOCK_CLOEXEC: macOS's socketpair refuses it. The server has one
    // thread, so no other fork can start before `fcntl` sets the flag.
    var pair: [2]i32 = undefined;
    if (std.c.socketpair(lib_posix.AF.UNIX, lib_posix.SOCK.STREAM, 0, &pair) != 0) return error.SocketPair;
    errdefer lib_posix.close(pair[0]);
    defer lib_posix.close(pair[1]);
    for (pair) |fd| _ = try lib_posix.fcntl(fd, lib_posix.F.SETFD, std.c.FD_CLOEXEC);
    const flags = try lib_posix.fcntl(pair[0], lib_posix.F.GETFL, 0);
    _ = try lib_posix.fcntl(pair[0], lib_posix.F.SETFL, flags | lib_posix.O_NONBLOCK);

    var key_buf: [128]u8 = undefined;
    const command = try std.fmt.bufPrint(&key_buf, "sh -c 'echo macterm-host proxy; exec \"$HOME/.local/share/macterm/bin/macterm-{s}\" _internal proxy'", .{build_options.key.?});
    // `-F /dev/null`: the user's config adds nothing to a channel on a
    // master (no forwards, no `Match exec`). The other options are the
    // app's (`SSHConnections.commandArguments`).
    const argv = [_][]const u8{
        "ssh",                         "-F",               "/dev/null",          "-S",            path,
        "-o",                          "ControlMaster=no", "-o",                 "BatchMode=yes", "-o",
        "ProxyCommand=/usr/bin/false", "-o",               "RemoteCommand=none", "-T",            "--",
        f.host,                        command,
    };
    try spawnStep(s, f, &argv, .{ .socket = pair[1] });
    f.stage = .channel;
    f.step_deadline = s.now() + hello_ms;
    f.conn = .{ .fd = pair[0], .max_frame = server.frame_max };
    try f.conn.?.sendControl(s.gpa, hello(s, f));
}

/// The channel closed before the reply.
fn channelEnded(s: *Server, f: *Forward) void {
    const st = f.child.status.?;
    const line = sshError(f, &f.text);
    std.log.warn("server: the channel to {s} ended: code={?d} signal={?d} {s}", .{ f.host, st.code, st.signal, line });
    if (st.code == 127) {
        const message = std.fmt.bufPrint(&f.text, "The host {s} has no server of this build. Open Macterm to update it.", .{f.host}) catch
            "The host has no server of this build. Open Macterm to update it.";
        return fail(s, f, .{ .code = .unavailable, .message = message });
    }
    // 255: the master went between the check and the channel.
    if (st.code == 255) return fail(s, f, notConnected(f));
    if (line.len > 0) return fail(s, f, .{ .code = .unavailable, .message = line });
    fail(s, f, .{ .code = .unavailable, .message = "The host closed the channel." });
}
