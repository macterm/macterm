//! The debug verbs of v1 that the e2e suite uses: `project memory`, `pane
//! password`, `pane copy-mode` and `pane read-only`. Each one is an app
//! action that the server relays to the app (`project.memory`,
//! `pane.password`, `pane.copy_mode`, `pane.read_only`). Only a Debug build
//! of the app has them: a Release build answers `unknown_method`. So help
//! does not show them. They print the text and the JSON of v1.

const std = @import("std");
const cli = @import("cli.zig");
const command = @import("command.zig");
const client = @import("client.zig");
const output = @import("output.zig");
const panes = @import("panes.zig");
const m = @import("../protocol/messages.zig");

const Command = command.Command;
const Option = command.Option;
const Context = cli.Context;
const Error = error{ OutOfMemory, WriteFailed };

pub const project_memory_command: Command = .{
    .name = "memory",
    .abstract = "[debug] Read a project's memory, or change it.",
    .hidden = true,
    .options = &([_]Option{
        .{ .names = &.{"--set"}, .value = "set", .abstract = "on or off (the setting), or forget (delete this project's records)." },
        .{ .names = &.{"--panel"}, .value = "panel", .abstract = "show or hide the key window's project memory panel." },
        .{ .names = &.{"--summary"}, .value = "summary", .abstract = "write: write the summary now, as the panel's button does." },
    } ++ cli.connection_options),
    .arguments = &.{.{ .name = "project", .abstract = "Project name, UUID, or index." }},
};

pub const pane_password_command: Command = .{
    .name = "password",
    .abstract = "[debug] Read a pane's password-prompt state, or answer its bubble.",
    .hidden = true,
    .options = &([_]Option{
        .{ .names = &.{"--answer"}, .value = "answer", .abstract = "Answer the bubble: accept (Save/Update), dismiss, or autofill." },
    } ++ cli.target_and_connection),
};

pub const pane_copy_mode_command: Command = .{
    .name = "copy-mode",
    .abstract = "[debug] Read a pane's copy-mode state, or enter or exit the mode.",
    .hidden = true,
    .options = &([_]Option{
        .{ .names = &.{"--keymap"}, .value = "keymap", .abstract = "The keymap for enter: helix or vim. The default is the setting." },
    } ++ cli.target_and_connection),
    .arguments = &.{.{ .name = "action", .abstract = "enter or exit. Omit it to read the state.", .optional = true }},
};

pub const pane_read_only_command: Command = .{
    .name = "read-only",
    .abstract = "[debug] Toggle read-only on a pane. Read the state with pane inspect.",
    .hidden = true,
    .options = &cli.target_and_connection,
};

/// The verbs of this file, for the list of verbs that a Release app does
/// not have.
pub const commands = [_]*const Command{ &project_memory_command, &pane_password_command, &pane_copy_mode_command, &pane_read_only_command };

/// Runs `parsed` when it is a verb of this file.
pub fn run(ctx: Context, parsed: command.Parsed) Error!?u8 {
    const c = parsed.command();
    if (c == &project_memory_command) return try projectMemory(ctx, parsed);
    if (c == &pane_password_command) return try panePassword(ctx, parsed);
    if (c == &pane_copy_mode_command) return try paneCopyMode(ctx, parsed);
    if (c == &pane_read_only_command) return try paneReadOnly(ctx, parsed);
    return null;
}

/// The result of an app action, or the exit code after the error is
/// printed: 2 when no app answers.
fn Reply(comptime M: type) type {
    return union(enum) { ok: M.Result, exit: u8 };
}

fn ask(ctx: Context, conn: *client.Connection, comptime M: type, args: M.Args) Error!Reply(M) {
    return switch (conn.request(M, args) catch |err| return .{ .exit = try cli.requestFailed(ctx, conn.*, err) }) {
        .ok => |r| .{ .ok = r },
        .err => |e| .{ .exit = try cli.appError(ctx, e) },
    };
}

/// `{"<key>": value}` as v1's `--json` printed it.
fn writeData(ctx: Context, key: []const u8, value: std.json.Value) Error!void {
    var data: std.json.ObjectMap = .empty;
    try data.put(ctx.arena, key, value);
    try output.writeJson(ctx.arena, ctx.out, .{ .object = data });
}

// ── pane password ───────────────────────────────────────────────────────────

/// v1's `ControlPasswordState`.
pub const PasswordState = struct {
    phase: []const u8,
    prompt: ?[]const u8 = null,
    command: ?[]const u8 = null,
    saved: bool,
    bubble: ?[]const u8 = null,
};

fn panePassword(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try cli.resolveTarget(ctx, &conn, parsed, false)) orelse return 1;
    const p = switch (try ask(ctx, &conn, m.PanePassword, .{ .id = target.session, .answer = parsed.value("--answer") })) {
        .ok => |r| r.password,
        .exit => |code| return code,
    };
    const state: PasswordState = .{ .phase = p.phase, .prompt = p.prompt, .command = p.command, .saved = p.saved, .bubble = p.bubble };
    try printPassword(ctx, state, parsed.flag("--json"));
    return 0;
}

pub fn printPassword(ctx: Context, state: PasswordState, json: bool) Error!void {
    if (json) return writeData(ctx, "password", try cli.toJson(ctx.arena, state));
    try writePassword(ctx.out, state);
}

/// v1's `renderPassword`.
fn writePassword(w: *std.Io.Writer, s: PasswordState) std.Io.Writer.Error!void {
    try w.print("phase={s} saved={} bubble={s}", .{ s.phase, s.saved, s.bubble orelse "none" });
    if (s.prompt) |prompt| try w.print(" prompt={s}", .{prompt});
    if (s.command) |c| try w.print(" command={s}", .{c});
    try w.writeByte('\n');
}

// ── pane copy-mode ──────────────────────────────────────────────────────────

/// v1's `ControlCopyModeState`.
pub const CopyModeState = struct {
    active: bool,
    selectMode: bool,
    selection: ?[]const u8 = null,
};

fn paneCopyMode(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try cli.resolveTarget(ctx, &conn, parsed, false)) orelse return 1;
    const action: ?[]const u8 = if (parsed.positionals.len > 0) parsed.positionals[0] else null;
    const args: m.PaneCopyMode.Args = .{ .id = target.session, .action = action, .keymap = parsed.value("--keymap") };
    const c = switch (try ask(ctx, &conn, m.PaneCopyMode, args)) {
        .ok => |r| r.copy_mode,
        .exit => |code| return code,
    };
    const state: CopyModeState = .{ .active = c.active, .selectMode = c.select_mode, .selection = c.selection };
    try printCopyMode(ctx, state, parsed.flag("--json"));
    return 0;
}

/// v1's `renderCopyMode`, or the JSON.
pub fn printCopyMode(ctx: Context, state: CopyModeState, json: bool) Error!void {
    if (json) return writeData(ctx, "copyMode", try cli.toJson(ctx.arena, state));
    try ctx.out.print("active={} select={}", .{ state.active, state.selectMode });
    if (state.selection) |selection| try ctx.out.print(" selection={s}", .{selection});
    try ctx.out.writeByte('\n');
}

// ── pane read-only ──────────────────────────────────────────────────────────

/// v1 answered the pane's row. libghostty changes the mode later, so the
/// row does not show it: `pane inspect` does.
fn paneReadOnly(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try cli.resolveTarget(ctx, &conn, parsed, true)) orelse return 1;
    switch (try ask(ctx, &conn, m.PaneReadOnly, .{ .id = target.session })) {
        .ok => {},
        .exit => |code| return code,
    }
    const rows: []const cli.PaneRow = if (target.row) |row| &.{row} else &.{};
    try cli.writePanes(ctx, rows, parsed.flag("--json"));
    return 0;
}

// ── project memory ──────────────────────────────────────────────────────────

/// v1's `ControlMemoryState`.
pub const MemoryState = struct {
    const Entry = struct {
        command: ?[]const u8 = null,
        directory: ?[]const u8 = null,
        exitCode: ?i64 = null,
        failureTail: ?[]const u8 = null,
    };
    const Action = struct { kind: []const u8, title: []const u8, command: []const u8 };
    const Summary = struct { phase: []const u8, text: []const u8 };

    recording: bool,
    entries: []const Entry,
    unresolvedFailure: ?[]const u8 = null,
    actions: []const Action,
    summary: ?Summary = null,
};

fn memoryState(a: std.mem.Allocator, s: m.MemoryState) error{OutOfMemory}!MemoryState {
    const entries = try a.alloc(MemoryState.Entry, s.entries.len);
    for (s.entries, entries) |e, *out| out.* = .{ .command = e.command, .directory = e.directory, .exitCode = e.exit_code, .failureTail = e.failure_tail };
    const actions = try a.alloc(MemoryState.Action, s.actions.len);
    for (s.actions, actions) |x, *out| out.* = .{ .kind = x.kind, .title = x.title, .command = x.command };
    return .{
        .recording = s.recording,
        .entries = entries,
        .unresolvedFailure = s.unresolved_failure,
        .actions = actions,
        .summary = if (s.summary) |x| .{ .phase = x.phase, .text = x.text } else null,
    };
}

fn projectMemory(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (conn.request(m.StateSubscribe, .{ .status_read = false }) catch |err| return cli.requestFailed(ctx, conn, err)) {
        .ok => |r| r,
        .err => |e| return cli.appError(ctx, e),
    };
    const data = state.model orelse {
        try output.writeError(ctx.err, "this server has no model", null);
        return 1;
    };
    const project = switch (try panes.resolveProject(ctx.arena, &data, parsed.positionals[0])) {
        .found => |p| p,
        .failed => |f| {
            try output.writeError(ctx.err, f.message, f.action);
            return 1;
        },
    };
    const args: m.ProjectMemory.Args = .{
        .project = try ctx.arena.dupe(u8, project.id.text),
        .set = parsed.value("--set"),
        .panel = parsed.value("--panel"),
        .summary = parsed.value("--summary"),
    };
    const memory = try memoryState(ctx.arena, switch (try ask(ctx, &conn, m.ProjectMemory, args)) {
        .ok => |r| r.memory,
        .exit => |code| return code,
    });
    try printMemory(ctx, memory, parsed.flag("--json"));
    return 0;
}

pub fn printMemory(ctx: Context, state: MemoryState, json: bool) Error!void {
    if (json) return writeData(ctx, "memory", try cli.toJson(ctx.arena, state));
    try writeMemory(ctx.out, state);
}

/// v1's `renderMemory`.
fn writeMemory(w: *std.Io.Writer, s: MemoryState) std.Io.Writer.Error!void {
    try w.print("recording={} entries={d}\n", .{ s.recording, s.entries.len });
    for (s.entries) |e| {
        if (e.exitCode) |code| try w.print("{d}", .{code}) else try w.writeByte('?');
        try w.print("\t{s}\n", .{e.command orelse "-"});
    }
    if (s.unresolvedFailure) |failure| try w.print("unresolved: {s}\n", .{failure});
    for (s.actions) |x| try w.print("action[{s}]: {s}\n", .{ x.kind, x.command });
    if (s.summary) |x| try w.print("summary[{s}]: {s}\n", .{ x.phase, x.text });
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

test "the text of the password state is v1's" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writePassword(&out.writer, .{ .phase = "idle", .saved = false });
    try writePassword(&out.writer, .{ .phase = "prompting", .prompt = "Password:", .command = "sudo", .saved = true, .bubble = "autofill" });
    try testing.expectEqualStrings(
        \\phase=idle saved=false bubble=none
        \\phase=prompting saved=true bubble=autofill prompt=Password: command=sudo
        \\
    , out.written());
}

test "the text of the memory is v1's" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try writeMemory(&out.writer, .{
        .recording = true,
        .entries = &.{ .{ .command = "make", .exitCode = 2 }, .{} },
        .unresolvedFailure = "make",
        .actions = &.{.{ .kind = "rerun", .title = "Run Again", .command = "make" }},
        .summary = .{ .phase = "done", .text = "It builds." },
    });
    try testing.expectEqualStrings("recording=true entries=2\n2\tmake\n?\t-\nunresolved: make\naction[rerun]: make\nsummary[done]: It builds.\n", out.written());
}
