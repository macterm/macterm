//! `file.read`: a part of a file on the server's machine, for the Markdown
//! view of a remote project (design/019 §5).

const std = @import("std");
const protocol = @import("protocol/protocol.zig");
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const lib_posix = @import("posix.zig");
const Server = server.Server;
const Peer = peers.Peer;

pub fn read(s: *Server, p: *Peer, re: u64, args: m.FileRead.Args) void {
    const path = args.path.bytes;
    if (path.len == 0 or path[0] != '/' or std.mem.findScalar(u8, path, 0) != null)
        return peers.replyError(s, p.id, re, .invalid_args, "The path must be an absolute path.");
    if (args.length > m.read_max)
        return peers.replyError(s, p.id, re, .invalid_args, "A read is at most 1 MiB.");

    // One open with O_NONBLOCK, then the kind of what it opened: the open of
    // a FIFO with no writer waits, and the server has one thread. A check of
    // the path before the open would race with a change of the path.
    const fd = lib_posix.open(path, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0) catch |err|
        return replyOpenError(s, p, re, err);
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
    defer file.close(s.io);
    const stat = file.stat(s.io) catch return peers.replyError(s, p.id, re, .unavailable, "The server cannot read the file.");
    if (stat.kind != .file) return peers.replyError(s, p.id, re, .invalid_args, "The path is not a regular file.");
    const left = if (args.offset < stat.size) stat.size - args.offset else 0;
    const length: usize = @intCast(@min(args.length, left));
    const buffer = s.gpa.alloc(u8, length) catch return peers.replyError(s, p.id, re, .unavailable, "The server has no memory for the read.");
    defer s.gpa.free(buffer);
    // The file can get shorter during the read: the data is what is there.
    const count = file.readPositionalAll(s.io, buffer, args.offset) catch
        return peers.replyError(s, p.id, re, .unavailable, "The server cannot read the file.");
    peers.reply(s, p.id, re, m.FileRead, .{
        .data = .{ .bytes = buffer[0..count] },
        .size = stat.size,
        .modified_ns = std.math.cast(i64, stat.mtime.nanoseconds) orelse 0,
    });
}

fn replyOpenError(s: *Server, p: *Peer, re: u64, err: anyerror) void {
    switch (err) {
        error.FileNotFound, error.NotDir, error.SymLinkLoop, error.NameTooLong => peers.replyError(s, p.id, re, .not_found, "The file does not exist."),
        error.AccessDenied, error.PermissionDenied => peers.replyError(s, p.id, re, .forbidden, "The user of the server may not read the file."),
        error.IsDir => peers.replyError(s, p.id, re, .invalid_args, "The path is not a regular file."),
        else => {
            std.log.warn("server: cannot open a file for file.read: {s}", .{@errorName(err)});
            peers.replyError(s, p.id, re, .unavailable, "The server cannot read the file.");
        },
    }
}
