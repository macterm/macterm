//! `macterm palette exec <shell> <flags…> -- <argv…>`: the runner of a
//! palette `run:` action (`CustomPaletteLaunch` in the app). The app puts it
//! in front of the launch of a new pane, with the command in
//! `MACTERM_PALETTE_COMMAND`. It runs the command through the user's shell
//! (`<shell> <flags…> <trampoline>`), takes the terminal back, and then
//! becomes `<argv…>`, the pane's launch, with no change.
//!
//! The shell is interactive, so it moves the terminal to its own process
//! group, and zsh and bash leave it there when they exit. The runner takes
//! the terminal back (`tcsetpgrp`) before the exec, or the login shell starts
//! in the background and stops. That is why the runner is a program, not a
//! script.

const std = @import("std");
const builtin = @import("builtin");
const cross = @import("cross");
const lib_posix = @import("../posix.zig");
const output = @import("output.zig");

/// The variable that holds the command (`CustomPaletteScript.commandVariable`).
pub const command_variable = "MACTERM_PALETTE_COMMAND";

/// The one line that the shell runs (`CustomPaletteScript.trampoline`).
/// `CustomPaletteLaunchTests` checks that the app has the same text.
pub const trampoline = @embedFile("fixtures/palette-trampoline.txt");

/// The runner's arguments: the shell and its flags, then the argv to exec.
pub const Launch = struct { shell: []const []const u8, exec: []const []const u8 };

/// Reads `<shell> <flags…> -- <argv…>`. Null when they are not in that shape.
pub fn parse(arguments: []const []const u8) ?Launch {
    for (arguments, 0..) |word, i| {
        if (!std.mem.eql(u8, word, "--")) continue;
        if (i == 0 or i + 1 == arguments.len) return null;
        return .{ .shell = arguments[0..i], .exec = arguments[i + 1 ..] };
    }
    return null;
}

/// Runs the command when there is one, then becomes the launch. Returns only
/// when it cannot do that, with the exit code.
pub fn run(arena: std.mem.Allocator, err: *std.Io.Writer, arguments: []const []const u8) error{ OutOfMemory, WriteFailed }!u8 {
    const launch = parse(arguments) orelse {
        try output.writeError(err, "palette exec: expected <shell> <flags…> -- <command…>", null);
        return 2;
    };
    // Zig's start code ignores SIGPIPE, and an ignored signal stays ignored
    // after exec: the command and the shell get the default, as from a shell.
    _ = setSignal(.PIPE, lib_posix.SIG.DFL);
    if (std.c.getenv(command_variable) != null) {
        const argv = try arena.alloc([]const u8, launch.shell.len + 1);
        @memcpy(argv[0..launch.shell.len], launch.shell);
        argv[launch.shell.len] = trampoline;
        try runToCompletion(arena, err, argv);
    }
    // The trampoline read it in its own process. The shell that follows must
    // not see it.
    _ = unsetenv(command_variable);

    try err.flush();
    const argv_z = try argvZ(arena, launch.exec);
    _ = execvp(argv_z[0].?, argv_z.ptr);
    const text = try std.fmt.allocPrint(arena, "palette exec: could not run {s}: {s}", .{ launch.exec[0], std.mem.span(strerror(std.c._errno().*)) });
    try output.writeError(err, text, null);
    return 127;
}

/// Runs `argv` in the foreground and waits for it. ⌃C and ⌃\ are for the
/// command, so the runner ignores them while it runs (an interrupt of
/// `kubectl logs -f` must not close the pane), and the child gets them at
/// their defaults. ⌃Z is off while the command runs: with no job control in
/// front of it, nothing could resume a stopped command, and the pane would
/// freeze. The shell that follows gets the terminal's settings back.
fn runToCompletion(arena: std.mem.Allocator, err: *std.Io.Writer, argv: []const []const u8) error{ OutOfMemory, WriteFailed }!void {
    const argv_z = try argvZ(arena, argv);
    _ = setSignal(.INT, lib_posix.SIG.IGN);
    _ = setSignal(.QUIT, lib_posix.SIG.IGN);

    var saved: cross.termios = undefined;
    const has_terminal = cross.isatty(0) != 0 and cross.tcgetattr(0, &saved) == 0;
    if (has_terminal) {
        var no_suspend = saved;
        no_suspend.c_cc[cross.VSUSP] = vdisable;
        if (@hasDecl(cross, "VDSUSP")) no_suspend.c_cc[cross.VDSUSP] = vdisable;
        _ = cross.tcsetattr(0, cross.TCSANOW, &no_suspend);
    }

    if (lib_posix.fork()) |pid| {
        if (pid == 0) {
            _ = setSignal(.INT, lib_posix.SIG.DFL);
            _ = setSignal(.QUIT, lib_posix.SIG.DFL);
            _ = execvp(argv_z[0].?, argv_z.ptr);
            // The child has the parent's copy of `err`: write past it.
            var buf: [512]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "macterm: palette exec: could not start {s}: {s}\n", .{ argv[0], std.mem.span(strerror(std.c._errno().*)) }) catch buf[0..0];
            _ = std.c.write(2, text.ptr, text.len);
            std.c._exit(127);
        }
        while (true) {
            var status: c_int = 0;
            if (std.c.waitpid(pid, &status, std.c.W.UNTRACED) == -1) {
                if (std.c._errno().* == @backingInt(std.c.E.INTR)) continue;
                break;
            }
            // Stopped all the same: a program that stops itself, as an
            // editor does on its own ⌃Z. Nothing could resume it, so go on,
            // as bash does with a ⌃Z that it cannot use.
            if (!std.c.W.IFSTOPPED(@bitCast(status))) break;
            const foreground = cross.tcgetpgrp(0);
            _ = std.c.kill(if (foreground > 0) -foreground else pid, std.c.SIG.CONT);
        }
    } else |e| {
        const text = try std.fmt.allocPrint(arena, "palette exec: could not start {s}: {s}", .{ argv[0], @errorName(e) });
        try output.writeError(err, text, null);
        try err.flush();
    }

    _ = setSignal(.INT, lib_posix.SIG.DFL);
    _ = setSignal(.QUIT, lib_posix.SIG.DFL);
    if (cross.isatty(0) != 0) {
        // A request from the background raises SIGTTOU, so it is ignored
        // meanwhile.
        const previous = setSignal(.TTOU, lib_posix.SIG.IGN);
        if (has_terminal) _ = cross.tcsetattr(0, cross.TCSANOW, &saved);
        // The runner's process group takes the terminal back.
        _ = cross.tcsetpgrp(0, cross.getpgrp());
        lib_posix.sigaction(.TTOU, &previous, null);
    }
}

/// `_POSIX_VDISABLE`: 0xFF on macOS, 0 on Linux.
const vdisable: cross.cc_t = if (builtin.os.tag.isDarwin()) 0xFF else 0;

fn setSignal(sig: lib_posix.SIG, handler: @TypeOf(lib_posix.SIG.DFL)) lib_posix.Sigaction {
    var old: lib_posix.Sigaction = undefined;
    lib_posix.sigaction(sig, &.{ .handler = .{ .handler = handler }, .mask = lib_posix.sigemptyset(), .flags = 0 }, &old);
    return old;
}

fn argvZ(arena: std.mem.Allocator, argv: []const []const u8) error{OutOfMemory}![:null]?[*:0]const u8 {
    const list = try arena.allocSentinel(?[*:0]const u8, argv.len, null);
    for (argv, list) |word, *z| z.* = try arena.dupeSentinel(u8, word, 0);
    return list;
}

extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn unsetenv(name: [*:0]const u8) c_int;
extern "c" fn strerror(errnum: c_int) [*:0]const u8;

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

test "the runner's arguments are the shell and its flags, then the launch" {
    const l = parse(&.{ "/bin/zsh", "-i", "-l", "-c", "--", "/usr/bin/login", "-flp", "me" }).?;
    try testing.expectEqual(4, l.shell.len);
    try testing.expectEqualStrings("/usr/bin/login", l.exec[0]);
    try testing.expectEqual(3, l.exec.len);
    try testing.expect(parse(&.{ "--", "/bin/sh" }) == null);
    try testing.expect(parse(&.{ "/bin/sh", "--" }) == null);
    try testing.expect(parse(&.{"/bin/sh"}) == null);
}

test "the trampoline runs the command and exits with its status" {
    try testing.expect(std.mem.startsWith(u8, trampoline, "/bin/sh -c '"));
    try testing.expect(!std.mem.endsWith(u8, trampoline, "\n"));
}
