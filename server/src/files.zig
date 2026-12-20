//! `file.read`: a part of a file on the server's machine, for the Markdown
//! view of a remote project (design/019 §5).

const std = @import("std");
const protocol = @import("protocol/protocol.zig");
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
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
    var text: [message_max]u8 = undefined;
    const fd = switch (open(path)) {
        .fd => |fd| fd,
        .err => |e| {
            const answer = openAnswer(e, &text);
            if (answer.code == .unavailable) std.log.warn("server: file.read: {s}", .{answer.message});
            return peers.replyError(s, p.id, re, answer.code, answer.message);
        },
    };
    const file: std.Io.File = .{ .handle = fd, .flags = .{ .nonblocking = true } };
    defer file.close(s.io);
    const stat = file.stat(s.io) catch |err|
        return replyUnavailable(s, p, re, unavailableText(&text, "stat", @errorName(err)));
    if (stat.kind != .file) return peers.replyError(s, p.id, re, .invalid_args, "The path is not a regular file.");
    const left = if (args.offset < stat.size) stat.size - args.offset else 0;
    const length: usize = @intCast(@min(args.length, left));
    const buffer = s.gpa.alloc(u8, length) catch return peers.replyError(s, p.id, re, .unavailable, "The server has no memory for the read.");
    defer s.gpa.free(buffer);
    // The file can get shorter during the read: the data is what is there.
    const count = file.readPositionalAll(s.io, buffer, args.offset) catch |err|
        return replyUnavailable(s, p, re, unavailableText(&text, "read", @errorName(err)));
    peers.reply(s, p.id, re, m.FileRead, .{
        .data = .{ .bytes = buffer[0..count] },
        .size = stat.size,
        .modified_ns = std.math.cast(i64, stat.mtime.nanoseconds) orelse 0,
    });
}

const message_max = 128;
const unavailable_text = "The server cannot read the file.";

/// The open of `file.read`, with the errno of a failure. The open goes to
/// libc, not to a wrapper that maps the errno to an error set: a wrapper
/// gives `Unexpected` for an errno that it does not know, and the message
/// of `unavailable` must name it (issue 1034).
fn open(path: []const u8) union(enum) { fd: std.posix.fd_t, err: std.c.E } {
    if (path.len >= std.posix.PATH_MAX) return .{ .err = .NAMETOOLONG };
    var path_z: [std.posix.PATH_MAX:0]u8 = undefined;
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    while (true) {
        const rc = std.c.open(&path_z, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
        switch (std.c.errno(rc)) {
            .SUCCESS => return .{ .fd = rc },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
}

const Answer = struct { code: m.ErrorCode, message: []const u8 };

/// The answer to an open that failed with `e`. An errno that has no code of
/// its own is `unavailable`, and its message names the errno, so that a
/// failure that a test cannot make again says its cause (issue 1034: the
/// race of a path that changes from a file to a FIFO gave `unavailable`
/// once on a macOS runner, with no log).
fn openAnswer(e: std.c.E, buffer: []u8) Answer {
    return switch (e) {
        .NOENT, .NOTDIR, .LOOP, .NAMETOOLONG => .{ .code = .not_found, .message = "The file does not exist." },
        .ACCES, .PERM => .{ .code = .forbidden, .message = "The user of the server may not read the file." },
        .ISDIR => .{ .code = .invalid_args, .message = "The path is not a regular file." },
        else => .{ .code = .unavailable, .message = if (std.enums.tagName(std.c.E, e)) |name|
            std.fmt.bufPrint(buffer, "The server cannot read the file (open: E{s}).", .{name}) catch unavailable_text
        else
            std.fmt.bufPrint(buffer, "The server cannot read the file (open: errno {d}).", .{@backingInt(e)}) catch unavailable_text },
    };
}

/// "The server cannot read the file (open: ENXIO)." The call and its error
/// are in the message, because the client sees only the code.
fn unavailableText(buffer: []u8, call: []const u8, err: []const u8) []const u8 {
    return std.fmt.bufPrint(buffer, "The server cannot read the file ({s}: {s}).", .{ call, err }) catch unavailable_text;
}

fn replyUnavailable(s: *Server, p: *Peer, re: u64, message: []const u8) void {
    std.log.warn("server: file.read: {s}", .{message});
    peers.replyError(s, p.id, re, .unavailable, message);
}

test "an open error that has no code of its own names the errno" {
    var buffer: [message_max]u8 = undefined;
    const nxio = openAnswer(.NXIO, &buffer);
    try std.testing.expectEqual(m.ErrorCode.unavailable, nxio.code);
    try std.testing.expectEqualStrings("The server cannot read the file (open: ENXIO).", nxio.message);
    const unknown = openAnswer(@fromBackingInt(@intCast(250)), &buffer);
    try std.testing.expectEqualStrings("The server cannot read the file (open: errno 250).", unknown.message);
}

test "an open error of the path keeps its code" {
    var buffer: [message_max]u8 = undefined;
    for ([_]std.c.E{ .NOENT, .NOTDIR, .LOOP, .NAMETOOLONG }) |e|
        try std.testing.expectEqual(m.ErrorCode.not_found, openAnswer(e, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.forbidden, openAnswer(.ACCES, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.forbidden, openAnswer(.PERM, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.invalid_args, openAnswer(.ISDIR, &buffer).code);
}

test "a failed stat or read names its call and its error" {
    var buffer: [message_max]u8 = undefined;
    try std.testing.expectEqualStrings(
        "The server cannot read the file (read: WouldBlock).",
        unavailableText(&buffer, "read", @errorName(error.WouldBlock)),
    );
}
