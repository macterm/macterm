//! The processes of a foreground job, for `session.inspect`. A layout save
//! writes the command line of a job only when these processes are its words,
//! so a member that cannot be read makes the whole job unknown.
//!
//! A job's processes are those of the group that holds the pty whose parent
//! is not in the group: each command of a pipeline, and not what a command
//! started itself.

const std = @import("std");
const builtin = @import("builtin");
const lib_posix = @import("posix.zig");
const foreground = @import("foreground.zig");

/// The most processes of one job. A longer pipeline is unknown.
pub const processes_max = 16;

/// The most processes of one group that are read.
const group_max = 512;

pub const Process = struct {
    pid: i32,
    parent: i32,
};

/// Writes to `out` the pids of `group` whose parent is not in `group`, in pid
/// order. null when there are more than `out` holds, or none.
pub fn roots(group: []const Process, out: []i32) ?[]i32 {
    var n: usize = 0;
    for (group) |process| {
        const inside = for (group) |other| {
            if (other.pid == process.parent) break true;
        } else false;
        if (inside) continue;
        if (n == out.len) return null;
        out[n] = process.pid;
        n += 1;
    }
    if (n == 0) return null;
    std.mem.sort(i32, out[0..n], {}, std.sort.asc(i32));
    return out[0..n];
}

/// The pids of the job of the group `pgrp`, in `out`.
pub fn pids(pgrp: lib_posix.pid_t, out: []i32) ?[]i32 {
    var group: [group_max]Process = undefined;
    const members = switch (builtin.os.tag) {
        .macos => macos.group(pgrp, &group),
        .linux => linux.group(pgrp, &group),
        else => null,
    } orelse return null;
    return roots(members, out);
}

/// Whether `pid` did not `exec` after its `fork`, so it is a copy of its
/// parent: the shell of `(while …; done)` has the arguments of the shell.
/// null when the process does not read.
pub fn forked(pid: i32) ?bool {
    return switch (builtin.os.tag) {
        .macos => macos.forked(pid),
        .linux => linux.forked(pid),
        else => null,
    };
}

/// Whether the standard input and output of `pid` are a terminal, so that no
/// pipe and no redirect is on them.
pub fn onTerminal(pid: i32) bool {
    return switch (builtin.os.tag) {
        .macos => macos.isTerminal(pid, 0) and macos.isTerminal(pid, 1),
        .linux => linux.isTerminal(pid, 0) and linux.isTerminal(pid, 1),
        else => false,
    };
}

/// Whether `path` names a terminal device.
pub fn terminalPath(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "/dev/tty") or std.mem.startsWith(u8, path, "/dev/pts/");
}

const macos = struct {
    extern "c" fn kill(pid: c_int, sig: c_int) c_int;
    extern "c" fn proc_listpids(type: u32, typeinfo: u32, buffer: *anyopaque, buffersize: c_int) c_int;
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, buffersize: c_int) c_int;
    extern "c" fn proc_pidfdinfo(pid: c_int, fd: c_int, flavor: c_int, buffer: *anyopaque, buffersize: c_int) c_int;

    // <sys/proc_info.h>.
    const PROC_PGRP_ONLY: u32 = 2;
    const PROC_PIDTBSDINFO: c_int = 3;
    const PROC_PIDFDVNODEPATHINFO: c_int = 2;
    /// `struct proc_bsdinfo`, and where `pbi_ppid` is in it.
    const bsdinfo_size = 136;
    const ppid_at = 16;
    /// `struct vnode_fdinfowithpath`, and where its path is.
    const vnode_size = 1200;
    const path_at = 176;
    /// `PROC_FLAG_EXEC` of `pbi_flags`, the first member of `proc_bsdinfo`.
    const PROC_FLAG_EXEC: u32 = 0x4000;

    fn forked(pid: i32) ?bool {
        var info: [bsdinfo_size]u8 = undefined;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, info.len) != info.len) return null;
        return std.mem.readInt(u32, info[0..4], .native) & PROC_FLAG_EXEC == 0;
    }

    fn group(pgrp: lib_posix.pid_t, out: []Process) ?[]Process {
        var list: [group_max]c_int = undefined;
        const bytes = proc_listpids(PROC_PGRP_ONLY, @intCast(pgrp), &list, @sizeOf(@TypeOf(list)));
        if (bytes <= 0) return null;
        const count = @as(usize, @intCast(bytes)) / @sizeOf(c_int);
        if (count >= list.len) return null;
        var n: usize = 0;
        for (list[0..count]) |pid| {
            if (pid <= 0 or n == out.len) continue;
            var info: [bsdinfo_size]u8 = undefined;
            if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, info.len) != info.len) {
                // A process of another user (root) still runs, so the job is
                // unknown. One that ended since the list was read is not.
                if (kill(pid, 0) == 0 or std.c._errno().* == @intFromEnum(std.c.E.PERM)) return null;
                continue;
            }
            out[n] = .{ .pid = pid, .parent = std.mem.readInt(i32, info[ppid_at..][0..4], .native) };
            n += 1;
        }
        return out[0..n];
    }

    fn isTerminal(pid: i32, fd: i32) bool {
        var info: [vnode_size]u8 = undefined;
        if (proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &info, info.len) != info.len) return false;
        return terminalPath(std.mem.sliceTo(info[path_at..], 0));
    }
};

const linux = struct {
    /// `PF_FORKNOEXEC` of the flags in `/proc/<pid>/stat`.
    const PF_FORKNOEXEC: u32 = 0x40;

    fn forked(pid: i32) ?bool {
        var buf: [512]u8 = undefined;
        const stat = parseStat(readStat(pid, &buf) orelse return null) orelse return null;
        return stat.flags & PF_FORKNOEXEC != 0;
    }

    /// `/proc/<pid>/stat` in `buf`.
    fn readStat(pid: i32, buf: []u8) ?[]const u8 {
        var path: [32]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/stat", .{pid}, 0) catch return null;
        const fd = std.c.open(z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) return null;
        defer _ = std.c.close(fd);
        const len = lib_posix.read(fd, buf) catch return null;
        return buf[0..len];
    }

    fn group(pgrp: lib_posix.pid_t, out: []Process) ?[]Process {
        const dir = std.c.opendir("/proc") orelse return null;
        defer _ = std.c.closedir(dir);
        var n: usize = 0;
        while (std.c.readdir(dir)) |entry| {
            const name = std.mem.sliceTo(&entry.name, 0);
            const pid = std.fmt.parseInt(i32, name, 10) catch continue;
            var buf: [512]u8 = undefined;
            const stat = parseStat(readStat(pid, &buf) orelse continue) orelse continue;
            if (stat.group != pgrp) continue;
            if (n == out.len) return null;
            out[n] = .{ .pid = pid, .parent = stat.parent };
            n += 1;
        }
        return out[0..n];
    }

    fn isTerminal(pid: i32, fd: i32) bool {
        var path: [48]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&path, "/proc/{d}/fd/{d}", .{ pid, fd }, 0) catch return false;
        var target: [256]u8 = undefined;
        const len = std.c.readlink(z, &target, target.len);
        if (len <= 0) return false;
        return terminalPath(target[0..@intCast(len)]);
    }
};

/// The parent, the group and the flags in `/proc/<pid>/stat`: the second,
/// third and seventh fields after the name, which can hold spaces and
/// parentheses.
pub fn parseStat(text: []const u8) ?struct { parent: i32, group: i32, flags: u32 } {
    const end = std.mem.findScalarLast(u8, text, ')') orelse return null;
    var words = std.mem.tokenizeScalar(u8, text[end + 1 ..], ' ');
    _ = words.next() orelse return null;
    const parent = std.fmt.parseInt(i32, words.next() orelse return null, 10) catch return null;
    const group = std.fmt.parseInt(i32, words.next() orelse return null, 10) catch return null;
    // The session, the terminal and its group are between.
    for (0..3) |_| _ = words.next() orelse return null;
    const flags = std.fmt.parseInt(u32, words.next() orelse return null, 10) catch return null;
    return .{ .parent = parent, .group = group, .flags = flags };
}

const testing = std.testing;

test "job: the processes whose parent is not in the group" {
    var out: [processes_max]i32 = undefined;
    // A pipeline of two commands of the shell (7), one with a child.
    const group = [_]Process{
        .{ .pid = 21, .parent = 7 },
        .{ .pid = 22, .parent = 21 },
        .{ .pid = 20, .parent = 7 },
    };
    try testing.expectEqualSlices(i32, &.{ 20, 21 }, roots(&group, &out).?);
    try testing.expectEqual(null, roots(&.{}, &out));
    var one: [1]i32 = undefined;
    try testing.expectEqual(null, roots(&group, &one));
}

test "job: the stat line gives the parent and the group" {
    const stat = parseStat("42 (a ) b) S 7 40 40 34816 40 4194368 0").?;
    try testing.expectEqual(7, stat.parent);
    try testing.expectEqual(40, stat.group);
    try testing.expectEqual(4194368, stat.flags);
}

test "job: only a terminal device is a terminal" {
    try testing.expect(terminalPath("/dev/ttys003"));
    try testing.expect(terminalPath("/dev/pts/4"));
    try testing.expect(!terminalPath("/dev/null"));
    try testing.expect(!terminalPath("pipe:[1234]"));
}

extern "c" fn getpgrp() c_int;
extern "c" fn pause() c_int;

test "job: a child that did not exec is a copy" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return;
    // The test runner did exec.
    try testing.expectEqual(false, forked(std.c.getpid()));
    const child = std.c.fork();
    try testing.expect(child >= 0);
    if (child == 0) {
        _ = pause();
        std.c._exit(0);
    }
    defer {
        _ = std.c.kill(child, .KILL);
        _ = std.c.waitpid(child, null, 0);
    }
    try testing.expectEqual(true, forked(child));
}

test "job: the group of this process has a root" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return;
    var out: [processes_max]i32 = undefined;
    const found = pids(getpgrp(), &out) orelse return;
    try testing.expect(found.len > 0);
}
