//! The v2 session process (design/001, design/003 §1 and §4, design/006 §1).
//!
//! One process for each pane. It is the shell's parent, reads the pty all
//! the time, and parses every byte into its terminal. Clients connect to its
//! socket in the runtime directory (`runtime.zig`) and speak frames: `hello`
//! on channel 0, then the pane on channel 1 (`bytes` in and out, and the
//! messages in `messages.zig`, "A session's pane channel").

const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const cross = @import("cross");
const log = @import("log.zig");
const util = @import("util.zig");
const lib_posix = @import("posix.zig");
const signal = @import("signal.zig");
const socket = @import("socket.zig");
const pty_mod = @import("pty.zig");
const Resize = pty_mod.Resize;
const runtime = @import("runtime.zig");
const terminal = @import("terminal.zig");
const events = @import("events.zig");
const foreground = @import("foreground.zig");
const job = @import("job.zig");
const chord = @import("chord.zig");
const protocol = @import("protocol/protocol.zig");
const ghostty_vt = terminal.ghostty_vt;
const frame = protocol.frame;
const msgpack = protocol.msgpack;
const ring = @import("ring.zig");
const conn_mod = @import("conn.zig");
const FrameConn = conn_mod.FrameConn;
const m = protocol.messages;

/// The internal verb of the session process: `_internal session <id>`. The
/// server runs it (`registry.spawn`).
pub const command_name = "session";

/// The most output that waits for one client. Over it, the session drops
/// that client's queue and sends it a snapshot of the screen when the client
/// can take data again (design/001, Back-pressure). A starting value: issue
/// 0036's benchmark sets it.
pub const client_cap = 1024 * 1024;

/// The most that may wait for one client in all, messages and snapshots
/// included. Over it, the client is closed: it asks for more than it reads.
pub const client_hard_cap = 64 * 1024 * 1024;

/// The largest frame that a client may send. Input over `pty_in_max` is
/// dropped anyway, and no message needs more.
pub const client_frame_max = 1024 * 1024;

/// The most clients at one time. A connection over it is closed.
pub const max_clients = 64;

/// The largest pane size that a client may ask for, in cells. A larger one
/// is cut to it; a size of 0 is ignored.
pub const max_cells = m.max_cells;

/// A snapshot goes out in `bytes` frames of at most this size.
const snapshot_chunk = 64 * 1024;
/// The most text that `history` holds: it must fit the server's frame.
const history_max = 960 * 1024;
/// While output comes, a wait for a marker reads the terminal text at most
/// this often.
const wait_scan_ms = 100;

/// A `wait` of the server (`session.wait`).
const Wait = struct {
    client: *Client,
    tag: u64,
    /// The marker, owned. Null: wait until no run is in progress and the
    /// pane is quiet.
    text: ?[]u8,
    deadline: i64,
};

pub const Options = struct {
    name: []const u8,
    /// The command in place of a login shell.
    command: ?[]const []const u8 = null,
    shell: []const u8 = "/bin/sh",
    size: Resize = .{ .cols = 80, .rows = 24 },
    max_scrollback_lines: usize = 10_000,
};

/// A session name names a file in the runtime directory, so it may not hold
/// a slash or start with a dot (the directory's own files start with one).
/// It may not start with `-` either.
pub fn validName(name: []const u8) bool {
    // Not `-` first: the name is an argument of `session`, not an option.
    if (name.len == 0 or name[0] == '.' or name[0] == '-') return false;
    for (name) |c| switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '_', '.' => {},
        else => return false,
    };
    return true;
}

/// The fd on which the server gives `_internal session` its spec and reads the
/// answer (`registry.spawn`).
pub const spec_fd = 3;

/// The answer on `spec_fd` when the socket listens and the shell runs. Any
/// other answer is the error text.
pub const ready_answer = "ok";

/// The `_internal session` process. The server started it with `posix_spawn`, so it
/// is already the leader of its own session and, on macOS, its own
/// responsible process (server/AGENTS.md). It enters `cwd`, binds its socket
/// and starts the shell, then writes `ready_answer` or the error on
/// `answer_fd`, and serves until the session ends. It never returns.
/// `dir` is absolute: the server sets the runtime directory.
pub fn run(dir: []const u8, opts: Options, cwd: ?[]const u8, answer_fd: i32) noreturn {
    const gpa = std.heap.c_allocator;
    var text_buf: [512]u8 = undefined;
    // Before the bind: a folder that fails leaves no socket behind.
    if (cwd) |folder| if (enter(folder, &text_buf)) |text| fail(answer_fd, text);
    const listen_fd = bindAndCheck(gpa, dir, opts.name) catch |err| {
        const text = switch (err) {
            error.InvalidName => std.fmt.bufPrint(&text_buf, "invalid session name \"{s}\": use letters, digits, '-', '_' and '.', not first", .{opts.name}),
            error.NameTooLong => std.fmt.bufPrint(&text_buf, "session name \"{s}\" is too long for a socket in {s}", .{ opts.name, dir }),
            error.SessionExists => std.fmt.bufPrint(&text_buf, "session \"{s}\" already exists", .{opts.name}),
            error.RuntimeDir => dir: {
                const reason = if (runtime.ensureDir(dir)) |_| "failed the check" else |e| runtime.describe(e);
                break :dir std.fmt.bufPrint(&text_buf, "runtime directory {s} {s}", .{ dir, reason });
            },
            else => std.fmt.bufPrint(&text_buf, "cannot start session \"{s}\": {s}", .{ opts.name, @errorName(err) }),
        } catch "the session did not start";
        fail(answer_fd, text);
    };
    const cmd = pty_mod.createCmdZ(opts.shell, opts.command) catch fail(answer_fd, "out of memory");
    const pty = pty_mod.spawnPty(opts.name, cmd, opts.size, runtime.session_env) catch |err| {
        lib_posix.close(listen_fd);
        unlinkSocket(dir, opts.name);
        fail(answer_fd, std.fmt.bufPrint(&text_buf, "cannot start session \"{s}\": {s}", .{ opts.name, @errorName(err) }) catch "the pty failed");
    };
    answer(answer_fd, ready_answer);
    serveAndExit(dir, opts, listen_fd, pty);
}

/// Checks the runtime directory and binds the socket. The directory lock is
/// held from the check to the bind, so that two starts of one name cannot
/// both find the socket stale.
fn bindAndCheck(gpa: std.mem.Allocator, dir: []const u8, name: []const u8) !i32 {
    if (!validName(name)) return error.InvalidName;
    runtime.ensureDir(dir) catch return error.RuntimeDir;
    const path = try socket.getSocketPath(gpa, dir, name);
    defer gpa.free(path);

    const lock_fd = try lockDir(dir);
    defer lib_posix.close(lock_fd);

    if (socket.connectSession(path)) |fd| {
        lib_posix.close(fd);
        return error.SessionExists;
    } else |err| switch (err) {
        // Nothing listens: a session that crashed left its socket.
        error.ConnectionRefused => unlinkSocket(dir, name),
        error.Unexpected => {},
    }
    return bindSocket(path);
}

/// Enters `folder`. Null when it worked, else the text for the server.
fn enter(folder: []const u8, text_buf: []u8) ?[]const u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const folder_z = std.fmt.bufPrintSentinel(&buf, "{s}", .{folder}, 0) catch return "the folder is too long";
    if (std.c.chdir(folder_z.ptr) == 0) return null;
    return std.fmt.bufPrint(text_buf, "cannot enter directory {s}: {s}", .{ folder, @tagName(std.c.errno(-1)) }) catch "cannot enter the directory";
}

/// Answers `text` and exits 1.
pub fn fail(fd: i32, text: []const u8) noreturn {
    answer(fd, text);
    std.process.exit(1);
}

/// Writes the answer and closes `fd`, so that the server reads EOF after it.
fn answer(fd: i32, text: []const u8) void {
    var rest = text;
    while (rest.len > 0) {
        const n = lib_posix.write(fd, rest) catch break;
        rest = rest[n..];
    }
    lib_posix.close(fd);
}

pub fn lockDir(dir: []const u8) !i32 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&buf, "{s}/.lock", .{dir}, 0);
    const fd = std.c.open(path.ptr, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true, .NOFOLLOW = true }, @as(std.c.mode_t, 0o600));
    if (fd < 0) return error.LockFailed;
    if (std.c.flock(fd, std.c.LOCK.EX) != 0) {
        lib_posix.close(fd);
        return error.LockFailed;
    }
    return fd;
}

pub fn bindSocket(path: []const u8) !i32 {
    // The socket file is 0600 from the moment it exists.
    const old_mask = std.c.umask(0o177);
    defer _ = std.c.umask(old_mask);
    return socket.createSocket(path);
}

pub fn unlinkSocket(dir: []const u8, name: []const u8) void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, name }, 0) catch return;
    _ = std.c.unlink(path.ptr);
}

fn serveAndExit(dir: []const u8, opts: Options, listen_fd: i32, pty: pty_mod.PtyInfo) noreturn {
    // The session runs on one thread.
    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();
    const gpa = std.heap.c_allocator;

    openLog(io, dir, opts.name);

    var session = Session.init(gpa, io, opts, listen_fd, pty) catch |err| {
        std.log.err("session {s}: start failed: {s}", .{ opts.name, @errorName(err) });
        unlinkSocket(dir, opts.name);
        std.process.exit(1);
    };
    session.run() catch |err| std.log.err("session {s}: loop failed: {s}", .{ opts.name, @errorName(err) });
    // Close and unlink first, so that a new session of this name can start
    // while the shell's process group gets its grace time.
    lib_posix.close(listen_fd);
    unlinkSocket(dir, opts.name);
    session.end();
    std.log.info("session {s} ended", .{opts.name});
    std.process.exit(0);
}

/// `<dir>/log/<name>.log`. A failure leaves the session with no log.
pub fn openLog(io: std.Io, dir: []const u8, name: []const u8) void {
    log.log_system.deinit();
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const log_dir = std.fmt.bufPrintSentinel(&buf, "{s}/log", .{dir}, 0) catch return;
    _ = std.c.mkdir(log_dir.ptr, 0o700);
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}.log", .{ log_dir, name }) catch return;
    log.log_system.init(io, path, std.Io.File.Permissions.fromMode(0o600)) catch {};
}

const Client = struct {
    /// The connection to the client. It is `greeted` when the client's
    /// `hello` came and was accepted.
    conn: FrameConn,
    /// It sent `attach`: it gets the pane's output.
    attached: bool = false,
    /// Its `attach` asked for `foreground` messages.
    wants_foreground: bool = false,
    /// Its `attach` asked for `tty_mode` messages.
    wants_tty: bool = false,
    /// Its output was dropped. It gets a snapshot when it can take data.
    behind: bool = false,
    /// A bell rang since its queue was last empty. A bell is dropped with
    /// output, so a client that falls behind gets it again after its
    /// snapshot.
    rang: bool = false,

    fn deinit(c: *Client, gpa: std.mem.Allocator) void {
        c.conn.deinit(gpa);
    }
};

pub const ExitStatus = struct {
    code: ?u8 = null,
    signal: ?u8 = null,

    /// From a `waitpid` status (POSIX layout, the same on Linux and macOS).
    pub fn fromWait(status: u32) ExitStatus {
        const sig: u8 = @intCast(status & 0x7f);
        if (sig == 0) return .{ .code = @intCast((status >> 8) & 0xff) };
        return .{ .signal = sig };
    }
};

const Source = union(enum) { signal, listen, pty, client: *Client };
const Reactor = conn_mod.Reactor(Source);

const Session = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    name: []const u8,
    listen_fd: i32,
    pty_fd: i32,
    shell_pid: lib_posix.pid_t,
    /// The shell's process group. It is `shell_pid` until a shell under
    /// login(1) takes the foreground (`isShellGroup`).
    shell_pgid: lib_posix.pid_t,
    /// The last group in front that `isShellGroup` found is not the shell's,
    /// so that a program in front costs no read of its parent at each output.
    other_pgid: lib_posix.pid_t = 0,
    pty_name: []const u8,
    pty_name_buf: [128]u8,
    epoch: u64,
    /// The last output bytes, and their count (design/003 §7).
    output: ring.Ring = .{},
    size: Resize,
    /// The terminal, and the events it gives (events.zig).
    watch: events.Watch,
    clients: std.ArrayList(*Client) = .empty,
    leader: ?*Client = null,
    /// For the frame that a client's handler decodes. Reset after each frame.
    arena: std.heap.ArenaAllocator,
    pty_in: std.ArrayList(u8) = .empty,
    has_output: bool = false,
    had_attached: bool = false,
    /// The shell's status, once reaped.
    reaped: ?ExitStatus = null,
    /// The pty gave EOF: all its output is read.
    pty_closed: bool = false,
    /// The exit went to the clients.
    announced: bool = false,
    /// A client took the exit status.
    taken: bool = false,
    /// The pty's foreground process group at the last read, when that read
    /// was, and a hash of the last `foreground` message sent.
    foreground_pgid: ?lib_posix.pid_t = null,
    foreground_read_at: i64 = 0,
    foreground_hash: u64 = 0,
    /// sudo led the group at the last read and ran no command yet. The group
    /// does not change when the command starts, so each output reads again:
    /// the command's name must go before its output, because a change of name
    /// clears the title that a program set.
    foreground_sudo_waits: bool = false,
    /// The shell's group at the last read of its program, and a hash of that
    /// program (`noteShellProgram`).
    shell_program_pgid: lib_posix.pid_t = 0,
    shell_program_hash: u64 = 0,
    /// The last tty mode sent (`ttyModeOf`), or null before the first read.
    tty_mode: ?m.TtyMode = null,
    etc_shells: ?[]const u8 = null,
    etc_shells_loaded: bool = false,
    etc_shells_buf: [4096]u8 = undefined,
    /// A client sent `end`.
    ending: bool = false,
    /// The waits that did not end, in the order they came.
    waits: std.ArrayList(Wait) = .empty,
    /// Output came since the last read of the text for a marker.
    wait_dirty: bool = false,
    wait_scanned_at: i64 = 0,
    /// The last submission (`queueUserInput`). A wait with no marker counts
    /// its quiet time from it too: the run that it starts can show only
    /// after the shell read it.
    submitted_at: i64 = 0,

    const pty_in_max = 256 * 1024;

    fn init(gpa: std.mem.Allocator, io: std.Io, opts: Options, listen_fd: i32, pty: pty_mod.PtyInfo) !Session {
        var epoch: u64 = undefined;
        io.random(std.mem.asBytes(&epoch));
        var s: Session = .{
            .gpa = gpa,
            .io = io,
            .name = opts.name,
            .listen_fd = listen_fd,
            .pty_fd = pty.master_fd,
            .shell_pid = pty.pid,
            .shell_pgid = pty.pid,
            .pty_name = "",
            .pty_name_buf = pty.name_buf,
            .epoch = epoch,
            .size = opts.size,
            .arena = .init(gpa),
            .watch = .init(gpa, try ghostty_vt.Terminal.init(io, gpa, .{
                .cols = opts.size.cols,
                .rows = opts.size.rows,
                .max_scrollback_lines = opts.max_scrollback_lines,
                .max_scrollback_bytes = null,
            })),
        };
        s.pty_name = std.mem.sliceTo(&s.pty_name_buf, 0);
        return s;
    }

    fn exited(s: *const Session) ?ExitStatus {
        if (!s.pty_closed) return null;
        return s.reaped;
    }

    fn run(s: *Session) !void {
        // `init` copied the struct: the name slice must point into this copy.
        s.pty_name = std.mem.sliceTo(&s.pty_name_buf, 0);
        try signal.openSignalPipe();
        signal.installWakeHandler(@backingInt(lib_posix.SIG.TERM));
        signal.installWakeHandler(@backingInt(lib_posix.SIG.CHLD));
        var stream = s.watch.term.vtStream();
        defer stream.deinit();
        s.watch.install(&stream.handler);
        var reactor: Reactor = .{};
        defer reactor.deinit(s.gpa);
        defer s.arena.deinit();
        std.log.info("session {s} started pid={d} shell={d} pty={s}", .{ s.name, std.c.getpid(), s.shell_pid, s.pty_name });

        while (!s.taken and !s.ending) {
            s.updateFocus();
            reactor.clear();
            try reactor.add(s.gpa, signal.sig_pipe[0], lib_posix.POLL.IN, .signal);
            try reactor.add(s.gpa, s.listen_fd, lib_posix.POLL.IN, .listen);
            var pty_events: i16 = 0;
            if (!s.pty_closed) {
                pty_events = lib_posix.POLL.IN;
                if (s.pty_in.items.len > 0) pty_events |= lib_posix.POLL.OUT;
            }
            try reactor.add(s.gpa, if (s.pty_closed) -1 else s.pty_fd, pty_events, .pty);
            for (s.clients.items) |c| try reactor.add(s.gpa, c.conn.fd, c.conn.events(c.behind), .{ .client = c });

            try reactor.poll(s.pollTimeout());

            // Held events whose window ended, and a foreground that changed
            // while the pty was quiet. Output that waits in the pty came
            // before the change: a run of a group that took the front starts
            // after `readPty` parses it.
            s.watch.flush(s.nowMs());
            if (s.watch.watchesForeground(s.nowMs())) {
                s.readForeground();
                s.settleForeground();
            }
            s.checkForeground(null);
            s.checkTty(null);
            s.sendEvents();
            s.checkWaits(false);

            for (reactor.fds.items, reactor.sources.items) |pfd, source| switch (source) {
                .signal => if (pfd.revents & lib_posix.POLL.IN != 0) {
                    signal.drainSignalPipe() catch {
                        std.log.info("session {s}: SIGTERM", .{s.name});
                        return;
                    };
                    s.reap();
                    s.announceExit();
                },
                .listen => if (pfd.revents & lib_posix.POLL.IN != 0) s.accept(),
                .pty => {
                    if (pfd.revents & (lib_posix.POLL.IN | lib_posix.POLL.HUP | lib_posix.POLL.ERR) != 0) s.readPty(&stream);
                    if (pfd.revents & lib_posix.POLL.OUT != 0) s.writePty();
                },
                .client => |c| {
                    if (c.conn.dead) continue;
                    if (pfd.revents & lib_posix.POLL.IN != 0) {
                        if (!c.attached) s.readOthersFirst(c);
                        if (!c.conn.dead) if (c.conn.read(s.gpa, &s.arena, .{ s, c }, handleFrame)) |_| s.dropClient(c);
                    }
                    if (!c.conn.dead and pfd.revents & lib_posix.POLL.OUT != 0) s.writeClient(c);
                    if (!c.conn.dead and conn_mod.hungUp(pfd.revents)) s.dropClient(c);
                },
            };
            s.sweep();
        }
    }

    /// Ends the shell's process group if it still runs, as v1 does: SIGHUP
    /// (shells ignore SIGTERM), then SIGKILL after a grace time.
    ///
    /// The pty closes before the wait. The loop no longer reads it, and a
    /// process that exits drains its terminal first: with output that nobody
    /// reads, the shell stayed in its exit and this wait never returned. The
    /// session then stayed as a process with no socket.
    fn end(s: *Session) void {
        for (s.clients.items) |c| {
            c.deinit(s.gpa);
            s.gpa.destroy(c);
        }
        s.clients.clearRetainingCapacity();
        if (s.reaped != null) return;
        lib_posix.kill(-s.shell_pid, lib_posix.SIG.HUP) catch {};
        std.Io.sleep(s.io, .fromMilliseconds(500), .real) catch {};
        lib_posix.kill(-s.shell_pid, lib_posix.SIG.KILL) catch {};
        if (!s.pty_closed) {
            lib_posix.close(s.pty_fd);
            s.pty_closed = true;
        }
        _ = lib_posix.waitpid(s.shell_pid, 0);
    }

    fn reap(s: *Session) void {
        if (s.reaped != null) return;
        const res = lib_posix.waitpid(s.shell_pid, std.c.W.NOHANG);
        if (res.pid != s.shell_pid) return;
        s.reaped = ExitStatus.fromWait(res.status);
        std.log.info("session {s}: shell exited code={?d} signal={?d}", .{ s.name, s.reaped.?.code, s.reaped.?.signal });
    }

    /// Sends the exit to every client once both the shell is reaped and its
    /// output is all read, so the exit comes after the last output.
    fn announceExit(s: *Session) void {
        if (s.announced) return;
        const status = s.exited() orelse return;
        s.announced = true;
        s.watch.shellExited(s.nowMs());
        s.sendEvents();
        for (s.clients.items) |c| {
            if (c.conn.greeted) s.sendExit(c, status);
        }
    }

    fn sendExit(s: *Session, c: *Client, status: ExitStatus) void {
        s.sendPane(c, m.Exit, .{ .code = status.code, .signal = status.signal });
    }

    fn accept(s: *Session) void {
        const fd = lib_posix.accept(s.listen_fd, null, null, lib_posix.SOCK.NONBLOCK | lib_posix.SOCK.CLOEXEC) catch return;
        if (!runtime.allowPeer(runtime.peerUid(fd), std.c.getuid())) {
            std.log.warn("session {s}: refused a peer of another user", .{s.name});
            lib_posix.close(fd);
            return;
        }
        if (s.clients.items.len >= max_clients) {
            std.log.warn("session {s}: {d} clients, a new one closed", .{ s.name, max_clients });
            lib_posix.close(fd);
            return;
        }
        const c = s.gpa.create(Client) catch {
            lib_posix.close(fd);
            return;
        };
        c.* = .{ .conn = .{ .fd = fd, .max_frame = client_frame_max } };
        s.clients.append(s.gpa, c) catch {
            s.gpa.destroy(c);
            lib_posix.close(fd);
            return;
        };
        s.sendControl(c, s.hello());
    }

    fn hello(s: *const Session) m.Hello {
        return .{
            .level = m.level,
            .min_level = m.min_level,
            .build = build_options.version,
            .build_key = build_options.key,
            .session_key = build_options.session_key,
            .role = .session,
            .epoch = s.epoch,
            .caps = &.{ m.tty_read_cap, m.notification_cap },
        };
    }

    fn readPty(s: *Session, stream: anytype) void {
        var buf: [4096]u8 = undefined;
        const n = lib_posix.read(s.pty_fd, &buf) catch |err| switch (err) {
            error.WouldBlock => return,
            // Linux gives EIO once the slave side is closed.
            else => 0,
        };
        if (n == 0) {
            s.pty_closed = true;
            lib_posix.close(s.pty_fd);
            // SIGCHLD can come before or after the EOF. The exit goes out
            // when both are in.
            s.reap();
            s.announceExit();
            return;
        }
        const data = buf[0..n];
        s.has_output = true;
        s.wait_dirty = true;
        // With no leader, no terminal of a client answers the queries: the
        // session's terminal answers them (`Watch.answers_all`).
        s.watch.answers_all = s.leader == null;

        // A foreground change goes before the output: a report that the
        // shell is back lands before the shell's prompt (zmx 0010). A run
        // of a group that took the front starts after the output
        // (`Watch.startMovedRun`).
        s.readForeground();
        s.checkForeground(null);
        s.checkTty(null);
        s.sendEvents();
        // Each event goes between the output before the sequence that gave
        // it and the output after: a client that reads its screen at an end
        // mark has the command's last line. The terminal parses up to the
        // end of each sequence (BEL or ST), and the output is cut only where
        // an event came.
        const now = s.nowMs();
        var sent: usize = 0;
        var at: usize = 0;
        while (at < data.len) {
            const stop = sequenceEnd(data, at);
            s.watch.feed(stream, data[at..stop], now);
            at = stop;
            if (s.watch.reply.items.len > 0) {
                s.queueInput(s.watch.reply.items);
                s.watch.reply.clearRetainingCapacity();
            }
            if (s.watch.ready.items.len == 0) continue;
            s.sendOutput(data[sent..at]);
            sent = at;
            s.sendEvents();
        }
        s.sendOutput(data[sent..]);
        s.settleForeground();
        s.sendEvents();
    }

    /// Queues pane output for every client that shows the pane, as the pty
    /// gave it.
    fn sendOutput(s: *Session, data: []const u8) void {
        if (data.len == 0) return;
        s.output.append(s.gpa, data);
        for (s.clients.items) |c| {
            if (!c.attached or c.behind or c.conn.dead) continue;
            c.conn.out.push(s.gpa, m.pane_channel, .bytes, data, 0, .output) catch {
                s.dropClient(c);
                continue;
            };
            if (c.conn.out.output_tail > client_cap) {
                c.conn.out.dropOutput(s.gpa);
                c.behind = true;
                std.log.info("session {s}: client fd={d} fell behind, output dropped", .{ s.name, c.conn.fd });
            }
        }
    }

    fn writePty(s: *Session) void {
        while (s.pty_in.items.len > 0) {
            const n = lib_posix.write(s.pty_fd, s.pty_in.items) catch |err| {
                if (err != error.WouldBlock) s.pty_in.clearRetainingCapacity();
                return;
            };
            if (n == 0) return;
            s.pty_in.replaceRangeAssumeCapacity(0, n, &.{});
        }
    }

    fn queueInput(s: *Session, data: []const u8) void {
        if (s.pty_closed or data.len == 0) return;
        // Drop new input, not old, so that no sequence is torn (v1's rule).
        if (s.pty_in.items.len + data.len > pty_in_max) {
            std.log.warn("session {s}: input dropped, shell not reading", .{s.name});
            return;
        }
        s.pty_in.appendSlice(s.gpa, data) catch {};
    }

    fn hasAttached(s: *const Session) bool {
        for (s.clients.items) |c| if (c.attached and !c.conn.dead) return true;
        return false;
    }

    /// A program that asked for focus reports (DECSET 1004) gets focus-out
    /// when the last client that shows the pane leaves, and focus-in when one
    /// comes back, as v1 does.
    fn updateFocus(s: *Session) void {
        const now = s.hasAttached();
        if (now != s.had_attached and s.watch.term.modes.get(.focus_event))
            s.queueInput(if (now) "\x1b[I" else "\x1b[O");
        s.had_attached = now;
    }

    fn handleFrame(s: *Session, c: *Client, f: frame.Frame, arena: std.mem.Allocator) void {
        if (!c.conn.greeted) {
            // The first frame must be the peer's hello.
            if (f.channel != frame.control_channel) return s.dropClient(c);
            const msg = m.decodeControl(arena, f.body) catch return s.dropClient(c);
            const theirs = switch (msg) {
                .hello => |h| h,
                else => return s.dropClient(c),
            };
            switch (m.negotiate(s.hello(), theirs)) {
                .refuse => |r| {
                    std.log.info("session {s}: refused a client at level {d}: {s}", .{ s.name, theirs.level, r.reason });
                    s.sendControl(c, r);
                    c.conn.closing = true;
                },
                .speak => {
                    c.conn.greeted = true;
                    s.sendPane(c, m.State, s.state());
                    s.sendCurrent(c);
                    if (s.exited()) |status| s.sendExit(c, status);
                },
            }
            return;
        }

        if (f.channel == frame.control_channel) {
            // The session has no methods. A request gets an error reply, so
            // that a peer of a later level does not wait for ever.
            const msg = m.decodeControl(arena, f.body) catch return s.dropClient(c);
            if (msg == .request) s.sendControl(c, m.Response{ .re = msg.request.id, .err = .{
                .code = @tagName(m.ErrorCode.unknown_method),
                .message = "A session has no methods.",
            } });
            return;
        }
        if (f.channel != m.pane_channel) return;
        switch (f.kind) {
            .bytes => s.handleInput(c, f.body),
            .msg => {
                const msg = msgpack.decodeSlice(m.PaneMessage, arena, f.body) catch return s.dropClient(c);
                s.handlePane(c, arena, msg) catch return s.dropClient(c);
            },
            _ => {},
        }
    }

    fn handlePane(s: *Session, c: *Client, arena: std.mem.Allocator, msg: m.PaneMessage) !void {
        if (std.mem.eql(u8, msg.t, m.Attach.name)) {
            const a = try m.decodePane(m.Attach, arena, msg);
            const size = paneSize(a.cols, a.rows, a.xpixel, a.ypixel) orelse return;
            s.attach(c, size, resumeOf(a));
            if (a.foreground and !c.wants_foreground) {
                c.wants_foreground = true;
                s.checkForeground(c);
            }
            if (a.tty and !c.wants_tty) {
                c.wants_tty = true;
                s.checkTty(c);
            }
        } else if (std.mem.eql(u8, msg.t, m.Resize.name)) {
            // Only a client that shows the pane has a size that counts.
            if (!c.attached) return;
            const r = try m.decodePane(m.Resize, arena, msg);
            const size = paneSize(r.cols, r.rows, r.xpixel, r.ypixel) orelse return;
            if (s.leader == null) s.setLeader(c);
            if (s.leader == c) s.resize(size);
        } else if (std.mem.eql(u8, msg.t, m.Claim.name)) {
            if (c.attached and s.leader != c) s.setLeader(c);
        } else if (std.mem.eql(u8, msg.t, m.End.name)) {
            std.log.info("session {s}: end", .{s.name});
            s.ending = true;
        } else if (std.mem.eql(u8, msg.t, m.Refresh.name)) {
            s.refresh(c);
        } else if (std.mem.eql(u8, msg.t, m.Seen.name)) {
            s.watch.seen();
            s.sendEvents();
        } else if (std.mem.eql(u8, msg.t, m.Key.name)) {
            const k = try m.decodePane(m.Key, arena, msg);
            const parsed = chord.parse(k.chord) orelse return;
            var buf: [128]u8 = undefined;
            var w: std.Io.Writer = .fixed(&buf);
            chord.encode(&w, parsed, &s.watch.term, chord.optionAsAlt(k.option_as_alt)) catch return;
            s.queueUserInput(w.buffered());
        } else if (std.mem.eql(u8, msg.t, m.HistoryRead.name)) {
            const r = try m.decodePane(m.HistoryRead, arena, msg);
            const text = terminal.plainText(arena, &s.watch.term, r.scrollback, history_max) catch
                terminal.PlainText{ .text = "", .truncated = false };
            s.sendPane(c, m.History, .{ .text = .{ .bytes = text.text }, .truncated = text.truncated });
        } else if (std.mem.eql(u8, msg.t, m.Wait.name)) {
            const w = try m.decodePane(m.Wait, arena, msg);
            const text = if (w.text) |t| try s.gpa.dupe(u8, t) else null;
            errdefer if (text) |t| s.gpa.free(t);
            try s.waits.append(s.gpa, .{
                .client = c,
                .tag = w.tag,
                .text = text,
                .deadline = s.nowMs() + w.timeout_ms,
            });
            // A marker that is already in the text ends the wait now.
            s.checkWaits(true);
        } else if (std.mem.eql(u8, msg.t, m.WaitCancel.name)) {
            const w = try m.decodePane(m.WaitCancel, arena, msg);
            for (s.waits.items, 0..) |pending, i| if (pending.client == c and pending.tag == w.tag) {
                _ = s.waits.orderedRemove(i);
                if (pending.text) |t| s.gpa.free(t);
                break;
            };
        } else if (std.mem.eql(u8, msg.t, m.InspectRead.name)) {
            s.sendPane(c, m.Inspect, .{ .terminal = s.terminalState(arena) });
        } else if (std.mem.eql(u8, msg.t, m.TtyRead.name)) {
            s.sendPane(c, m.TtyMode, s.readTtyMode());
        } else if (std.mem.eql(u8, msg.t, m.Take.name)) {
            if (s.exited() != null) {
                std.log.info("session {s}: exit status taken", .{s.name});
                s.taken = true;
            }
        }
        // A message of a later level: ignored.
    }

    /// Input from the leader goes to the pty. Input from another client that
    /// shows the pane makes it the leader when it is a keystroke, and is
    /// dropped when it is a terminal's reply (v1's rule). A client that does
    /// not show the pane (a script) sends input with no effect on leadership.
    /// Before the input of `c`, a client that does not show the pane (the
    /// server, which types `session.send` and `session.key`), reads what
    /// the other clients sent already. The server types only after the app
    /// wrote the input that it held for the pane, such as the start command
    /// of a new tab (`pane.surface`, issue 1542). That input is then in the
    /// app's socket, but one poll can show the server's socket ready and
    /// the app's socket not yet, and the loop reads the clients in a fixed
    /// order. So the input goes to the shell in the order in which the
    /// clients sent it.
    fn readOthersFirst(s: *Session, c: *Client) void {
        for (s.clients.items) |other| {
            if (other == c) continue;
            // A read takes at most 16 KiB: read again while more waits.
            var reads: usize = 0;
            while (reads < 64 and !other.conn.dead and readable(other.conn.fd)) : (reads += 1) {
                if (other.conn.read(s.gpa, &s.arena, .{ s, other }, handleFrame)) |_| s.dropClient(other);
            }
        }
    }

    /// The socket has bytes to read now.
    fn readable(fd: i32) bool {
        var fds = [_]lib_posix.pollfd{.{ .fd = fd, .events = lib_posix.POLL.IN, .revents = 0 }};
        const n = lib_posix.poll(&fds, 0) catch return false;
        return n > 0 and fds[0].revents & lib_posix.POLL.IN != 0;
    }

    fn handleInput(s: *Session, c: *Client, data: []const u8) void {
        if (!c.attached or s.leader == c) return s.queueUserInput(data);
        if (util.isUserInput(data)) {
            s.setLeader(c);
            s.queueUserInput(data);
        }
    }

    /// Input that a person or the CLI sent, not a reply of a terminal: a
    /// submission in it can start a run (`Watch.submitted`).
    fn queueUserInput(s: *Session, data: []const u8) void {
        if (!s.pty_closed and events.isSubmission(data)) {
            s.submitted_at = s.nowMs();
            // An exec that the timer did not see yet must not hide this
            // command from the foreground rule.
            s.readShellProgram();
            s.observeForeground();
            s.watch.submitted(s.submitted_at);
            s.sendEvents();
        }
        s.queueInput(data);
    }

    /// Whether `pgrp` is the shell's process group. login(1) starts the
    /// shell in a process group of its own, and is in front before that, so
    /// login counts as the shell. The first group in front whose leader is a
    /// child of login is the shell's: login has one child. The session reads
    /// the program that runs now, because a wrapper (`macterm _internal palette-exec`)
    /// can run login with exec. A read that fails is not kept, so that the
    /// next read tries again.
    fn isShellGroup(s: *Session, pgrp: lib_posix.pid_t) bool {
        if (pgrp == s.shell_pid or pgrp == s.shell_pgid) return true;
        if (s.shell_pgid != s.shell_pid or pgrp == s.other_pgid) return false;
        const parent = foreground.parentPid(pgrp) orelse return false;
        const login = parent == s.shell_pid and (foreground.runsLogin(s.shell_pid) orelse return false);
        if (!login) {
            s.other_pgid = pgrp;
            return false;
        }
        s.shell_pgid = pgrp;
        std.log.info("session {s}: the shell's group is {d}, under login pid={d}", .{ s.name, pgrp, s.shell_pid });
        return true;
    }

    /// The process that names the foreground group `pgrp`: its leader, but
    /// for login(1)'s own group, after the shell took a group of its own.
    /// zsh and bash move back into login's group before an `exec`, so the
    /// program that the shell starts with `exec` runs there, as login's only
    /// child. That child names the group, not login. With no only child
    /// (login before its shell, or at its end), login names it.
    fn programOf(s: *const Session, pgrp: lib_posix.pid_t) lib_posix.pid_t {
        if (pgrp != s.shell_pid or s.shell_pgid == s.shell_pid) return pgrp;
        const processes: foreground.LiveProcesses = .{};
        return processes.onlyChild(s.shell_pid) orelse pgrp;
    }

    /// The shell's group runs `comm`. Another program in the same group is
    /// an `exec` of the shell (`exec sh` from zsh, `isShellExec`): the watch
    /// must not wait for the old shell's marks (`Watch.shellReplaced`).
    ///
    /// The session reads the program at each submission
    /// (`readShellProgram`). It also reads it each `poll_interval_ms` while
    /// a client asks for the foreground (`checkForeground`). With no such
    /// client and no submission, an exec is seen at the next read, also
    /// after a detach. On Linux `comm` is the name only, so an exec of a
    /// shell with the same name is not seen.
    fn noteShellProgram(s: *Session, pgrp: lib_posix.pid_t, comm: []const u8) void {
        const hash = std.hash.Wyhash.hash(0, comm);
        const replaced = isShellExec(s.shell_program_pgid, s.shell_program_hash, pgrp, hash);
        s.shell_program_pgid = pgrp;
        s.shell_program_hash = hash;
        if (!replaced) return;
        std.log.info("session {s}: the shell's group {d} runs {s} now", .{ s.name, pgrp, comm });
        s.watch.shellReplaced(s.nowMs());
    }

    /// Reads the program of the shell's group now, when the shell's group is
    /// in front (`noteShellProgram`).
    fn readShellProgram(s: *Session) void {
        if (!foreground.supported or s.pty_closed) return;
        var pgrp: lib_posix.pid_t = 0;
        if (cross.ioctl(s.pty_fd, cross.TIOCGPGRP, &pgrp) != 0 or pgrp <= 0) return;
        if (!s.isShellGroup(pgrp)) return;
        var comm_buf: [std.fs.max_path_bytes]u8 = undefined;
        var args_buf: [foreground.args_max]u8 = undefined;
        var scratch: [8192]u8 = undefined;
        const process = foreground.readProcess(s.gpa, pgrp, &comm_buf, &args_buf, &scratch, ' ') orelse return;
        s.noteShellProgram(pgrp, process.comm);
    }

    /// Reads the foreground at a submission (`readForeground`). A run that
    /// waits for output starts at once, also when output waits: the new
    /// submission arms the rule again, and must not take the run of the
    /// last one.
    fn observeForeground(s: *Session) void {
        s.readForeground();
        s.watch.startMovedRun();
    }

    /// Starts a run that a read of the foreground left (`Watch.startMovedRun`)
    /// when no output waits in the pty. Output that waits was written before
    /// the read, and a mark in it must come first: `readPty` calls this again
    /// after it parses each chunk.
    fn settleForeground(s: *Session) void {
        if (!s.ptyHasOutput()) s.watch.startMovedRun();
    }

    /// Output waits in the pty. The caller reads the foreground first, so
    /// that this check sees each byte written before the change.
    fn ptyHasOutput(s: *Session) bool {
        if (s.pty_closed) return false;
        var fds = [_]lib_posix.pollfd{.{ .fd = s.pty_fd, .events = lib_posix.POLL.IN, .revents = 0 }};
        const n = lib_posix.poll(&fds, 0) catch return false;
        return n > 0 and fds[0].revents & lib_posix.POLL.IN != 0;
    }

    /// Reads the foreground group and the line mode of the pty for the run
    /// status (`Watch.readForeground`), with no client. The session reads it
    /// at each output, at each submission, and on a timer only while
    /// `Watch.watchesForeground`, so an idle session does not wake. A run of
    /// a group that took the front waits for `settleForeground`.
    fn readForeground(s: *Session) void {
        if (s.pty_closed) return;
        var pgrp: lib_posix.pid_t = 0;
        if (cross.ioctl(s.pty_fd, cross.TIOCGPGRP, &pgrp) != 0 or pgrp <= 0) return;
        var t: cross.termios = undefined;
        const raw = cross.tcgetattr(s.pty_fd, &t) == 0 and !ttyModeOf(t.c_lflag).canonical;
        const next: events.Foreground = .{ .idle = s.isShellGroup(pgrp), .raw = raw, .pgrp = pgrp };
        if (std.meta.eql(next, s.watch.fg)) return;
        s.watch.readForeground(next, s.nowMs());
    }

    fn attach(s: *Session, c: *Client, size: Resize, want: ?Resume) void {
        // Output that queued before the attach is not this client's: a client
        // gets output only after its snapshot.
        const was_attached = c.attached;
        c.attached = true;
        if (!was_attached) s.announceClients();
        if (s.leader == null) s.setLeader(c);
        const leads = s.leader == c;
        // A client that does not lead hears it at its first attach, so that
        // it knows its state before any change of the leader.
        if (!was_attached and !leads) s.sendPane(c, m.Lead, .{ .leader = false });
        // The snapshot is laid out for the size the leader renders at.
        if (leads) s.resizeWatch(size);
        // A client that lost its link and has all of its output but the last
        // bytes gets those bytes, and nothing is drawn again.
        const resumed = if (!was_attached) if (want) |w| s.resumeOutput(c, w) else false else false;
        if (!resumed and s.has_output) _ = s.sendSnapshot(c, true);
        if (leads) {
            s.resize(size);
            // A repaint for incremental renderers: TIOCSWINSZ with the same
            // size sends no SIGWINCH, so send it (v1's reattach rule). Not
            // for a resume: the program has drawn what the client missed.
            if (!resumed and s.has_output and !s.pty_closed) {
                var pgrp: lib_posix.pid_t = 0;
                if (cross.ioctl(s.pty_fd, cross.TIOCGPGRP, &pgrp) == 0 and pgrp > 0) {
                    s.watch.expectRedraw();
                    lib_posix.kill(-pgrp, .WINCH) catch {};
                }
            }
        }
    }

    /// Answers a resume: `Resumed` and the bytes after the client's offset.
    /// False when the session cannot (another epoch, bytes that the ring
    /// lost): nothing was sent, and the client gets a snapshot.
    fn resumeOutput(s: *Session, c: *Client, want: Resume) bool {
        if (want.epoch != s.epoch) return false;
        const missing = s.output.since(want.offset) orelse return false;
        s.sendPane(c, m.Resumed, .{ .offset = want.offset });
        var rest = missing;
        while (rest.len > 0 and !c.conn.dead) {
            const n = @min(rest.len, snapshot_chunk);
            // Output, so a client that falls behind drops it as it drops any
            // output, and then gets a snapshot.
            c.conn.out.push(s.gpa, m.pane_channel, .bytes, rest[0..n], 0, .output) catch {
                s.dropClient(c);
                return true;
            };
            rest = rest[n..];
        }
        if (c.conn.out.output_tail > client_cap) {
            c.conn.out.dropOutput(s.gpa);
            c.behind = true;
        }
        return true;
    }

    /// `size` comes from `paneSize`: never 0.
    fn resize(s: *Session, size: Resize) void {
        s.size = size;
        if (!s.pty_closed) {
            var ws = size.winsize();
            _ = cross.ioctl(s.pty_fd, cross.TIOCSWINSZ, &ws);
        }
        s.resizeWatch(size);
    }

    fn resizeWatch(s: *Session, size: Resize) void {
        // The same size sends no SIGWINCH, so no redraw comes.
        const term = &s.watch.term;
        if (term.cols == size.cols and term.rows == size.rows) return;
        s.watch.resizing();
        resizeTerm(s.gpa, &s.watch.term, size) catch |err|
            std.log.warn("session {s}: resize failed: {s}", .{ s.name, @errorName(err) });
        s.watch.resized();
    }

    fn setLeader(s: *Session, c: *Client) void {
        if (s.leader) |old| if (old != c and !old.conn.dead) s.sendPane(old, m.Lead, .{ .leader = false });
        s.leader = c;
        s.sendPane(c, m.Lead, .{ .leader = true });
    }

    fn state(s: *const Session) m.State {
        return .{
            .pid = std.c.getpid(),
            .shell_pid = s.shell_pid,
            .pty = .{ .bytes = s.pty_name },
            .cols = s.size.cols,
            .rows = s.size.rows,
            .clients = s.attachedCount(),
        };
    }

    fn attachedCount(s: *const Session) u16 {
        var n: u16 = 0;
        for (s.clients.items) |c| {
            if (c.attached and !c.conn.dead) n +|= 1;
        }
        return n;
    }

    /// The count of attached clients changed: the connections that do not
    /// show the pane (the server's) get the new `state`.
    fn announceClients(s: *Session) void {
        const st = s.state();
        for (s.clients.items) |c| {
            if (c.conn.greeted and !c.attached and !c.conn.dead and !c.conn.closing) s.sendPane(c, m.State, st);
        }
    }

    /// False when the terminal state could not be read: nothing was sent.
    fn sendSnapshot(s: *Session, c: *Client, scrollback: bool) bool {
        const data = (if (scrollback) util.serializeTerminalState(s.gpa, &s.watch.term) else util.serializeScreenState(s.gpa, &s.watch.term)) orelse return false;
        defer s.gpa.free(data);
        s.sendPane(c, m.SnapshotStart, .{ .scrollback = scrollback, .offset = s.output.end() });
        var rest = data;
        while (rest.len > 0 and !c.conn.dead) {
            const n = @min(rest.len, snapshot_chunk);
            // Never dropped: a drop is followed by a snapshot of its own.
            c.conn.send(s.gpa, m.pane_channel, .bytes, rest[0..n]) catch {
                s.dropClient(c);
                return true;
            };
            rest = rest[n..];
        }
        s.sendPane(c, m.SnapshotEnd, .{});
        s.checkHardCap(c);
        return true;
    }

    /// A client asks for the screen again (`m.Refresh`). A client that is
    /// behind gets its snapshot when it catches up.
    fn refresh(s: *Session, c: *Client) void {
        if (!c.attached or c.behind) return;
        c.conn.out.dropOutput(s.gpa);
        // Events went with the dropped output.
        defer s.sendCurrent(c);
        if (s.has_output and s.sendSnapshot(c, false)) return;
        // With no output, or no memory for the snapshot: an empty one, so
        // that a relay that waits for one stops waiting.
        s.sendPane(c, m.SnapshotStart, .{ .scrollback = false, .offset = s.output.end() });
        s.sendPane(c, m.SnapshotEnd, .{});
    }

    fn writeClient(s: *Session, c: *Client) void {
        c.conn.flush(s.gpa) catch return s.dropClient(c);
        if (c.conn.out.bytes > 0) return;
        if (c.conn.closing) return s.dropClient(c);
        // The client takes data again: it gets the screen as it is now.
        if (c.behind) {
            c.behind = false;
            std.log.info("session {s}: client fd={d} caught up, snapshot sent", .{ s.name, c.conn.fd });
            // A drop can take a `lead` that waited: say it again.
            s.sendPane(c, m.Lead, .{ .leader = s.leader == c });
            _ = s.sendSnapshot(c, false);
            // Events went with the dropped output.
            s.sendCurrent(c);
            if (c.rang) s.sendPane(c, m.Bell, .{});
        }
        c.rang = false;
    }

    fn dropClient(s: *Session, c: *Client) void {
        if (c.conn.dead) return;
        c.conn.dead = true;
        if (c.attached) s.announceClients();
        if (s.leader != c) return;
        s.leader = null;
        // The client that attached first of those left leads next. It sends
        // its size when it reads `lead`.
        for (s.clients.items) |next| {
            if (next.attached and !next.conn.dead) return s.setLeader(next);
        }
    }

    fn sweep(s: *Session) void {
        var w: usize = 0;
        while (w < s.waits.items.len) {
            if (s.waits.items[w].client.conn.dead) s.endWait(w, .timeout, null) else w += 1;
        }
        var i: usize = 0;
        while (i < s.clients.items.len) {
            const c = s.clients.items[i];
            if (c.conn.dead) {
                c.deinit(s.gpa);
                s.gpa.destroy(c);
                _ = s.clients.orderedRemove(i);
            } else i += 1;
        }
    }

    fn sendControl(s: *Session, c: *Client, value: anytype) void {
        c.conn.sendControl(s.gpa, value) catch return s.dropClient(c);
        s.checkHardCap(c);
    }

    fn sendPane(s: *Session, c: *Client, comptime M: type, value: M) void {
        c.conn.sendPane(s.gpa, M, value) catch return s.dropClient(c);
        s.checkHardCap(c);
    }

    fn nowMs(s: *const Session) i64 {
        return std.Io.Timestamp.now(s.io, .awake).toMilliseconds();
    }

    fn pollTimeout(s: *const Session) i32 {
        const now = s.nowMs();
        var deadline = s.watch.deadline();
        if (s.waitDeadline()) |d| deadline = @min(deadline orelse d, d);
        return pollTimeoutFor((foreground.supported and s.hasForegroundClient()) or s.hasTtyClient() or s.watch.watchesForeground(now), deadline, now);
    }

    /// When a wait must be checked again: its timeout, the end of the quiet
    /// time, or the next read of the text.
    fn waitDeadline(s: *const Session) ?i64 {
        var next: ?i64 = null;
        for (s.waits.items) |w| {
            next = @min(next orelse w.deadline, w.deadline);
            const again = if (w.text != null)
                (if (s.wait_dirty) s.wait_scanned_at + wait_scan_ms else null)
            else if (s.watch.status.state != .running)
                s.quietFrom() + m.wait_quiet_ms
            else
                null;
            if (again) |d| next = @min(next orelse d, d);
        }
        return next;
    }

    /// Ends each wait whose condition holds. A marker is looked for in the
    /// text when output came, at most each `wait_scan_ms`, or at once with
    /// `now_scan` (a new wait).
    fn checkWaits(s: *Session, now_scan: bool) void {
        if (s.waits.items.len == 0) return;
        const now = s.nowMs();
        var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena_state.deinit();
        var text: ?terminal.PlainText = null;
        const has_marker = for (s.waits.items) |w| {
            if (w.text != null) break true;
        } else false;
        const gone = s.exited() != null;
        // The last output before the exit is read before the exit ends a wait.
        const due = now_scan or (s.wait_dirty and (gone or now >= s.wait_scanned_at + wait_scan_ms));
        if (has_marker and due) {
            s.wait_dirty = false;
            s.wait_scanned_at = now;
            text = terminal.plainText(arena_state.allocator(), &s.watch.term, true, std.math.maxInt(usize)) catch null;
        }
        const quiet = s.watch.status.state != .running and now - s.quietFrom() >= m.wait_quiet_ms;
        var i: usize = 0;
        while (i < s.waits.items.len) {
            const w = s.waits.items[i];
            if (w.text) |marker| if (text) |t| if (markedLine(t.text, marker)) |line| {
                s.endWait(i, .matched, line);
                continue;
            };
            if (gone) {
                s.endWait(i, .exited, null);
            } else if (w.text == null and quiet) {
                s.endWait(i, .done, null);
            } else if (now >= w.deadline) {
                s.endWait(i, .timeout, null);
            } else i += 1;
        }
    }

    /// The last output or submission.
    fn quietFrom(s: *const Session) i64 {
        return @max(s.watch.quiet_from, s.submitted_at);
    }

    /// Answers the wait at `i` and removes it. A client that is gone gets
    /// nothing.
    fn endWait(s: *Session, i: usize, end_: m.WaitEnd, line: ?[]const u8) void {
        const w = s.waits.orderedRemove(i);
        defer if (w.text) |t| s.gpa.free(t);
        if (w.client.conn.dead) return;
        s.sendPane(w.client, m.Waited, .{ .tag = w.tag, .end = end_, .line = if (line) |l| .{ .bytes = l } else null });
    }

    /// A live client asked for `foreground` messages. With none, the
    /// session reads no foreground and an idle session never wakes.
    fn hasForegroundClient(s: *const Session) bool {
        for (s.clients.items) |c| if (c.wants_foreground and !c.conn.dead) return true;
        return false;
    }

    /// The pty's line modes now, for `tty_read`. A pty that cannot be read
    /// reads as a password read: the server then refuses the input.
    fn readTtyMode(s: *const Session) m.TtyMode {
        const password: m.TtyMode = .{ .canonical = true, .echo = false };
        if (s.pty_closed) return password;
        var t: cross.termios = undefined;
        if (cross.tcgetattr(s.pty_fd, &t) != 0) return password;
        return ttyModeOf(t.c_lflag);
    }

    /// A live client asked for `tty_mode` messages.
    fn hasTtyClient(s: *const Session) bool {
        for (s.clients.items) |c| if (c.wants_tty and !c.conn.dead) return true;
        return false;
    }

    /// Reads the pty's line modes and sends `tty_mode` to the clients that
    /// asked for it when they changed. A program that reads a password puts
    /// the tty in canonical mode with echo off, and the GUI cannot read this
    /// tty when the session is on another machine. With `new_client`, that
    /// client alone gets the current mode. Nothing is read with no such
    /// client. The message carries two flags, never any input.
    fn checkTty(s: *Session, new_client: ?*Client) void {
        if (s.pty_closed or !s.hasTtyClient()) return;
        var t: cross.termios = undefined;
        if (cross.tcgetattr(s.pty_fd, &t) != 0) return;
        const now = ttyModeOf(t.c_lflag);
        if (s.tty_mode) |last| if (last.canonical == now.canonical and last.echo == now.echo) {
            if (new_client) |c| s.sendPane(c, m.TtyMode, now);
            return;
        };
        s.tty_mode = now;
        var out: std.Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        m.encodePane(&out.writer, m.TtyMode, now) catch return;
        for (s.clients.items) |c| {
            if (!c.wants_tty or c.conn.dead or c.behind) continue;
            c.conn.out.push(s.gpa, m.pane_channel, .msg, out.written(), 0, .output) catch {
                s.dropClient(c);
                continue;
            };
            s.checkHardCap(c);
        }
    }

    /// What `session.inspect` answers.
    fn terminalState(s: *Session, arena: std.mem.Allocator) m.TerminalState {
        const term = &s.watch.term;
        const bar = term.screens.active.pages.scrollbar();
        var out: m.TerminalState = .{
            .cols = term.cols,
            .rows = term.rows,
            .scrollback_total = bar.total,
            .scrollback_offset = bar.offset,
            .scrollback_len = bar.len,
            .alt_screen = term.screens.active_key == .alternate,
            .exited = s.exited() != null,
        };
        if (s.pty_closed) return out;
        var pgrp: lib_posix.pid_t = 0;
        if (cross.ioctl(s.pty_fd, cross.TIOCGPGRP, &pgrp) != 0 or pgrp <= 0) return out;
        out.foreground_pid = pgrp;
        out.busy = !s.isShellGroup(pgrp);
        if (!foreground.supported) return out;
        out.foreground_argv = s.argumentsOf(arena, pgrp);
        if (out.busy == true) {
            out.foreground_forked = job.forked(pgrp);
            if (s.watch.command) |command| {
                if (command.len <= command_max) {
                    if (arena.dupe(u8, command)) |copy| out.command = .{ .bytes = copy } else |_| {}
                }
            }
            out.job = s.jobOf(arena, pgrp);
            if (std.c.getenv("HOME")) |home| out.home = .{ .bytes = std.mem.span(home) };
        }
        return out;
    }

    /// The longest command line that `session.inspect` gives.
    const command_max = 4096;

    /// The arguments of `pid`, null when the session cannot read them.
    fn argumentsOf(s: *Session, arena: std.mem.Allocator, pid: lib_posix.pid_t) ?[]const msgpack.Bin {
        var comm_buf: [std.fs.max_path_bytes]u8 = undefined;
        var args_buf: [foreground.args_max]u8 = undefined;
        var scratch: [8192]u8 = undefined;
        const process = foreground.readProcess(s.gpa, pid, &comm_buf, &args_buf, &scratch, 0) orelse return null;
        if (process.args.len == 0) return null;
        var argv: std.ArrayList(msgpack.Bin) = .empty;
        var words = std.mem.splitScalar(u8, process.args, 0);
        while (words.next()) |word| {
            const copy = arena.dupe(u8, word) catch return null;
            argv.append(arena, .{ .bytes = copy }) catch return null;
        }
        return argv.items;
    }

    /// The processes of the job of `pgrp`, null when one of them does not read.
    fn jobOf(s: *Session, arena: std.mem.Allocator, pgrp: lib_posix.pid_t) ?[]const m.JobProcess {
        var found: [job.processes_max]i32 = undefined;
        const pids = job.pids(pgrp, &found) orelse return null;
        const processes = arena.alloc(m.JobProcess, pids.len) catch return null;
        for (pids, processes) |pid, *process| {
            const argv = s.argumentsOf(arena, pid) orelse return null;
            process.* = .{ .argv = argv, .on_terminal = job.onTerminal(pid) };
        }
        return processes;
    }

    /// Reads the pty's foreground process group and, when it changed, sends
    /// `foreground` to every client that asked for it. One ioctl when nothing
    /// changed. With no such client, nothing is read: a client that asks
    /// reads it then.
    ///
    /// The leader is also read again once in `poll_interval_ms` with no
    /// change of group: the group changes before its child `exec`s the
    /// program, and a leader can `exec` in place (`exec zsh`). A message that
    /// differs from the last one goes to every client. A sudo with no command
    /// yet is read each time (`foreground_sudo_waits`).
    ///
    /// With `new_client`, the process is read at once, and that client alone
    /// gets it when nothing changed. No message is kept to send later, so a
    /// client never gets a name that went stale.
    fn checkForeground(s: *Session, new_client: ?*Client) void {
        if (!foreground.supported or s.pty_closed or !s.hasForegroundClient()) return;
        var pgrp: lib_posix.pid_t = 0;
        if (cross.ioctl(s.pty_fd, cross.TIOCGPGRP, &pgrp) != 0 or pgrp <= 0) return;
        const now = s.nowMs();
        const due = now - s.foreground_read_at >= foreground.poll_interval_ms;
        if (s.foreground_pgid == pgrp and new_client == null and !due and !s.foreground_sudo_waits) return;
        s.foreground_pgid = pgrp;
        s.foreground_read_at = now;
        if (!s.etc_shells_loaded) {
            s.etc_shells_loaded = true;
            s.etc_shells = foreground.readEtcShells(&s.etc_shells_buf);
        }
        // The group leader can be gone while the group lives on (the first
        // process of a pipeline exited). Then there is no name to send; the
        // next change sends again.
        var comm_buf: [std.fs.max_path_bytes]u8 = undefined;
        var args_buf: [foreground.args_max]u8 = undefined;
        var scratch: [8192]u8 = undefined;
        const program = s.programOf(pgrp);
        const process = foreground.readProcess(s.gpa, program, &comm_buf, &args_buf, &scratch, 0) orelse {
            std.log.info("session {s}: foreground pgid={d} has no readable leader", .{ s.name, pgrp });
            return;
        };
        const idle = s.isShellGroup(pgrp);
        // login's child is not the leader of login's group: the leader runs
        // login still, so no exec of the shell is seen there.
        if (idle and program == pgrp) s.noteShellProgram(pgrp, process.comm);
        var command: ?foreground.Process = null;
        var command_comm_buf: [std.fs.max_path_bytes]u8 = undefined;
        var command_args_buf: [foreground.args_max]u8 = undefined;
        s.foreground_sudo_waits = false;
        if (!idle) {
            const processes: foreground.LiveProcesses = .{};
            if (foreground.sudoCommand(pgrp, processes)) |pid| {
                command = foreground.readProcess(s.gpa, pid, &command_comm_buf, &command_args_buf, &scratch, 0);
            }
            s.foreground_sudo_waits = command == null and (processes.isSudo(pgrp) orelse false);
        }
        const shown = foreground.displayed(process, command, idle, s.etc_shells);
        const comm = shown.comm;
        // The report joins the arguments with spaces.
        std.mem.replaceScalar(u8, args_buf[0..process.args.len], 0, ' ');
        const args = shown.args;
        const msg: m.Foreground = .{
            .idle = idle,
            .shell = if (s.etc_shells) |shells| foreground.isListedShell(shells, process.comm) else null,
            .comm = .{ .bytes = comm },
            .args = .{ .bytes = args },
        };
        var hasher: std.hash.Wyhash = .init(0);
        std.hash.autoHashStrat(&hasher, msg, .Deep);
        const hash = hasher.final();
        if (hash != s.foreground_hash) {
            s.foreground_hash = hash;
            s.broadcastForeground(msg);
        } else if (new_client) |c| s.sendPane(c, m.Foreground, msg);
    }

    /// Sends the events that the terminal gave, in order, to every client.
    fn sendEvents(s: *Session) void {
        defer s.watch.clearReady();
        for (s.watch.ready.items) |e| s.broadcastEvent(e);
    }

    /// Every event but a mark can be dropped with the output of a client
    /// that falls behind: the client gets the current state again after its
    /// snapshot. A kept frame stops a drop of the output before it, and the
    /// heartbeat alone comes every `activity_ms`.
    fn broadcastEvent(s: *Session, e: events.Event) void {
        switch (e) {
            .title => |t| s.broadcastPane(m.Title, .{ .title = .{ .bytes = t } }, true),
            .cwd => |u| s.broadcastPane(m.Cwd, .{ .url = .{ .bytes = u } }, true),
            .mark => |mk| s.broadcastPane(m.Mark, .{
                .kind = mk.kind,
                .command = if (mk.command) |c| .{ .bytes = c } else null,
                .exit_code = mk.exit_code,
                .output_tail = if (mk.output_tail) |t| .{ .bytes = t } else null,
            }, false),
            .progress => |p| s.broadcastPane(m.Progress, p, true),
            .notification => |n| s.broadcastPane(m.DesktopNotification, .{
                .title = .{ .bytes = n.title },
                .body = .{ .bytes = n.body },
            }, false),
            .bell => {
                for (s.clients.items) |c| c.rang = true;
                s.broadcastPane(m.Bell, .{}, true);
            },
            .activity => s.broadcastPane(m.Activity, .{}, true),
            .status => |st| s.broadcastPane(m.Status, st, true),
            .attention => |a| s.broadcastPane(m.Attention, a, false),
            .program => |records| s.broadcastPane(m.ProgramStatus, .{ .records = records }, true),
        }
    }

    /// The current title, cwd, progress, status and program status, for a
    /// client that just greeted or lost its queue. The foreground goes only
    /// to a client that asked for it at its `attach`.
    fn sendCurrent(s: *Session, c: *Client) void {
        if (c.wants_foreground) s.checkForeground(c);
        if (c.wants_tty) s.checkTty(c);

        var list: std.ArrayList(events.Event) = .empty;
        defer list.deinit(s.gpa);
        defer for (list.items) |e| if (e == .program) events.freeProgram(s.gpa, e.program);
        s.watch.current(&list) catch return;
        for (list.items) |e| switch (e) {
            .title => |t| s.sendPane(c, m.Title, .{ .title = .{ .bytes = t } }),
            .cwd => |u| s.sendPane(c, m.Cwd, .{ .url = .{ .bytes = u } }),
            .progress => |p| s.sendPane(c, m.Progress, p),
            .status => |st| s.sendPane(c, m.Status, st),
            .attention => |a| s.sendPane(c, m.Attention, a),
            .program => |records| s.sendPane(c, m.ProgramStatus, .{ .records = records }),
            .mark => |mk| s.sendPane(c, m.Mark, .{ .kind = mk.kind }),
            else => {},
        };
    }

    /// Encodes `value` once and queues it for every client that greeted. A
    /// `droppable` message skips a client that is behind, as output does.
    fn broadcastPane(s: *Session, comptime M: type, value: M, droppable: bool) void {
        var out: std.Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        m.encodePane(&out.writer, M, value) catch return;
        for (s.clients.items) |c| {
            if (!c.conn.greeted or c.conn.dead or (droppable and c.behind)) continue;
            c.conn.out.push(s.gpa, m.pane_channel, .msg, out.written(), 0, if (droppable) .output else .message) catch {
                s.dropClient(c);
                continue;
            };
            s.checkHardCap(c);
        }
    }

    /// As `broadcastPane`, to the clients that asked for `foreground`.
    fn broadcastForeground(s: *Session, msg: m.Foreground) void {
        var out: std.Io.Writer.Allocating = .init(s.gpa);
        defer out.deinit();
        m.encodePane(&out.writer, m.Foreground, msg) catch return;
        for (s.clients.items) |c| {
            if (!c.wants_foreground or c.conn.dead or c.behind) continue;
            c.conn.out.push(s.gpa, m.pane_channel, .msg, out.written(), 0, .output) catch {
                s.dropClient(c);
                continue;
            };
            s.checkHardCap(c);
        }
    }

    fn checkHardCap(s: *Session, c: *Client) void {
        if (c.conn.out.bytes <= client_hard_cap) return;
        std.log.warn("session {s}: client fd={d} does not read, closed", .{ s.name, c.conn.fd });
        s.dropClient(c);
    }
};

/// The line modes of a pty from its `c_lflag`.
fn ttyModeOf(lflag: anytype) m.TtyMode {
    return .{
        .canonical = lflag & cross.ICANON != 0,
        .echo = lflag & cross.ECHO != 0,
    };
}

/// The index after the next string terminator (BEL, or ESC \) at or after
/// `from`, or the end of `data`.
fn sequenceEnd(data: []const u8, from: usize) usize {
    var i = from;
    while (std.mem.indexOfAnyPos(u8, data, i, "\x07\\")) |j| {
        if (data[j] == 0x07) return j + 1;
        if (j > 0 and data[j - 1] == 0x1b) return j + 1;
        i = j + 1;
    }
    return data.len;
}

/// Until the next held event is due, and at most the foreground poll
/// interval while a client wants foreground reports: a program that takes
/// the pty and prints nothing is still reported (zmx 0010). With neither,
/// -1: the session sleeps until a fd is ready.
/// Whether a read of the shell's group shows an exec: the same group runs
/// another program. A new group (the shell under login(1), after login) is
/// no exec.
fn isShellExec(last_pgid: lib_posix.pid_t, last_hash: u64, pgrp: lib_posix.pid_t, hash: u64) bool {
    return pgrp == last_pgid and hash != last_hash;
}

fn pollTimeoutFor(foreground_client: bool, deadline: ?i64, now: i64) i32 {
    var timeout: i32 = if (foreground_client) foreground.poll_interval_ms else -1;
    if (deadline) |due| {
        const wait: i32 = @intCast(std.math.clamp(due - now, 0, std.math.maxInt(i32)));
        timeout = if (timeout < 0) wait else @min(timeout, wait);
    }
    return timeout;
}

/// The newest line of `text` that starts with `marker`, cut at
/// `m.wait_line_max` bytes (at the start of a UTF-8 character).
fn markedLine(text: []const u8, marker: []const u8) ?[]const u8 {
    var end = text.len;
    while (true) {
        const start = if (std.mem.lastIndexOfScalar(u8, text[0..end], '\n')) |nl| nl + 1 else 0;
        const line = text[start..end];
        if (std.mem.startsWith(u8, line, marker)) {
            if (line.len <= m.wait_line_max) return line;
            var cut: usize = m.wait_line_max;
            while (cut > 0 and line[cut] & 0xC0 == 0x80) cut -= 1;
            return line[0..cut];
        }
        if (start == 0) return null;
        end = start - 1;
    }
}

/// What an `Attach` asks to resume from.
const Resume = struct { epoch: u64, offset: u64 };

fn resumeOf(a: m.Attach) ?Resume {
    return .{ .epoch = a.resume_epoch orelse return null, .offset = a.resume_offset orelse return null };
}

/// A size from a client, cut to `max_cells`. Null for a size of 0.
fn paneSize(cols: u16, rows: u16, xpixel: u16, ypixel: u16) ?Resize {
    if (cols == 0 or rows == 0) return null;
    return .{ .cols = @min(cols, max_cells), .rows = @min(rows, max_cells), .xpixel = xpixel, .ypixel = ypixel };
}

fn resizeTerm(gpa: std.mem.Allocator, term: *ghostty_vt.Terminal, size: Resize) !void {
    try terminal.resizeSessionTerminal(gpa, term, size.cols, size.rows);
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

test "a session name is one plain file name" {
    try testing.expect(validName("macterm-0b6c5e9a-1f2d-4c3b-9a8e-7d6f5e4c3b2a"));
    try testing.expect(validName("a.b_c"));
    try testing.expect(!validName(""));
    try testing.expect(!validName(".hidden"));
    try testing.expect(!validName("--cwd"));
    try testing.expect(!validName("a/b"));
    try testing.expect(!validName("a b"));
}

test "the exit status reads a code or a signal" {
    try testing.expectEqual(ExitStatus{ .code = 7 }, ExitStatus.fromWait(7 << 8));
    try testing.expectEqual(ExitStatus{ .code = 0 }, ExitStatus.fromWait(0));
    try testing.expectEqual(ExitStatus{ .signal = 9 }, ExitStatus.fromWait(9));
    try testing.expectEqual(ExitStatus{ .signal = 1 }, ExitStatus.fromWait(1 | 0x80));
}

test "the output is cut after each BEL and ST" {
    const data = "a\x1b]2;t\x07b\\c\x1b]7;u\x1b\\d";
    try testing.expectEqual(7, sequenceEnd(data, 0));
    try testing.expectEqual(17, sequenceEnd(data, 7));
    try testing.expectEqual(data.len, sequenceEnd(data, 17));
}

test "a wait finds the newest line that starts with the marker" {
    const text = "$ make; echo done-7f3a-$?\nbuild\ndone-7f3a-1\n$ make; echo done-7f3a-$?\ndone-7f3a-0\n$ ";
    try testing.expectEqualStrings("done-7f3a-0", markedLine(text, "done-7f3a").?);
    try testing.expectEqual(null, markedLine("$ echo done-7f3a\n$ ", "done-7f3a"));
    try testing.expectEqualStrings("first", markedLine("first\nsecond", "fir").?);
    try testing.expectEqual(null, markedLine("", "x"));
    // A long line keeps its start, cut before a UTF-8 character.
    var long: [m.wait_line_max + 10]u8 = undefined;
    @memset(&long, 'a');
    long[m.wait_line_max - 1] = 0xC3;
    long[m.wait_line_max] = 0xA9;
    const cut = markedLine(&long, "aaa").?;
    try testing.expectEqual(m.wait_line_max - 1, cut.len);
}

test "a pane size is cut to the limit, and 0 is ignored" {
    try testing.expectEqual(null, paneSize(0, 24, 0, 0));
    try testing.expectEqual(null, paneSize(80, 0, 0, 0));
    const big = paneSize(65535, 65535, 1, 2).?;
    try testing.expectEqual(max_cells, big.cols);
    try testing.expectEqual(max_cells, big.rows);
    try testing.expectEqual(80, paneSize(80, 24, 0, 0).?.cols);
}

test "an exec is another program in the same group of the shell" {
    // The first read records the program.
    try std.testing.expect(!isShellExec(0, 0, 10, 1));
    // The same program again.
    try std.testing.expect(!isShellExec(10, 1, 10, 1));
    // `exec sh` from zsh.
    try std.testing.expect(isShellExec(10, 1, 10, 2));
    // login(1) starts the shell in a new group.
    try std.testing.expect(!isShellExec(10, 1, 20, 2));
}

test "a session polls the foreground only for a client that wants it" {
    // Only clients that did not ask, and no held event: no timeout.
    try std.testing.expectEqual(@as(i32, -1), pollTimeoutFor(false, null, 1000));
    try std.testing.expectEqual(@as(i32, foreground.poll_interval_ms), pollTimeoutFor(true, null, 1000));
    // A held event is due first, or after the poll interval.
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutFor(false, 1016, 1000));
    try std.testing.expectEqual(@as(i32, 16), pollTimeoutFor(true, 1016, 1000));
    try std.testing.expectEqual(@as(i32, foreground.poll_interval_ms), pollTimeoutFor(true, 1000 + 10_000, 1000));
    try std.testing.expectEqual(@as(i32, 0), pollTimeoutFor(false, 900, 1000));
}
