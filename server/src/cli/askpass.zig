//! `macterm _internal askpass <prompt>` (design 011 §2): the `SSH_ASKPASS` of an ssh
//! master of the app (design/005 step 2), through the `macterm-askpass` shim.
//! It sends ssh's prompt as `ssh.askpass` to the local server that
//! `MACTERM_ASKPASS_SOCKET` names, and prints the answer for ssh. The server
//! relays it to the app with the pid of this process, and the app answers
//! only when an ssh master of the app is an ancestor of this process
//! (design/006 §4). Exit 1: the user cancelled or the app refused, and ssh
//! stops the login.

const std = @import("std");
const protocol = @import("../protocol/protocol.zig");
const m = protocol.messages;
const client = @import("client.zig");
const output = @import("output.zig");

/// The variable that names the local server's socket. `SSHConnections` sets
/// it for its ssh masters, so it also tells that an ssh of the app runs this.
pub const socket_variable = "MACTERM_ASKPASS_SOCKET";

/// Runs the command. `prompt` is ssh's text.
pub fn run(arena: std.mem.Allocator, env: *const std.process.Environ.Map, out: *std.Io.Writer, err: *std.Io.Writer, prompt: []const u8) error{ OutOfMemory, WriteFailed }!u8 {
    const mode = env.get("SSH_ASKPASS_PROMPT") orelse "";
    // "none" tells that ssh ends the prompt itself (a security key to
    // touch). There is nothing to answer.
    if (std.mem.eql(u8, mode, "none")) return 0;
    const confirm = std.mem.eql(u8, mode, "confirm");
    const path = env.get(socket_variable) orelse "";
    if (path.len == 0) {
        try output.writeError(err, "macterm _internal askpass runs only for an ssh that Macterm started", null);
        return 1;
    }
    var conn = switch (try client.connect(arena, &.{path})) {
        .ok => |c| c,
        .failed => |message| {
            try output.writeError(err, message, null);
            return 1;
        },
        .no_server => |attempts| {
            const reason = if (attempts.len > 0) attempts[0].reason else "cannot connect";
            try output.writeError(err, try std.fmt.allocPrint(arena, "could not reach the Macterm server:\n  {s}: {s}", .{ path, reason }), null);
            return 1;
        },
    };
    defer conn.close();
    const reply = conn.request(m.SshAskpass, .{ .prompt = prompt, .confirm = confirm }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoReply => {
            try output.writeError(err, try std.fmt.allocPrint(arena, "the server at {s} stopped answering", .{path}), null);
            return 1;
        },
        error.Protocol => {
            try output.writeError(err, try std.fmt.allocPrint(arena, "undecodable response from {s}", .{path}), null);
            return 1;
        },
    };
    switch (reply) {
        .ok => |r| {
            if (!confirm) try out.print("{s}\n", .{r.answer});
            return 0;
        },
        .err => |e| {
            try output.writeError(err, e.message, null);
            return 1;
        },
    }
}
