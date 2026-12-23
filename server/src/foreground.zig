//! Foreground reports: the daemon tells a client that asked which process
//! group holds its pty, each time that changes.
//!
//! A GUI frontend over a remote session (Macterm) names the tab after the
//! foreground process, warns before it closes a pane whose program is still
//! running, and shows a logo for a coding agent. Without this it had to
//! ask the host over a separate ssh connection every few seconds, and the
//! answer was a round trip old: when an agent quit, the shell's prompt
//! title arrived while the last answer still said the agent was in front.
//!
//! The daemon reads the pty's foreground process group before it forwards
//! each chunk of output (and on a timer, for a program that is silent), and
//! sends `Tag.Foreground` to every client that subscribed. The client writes
//! the report into its stdout as an APC sequence, `ESC _ <report> ESC \`,
//! in front of the output it precedes. The order is the point: a report
//! that the shell is back always lands before the shell's prompt. APC
//! because no keyboard produces one, a terminal that does not know it
//! discards it, and it rides the client's own connection.
//!
//! Only a client started with `ZMX_FOREGROUND_EVENTS` in its environment
//! subscribes and writes the sequence, so no other terminal ever sees it.
//! The daemon removes the variable in the child that execs the session's
//! shell, so a shell in the session does not inherit it: a nested
//! `zmx _internal connect` would otherwise report its own session's foreground into
//! the outer one. No zmx process that goes on running removes it: zig's
//! `std.Io` caches the environment block at startup, and its next scan of a
//! block that `unsetenv` shortened panics.
//!
//! The report is `zmx;foreground;<idle>;<shell>;<comm>;<args>`:
//!   - `idle` is `1` when the foreground group is the session's own shell
//!     (the group of the process the daemon spawned), `0` otherwise. It is
//!     the host's verdict, so the frontend needs no shell database.
//!   - `shell` is `1` when the leader is listed in the host's `/etc/shells`, `0`
//!     when it is not, and empty when the host has no `/etc/shells`. A
//!     terminal multiplexer never counts (Debian lists tmux and screen).
//!   - `comm` is the process name: the executable path on macOS, the kernel
//!     `comm` on Linux. When a shell of `/etc/shells` that is not the
//!     session's shell runs a script, `comm` is the path of the script
//!     (`scriptPath`): `man` is a `/bin/sh` script, so the tab says `man`,
//!     not `sh`. `shell` stays the verdict for the leader, the shell.
//!     When sudo leads, `comm` is the name of the command that sudo runs
//!     (`sudoCommand`), then of the script if that command is a shell.
//!   - The last field, `args`, is the command line of the leader, or, when
//!     `comm` names the command of a sudo whose command line cannot be read
//!     (macOS), the path of that sudo. `comm` and `args`
//!     have every control byte replaced by a space, `comm` has `;` replaced
//!     too, and `args` is cut at `args_max`, so the sequence always ends
//!     where the client ends it.
//!
//! On a platform with no process reader (`supported` is false) the daemon
//! never reports, and a frontend falls back to whatever it did before.
const std = @import("std");
const builtin = @import("builtin");
const lib_posix = @import("posix.zig");

/// Set in the client's environment to subscribe. Any value.
pub const env_var = "ZMX_FOREGROUND_EVENTS";

/// How often the daemon reads the foreground group while a client is
/// subscribed and no output wakes it: a program that takes the pty and
/// prints nothing (`sleep`, a quiet build) is reported within this.
pub const poll_interval_ms: i32 = 500;

/// Where the daemon can read a process by its pid.
pub const supported = builtin.os.tag == .macos or builtin.os.tag == .linux;

pub const prefix = "zmx;foreground;";
pub const comm_max = 512;
pub const args_max = 1024;
/// A buffer this long holds any report `write` produces.
pub const report_max = prefix.len + 4 + comm_max + 1 + args_max;

pub const Report = struct {
    idle: bool,
    /// null: the host has no `/etc/shells` to ask.
    shell: ?bool,
    comm: []const u8,
    args: []const u8,
};

/// Formats a report into `buf` (at least `report_max` long) and returns it.
pub fn write(buf: []u8, report: Report) []const u8 {
    std.debug.assert(buf.len >= report_max);
    var n: usize = 0;
    n += copy(buf[n..], prefix);
    n += copy(buf[n..], if (report.idle) "1;" else "0;");
    n += copy(buf[n..], if (report.shell) |s| (if (s) "1;" else "0;") else ";");
    n += copyField(buf[n..], report.comm, comm_max, true);
    n += copy(buf[n..], ";");
    n += copyField(buf[n..], report.args, args_max, false);
    return buf[0..n];
}

fn copy(dst: []u8, src: []const u8) usize {
    @memcpy(dst[0..src.len], src);
    return src.len;
}

/// Copies `src` cut at `max` bytes, backing off a UTF-8 continuation byte
/// so a multibyte character is never split, with every control byte (and
/// `;` when `no_semicolon`) replaced by a space.
fn copyField(dst: []u8, src: []const u8, max: usize, no_semicolon: bool) usize {
    var len = @min(src.len, max);
    while (len > 0 and len < src.len and isUtf8Continuation(src[len])) : (len -= 1) {}
    for (src[0..len], 0..) |c, i| {
        dst[i] = if (c < 0x20 or c == 0x7f or (no_semicolon and c == ';')) ' ' else c;
    }
    return len;
}

fn isUtf8Continuation(byte: u8) bool {
    return byte >= 0x80 and byte <= 0xBF;
}

/// Whether `comm` names a shell of this host: its basename, without the
/// login `-`, ends a line of `/etc/shells`. A multiplexer never counts,
/// whatever the file says, because `tmux attach` is a program to report.
pub fn isListedShell(etc_shells: []const u8, comm: []const u8) bool {
    var base = comm;
    if (std.mem.lastIndexOfScalar(u8, base, '/')) |i| base = base[i + 1 ..];
    if (base.len > 0 and base[0] == '-') base = base[1..];
    if (base.len == 0) return false;
    for ([_][]const u8{ "tmux", "screen", "zellij" }) |mux| {
        if (std.mem.eql(u8, base, mux)) return false;
    }
    var lines = std.mem.splitScalar(u8, etc_shells, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line.len > base.len and line[line.len - base.len - 1] == '/' and
            std.mem.endsWith(u8, line, base))
        {
            return true;
        }
    }
    return false;
}

/// The script that a shell runs, from its command line (`argv`, a NUL
/// between two arguments, the shell first), or null. It fails closed: null
/// for a login shell (`-zsh`), an empty or `-` argument, and every option
/// that it does not know. Only a POSIX shell (`posix_shells`) may have
/// options before the script: `--`, and clusters of letters that take no
/// value (`no_value_flags`: `-e`, `-eux`, `+x`). So `-c`, `-s`, `-i`, `-l`,
/// `-o pipefail` and every long option give null. A shell that is not POSIX
/// (fish, nu, tcsh) names a script only as its first argument. The app's
/// `ProcessInspector.scriptPath(ofShellInvocation:)` has the same rule, and
/// `fixtures/shell_script.json` holds the cases of the two.
pub fn scriptPath(argv: []const u8) ?[]const u8 {
    var words = std.mem.splitScalar(u8, argv, 0);
    const shell = words.first();
    if (shell.len > 0 and shell[0] == '-') return null;
    const posix = isPosixShell(std.fs.path.basename(shell));
    while (words.next()) |word| {
        if (word.len == 0 or std.mem.eql(u8, word, "-")) return null;
        if (word[0] != '-' and word[0] != '+') return word;
        if (!posix) return null;
        if (std.mem.eql(u8, word, "--")) {
            const script = words.next() orelse return null;
            return if (script.len > 0) script else null;
        }
        if (word.len < 2) return null;
        for (word[1..]) |c| {
            if (std.mem.indexOfScalar(u8, no_value_flags, c) == null) return null;
        }
    }
    return null;
}

/// The shells whose options are the POSIX `sh` options.
const posix_shells = [_][]const u8{ "sh", "bash", "rbash", "zsh", "dash", "ash", "ksh", "ksh93", "mksh", "yash" };

/// The option letters of a POSIX shell that take no value and do not
/// change what the shell runs (not `c`, `s`, `i`, `l` or `o`).
const no_value_flags = "abefhkmnptuvxBCEHPT";

fn isPosixShell(name: []const u8) bool {
    for (posix_shells) |s| {
        if (std.mem.eql(u8, name, s)) return true;
    }
    return false;
}

/// The process that sudo runs for `leader`, or null when `leader` is not
/// sudo, or runs no command yet: it asks for the password. With `use_pty`,
/// sudo runs the command on a second pty under a second sudo process, and
/// without it the command is sudo's own child. So this goes from each sudo to
/// its only child, to the first process that is not sudo. That also gives the
/// command of a sudo that sudo runs. It fails closed: null for a sudo with
/// more than one child, or one that cannot be read. `processes` has
/// `isSudo(pid)` and `onlyChild(pid)` (`LiveProcesses`). The app's
/// `ProcessInspector.sudoCommand(of:isSudo:onlyChild:)` has the same rule,
/// and `fixtures/sudo_command.json` holds the cases of the two.
pub fn sudoCommand(leader: lib_posix.pid_t, processes: anytype) ?lib_posix.pid_t {
    var pid = leader;
    for (0..sudo_depth_max) |depth| {
        const is_sudo = processes.isSudo(pid) orelse return null;
        if (!is_sudo) return if (depth == 0) null else pid;
        pid = processes.onlyChild(pid) orelse return null;
    }
    return null;
}

/// How many processes `sudoCommand` reads: a chain that changes while it is
/// read must end.
const sudo_depth_max = 16;

/// The name and the command line that a report gives for the leader of the
/// foreground group. `command` is the process that sudo runs
/// (`sudoCommand`). A shell that runs a script is named by the script
/// (`man` is a `/bin/sh` script on macOS), and the session's own shell
/// (`idle`) keeps its name. `args` is the leader's. When the leader is sudo
/// and its arguments cannot be read (macOS, root's process), `args` is
/// its path: it says that the program in front is sudo, not `comm`. The
/// fields are slices of the arguments, and the `args` have a NUL between
/// two arguments, as `scriptPath` needs them.
pub fn displayed(leader: Process, command: ?Process, idle: bool, etc_shells: ?[]const u8) Process {
    const named = command orelse leader;
    var shown: Process = .{ .comm = named.comm, .args = leader.args };
    if (command != null and leader.args.len == 0) shown.args = leader.comm;
    if (idle) return shown;
    if (etc_shells) |shells| {
        if (isListedShell(shells, named.comm)) {
            if (scriptPath(named.args)) |script| shown.comm = script;
        }
    }
    return shown;
}

/// The process table of this host, for `sudoCommand`. sudo and its command
/// run as another user, so this reads only what every user can read.
pub const LiveProcesses = struct {
    /// Whether the program of `pid` is named `sudo`. null when it cannot be
    /// read.
    pub fn isSudo(_: LiveProcesses, pid: lib_posix.pid_t) ?bool {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const comm = readComm(pid, &buf) orelse return null;
        return std.mem.eql(u8, std.fs.path.basename(comm), "sudo");
    }

    /// The child of `pid`, or null when it has none, has more than one, or
    /// cannot be read. Linux lists the children only in a kernel with
    /// `CONFIG_PROC_CHILDREN`, which the usual distributions have.
    pub fn onlyChild(_: LiveProcesses, pid: lib_posix.pid_t) ?lib_posix.pid_t {
        switch (builtin.os.tag) {
            .macos => {
                var pids: [2]c_int = undefined;
                const n = macos.proc_listpids(macos.PROC_PPID_ONLY, @intCast(pid), &pids, @sizeOf(@TypeOf(pids)));
                return if (n == @sizeOf(c_int)) @intCast(pids[0]) else null;
            },
            .linux => {
                var path_buf: [64]u8 = undefined;
                const path = std.fmt.bufPrint(&path_buf, "/proc/{d}/task/{d}/children", .{ pid, pid }) catch return null;
                var buf: [64]u8 = undefined;
                return parseOnlyChild(readFile(path, &buf) orelse return null);
            },
            else => return null,
        }
    }
};

/// The pid of a `/proc/<pid>/task/<tid>/children` file that has one.
fn parseOnlyChild(raw: []const u8) ?lib_posix.pid_t {
    var words = std.mem.tokenizeAny(u8, raw, " \n");
    const child = words.next() orelse return null;
    if (words.next() != null) return null;
    return std.fmt.parseInt(lib_posix.pid_t, child, 10) catch null;
}

/// Reads `/etc/shells` into `buf`, or null when the host has none (or it
/// is unreadable, which means the same to a report).
pub fn readEtcShells(buf: []u8) ?[]const u8 {
    return readFile("/etc/shells", buf);
}

pub const Process = struct {
    comm: []const u8,
    args: []const u8,
};

/// Reads the name and command line of `pid`. `comm_buf` and `args_buf`
/// receive the fields; `scratch` is for the raw kernel data. On macOS that
/// data holds the environment too, and a process whose data is longer than
/// `scratch` is read into a buffer from `gpa`. null when the process is
/// gone or cannot be read; a process whose command line alone cannot be
/// read gets an empty `args`. On Linux, a process that runs `exec` gets
/// its new `comm` first. The kernel sets the argument range (`arg_start`)
/// after it sets the name. So one read can give the new name with an
/// empty `args`, and the next read gives both. `sep` goes between two
/// arguments: a space for a report, NUL to split them again.
pub fn readProcess(gpa: std.mem.Allocator, pid: lib_posix.pid_t, comm_buf: []u8, args_buf: []u8, scratch: []u8, sep: u8) ?Process {
    const comm = readComm(pid, comm_buf) orelse return null;
    switch (builtin.os.tag) {
        .macos => return .{ .comm = comm, .args = macos.procArgs(gpa, pid, args_buf, scratch, sep) },
        .linux => {
            var path_buf: [64]u8 = undefined;
            const cmdline_path = std.fmt.bufPrint(&path_buf, "/proc/{d}/cmdline", .{pid}) catch return null;
            const args = if (readFile(cmdline_path, scratch)) |raw| joinCmdline(raw, args_buf, sep) else "";
            return .{ .comm = comm, .args = args };
        },
        else => {
            _ = .{ gpa, args_buf, scratch, sep };
            return null;
        },
    }
}

/// The name of `pid`: the executable path on macOS, the kernel `comm` on
/// Linux. null when the process is gone or cannot be read.
fn readComm(pid: lib_posix.pid_t, buf: []u8) ?[]const u8 {
    switch (builtin.os.tag) {
        .macos => {
            const n = macos.proc_pidpath(@intCast(pid), buf.ptr, @intCast(buf.len));
            return if (n > 0) buf[0..@intCast(n)] else null;
        },
        .linux => {
            var path_buf: [64]u8 = undefined;
            const path = std.fmt.bufPrint(&path_buf, "/proc/{d}/comm", .{pid}) catch return null;
            const comm = std.mem.trimEnd(u8, readFile(path, buf) orelse return null, "\n");
            return if (comm.len > 0) comm else null;
        },
        else => return null,
    }
}

/// The parent of `pid`, or null when it cannot be read. On macOS only: a
/// session finds the shell under login(1) with it, and only macOS starts a
/// shell that way.
pub fn parentPid(pid: lib_posix.pid_t) ?lib_posix.pid_t {
    if (builtin.os.tag != .macos) return null;
    var info: macos.ShortBsdInfo = undefined;
    const n = macos.proc_pidinfo(@intCast(pid), macos.PROC_PIDT_SHORTBSDINFO, 0, &info, @sizeOf(macos.ShortBsdInfo));
    if (n != @sizeOf(macos.ShortBsdInfo) or info.pid != pid) return null;
    return @intCast(info.ppid);
}

/// Whether `pid` runs login(1): its executable is a file named `login`.
/// null when it cannot be read. On macOS only, as `parentPid`.
pub fn runsLogin(pid: lib_posix.pid_t) ?bool {
    if (builtin.os.tag != .macos) return null;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = macos.proc_pidpath(@intCast(pid), &buf, buf.len);
    if (n <= 0) return null;
    return std.mem.eql(u8, std.fs.path.basename(buf[0..@intCast(n)]), "login");
}

const macos = struct {
    const PROC_PIDT_SHORTBSDINFO: c_int = 13;
    /// `struct proc_bsdshortinfo` of <sys/proc_info.h>.
    const ShortBsdInfo = extern struct {
        pid: u32,
        ppid: u32,
        pgid: u32,
        status: u32,
        comm: [16]u8,
        flags: u32,
        uid: u32,
        gid: u32,
        ruid: u32,
        rgid: u32,
        svuid: u32,
        svgid: u32,
        rfu: u32,
    };
    extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: *anyopaque, buffersize: c_int) c_int;
    /// The children of a process, of any user (<sys/proc_info.h>).
    const PROC_PPID_ONLY: u32 = 6;
    extern "c" fn proc_listpids(type: u32, typeinfo: u32, buffer: *anyopaque, buffersize: c_int) c_int;
    const CTL_KERN: c_int = 1;
    const KERN_PROCARGS2: c_int = 49;
    extern "c" fn proc_pidpath(pid: c_int, buffer: [*]u8, buffersize: u32) c_int;

    /// The command line of `pid` from `KERN_PROCARGS2`, or "" when it
    /// cannot be read. The data holds the environment after the arguments,
    /// and the kernel fills a buffer that is too short from the end of the
    /// data, so the size is asked first. The buffer is one byte longer than
    /// that size: a read that fills it was cut short (the process ran a new
    /// program in between), and gets no args rather than wrong ones.
    fn procArgs(gpa: std.mem.Allocator, pid: lib_posix.pid_t, args_buf: []u8, scratch: []u8, sep: u8) []const u8 {
        var mib = [_]c_int{ CTL_KERN, KERN_PROCARGS2, @intCast(pid) };
        var size: usize = 0;
        if (std.c.sysctl(&mib, mib.len, null, &size, null, 0) != 0) return "";
        const heap = if (size >= scratch.len) gpa.alloc(u8, size + 1) catch return "" else null;
        defer if (heap) |h| gpa.free(h);
        const raw = heap orelse scratch;
        var len: usize = raw.len;
        if (std.c.sysctl(&mib, mib.len, @as(*anyopaque, @ptrCast(raw.ptr)), &len, null, 0) != 0) return "";
        if (len == raw.len) return "";
        return parseProcArgs2(raw[0..len], args_buf, sep);
    }
};

/// The command line from a `KERN_PROCARGS2` buffer: the argument count,
/// the executable path, NUL padding, then the arguments, each NUL
/// terminated (the environment follows and is not read). Returns the
/// arguments joined by `sep`, in `out`, cut at its length.
pub fn parseProcArgs2(raw: []const u8, out: []u8, sep: u8) []const u8 {
    if (raw.len < 4) return "";
    const argc = std.mem.readInt(u32, raw[0..4], builtin.cpu.arch.endian());
    var i: usize = 4;
    // The executable path, then its padding.
    while (i < raw.len and raw[i] != 0) : (i += 1) {}
    while (i < raw.len and raw[i] == 0) : (i += 1) {}
    var n: usize = 0;
    var taken: u32 = 0;
    while (taken < argc and i < raw.len) : (taken += 1) {
        const end = std.mem.indexOfScalarPos(u8, raw, i, 0) orelse raw.len;
        if (taken > 0) {
            if (n >= out.len) break;
            out[n] = sep;
            n += 1;
        }
        const take = @min(end - i, out.len - n);
        @memcpy(out[n .. n + take], raw[i .. i + take]);
        n += take;
        if (take < end - i) break;
        i = end + 1;
    }
    return out[0..n];
}

/// The command line from `/proc/<pid>/cmdline`: NUL-separated arguments,
/// joined by `sep`, in `out`, cut at its length.
pub fn joinCmdline(raw: []const u8, out: []u8, sep: u8) []const u8 {
    const trimmed = std.mem.trimEnd(u8, raw, "\x00");
    const n = @min(trimmed.len, out.len);
    for (trimmed[0..n], 0..) |c, i| out[i] = if (c == 0) sep else c;
    return out[0..n];
}

/// Reads as much of a file as fits `buf`. null when it cannot be opened.
fn readFile(path: []const u8, buf: []u8) ?[]const u8 {
    const fd = lib_posix.open(path, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0) catch return null;
    defer lib_posix.close(fd);
    var n: usize = 0;
    while (n < buf.len) {
        const got = lib_posix.read(fd, buf[n..]) catch return null;
        if (got == 0) break;
        n += got;
    }
    return buf[0..n];
}

const testing = std.testing;

test "foreground: a report has every field in order" {
    var buf: [report_max]u8 = undefined;
    const report = write(&buf, .{ .idle = false, .shell = false, .comm = "/usr/bin/hx", .args = "hx README.md" });
    try testing.expectEqualStrings("zmx;foreground;0;0;/usr/bin/hx;hx README.md", report);
}

test "foreground: an idle shell and an unknown shell verdict" {
    var buf: [report_max]u8 = undefined;
    const report = write(&buf, .{ .idle = true, .shell = null, .comm = "-zsh", .args = "" });
    try testing.expectEqualStrings("zmx;foreground;1;;-zsh;", report);
}

test "foreground: control bytes cannot end the sequence early" {
    var buf: [report_max]u8 = undefined;
    const report = write(&buf, .{
        .idle = false,
        .shell = false,
        .comm = "ev;il\x1b",
        .args = "printf '\x1b\\'; echo \x07",
    });
    try testing.expectEqualStrings("zmx;foreground;0;0;ev il ;printf ' \\'; echo  ", report);
}

test "foreground: a long command line is cut at a character boundary" {
    var buf: [report_max]u8 = undefined;
    var long: [args_max + 8]u8 = undefined;
    @memset(&long, 'a');
    // A three-byte character that starts on the last byte before the cut.
    long[args_max - 1] = 0xE2;
    long[args_max] = 0x82;
    long[args_max + 1] = 0xAC;
    const report = write(&buf, .{ .idle = false, .shell = false, .comm = "x", .args = &long });
    try testing.expectEqual(prefix.len + 4 + 1 + 1 + (args_max - 1), report.len);
    try testing.expectEqual(@as(u8, 'a'), report[report.len - 1]);
}

test "foreground: isListedShell matches the basename against /etc/shells" {
    const shells = "# List of acceptable shells\n/bin/sh\n/bin/zsh\n/usr/bin/tmux\n/usr/local/bin/fish\n";
    try testing.expect(isListedShell(shells, "zsh"));
    try testing.expect(isListedShell(shells, "-zsh"));
    try testing.expect(isListedShell(shells, "/bin/zsh"));
    try testing.expect(isListedShell(shells, "fish"));
    try testing.expect(!isListedShell(shells, "sh.py"));
    try testing.expect(!isListedShell(shells, "hx"));
    try testing.expect(!isListedShell(shells, ""));
    // Listed, but a multiplexer is a program to report.
    try testing.expect(!isListedShell(shells, "tmux"));
}

test "foreground: scriptPath passes the fixtures that the app's tests share" {
    const Fixtures = struct {
        script: []const struct { argv: []const []const u8, script: []const u8 },
        none: []const []const []const u8,
    };
    const parsed = try std.json.parseFromSlice(Fixtures, testing.allocator, @embedFile("fixtures/shell_script.json"), .{});
    defer parsed.deinit();
    // An empty list would check nothing.
    try testing.expect(parsed.value.script.len > 0 and parsed.value.none.len > 0);
    for (parsed.value.script) |c| {
        const argv = try std.mem.join(testing.allocator, "\x00", c.argv);
        defer testing.allocator.free(argv);
        try testing.expectEqualStrings(c.script, scriptPath(argv) orelse return error.NoScript);
    }
    for (parsed.value.none) |words| {
        const argv = try std.mem.join(testing.allocator, "\x00", words);
        defer testing.allocator.free(argv);
        try testing.expectEqual(@as(?[]const u8, null), scriptPath(argv));
    }
}

test "foreground: sudoCommand passes the fixtures that the app's tests share" {
    const Table = struct {
        processes: []const Entry,

        /// A process with no name cannot be read.
        const Entry = struct { pid: lib_posix.pid_t, ppid: lib_posix.pid_t, name: ?[]const u8 };

        pub fn isSudo(t: @This(), pid: lib_posix.pid_t) ?bool {
            for (t.processes) |p| if (p.pid == pid) return std.mem.eql(u8, p.name orelse return null, "sudo");
            return null;
        }

        pub fn onlyChild(t: @This(), pid: lib_posix.pid_t) ?lib_posix.pid_t {
            var child: ?lib_posix.pid_t = null;
            for (t.processes) |p| {
                if (p.ppid != pid) continue;
                if (child != null) return null;
                child = p.pid;
            }
            return child;
        }
    };
    const Case = struct { case: []const u8, processes: []const Table.Entry, command: ?lib_posix.pid_t };
    const parsed = try std.json.parseFromSlice([]const Case, testing.allocator, @embedFile("fixtures/sudo_command.json"), .{});
    defer parsed.deinit();
    try testing.expect(parsed.value.len > 0);
    for (parsed.value) |c| {
        errdefer std.debug.print("case: {s}\n", .{c.case});
        const table: Table = .{ .processes = c.processes };
        try testing.expectEqual(c.command, sudoCommand(c.processes[0].pid, table));
    }
}

test "foreground: displayed names sudo by its command, and the command's shell by its script" {
    const shells = "/bin/sh\n/bin/zsh\n";
    const sudo: Process = .{ .comm = "/usr/bin/sudo", .args = "sudo\x00x" };
    const Case = struct { leader: Process, command: ?Process, idle: bool = false, comm: []const u8, args: []const u8 };
    for ([_]Case{
        .{ .leader = sudo, .command = .{ .comm = "/bin/btop", .args = "btop" }, .comm = "/bin/btop", .args = sudo.args },
        // The password prompt.
        .{ .leader = sudo, .command = null, .comm = sudo.comm, .args = sudo.args },
        // Root's processes on macOS: no arguments.
        .{ .leader = .{ .comm = sudo.comm, .args = "" }, .command = .{ .comm = "/bin/btop", .args = "" }, .comm = "/bin/btop", .args = sudo.comm },
        .{ .leader = .{ .comm = sudo.comm, .args = "" }, .command = null, .comm = sudo.comm, .args = "" },
        // The script rule comes after the sudo rule.
        .{ .leader = sudo, .command = .{ .comm = "/bin/sh", .args = "sh\x00./deploy.sh" }, .comm = "./deploy.sh", .args = sudo.args },
        // `sudo -s`.
        .{ .leader = sudo, .command = .{ .comm = "/bin/zsh", .args = "/bin/zsh" }, .comm = "/bin/zsh", .args = sudo.args },
        .{ .leader = .{ .comm = "/bin/sh", .args = "sh\x00x.sh" }, .command = null, .comm = "x.sh", .args = "sh\x00x.sh" },
        // The session's own shell.
        .{ .leader = .{ .comm = "/bin/sh", .args = "sh\x00x.sh" }, .command = null, .idle = true, .comm = "/bin/sh", .args = "sh\x00x.sh" },
    }) |c| {
        const shown = displayed(c.leader, c.command, c.idle, shells);
        try testing.expectEqualStrings(c.comm, shown.comm);
        try testing.expectEqualStrings(c.args, shown.args);
    }
}

test "foreground: a process that is not sudo runs no sudo command" {
    if (!supported) return error.SkipZigTest;
    const live: LiveProcesses = .{};
    try testing.expectEqual(false, live.isSudo(std.c.getpid()).?);
    try testing.expectEqual(null, sudoCommand(std.c.getpid(), live));
}

test "foreground: parseOnlyChild reads one pid" {
    try testing.expectEqual(11667, parseOnlyChild("11667 ").?);
    try testing.expectEqual(null, parseOnlyChild(""));
    try testing.expectEqual(null, parseOnlyChild("11667 11668 "));
}

test "foreground: parseProcArgs2 joins argv after the executable path" {
    var raw: [64]u8 = undefined;
    const argc: u32 = 3;
    std.mem.writeInt(u32, raw[0..4], argc, builtin.cpu.arch.endian());
    const rest = "/usr/bin/hx\x00\x00\x00hx\x00--vsplit\x00README.md\x00TERM=xterm\x00";
    @memcpy(raw[4 .. 4 + rest.len], rest);
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("hx --vsplit README.md", parseProcArgs2(raw[0 .. 4 + rest.len], &out, ' '));
    try testing.expectEqualStrings("hx\x00--vsplit\x00README.md", parseProcArgs2(raw[0 .. 4 + rest.len], &out, 0));
}

test "foreground: parseProcArgs2 cuts at the output buffer" {
    var raw: [32]u8 = undefined;
    std.mem.writeInt(u32, raw[0..4], 2, builtin.cpu.arch.endian());
    const rest = "/bin/x\x00x\x00abcdefgh\x00";
    @memcpy(raw[4 .. 4 + rest.len], rest);
    var out: [5]u8 = undefined;
    try testing.expectEqualStrings("x abc", parseProcArgs2(raw[0 .. 4 + rest.len], &out, ' '));
    try testing.expectEqualStrings("", parseProcArgs2("ab", &out, ' '));
}

test "foreground: parentPid reads the parent of this process" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    try testing.expectEqual(std.c.getppid(), parentPid(std.c.getpid()).?);
}

test "foreground: runsLogin reads the program of a process" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    try testing.expectEqual(false, runsLogin(std.c.getpid()).?);
}

test "foreground: joinCmdline turns NUL separators into spaces" {
    var out: [32]u8 = undefined;
    try testing.expectEqualStrings("hx --vsplit README.md", joinCmdline("hx\x00--vsplit\x00README.md\x00", &out, ' '));
    try testing.expectEqualStrings("", joinCmdline("", &out, ' '));
}
