//! `system.ports`: the TCP ports that the processes of some sessions listen
//! on, for the Ports card of a remote project. The roots are the shells of
//! the named sessions, and the walk goes down to their children. It stops at
//! the shell of every other session: a program that runs in one pane can
//! start a server (`attach`), and each session is then under that pane.
//!
//! The server reads in its own process: `/proc` on Linux, libproc on macOS.
//! It runs no `lsof`, `ss` or `netstat`. A process of another user does not
//! let it read its sockets, so a server that `sudo` runs does not show.

const std = @import("std");
const builtin = @import("builtin");
const protocol = @import("protocol/protocol.zig");
const m = protocol.messages;
const server = @import("server.zig");
const peers = @import("peers.zig");
const lib_posix = @import("posix.zig");
const Server = server.Server;
const Peer = peers.Peer;

/// The most processes of one scan. The walk goes level by level from the
/// shells, so the processes nearest to a shell come first.
const processes_max = 512;
/// The most open files that one scan looks at.
const looked_max = 16384;
/// The most ports of a reply. The card shows 10.
const ports_max = 64;
/// The most shells that a scan stops at or starts from.
const shells_max = 256;

pub fn reply(s: *Server, p: *Peer, re: u64, args: m.SystemPorts.Args) void {
    var roots: [shells_max]i32 = undefined;
    var others: [shells_max]i32 = undefined;
    var root_count: usize = 0;
    var other_count: usize = 0;
    for (s.entries.items) |e| {
        if (e.conn.dead or e.exit != null) continue;
        const shell: i32 = std.math.cast(i32, (e.state orelse continue).shell_pid) orelse continue;
        const named = for (args.sessions) |id| {
            if (std.mem.eql(u8, id, e.id)) break true;
        } else false;
        if (named and root_count < roots.len) {
            roots[root_count] = shell;
            root_count += 1;
        } else if (!named and other_count < others.len) {
            others[other_count] = shell;
            other_count += 1;
        }
    }
    var found: Found = .{};
    if (root_count > 0) native.scan(roots[0..root_count], others[0..other_count], &found);
    var out: [ports_max]m.ListeningPort = undefined;
    peers.reply(s, p.id, re, m.SystemPorts, .{ .ports = found.ports(&out) });
}

/// The ports that a scan found.
const Found = struct {
    const Port = struct { number: u16, loopback: bool, name: [64]u8, name_len: u8 };

    list: [ports_max]Port = undefined,
    count: usize = 0,

    /// One listener of `number`. The first one gives the name of the process:
    /// the workers of a server have the same listener as their parent. The
    /// port is on the loopback only while every listener of it is.
    fn add(self: *Found, number: u16, loopback: bool, name: []const u8) void {
        if (number == 0) return;
        for (self.list[0..self.count]) |*port| {
            if (port.number != number) continue;
            port.loopback = port.loopback and loopback;
            return;
        }
        if (self.count == self.list.len) return;
        const port = &self.list[self.count];
        port.* = .{ .number = number, .loopback = loopback, .name = undefined, .name_len = 0 };
        // Cut at a whole character.
        var length = @min(name.len, port.name.len);
        while (length > 0 and length < name.len and name[length] & 0xC0 == 0x80) length -= 1;
        if (!std.unicode.utf8ValidateSlice(name[0..length])) length = 0;
        @memcpy(port.name[0..length], name[0..length]);
        port.name_len = @intCast(length);
        self.count += 1;
    }

    /// The ports by number.
    fn ports(self: *Found, out: *[ports_max]m.ListeningPort) []const m.ListeningPort {
        std.mem.sort(Port, self.list[0..self.count], {}, struct {
            fn less(_: void, a: Port, b: Port) bool {
                return a.number < b.number;
            }
        }.less);
        for (self.list[0..self.count], 0..) |*port, i| {
            out[i] = .{ .port = port.number, .process = port.name[0..port.name_len], .loopback = port.loopback };
        }
        return out[0..self.count];
    }
};

/// The roots and the processes under them, level by level. `children` gives
/// the children of a process.
const Tree = struct {
    pids: [processes_max]i32 = undefined,
    count: usize = 0,

    fn add(self: *Tree, pid: i32, others: []const i32) void {
        if (self.count == self.pids.len or pid <= 0) return;
        if (std.mem.findScalar(i32, others, pid) != null) return;
        if (std.mem.findScalar(i32, self.pids[0..self.count], pid) != null) return;
        self.pids[self.count] = pid;
        self.count += 1;
    }
};

/// Whether an IPv4 address, in network byte order, is a loopback address.
fn isLoopback4(address: [4]u8) bool {
    return address[0] == 127;
}

/// Whether an IPv6 address is a loopback address: `::1`, or a mapped IPv4
/// loopback address.
fn isLoopback6(address: [16]u8) bool {
    const zeros: [15]u8 = @splat(0);
    if (std.mem.startsWith(u8, &address, &zeros) and address[15] == 1) return true;
    const mapped = zeros[0..10].* ++ [_]u8{ 0xFF, 0xFF };
    return std.mem.startsWith(u8, &address, &mapped) and isLoopback4(address[12..16].*);
}

const native = switch (builtin.os.tag) {
    .linux => linux,
    .macos => macos,
    else => struct {
        fn scan(_: []const i32, _: []const i32, _: *Found) void {}
    },
};

// ── Linux ───────────────────────────────────────────────────────────────────

/// A socket that listens, by its inode.
const Listener = struct { inode: u64, port: u16, loopback: bool };

/// One line of `/proc/net/tcp` or `tcp6`: nil for the header and for a line
/// that does not read. `listens` is false for a connection.
const TcpLine = struct {
    listens: bool,
    listener: Listener,

    fn parse(line: []const u8) ?TcpLine {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const slot = words.next() orelse return null;
        if (!std.mem.endsWith(u8, slot, ":")) return null;
        const local = words.next() orelse return null;
        _ = words.next() orelse return null; // the peer
        const state = words.next() orelse return null;
        for (0..5) |_| _ = words.next() orelse return null; // queues, timer, retransmits, uid, timeout
        const inode = std.fmt.parseInt(u64, words.next() orelse return null, 10) catch return null;
        const colon = std.mem.findScalar(u8, local, ':') orelse return null;
        const port = std.fmt.parseInt(u16, local[colon + 1 ..], 16) catch return null;
        const hex = local[0..colon];
        var bytes: [16]u8 = undefined;
        if (hex.len != 8 and hex.len != 32) return null;
        // The kernel prints each 32 bit word of the address in the byte order
        // of the machine.
        var i: usize = 0;
        while (i < hex.len) : (i += 8) {
            const word = std.fmt.parseInt(u32, hex[i..][0..8], 16) catch return null;
            std.mem.writeInt(u32, bytes[i / 2 ..][0..4], word, builtin.cpu.arch.endian());
        }
        return .{
            // 0A is TCP_LISTEN.
            .listens = std.mem.eql(u8, state, "0A"),
            .listener = .{
                .inode = inode,
                .port = port,
                .loopback = if (hex.len == 8) isLoopback4(bytes[0..4].*) else isLoopback6(bytes),
            },
        };
    }
};

const linux = struct {
    const listeners_max = 1024;
    /// Above the processes of a busy host: `/proc` lists the newest last.
    const table_max = 32768;

    const Process = struct {
        parent: i32,
        pid: i32,

        fn less(_: void, a: Process, b: Process) bool {
            return a.parent < b.parent or (a.parent == b.parent and a.pid < b.pid);
        }
    };

    var table: [table_max]Process = undefined;
    var listeners: [listeners_max]Listener = undefined;

    fn scan(roots: []const i32, others: []const i32, found: *Found) void {
        var listener_count: usize = 0;
        readListeners("/proc/net/tcp", &listener_count);
        readListeners("/proc/net/tcp6", &listener_count);
        if (listener_count == 0) return;
        const processes = readProcesses();
        var tree: Tree = .{};
        for (roots) |pid| tree.add(pid, others);
        var looked: usize = 0;
        var next: usize = 0;
        while (next < tree.count) : (next += 1) {
            const pid = tree.pids[next];
            readSockets(pid, listeners[0..listener_count], &looked, found);
            // The children of `pid`, which are together in the sorted table.
            var i = std.sort.lowerBound(Process, processes, pid, struct {
                fn compare(parent: i32, process: Process) std.math.Order {
                    return std.math.order(parent, process.parent);
                }
            }.compare);
            while (i < processes.len and processes[i].parent == pid) : (i += 1) tree.add(processes[i].pid, others);
        }
    }

    /// The listeners come first in the file, before the connections, so the
    /// read stops at the first connection: a busy host has thousands.
    fn readListeners(path: [*:0]const u8, count: *usize) void {
        const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) return;
        defer _ = std.c.close(fd);
        var buf: [16 * 1024]u8 = undefined;
        var held: usize = 0;
        while (true) {
            const n = lib_posix.read(fd, buf[held..]) catch return;
            if (n == 0) return;
            var text: []const u8 = buf[0 .. held + n];
            while (std.mem.findScalar(u8, text, '\n')) |end| {
                const line = TcpLine.parse(text[0..end]);
                text = text[end + 1 ..];
                const tcp = line orelse continue;
                if (!tcp.listens or count.* == listeners.len) return;
                listeners[count.*] = tcp.listener;
                count.* += 1;
            }
            held = text.len;
            if (held == buf.len) return;
            std.mem.copyForwards(u8, buf[0..held], text);
        }
    }

    /// Each process and its parent, sorted by the parent.
    fn readProcesses() []const Process {
        const dir = std.c.opendir("/proc") orelse return table[0..0];
        defer _ = std.c.closedir(dir);
        var count: usize = 0;
        while (std.c.readdir(dir)) |entry| {
            if (count == table.len) break;
            const name = std.mem.sliceTo(&entry.name, 0);
            const pid = std.fmt.parseInt(i32, name, 10) catch continue;
            var path: [32]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch continue;
            var buf: [512]u8 = undefined;
            const parent = parentOfStat(read(z, &buf) orelse continue) orelse continue;
            table[count] = .{ .parent = parent, .pid = pid };
            count += 1;
        }
        std.mem.sort(Process, table[0..count], {}, Process.less);
        return table[0..count];
    }

    fn readSockets(pid: i32, listening: []const Listener, looked: *usize, found: *Found) void {
        var path: [64]u8 = undefined;
        const folder = std.fmt.bufPrintSentinel(&path, "/proc/{d}/fd", .{pid}, 0) catch return;
        // A process of another user does not open.
        const dir = std.c.opendir(folder) orelse return;
        defer _ = std.c.closedir(dir);
        var name_buf: [std.fs.max_path_bytes]u8 = undefined;
        var name: ?[]const u8 = null;
        while (std.c.readdir(dir)) |entry| {
            if (looked.* >= looked_max) return;
            looked.* += 1;
            var link_path: [96]u8 = undefined;
            const z = std.fmt.bufPrintSentinel(&link_path, "/proc/{d}/fd/{s}", .{ pid, std.mem.sliceTo(&entry.name, 0) }, 0) catch continue;
            var target: [64]u8 = undefined;
            const n = std.c.readlink(z, &target, target.len);
            if (n <= 0) continue;
            const inode = socketInode(target[0..@intCast(n)]) orelse continue;
            for (listening) |listener| {
                if (listener.inode != inode) continue;
                if (name == null) name = processName(pid, &name_buf);
                found.add(listener.port, listener.loopback, name.?);
                break;
            }
        }
    }

    /// The name of the program's file, as on macOS. `comm` is the name of a
    /// thread, which Node sets to `MainThread`, so it is only the fallback,
    /// for a file that does not read.
    fn processName(pid: i32, buf: []u8) []const u8 {
        var path: [32]u8 = undefined;
        if (std.fmt.bufPrintSentinel(&path, "/proc/{d}/exe", .{pid}, 0)) |z| {
            const n = std.c.readlink(z, buf.ptr, buf.len);
            if (n > 0) return programName(buf[0..@intCast(n)]);
        } else |_| {}
        const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/comm", .{pid}, 0) catch return "";
        return std.mem.trimEnd(u8, read(z, buf) orelse "", "\n");
    }

    fn read(path: [*:0]const u8, buf: []u8) ?[]const u8 {
        const fd = std.c.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) return null;
        defer _ = std.c.close(fd);
        const n = lib_posix.read(fd, buf) catch return null;
        return buf[0..n];
    }
};

/// The file name in the link `/proc/<pid>/exe`, which marks a removed file.
fn programName(link: []const u8) []const u8 {
    const deleted = " (deleted)";
    const path = if (std.mem.endsWith(u8, link, deleted)) link[0 .. link.len - deleted.len] else link;
    return std.fs.path.basename(path);
}

/// The inode in the link of a socket's file: `socket:[1234]`.
fn socketInode(link: []const u8) ?u64 {
    if (!std.mem.startsWith(u8, link, "socket:[") or !std.mem.endsWith(u8, link, "]")) return null;
    return std.fmt.parseInt(u64, link["socket:[".len .. link.len - 1], 10) catch null;
}

/// The parent in `/proc/<pid>/stat`: the second field after the name, which
/// can hold spaces and parentheses.
fn parentOfStat(text: []const u8) ?i32 {
    const end = std.mem.findScalarLast(u8, text, ')') orelse return null;
    var words = std.mem.tokenizeScalar(u8, text[end + 1 ..], ' ');
    _ = words.next() orelse return null;
    return std.fmt.parseInt(i32, words.next() orelse return null, 10) catch null;
}

// ── macOS ───────────────────────────────────────────────────────────────────

const macos = struct {
    extern "c" fn proc_listpids(type: u32, typeinfo: u32, buffer: *anyopaque, buffersize: c_int) c_int;
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: ?*anyopaque, buffersize: c_int) c_int;
    extern "c" fn proc_pidfdinfo(pid: c_int, fd: c_int, flavor: c_int, buffer: *anyopaque, buffersize: c_int) c_int;
    extern "c" fn proc_name(pid: c_int, buffer: [*]u8, buffersize: u32) c_int;

    // <sys/proc_info.h>. The offsets are those of `struct socket_fdinfo`.
    const PROC_PPID_ONLY: u32 = 6;
    const PROC_PIDLISTFDS: c_int = 1;
    const PROC_PIDFDSOCKETINFO: c_int = 3;
    const PROX_FDTYPE_SOCKET: u32 = 2;
    const SOCKINFO_TCP: i32 = 2;
    const TSI_S_LISTEN: i32 = 1;
    const INI_IPV4: u8 = 1;
    const info_size = 792;
    const kind_at = 256;
    const port_at = 268;
    const vflag_at = 288;
    const address6_at = 312;
    const address4_at = 324;
    const state_at = 344;

    const Fd = extern struct { fd: i32, type: u32 };
    const files_max = 4096;
    var files: [files_max]Fd = undefined;

    fn scan(roots: []const i32, others: []const i32, found: *Found) void {
        var tree: Tree = .{};
        for (roots) |pid| tree.add(pid, others);
        var looked: usize = 0;
        var next: usize = 0;
        while (next < tree.count) : (next += 1) {
            const pid = tree.pids[next];
            readSockets(pid, &looked, found);
            var children: [processes_max]c_int = undefined;
            const bytes = proc_listpids(PROC_PPID_ONLY, @intCast(pid), &children, @sizeOf(@TypeOf(children)));
            if (bytes <= 0) continue;
            for (children[0..@as(usize, @intCast(bytes)) / @sizeOf(c_int)]) |child| tree.add(child, others);
        }
    }

    fn readSockets(pid: i32, looked: *usize, found: *Found) void {
        const bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, @sizeOf(@TypeOf(files)));
        if (bytes <= 0) return;
        for (files[0..@as(usize, @intCast(bytes)) / @sizeOf(Fd)]) |file| {
            if (file.type != PROX_FDTYPE_SOCKET) continue;
            if (looked.* >= looked_max) return;
            looked.* += 1;
            var info: [info_size]u8 = undefined;
            if (proc_pidfdinfo(pid, file.fd, PROC_PIDFDSOCKETINFO, &info, info_size) != info_size) continue;
            if (std.mem.readInt(i32, info[kind_at..][0..4], .native) != SOCKINFO_TCP) continue;
            if (std.mem.readInt(i32, info[state_at..][0..4], .native) != TSI_S_LISTEN) continue;
            // The port is in network byte order.
            const port = std.mem.readInt(u16, info[port_at..][0..2], .big);
            const loopback = if (info[vflag_at] & INI_IPV4 != 0)
                isLoopback4(info[address4_at..][0..4].*)
            else
                isLoopback6(info[address6_at..][0..16].*);
            var name: [64]u8 = undefined;
            const length = proc_name(pid, &name, name.len);
            found.add(port, loopback, name[0..@intCast(@max(length, 0))]);
        }
    }
};

test "the listen lines of /proc/net/tcp" {
    if (builtin.cpu.arch.endian() != .little) return error.SkipZigTest;
    const all = TcpLine.parse("   0: 00000000:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 4242 1 0").?;
    try std.testing.expect(all.listens and !all.listener.loopback);
    try std.testing.expectEqual(@as(u16, 8080), all.listener.port);
    try std.testing.expectEqual(@as(u64, 4242), all.listener.inode);
    const local = TcpLine.parse("   1: 0100007F:0BB8 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 7 1").?;
    try std.testing.expect(local.listens and local.listener.loopback);
    const connection = TcpLine.parse("   2: 0100007F:0BB8 0100007F:D000 01 00000000:00000000 00:00000000 00000000  1000        0 8 1").?;
    try std.testing.expect(!connection.listens);
    try std.testing.expect(TcpLine.parse("  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode") == null);
}

test "the listen lines of /proc/net/tcp6" {
    if (builtin.cpu.arch.endian() != .little) return error.SkipZigTest;
    const line = "   0: {s}:1F90 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 9 1";
    var buf: [256]u8 = undefined;
    for ([_]struct { []const u8, bool }{
        .{ "00000000000000000000000000000000", false },
        .{ "00000000000000000000000001000000", true },
        .{ "0000000000000000FFFF00000100007F", true },
        .{ "0000000000000000FFFF00000101A8C0", false },
    }) |case| {
        const text = try std.fmt.bufPrint(&buf, line, .{case[0]});
        try std.testing.expectEqual(case[1], TcpLine.parse(text).?.listener.loopback);
    }
}

test "the parent of /proc/<pid>/stat and the inode of a socket" {
    try std.testing.expectEqual(@as(?i32, 7), parentOfStat("42 (a) b (c) S 7 42 42 0"));
    try std.testing.expect(parentOfStat("42 no name") == null);
    try std.testing.expectEqual(@as(?u64, 1234), socketInode("socket:[1234]"));
    try std.testing.expect(socketInode("pipe:[1234]") == null);
}

test "the walk stops at the shell of another session" {
    var tree: Tree = .{};
    for ([_]i32{ 10, 11, 20, 11 }) |pid| tree.add(pid, &.{20});
    try std.testing.expectEqualSlices(i32, &.{ 10, 11 }, tree.pids[0..tree.count]);
}

test "the program name of an exe link" {
    try std.testing.expectEqualStrings("node", programName("/usr/bin/node"));
    try std.testing.expectEqualStrings("node", programName("/opt/n/node (deleted)"));
}

test "a port with a listener on all interfaces is not on the loopback only" {
    var found: Found = .{};
    found.add(3000, true, "node");
    found.add(3000, false, "worker");
    found.add(80, true, "web");
    var out: [ports_max]m.ListeningPort = undefined;
    const ports = found.ports(&out);
    try std.testing.expectEqual(@as(usize, 2), ports.len);
    try std.testing.expectEqual(@as(u16, 80), ports[0].port);
    try std.testing.expect(ports[0].loopback and !ports[1].loopback);
    try std.testing.expectEqualStrings("node", ports[1].process);
}
