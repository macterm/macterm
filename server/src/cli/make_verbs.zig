//! The verbs of the CLI that make panes (design 011 issue 7c): `project
//! create`, `tab new`, `pane split` and `grid`. A new pane needs what only
//! the app has: its session name, its environment, the start of its
//! command, and for a remote project the check of the folder over the app's
//! ssh. So each verb is an app action (`project.new`, `tab.new`, `pane.new`,
//! `grid`) that the server relays to the app, which makes the panes. The
//! app answers the new ids, and the CLI reads the model and prints the rows
//! as the other model verbs do. `markdown open` (`markdown.open`) makes a
//! pane that shows a Markdown file (design/019 §3), with the options of
//! `pane split`.

const std = @import("std");
const cli = @import("cli.zig");
const command = @import("command.zig");
const client = @import("client.zig");
const output = @import("output.zig");
const panes = @import("panes.zig");
const model_verbs = @import("model_verbs.zig");
const m = @import("../protocol/messages.zig");

const Command = command.Command;
const Option = command.Option;
const Context = cli.Context;
const Error = error{ OutOfMemory, WriteFailed };

const run_option: Option = .{ .names = &.{"--run"}, .value = "run", .abstract = "Command to run in the new pane's shell." };

pub const project_create_command: Command = .{
    .name = "create",
    .abstract = "Add a project for a local directory or a remote spec. Each run adds a new project.",
    .discussion = "The folder must exist. For a remote spec, Macterm connects to the host to check the folder, as a new pane does. It can ask for the login.",
    .options = &([_]Option{
        .{ .names = &.{"--name"}, .value = "name", .abstract = "Display name, with no \">\". The default is the name of the directory." },
        .{ .names = &.{"--parent"}, .value = "parent", .abstract = "Project to put the new project in (name, UUID, or index). The default is the top level." },
        .{ .names = &.{"--select"}, .abstract = "Select the project too." },
        .{ .names = &.{"--skip-folder-check"}, .abstract = "[debug] Do not check the remote directory." },
    } ++ cli.connection_options),
    .arguments = &.{.{ .name = "path", .abstract = "Project directory (absolute or ~-prefixed), or a remote [user@]host:dir." }},
};

pub const tab_new_command: Command = .{
    .name = "new",
    .abstract = "Open a new tab. It becomes active, unless you use --no-focus.",
    .options = &([_]Option{
        .{ .names = &.{"--project"}, .value = "project", .abstract = "Project (name, UUID, or index). The default is the active project." },
        .{ .names = &.{"--run"}, .value = "run", .abstract = "Command to run in the new tab's shell." },
        .{ .names = &.{"--no-focus"}, .abstract = "Start the tab in the background. Do not change the selection." },
    } ++ cli.connection_options),
};

pub const pane_split_command: Command = .{
    .name = "split",
    .abstract = "Split a pane. The default is the focused pane, or the pane that you are in.",
    .options = &([_]Option{
        .{ .names = &.{"--direction"}, .value = "direction", .abstract = "right, left, down, up, or auto (longer on-screen axis).", .default = "auto" },
        run_option,
        .{ .names = &.{"--no-focus"}, .abstract = "Start the new pane. Do not change the focus or the zoom." },
    } ++ cli.target_and_connection),
};

pub const grid_command: Command = .{
    .name = "grid",
    .abstract = "Split a pane into an equal ROWSxCOLS grid.",
    .options = &([_]Option{.{ .names = &.{"--run"}, .value = "run", .abstract = "Command to run in each NEW pane. The source pane keeps its shell." }} ++ cli.target_and_connection),
    .arguments = &.{.{ .name = "shape", .abstract = "Grid shape, for example 2x2 or 3x1." }},
};

pub const markdown_open_command: Command = .{
    .name = "open",
    .abstract = "Show a Markdown file in a pane, beside the focused pane or the pane that you are in.",
    .discussion = "The file must be on this Mac and end in .md or .markdown. When a pane of the tab shows the file already, that pane gets the focus and no pane is added. A project with no tab gets a new tab.",
    .options = &([_]Option{
        .{ .names = &.{"--direction"}, .value = "direction", .abstract = "right, left, down, up, or auto (longer on-screen axis).", .default = "auto" },
        .{ .names = &.{"--no-focus"}, .abstract = "Add the pane. Do not change the focus or the zoom." },
    } ++ cli.target_and_connection),
    .arguments = &.{.{ .name = "file", .abstract = "Markdown file, absolute or relative to the current folder." }},
};

pub const markdown_command: Command = .{
    .name = "markdown",
    .abstract = "Show Markdown files in panes.",
    .subcommands = &.{&markdown_open_command},
};

/// Runs `parsed` when it is a verb of this file.
pub fn run(ctx: Context, parsed: command.Parsed) Error!?u8 {
    const c = parsed.command();
    if (c == &project_create_command) return try projectCreate(ctx, parsed);
    if (c == &tab_new_command) return try tabNew(ctx, parsed);
    if (c == &pane_split_command) return try paneSplit(ctx, parsed);
    if (c == &grid_command) return try grid(ctx, parsed);
    if (c == &markdown_open_command) return try markdownOpen(ctx, parsed);
    return null;
}

/// The rows (2 and 3) of a shape `2x3`, as v1 read it.
pub fn parseShape(shape: []const u8) ?struct { rows: u32, columns: u32 } {
    var buf: [32]u8 = undefined;
    if (shape.len > buf.len) return null;
    const lower = std.ascii.lowerString(&buf, shape);
    var parts = std.mem.splitScalar(u8, lower, 'x');
    const rows = std.fmt.parseInt(u32, parts.next() orelse return null, 10) catch return null;
    const columns = std.fmt.parseInt(u32, parts.next() orelse return null, 10) catch return null;
    if (parts.next() != null) return null;
    return .{ .rows = rows, .columns = columns };
}

const Sent = union(enum) { ok: client.Connection, exit: u8 };

/// Sends app action `M` and keeps the connection, so that the verb can read
/// the model after it. Null `result` on an error, which is printed.
fn act(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args, result: *M.Result) Error!Sent {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return .{ .exit = code },
    };
    switch (conn.request(M, args) catch |err| {
        const code = try cli.requestFailed(ctx, conn, err);
        conn.close();
        return .{ .exit = code };
    }) {
        .ok => |r| result.* = try dupeResult(ctx.arena, M, r),
        .err => |e| {
            const code = try cli.appError(ctx, e);
            conn.close();
            return .{ .exit = code };
        },
    }
    return .{ .ok = conn };
}

/// A copy of the ids: the reply is gone after the next request.
fn dupeResult(a: std.mem.Allocator, comptime M: type, r: M.Result) error{OutOfMemory}!M.Result {
    if (@hasField(M.Result, "ids")) {
        const ids = try a.alloc([]const u8, r.ids.len);
        for (r.ids, ids) |x, *y| y.* = try a.dupe(u8, x);
        return .{ .ids = ids };
    }
    return .{ .id = try a.dupe(u8, r.id) };
}

fn projectCreate(ctx: Context, parsed: command.Parsed) Error!u8 {
    var r: m.ProjectNew.Result = undefined;
    var conn = switch (try act(ctx, parsed, m.ProjectNew, .{
        .path = parsed.positionals[0],
        .name = parsed.value("--name"),
        .parent = parsed.value("--parent"),
        .select = parsed.flag("--select"),
        .skip_folder_check = parsed.flag("--skip-folder-check"),
    }, &r)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    return model_verbs.writeProjectAfter(ctx, parsed, &conn, r.id);
}

fn tabNew(ctx: Context, parsed: command.Parsed) Error!u8 {
    var r: m.TabNew.Result = undefined;
    var conn = switch (try act(ctx, parsed, m.TabNew, .{
        .project = parsed.value("--project"),
        .run = parsed.value("--run"),
        .focus = !parsed.flag("--no-focus"),
    }, &r)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    return model_verbs.writeTabAfter(ctx, parsed, &conn, r.id);
}

fn paneSplit(ctx: Context, parsed: command.Parsed) Error!u8 {
    const s = cli.selectorsOf(ctx.env, parsed);
    var r: m.PaneNew.Result = undefined;
    var conn = switch (try act(ctx, parsed, m.PaneNew, .{
        .project = s.project,
        .tab = s.tab,
        .pane = s.pane,
        .session = s.session,
        .direction = parsed.value("--direction"),
        .run = parsed.value("--run"),
        .focus = !parsed.flag("--no-focus"),
    }, &r)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    return model_verbs.writePanesAfter(ctx, parsed, &conn, &.{r.id});
}

fn grid(ctx: Context, parsed: command.Parsed) Error!u8 {
    const shape = parseShape(parsed.positionals[0]) orelse {
        try output.writeError(ctx.err, "grid shape must look like 2x2", null);
        return 1;
    };
    // v1's checks, before the app multiplies the two numbers.
    const cells = @as(u64, shape.rows) * shape.columns;
    if (shape.rows < 1 or shape.columns < 1 or cells < 2) {
        try output.writeError(ctx.err, "grid requires rows\u{d7}cols with at least 2 cells", null);
        return 1;
    }
    if (cells > 16) {
        try output.writeError(ctx.err, "grid caps at 16 cells", null);
        return 1;
    }
    const s = cli.selectorsOf(ctx.env, parsed);
    var r: m.Grid.Result = undefined;
    var conn = switch (try act(ctx, parsed, m.Grid, .{
        .project = s.project,
        .tab = s.tab,
        .pane = s.pane,
        .session = s.session,
        .rows = shape.rows,
        .columns = shape.columns,
        .run = parsed.value("--run"),
    }, &r)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    return model_verbs.writePanesAfter(ctx, parsed, &conn, r.ids);
}

/// `markdown open`: the app's folder is not the CLI's, so the CLI sends an
/// absolute path. The app checks the file: it reads the same disk, and an
/// `api call` gets the same checks.
fn markdownOpen(ctx: Context, parsed: command.Parsed) Error!u8 {
    const file = parsed.positionals[0];
    const path = if (std.fs.path.isAbsolute(file)) file else path: {
        const cwd = std.process.currentPathAlloc(ctx.io, ctx.arena) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try ctx.err.print("macterm: cannot read the current folder: {s}\n", .{@errorName(err)});
                return 1;
            },
        };
        break :path try std.fs.path.resolveAlloc(ctx.arena, &.{ cwd, file });
    };
    const s = cli.selectorsOf(ctx.env, parsed);
    var r: m.MarkdownOpen.Result = undefined;
    var conn = switch (try act(ctx, parsed, m.MarkdownOpen, .{
        .file = path,
        .project = s.project,
        .tab = s.tab,
        .pane = s.pane,
        .session = s.session,
        .direction = parsed.value("--direction"),
        .focus = !parsed.flag("--no-focus"),
    }, &r)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    return model_verbs.writePanesAfter(ctx, parsed, &conn, &.{r.id});
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

test "a grid shape is ROWSxCOLS" {
    const s = parseShape("2X3").?;
    try testing.expectEqual(@as(u32, 2), s.rows);
    try testing.expectEqual(@as(u32, 3), s.columns);
    try testing.expect(parseShape("2x") == null);
    try testing.expect(parseShape("2x2x2") == null);
    try testing.expect(parseShape("two") == null);
}
