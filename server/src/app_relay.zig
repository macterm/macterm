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
const Server = server.Server;
const Peer = peers.Peer;

/// How long the server waits for the app's answer: less than the 10 s that
/// the CLI waits for a reply, so the CLI shows why it got none.
pub const answer_ms = 8_000;

/// How long the server waits for the app's `pane.surface` before it types
/// or inspects with no answer. The input waits for it, so it is short.
pub const ask_ms = 2_000;

/// The most actions that wait for the app at one time.
const max_pending = 256;

/// What the server does with the app's answer.
pub const Then = union(enum) {
    /// A client's action: the answer goes back to it.
    forward,
    /// Input of the client for the session `id` (`registry.release`).
    input: struct { id: []u8, input: registry.Input },
    /// `session.inspect` of the client for this session (`registry.inspectNow`).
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
    deadline: i64,
    then: Then = .forward,
};

pub const State = struct {
    /// The connection that sent `app.serve` last.
    app: ?u64 = null,
    next_id: u64 = 1,
    pending: std.ArrayList(Pending) = .empty,

    pub fn deinit(st: *State, gpa: std.mem.Allocator) void {
        for (st.pending.items) |w| w.then.deinit(gpa);
        st.pending.deinit(gpa);
    }

    /// The first deadline of an action that waits, or null.
    pub fn deadline(st: *const State) ?i64 {
        var next: ?i64 = null;
        for (st.pending.items) |w| next = @min(next orelse w.deadline, w.deadline);
        return next;
    }
};

const no_app_message = "The Macterm app is not running.";

/// `app.serve`: `p` is the app from now on. While the connection of the
/// app is open, another connection cannot take its place (`refused`): a
/// local client cannot take the actions away from a running app. The app
/// sends `app.serve` again until it works (`ModelConnection`).
pub fn serve(s: *Server, p: *Peer, re: u64) void {
    if (s.app.app) |old| if (old != p.id) {
        if (peers.findPeer(s, old) != null)
            return peers.replyError(s, p.id, re, .refused, "Another connection is the app.");
        failFor(s, old, "The Macterm app closed its connection.");
    };
    s.app.app = p.id;
    peers.reply(s, p.id, re, m.AppServe, .{});
}

/// Sends the client's request `req` to the app. Its arguments go as they
/// came: the server decoded them once to refuse a bad request early.
pub fn forward(s: *Server, p: *Peer, req: m.Request) void {
    const app = if (s.app.app) |id| peers.findPeer(s, id) else null;
    const target = app orelse {
        s.app.app = null;
        return replyNoApp(s, p.id, req.id);
    };
    if (s.app.pending.items.len >= max_pending)
        return peers.replyError(s, p.id, req.id, .busy, "The Macterm app has too many actions to answer.");
    const id = s.app.next_id;
    s.app.pending.append(s.gpa, .{ .id = id, .peer = p.id, .re = req.id, .deadline = s.now() + answer_ms }) catch
        return peers.replyError(s, p.id, req.id, .unavailable, "The server is out of memory.");
    s.app.next_id += 1;
    peers.sendControl(s, target, m.Request{ .id = id, .m = req.m, .a = req.a });
}

/// An app serves: its connection is open.
pub fn serving(s: *Server) bool {
    const id = s.app.app orelse return false;
    return peers.findPeer(s, id) != null;
}

/// Asks the app for the state of the view of the pane that shows the session
/// of `then`, for the request `re` of the client `peer`. The server owns
/// `then`. When the app cannot get the request, the server goes on as with
/// no app.
pub fn ask(s: *Server, peer: u64, re: u64, then: Then) void {
    const id = switch (then) {
        .forward => unreachable,
        .input => |i| i.id,
        .inspect => |sid| sid,
    };
    const target = (if (s.app.app) |a| peers.findPeer(s, a) else null) orelse return proceed(s, peer, re, then, null);
    if (s.app.pending.items.len >= max_pending) return proceed(s, peer, re, then, null);
    const args = msgpack.encodeAlloc(s.gpa, m.PaneSurface.Args{ .id = id }) catch return proceed(s, peer, re, then, null);
    defer s.gpa.free(args);
    const rid = s.app.next_id;
    s.app.pending.append(s.gpa, .{ .id = rid, .peer = peer, .re = re, .deadline = s.now() + ask_ms, .then = then }) catch
        return proceed(s, peer, re, then, null);
    s.app.next_id += 1;
    peers.sendControl(s, target, m.Request{ .id = rid, .m = m.PaneSurface.name, .a = .{ .bytes = args } });
}

/// Goes on with the request that waited for the app: `surface` is null when
/// the app did not answer, or knows no pane of the session.
fn proceed(s: *Server, peer: u64, re: u64, then: Then, surface: ?m.SurfaceState) void {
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
    for (s.app.pending.items, 0..) |w, i| if (w.id == res.re) {
        _ = s.app.pending.swapRemove(i);
        if (w.then == .forward)
            return peers.sendControl(s, peers.findPeer(s, w.peer) orelse return, m.Response{ .re = w.re, .ok = res.ok, .err = res.err });
        var arena_state: std.heap.ArenaAllocator = .init(s.gpa);
        defer arena_state.deinit();
        const result = m.decodeResult(m.PaneSurface, arena_state.allocator(), res) catch null;
        return proceed(s, w.peer, w.re, w.then, if (result) |r| r.surface else null);
    };
}

/// Fails each action that waited too long.
pub fn timers(s: *Server) void {
    const t = s.now();
    var i: usize = 0;
    while (i < s.app.pending.items.len) {
        const w = s.app.pending.items[i];
        if (t < w.deadline) {
            i += 1;
            continue;
        }
        _ = s.app.pending.swapRemove(i);
        if (w.then != .forward) {
            std.log.warn("server: the app did not answer pane.surface in {d} ms", .{ask_ms});
            proceed(s, w.peer, w.re, w.then, null);
            continue;
        }
        std.log.warn("server: the app did not answer an action in {d} ms", .{answer_ms});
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
        _ = s.app.pending.swapRemove(i);
        w.then.deinit(s.gpa);
    }
}

/// Fails each action that waits, and forgets the app `id`. The app can
/// have done an action before its connection ended. A request of the server
/// itself goes on with no answer.
fn failFor(s: *Server, id: u64, message: []const u8) void {
    if (s.app.app == id) s.app.app = null;
    const waiting = s.app.pending.toOwnedSlice(s.gpa) catch return;
    defer s.gpa.free(waiting);
    for (waiting) |w| {
        if (w.then != .forward) {
            proceed(s, w.peer, w.re, w.then, null);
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
