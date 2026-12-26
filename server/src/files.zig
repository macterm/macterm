//! `file.read`: a part of a file on the server's machine, for the Markdown
//! pane of a remote project (design/019 §5).

const std = @import("std");
const protocol = @import("protocol/protocol.zig");
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const lib_posix = @import("posix.zig");
const builtin = @import("builtin");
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
        .ok => |fd| fd,
        .err => |e| return replyFailure(s, p, re, answer(.open, e, &text)),
    };
    defer _ = std.c.close(fd);
    const info = switch (stat(fd)) {
        .ok => |info| info,
        .err => |e| return replyFailure(s, p, re, answer(.stat, e, &text)),
    };
    if (!info.regular) return peers.replyError(s, p.id, re, .invalid_args, "The path is not a regular file.");
    const left = if (args.offset < info.size) info.size - args.offset else 0;
    const length: usize = @intCast(@min(args.length, left));
    const buffer = s.gpa.alloc(u8, length) catch return peers.replyError(s, p.id, re, .unavailable, "The server has no memory for the read.");
    defer s.gpa.free(buffer);
    // The file can get shorter during the read: the data is what is there.
    const count = switch (readAll(fd, buffer, args.offset)) {
        .ok => |count| count,
        .err => |e| return replyFailure(s, p, re, answer(.read, e, &text)),
    };
    peers.reply(s, p.id, re, m.FileRead, .{
        .data = .{ .bytes = buffer[0..count] },
        .size = info.size,
        .modified_ns = info.modified_ns,
    });
}

const message_max = 128;

/// The result of a call that keeps its errno. The calls go to the system
/// with no wrapper of `std`, because a wrapper changes an errno that it
/// does not know into `Unexpected`, and the message of `unavailable` must
/// name the errno.
fn Result(comptime T: type) type {
    return union(enum) { ok: T, err: std.c.E };
}

fn open(path: []const u8) Result(std.c.fd_t) {
    const path_z = lib_posix.toPosixPath(path) catch return .{ .err = .NAMETOOLONG };
    while (true) {
        const rc = std.c.open(&path_z, .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true });
        switch (std.c.errno(rc)) {
            .SUCCESS => return .{ .ok = rc },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
}

const Info = struct { regular: bool, size: u64, modified_ns: i64 };

fn stat(fd: std.c.fd_t) Result(Info) {
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        while (true) {
            var st = std.mem.zeroes(linux.Statx);
            const rc = linux.statx(fd, "", linux.AT.EMPTY_PATH, .{ .TYPE = true, .SIZE = true, .MTIME = true }, &st);
            switch (linux.errno(rc)) {
                .SUCCESS => return .{ .ok = .{
                    .regular = st.mode & linux.S.IFMT == linux.S.IFREG,
                    .size = st.size,
                    .modified_ns = nanoseconds(st.mtime.sec, st.mtime.nsec),
                } },
                .INTR => continue,
                else => |e| return .{ .err = e },
            }
        }
    }
    while (true) {
        var st: std.c.Stat = undefined;
        switch (std.c.errno(std.c.fstat(fd, &st))) {
            .SUCCESS => {
                const mtime = st.mtime();
                return .{ .ok = .{
                    .regular = st.mode & std.c.S.IFMT == std.c.S.IFREG,
                    .size = @intCast(st.size),
                    .modified_ns = nanoseconds(mtime.sec, mtime.nsec),
                } };
            },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
}

fn nanoseconds(sec: anytype, nsec: anytype) i64 {
    const ns = @as(i128, sec) * std.time.ns_per_s + nsec;
    return std.math.cast(i64, ns) orelse 0;
}

/// Reads until `buffer` is full or the file ends.
fn readAll(fd: std.c.fd_t, buffer: []u8, offset: u64) Result(usize) {
    var count: usize = 0;
    while (count < buffer.len) {
        const rc = std.c.pread(fd, buffer[count..].ptr, buffer.len - count, @intCast(offset + count));
        switch (std.c.errno(rc)) {
            .SUCCESS => {
                if (rc == 0) break;
                count += @intCast(rc);
            },
            .INTR => continue,
            else => |e| return .{ .err = e },
        }
    }
    return .{ .ok = count };
}

const Call = enum { open, stat, read };
const Answer = struct { code: m.ErrorCode, message: []const u8 };

/// The answer to a call that failed with `e`. An errno of the open that
/// says what is wrong with the path has its own code. Each other errno is
/// `unavailable`, and its message names the call and the errno, because a
/// client sees only the reply and the cause can be a race that a test does
/// not make again.
fn answer(call: Call, e: std.c.E, buffer: []u8) Answer {
    if (call == .open) switch (e) {
        .NOENT, .NOTDIR, .LOOP, .NAMETOOLONG => return .{ .code = .not_found, .message = "The file does not exist." },
        .ACCES, .PERM => return .{ .code = .forbidden, .message = "The user of the server may not read the file." },
        // The flags of the open are valid, so EINVAL is about what is at the
        // path: macOS gives it for a FIFO that changes during the open
        // (issue 1034, the race of a symlink between a file and a FIFO).
        .ISDIR, .INVAL => return .{ .code = .invalid_args, .message = "The path is not a regular file." },
        else => {},
    };
    const message = if (std.enums.tagName(std.c.E, e)) |name|
        std.fmt.bufPrint(buffer, "The server cannot read the file ({t}: E{s}).", .{ call, name })
    else
        std.fmt.bufPrint(buffer, "The server cannot read the file ({t}: errno {d}).", .{ call, @backingInt(e) });
    return .{ .code = .unavailable, .message = message catch "The server cannot read the file." };
}

fn replyFailure(s: *Server, p: *Peer, re: u64, a: Answer) void {
    if (a.code == .unavailable) std.log.warn("server: file.read: {s}", .{a.message});
    peers.replyError(s, p.id, re, a.code, a.message);
}

test "an errno with no code of its own names the call and the errno" {
    var buffer: [message_max]u8 = undefined;
    const nxio = answer(.open, .NXIO, &buffer);
    try std.testing.expectEqual(m.ErrorCode.unavailable, nxio.code);
    try std.testing.expectEqualStrings("The server cannot read the file (open: ENXIO).", nxio.message);
    try std.testing.expectEqualStrings("The server cannot read the file (stat: EIO).", answer(.stat, .IO, &buffer).message);
    try std.testing.expectEqualStrings("The server cannot read the file (read: EAGAIN).", answer(.read, .AGAIN, &buffer).message);
}

test "an errno of the open that is about the path keeps its code" {
    var buffer: [message_max]u8 = undefined;
    for ([_]std.c.E{ .NOENT, .NOTDIR, .LOOP, .NAMETOOLONG }) |e|
        try std.testing.expectEqual(m.ErrorCode.not_found, answer(.open, e, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.forbidden, answer(.open, .ACCES, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.forbidden, answer(.open, .PERM, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.invalid_args, answer(.open, .ISDIR, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.invalid_args, answer(.open, .INVAL, &buffer).code);
    // The same errno of a later call is not about the path.
    try std.testing.expectEqual(m.ErrorCode.unavailable, answer(.read, .ISDIR, &buffer).code);
    try std.testing.expectEqual(m.ErrorCode.unavailable, answer(.stat, .INVAL, &buffer).code);
}

test "a regular file reads in full, and a short file gives what it has" {
    const path = "/tmp/macterm-files-test";
    {
        const f = std.c.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o600));
        try std.testing.expect(f >= 0);
        defer _ = std.c.close(f);
        try std.testing.expectEqual(@as(isize, 5), std.c.write(f, "hello", 5));
    }
    defer _ = std.c.unlink(path);
    const fd = open(path).ok;
    defer _ = std.c.close(fd);
    const info = stat(fd).ok;
    try std.testing.expect(info.regular);
    try std.testing.expectEqual(@as(u64, 5), info.size);
    var buffer: [8]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 4), readAll(fd, buffer[0..], 1).ok);
    try std.testing.expectEqualStrings("ello", buffer[0..4]);
    try std.testing.expectEqual(std.c.E.NOENT, open("/tmp/macterm-files-test-none").err);
}
