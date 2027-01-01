//! The app actions (design/011, Decision): the methods that only the app can
//! do (windows, desktop widgets, palettes, the tutorial, layout files). The
//! server does not do them. It sends each one, as a request of its own, to
//! the connection that sent `app.serve`, and sends the app's response back
//! to the client that asked.
//!
//! The server also asks the app itself (`ask`): before it types into a
//! session or inspects one, it asks for the state of the pane's view
//! (`pane.surface`), which only the app has.

const std = @import("std");
const protocol = @import("protocol/protocol.zig");
const msgpack = protocol.msgpack;
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const registry = @import("registry.zig");
const runtime = @import("runtime.zig");
const Server = server.Server;
const Peer = peers.Peer;

/// How long the server waits for the app's answer. The CLI waits longer
/// (`client.replyTimeoutMs`), so it shows why it got none.
pub const answer_ms = 8_000;

/// How much longer than its own time a request can wait while the app
/// answers the requests before it (`State.due`). The CLI waits this long
/// too (`client.replyTimeoutMs`), so a client never gives up on a request
/// that the server still holds (issue 1554).
pub const queue_ms = 30_000;

/// The time that the app has for this request of action `M`: what the
/// method says for its arguments (a login on a host), else `answer_ms`.
pub fn answerMs(comptime M: type, args: M.Args) i64 {
    if (@hasDecl(M, "answerMs")) if (M.answerMs(args)) |ms| return ms;
    return answer_ms;
}

/// How long the server waits for the app's `pane.surface`. The input waits
/// for it, so it is short.
pub const ask_ms = 2_000;

/// The most actions that wait for the app at one time.
const max_pending = 256;

/// What the server does with the app's answer.
pub const Then = union(enum) {
    /// A client's action: the answer goes back to it.
    forward,
    /// `session.send` or `session.key` of the client, to the session `id`
    /// (`registry.release`).
    input: struct { id: []u8, input: registry.Input },
    /// `session.inspect` of the client, of this session (`registry.inspectNow`).
    inspect: []u8,

    fn deinit(t: Then, gpa: std.mem.Allocator) void {
        switch (t) {
            .forward => {},
            .input => |i| {
                gpa.free(i.id);
                i.input.deinit(gpa);
            },
            .inspect => |id| gpa.free(id),
        }
    }
};

/// An action that went to the app and waits for its answer.
const Pending = struct {
    /// The id of the server's request to the app.
    id: u64,
    /// The client that asked, and the id of its request.
    peer: u64,
    re: u64,
    /// When the server sent it, and how long the app may be silent after
    /// that (`State.due`).
    sent: i64,
    wait_ms: i64,
    then: Then = .forward,
};

pub const State = struct {
    /// The connection that sent `app.serve` last.
    app: ?u64 = null,
    /// The version that this app gave in `app.serve`, and its process
    /// (`app.info`).
    version: ?[]u8 = null,
    pid: ?i64 = null,
    next_id: u64 = 1,
    pending: std.ArrayList(Pending) = .empty,
    /// When the app answered last.
    heard: i64 = 0,

    pub fn deinit(st: *State, gpa: std.mem.Allocator) void {
        for (st.pending.items) |w| w.then.deinit(gpa);
        st.pending.deinit(gpa);
        if (st.version) |v| gpa.free(v);
    }

    /// The first deadline of an action that waits, or null.
    pub fn deadline(st: *const State) ?i64 {
        var next: ?i64 = null;
        for (st.pending.items) |w| next = @min(next orelse st.due(w), st.due(w));
        return next;
    }

    /// When a request fails because the app is silent: `wait_ms` after it
    /// was sent, or after the app's last answer when that is later. The app
    /// answers in order, so while it answers, a request that waits behind
    /// others is in the app's queue, and that wait is not silence (issue
    /// 1554: 300 `pane run` at once). A request waits at most `queue_ms`
    /// more than its own time, so the server answers before the CLI stops
    /// waiting.
    pub fn due(st: *const State, w: Pending) i64 {
        return @min(@max(w.sent, st.heard) + w.wait_ms, w.sent + w.wait_ms + queue_ms);
    }
};

const no_app_message = "The Macterm app is not running.";

/// `app.serve`: `p` is the app from now on. While the connection of the
/// app is open, another connection cannot take its place (`refused`): a
/// local client cannot take the actions away from a running app. The app
/// sends `app.serve` again until it works (`ModelConnection`).
pub fn serve(s: *Server, p: *Peer, re: u64, args: m.AppServe.Args) void {
    if (s.app.app) |old| if (old != p.id) {
        if (peers.findPeer(s, old) != null)
            return peers.replyError(s, p.id, re, .refused, "Another connection is the app.");
        failFor(s, old, "The Macterm app closed its connection.");
    };
    const version = if (args.version) |v|
        s.gpa.dupe(u8, v) catch return peers.replyError(s, p.id, re, .unavailable, "The server is out of memory.")
    else
        null;
    if (s.app.version) |old| s.gpa.free(old);
    s.app.app = p.id;
    s.app.version = version;
    s.app.pid = if (runtime.peerPid(p.conn.fd)) |pid| @as(i64, pid) else null;
    peers.reply(s, p.id, re, m.AppServe, .{});
}

/// `app.info`: the version and the process of the app that serves, or
/// `no_app` (`status` of the CLI).
pub fn info(s: *Server, p: *Peer, re: u64) void {
    const app = if (s.app.app) |id| peers.findPeer(s, id) else null;
    if (app == null) return replyNoApp(s, p.id, re);
    peers.reply(s, p.id, re, m.AppInfo, .{ .version = s.app.version, .pid = s.app.pid });
}

/// Sends the client's request `req` to the app. Its arguments go as they
/// came: the server decoded them once to refuse a bad request early. The app
/// has `wait_ms` to answer (`answerMs`).
pub fn forward(s: *Server, p: *Peer, req: m.Request, wait_ms: i64) void {
    const app = if (s.app.app) |id| peers.findPeer(s, id) else null;
    const target = app orelse {
        s.app.app = null;
        return replyNoApp(s, p.id, req.id);
    };
    if (s.app.pending.items.len >= max_pending)
        return peers.replyError(s, p.id, req.id, .busy, "The Macterm app has too many actions to answer.");
    const id = s.app.next_id;
    s.app.pending.append(s.gpa, .{ .id = id, .peer = p.id, .re = req.id, .sent = s.now(), .wait_ms = wait_ms }) catch
        return peers.replyError(s, p.id, req.id, .unavailable, "The server is out of memory.");
    s.app.next_id += 1;
    peers.sendControl(s, target, m.Request{ .id = id, .m = req.m, .a = req.a });
}

/// `ssh.askpass` (design/006 §4). The app gives the answer only to a process
/// under one of its ssh connections, so the server puts the pid of the
/// client's process, from its socket, in place of what the client sent. With
/// no pid, the app refuses. A peer that the server made itself (a roaming
/// link is one end of a socket pair) reads as the server's own pid, which
/// is never an askpass: it goes as no pid.
pub fn forwardAskpass(s: *Server, p: *Peer, re: u64, args: m.SshAskpass.Args) void {
    var asked = args;
    asked.pid = if (runtime.peerPid(p.conn.fd)) |pid| (if (pid == std.c.getpid()) null else @as(i64, pid)) else null;
    const bytes = msgpack.encodeAlloc(s.gpa, asked) catch
        return peers.replyError(s, p.id, re, .unavailable, "The server is out of memory.");
    defer s.gpa.free(bytes);
    forward(s, p, .{ .id = re, .m = m.SshAskpass.name, .a = .{ .bytes = bytes } }, answerMs(m.SshAskpass, asked));
}

/// The server asks the app before a request of the client `peer`: an app
/// serves, and the client is not the app. The app's own request does not
/// wait for the app, which waits for its reply.
pub fn asksFor(s: *Server, peer: u64) bool {
    const id = s.app.app orelse return false;
    return id != peer and peers.findPeer(s, id) != null;
}

/// What the server knows of the pane's view after it asked the app.
pub const Answer = union(enum) {
    /// The app's view of the pane.
    view: m.SurfaceState,
    /// No app serves now, or no pane of the app shows the session: the
    /// request goes on as with no app.
    none,
    /// The app serves but gave no view. Input fails with this error, so that
    /// a read-only pane never takes it (fail closed). An inspect has no view.
    failed: struct { code: m.ErrorCode, message: []const u8 },
};

/// Asks the app for the view of the pane that shows the session of `then`,
/// for the request `re` of the client `peer`. The server owns `then`.
pub fn ask(s: *Server, peer: u64, re: u64, then: Then) void {
    const id = switch (then) {
        .forward => unreachable,
        .input => |i| i.id,
        .inspect => |sid| sid,
    };
    const target = (if (s.app.app) |a| peers.findPeer(s, a) else null) orelse return proceed(s, peer, re, then, .none);
    if (s.app.pending.items.len >= max_pending)
        return proceed(s, peer, re, then, .{ .failed = .{ .code = .busy, .message = "The Macterm app has too many requests to answer." } });
    const out_of_memory: Answer = .{ .failed = .{ .code = .unavailable, .message = "The server is out of memory." } };
    const args = msgpack.encodeAlloc(s.gpa, m.PaneSurface.Args{ .id = id, .input = then == .input }) catch return proceed(s, peer, re, then, out_of_memory);
    defer s.gpa.free(args);
    const rid = s.app.next_id;
    s.app.pending.append(s.gpa, .{ .id = rid, .peer = peer, .re = re, .sent = s.now(), .wait_ms = ask_ms, .then = then }) catch
        return proceed(s, peer, re, then, out_of_memory);
    s.app.next_id += 1;
    peers.sendControl(s, target, m.Request{ .id = rid, .m = m.PaneSurface.name, .a = .{ .bytes = args } });
}

/// Goes on with the request that waited for the app.
fn proceed(s: *Server, peer: u64, re: u64, then: Then, surface: Answer) void {
    switch (then) {
        .forward => unreachable,
        .input => |i| {
            defer s.gpa.free(i.id);
            registry.release(s, peer, re, i.id, i.input, surface);
        },
        .inspect => |id| {
            defer s.gpa.free(id);
            registry.inspectNow(s, peer, re, id, surface);
        },
    }
}

/// A response from `p`: when `p` is the app and the response answers an
/// action that waits, the client that asked gets it with its own id.
pub fn answer(s: *Server, p: *Peer, res: m.Response) void {
    if (s.app.app != p.id) return;
    s.app.heard = s.now();
    for (s.app.pending.items, 0..) |w, i| if (w.id == res.re) {
        // Ordered: held input of one client keeps its order.
        _ = s.app.pending.orderedRemove(i);
        if (w.then == .forward)
            return peers.sendControl(s, peers.findPeer(s, w.peer) orelse return, m.Response{ .re = w.re, .ok = res.ok, .err = res.err });
        var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena_state.deinit();
        return proceed(s, w.peer, w.re, w.then, surfaceAnswer(arena_state.allocator(), res));
    };
}

/// The app's response to `pane.surface`. `not_found` (no pane shows the
/// session) and `unknown_method` (an older app) mean that there is nothing
/// to check.
fn surfaceAnswer(arena: std.mem.Allocator, res: m.Response) Answer {
    if (res.err) |e| {
        if (std.mem.eql(u8, e.code, "not_found") or std.mem.eql(u8, e.code, "unknown_method")) return .none;
        std.log.warn("server: the app could not give the view of a pane: {s}", .{e.code});
        return .{ .failed = .{ .code = .unavailable, .message = "The Macterm app could not read the pane." } };
    }
    const result = m.decodeResult(m.PaneSurface, arena, res) catch
        return .{ .failed = .{ .code = .unavailable, .message = "The Macterm app could not read the pane." } };
    return .{ .view = result.surface };
}

/// Fails each action that waited too long.
pub fn timers(s: *Server) void {
    const t = s.now();
    var i: usize = 0;
    while (i < s.app.pending.items.len) {
        const w = s.app.pending.items[i];
        if (t < s.app.due(w)) {
            i += 1;
            continue;
        }
        _ = s.app.pending.orderedRemove(i);
        if (w.then != .forward) {
            std.log.warn("server: the app did not answer pane.surface: {d} ms of silence, or {d} ms in its queue", .{ ask_ms, ask_ms + queue_ms });
            proceed(s, w.peer, w.re, w.then, .{ .failed = .{ .code = .timeout, .message = "The Macterm app did not answer." } });
            continue;
        }
        std.log.warn("server: the app did not answer an action in time", .{});
        peers.replyError(s, w.peer, w.re, .timeout, "The Macterm app did not answer.");
    }
}

/// A client left. When it was the app, each action that waits for it fails.
/// An action that the client asked for gets no answer.
pub fn peerGone(s: *Server, id: u64) void {
    if (s.app.app == id) failFor(s, id, "The Macterm app closed its connection.");
    var i: usize = 0;
    while (i < s.app.pending.items.len) {
        const w = s.app.pending.items[i];
        if (w.peer != id) {
            i += 1;
            continue;
        }
        _ = s.app.pending.orderedRemove(i);
        w.then.deinit(s.gpa);
    }
}

/// Fails each action that waits, and forgets the app `id`. The app can
/// have done an action before its connection ended. A request that waits
/// for the view of a pane goes on as with no app.
fn failFor(s: *Server, id: u64, message: []const u8) void {
    if (s.app.app == id) s.app.app = null;
    const waiting = s.app.pending.toOwnedSlice(s.gpa) catch return;
    defer s.gpa.free(waiting);
    for (waiting) |w| {
        if (w.then != .forward) {
            proceed(s, w.peer, w.re, w.then, .none);
            continue;
        }
        peers.sendControl(s, peers.findPeer(s, w.peer) orelse continue, m.Response{ .re = w.re, .err = .{
            .code = @tagName(m.ErrorCode.no_app),
            .message = message,
            .hint = "Start Macterm and try again.",
        } });
    }
}

fn replyNoApp(s: *Server, peer: u64, re: u64) void {
    const p = peers.findPeer(s, peer) orelse return;
    peers.sendControl(s, p, m.Response{ .re = re, .err = .{
        .code = @tagName(m.ErrorCode.no_app),
        .message = no_app_message,
        .hint = "Start Macterm and try again.",
    } });
}
