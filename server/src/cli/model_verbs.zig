//! The verbs of the CLI that read and change the model (design 011 issue
//! 7b): `project list/rename/move/remove`, `tab list/rename/close/remove/move`
//! and `pane list/close/zoom/resize-split`. Each one reads the model with
//! `state.subscribe`, finds its target with v1's rules (`panes.zig`), and
//! sends the model methods of design 010. After a change it reads the model
//! again and prints what the server made, so the row is never a guess.
//!
//! A close and a remove refuse with v1's `busy` text, unless `--force` is
//! given, when the app's close of the same target would ask (`close.judge`,
//! `AppState.judgeClose`). With no app, the server's reading decides: a pane
//! runs a program (`session.inspect`), and a pane whose state the CLI cannot
//! read counts as busy (a session that does not answer, or a remote pane whose
//! host is not connected).

const std = @import("std");
const cli = @import("cli.zig");
const command = @import("command.zig");
const client = @import("client.zig");
const output = @import("output.zig");
const panes = @import("panes.zig");
const make_verbs = @import("make_verbs.zig");
const debug_verbs = @import("debug_verbs.zig");
const m = @import("../protocol/messages.zig");
const model = @import("../model/model.zig");
const tree = @import("../model/tree.zig");

const Command = command.Command;
const Option = command.Option;
const Argument = command.Argument;
const Context = cli.Context;
const Error = error{ OutOfMemory, WriteFailed };
const State = m.StateSubscribe.Result;

// ── The commands ────────────────────────────────────────────────────────────

const scope_option: Option = .{ .names = &.{"--project"}, .value = "project", .abstract = "Project scope. The default is the active project." };
const list_project_option: Option = .{ .names = &.{"--project"}, .value = "project", .abstract = "Project to list (name, UUID, or index). The default is the active project." };
const project_argument: Argument = .{ .name = "project", .abstract = "Project name, path of names (quote it: \"Work>api\"), UUID, or index." };
const tab_argument: Argument = .{ .name = "tab", .abstract = "Tab title, UUID, or index (tab:3)." };
const tab_force_option: Option = .{ .names = &.{"--force"}, .abstract = "Close even if a pane has a running program. While the app runs, you need this only if Ask before closing is When a program runs or Always in Settings." };
const window_option: Option = .{ .names = &.{"--window"}, .value = "window", .abstract = "Window to select it in (index or id). The default is the focused window." };

pub const project_list_command: Command = .{
    .name = "list",
    .abstract = "List all projects.",
    .discussion = "The list is in sidebar order: a project, then the projects in it. On a terminal, the list shows as a tree. To a pipe, each project is one line, with the name of its parent (\"-\" at the top level).",
    .options = &cli.connection_options,
};

pub const project_select_command: Command = .{
    .name = "select",
    .abstract = "Make a project active.",
    .options = &([_]Option{window_option} ++ cli.connection_options),
    .arguments = &.{project_argument},
};

pub const project_rename_command: Command = .{
    .name = "rename",
    .abstract = "Rename a project.",
    .options = &cli.connection_options,
    .arguments = &.{ project_argument, .{ .name = "name", .abstract = "New name for the project, with no \">\"." } },
};

pub const project_move_command: Command = .{
    .name = "move",
    .abstract = "Move a project into another project or to the top level, or change its position.",
    .discussion = "--to puts the project, with the projects inside it, at the end of the destination. --slot sets its final position among the projects of its parent. Use --to, --slot, or both. --to root is the top level: to name a project with the name \"root\", use its UUID or index.",
    .options = &([_]Option{
        .{ .names = &.{"--to"}, .value = "project", .abstract = "Destination: a project (name, UUID, or index), or root for the top level." },
        .{ .names = &.{"--slot"}, .value = "slot", .abstract = "Final position among the projects of the parent, counted from 1." },
    } ++ cli.connection_options),
    .arguments = &.{project_argument},
};

pub const project_remove_command: Command = .{
    .name = "remove",
    .abstract = "Remove a project and every project inside it. This kills the zmx sessions of their panes.",
    .options = &([_]Option{.{ .names = &.{"--force"}, .abstract = "Remove even if a pane of one of them has a running program. While the app runs, you need this only if Ask before closing is When a program runs or Always in Settings." }} ++ cli.connection_options),
    .arguments = &.{project_argument},
};

pub const project_command: Command = .{
    .name = "project",
    .abstract = "List, create, select, rename, move, and remove projects.",
    .subcommands = &.{ &project_list_command, &make_verbs.project_create_command, &project_select_command, &project_rename_command, &project_move_command, &project_remove_command, &debug_verbs.project_memory_command },
    .default = &project_list_command,
};

pub const tab_list_command: Command = .{
    .name = "list",
    .abstract = "List tabs. The default is the active project.",
    .options = &([_]Option{list_project_option} ++ cli.connection_options),
};

pub const tab_select_command: Command = .{
    .name = "select",
    .abstract = "Make a tab active.",
    .options = &([_]Option{ scope_option, window_option } ++ cli.connection_options),
    .arguments = &.{tab_argument},
};

pub const tab_move_command: Command = .{
    .name = "move",
    .abstract = "Move a tab to a slot, to another project, or both.",
    .discussion = "The slot is the final position of the tab in the `tab list` order, counted from 1. With --to-project, the tab goes to the end of the tabs of that project, and the slot is in that project.",
    .options = &([_]Option{ .{ .names = &.{"--to-project"}, .value = "to-project", .abstract = "Destination project (name, UUID, or index)." }, scope_option } ++ cli.connection_options),
    .arguments = &.{ tab_argument, .{ .name = "slot", .abstract = "Destination slot: the position of the tab at the end, counted from 1.", .optional = true } },
};

pub const tab_rename_command: Command = .{
    .name = "rename",
    .abstract = "Rename a tab, or use --reset to restore its automatic title.",
    .options = &([_]Option{ .{ .names = &.{"--reset"}, .abstract = "Restore the automatic title." }, scope_option } ++ cli.connection_options),
    .arguments = &.{ tab_argument, .{ .name = "title", .abstract = "New title for the tab.", .optional = true } },
};

pub const tab_close_command: Command = .{
    .name = "close",
    .abstract = "Close a tab. This kills the zmx sessions of its panes.",
    .options = &([_]Option{ scope_option, tab_force_option } ++ cli.connection_options),
    .arguments = &.{tab_argument},
};

pub const tab_remove_command: Command = .{
    .name = "remove",
    .abstract = "Remove a tab. This is the same as `tab close`.",
    .options = &([_]Option{ scope_option, tab_force_option } ++ cli.connection_options),
    .arguments = &.{tab_argument},
};

pub const tab_command: Command = .{
    .name = "tab",
    .abstract = "List, create, select, move, and close tabs.",
    .subcommands = &.{ &tab_list_command, &make_verbs.tab_new_command, &tab_select_command, &tab_move_command, &tab_rename_command, &tab_close_command, &tab_remove_command },
    .default = &tab_list_command,
};

pub const pane_list_command: Command = .{
    .name = "list",
    .abstract = "List panes. The default is the active project.",
    .options = &([_]Option{ list_project_option, .{ .names = &.{"--tab"}, .value = "tab", .abstract = "Limit the list to one tab (title, UUID, or index)." } } ++ cli.connection_options),
};

pub const pane_focus_command: Command = .{
    .name = "focus",
    .abstract = "Focus a pane, or its neighbor in a direction. This selects its tab and brings the window forward.",
    .options = &([_]Option{.{ .names = &.{"--direction"}, .value = "direction", .abstract = "Focus the nearest pane from the target in this direction instead: left, down, up or right." }} ++ cli.target_and_connection),
};

pub const pane_close_command: Command = .{
    .name = "close",
    .abstract = "Close a pane. This kills its zmx session.",
    .discussion = "It always needs --pane or --session. It never uses $MACTERM_SESSION, so a bare `macterm pane close` inside a pane closes nothing. To close the pane that you are in, give its session name, the value of $MACTERM_SESSION, to --session.",
    .options = &([_]Option{ cli.project_option, cli.tab_option, cli.pane_option, cli.session_option, .{ .names = &.{"--force"}, .abstract = "Close even if a program is running. While the app runs, you need this only if Ask before closing is When a program runs or Always in Settings." } } ++ cli.connection_options),
};

pub const pane_zoom_command: Command = .{
    .name = "zoom",
    .abstract = "Turn zoom on or off for a pane. While zoomed, the tab shows only that pane.",
    .options = &cli.target_and_connection,
};

pub const pane_resize_split_command: Command = .{
    .name = "resize-split",
    .abstract = "Set the ratio of the nearest split around a pane, from 0.15 to 0.85.",
    .options = &([_]Option{
        .{ .names = &.{"--axis"}, .value = "axis", .abstract = "Split axis to resize: horizontal or vertical.", .required = true },
        .{ .names = &.{"--ratio"}, .value = "ratio", .abstract = "Exact ratio for the first child of the split, from 0.15 to 0.85.", .required = true },
    } ++ cli.target_and_connection),
};

/// Runs `parsed` when it is a verb of this file.
pub fn run(ctx: Context, parsed: command.Parsed) Error!?u8 {
    const c = parsed.command();
    if (c == &project_list_command) return try projectList(ctx, parsed);
    if (c == &project_select_command) return try projectSelect(ctx, parsed);
    if (c == &project_rename_command) return try projectRename(ctx, parsed);
    if (c == &project_move_command) return try projectMove(ctx, parsed);
    if (c == &project_remove_command) return try projectRemove(ctx, parsed);
    if (c == &tab_list_command) return try tabList(ctx, parsed);
    if (c == &tab_select_command) return try tabSelect(ctx, parsed);
    if (c == &tab_move_command) return try tabMove(ctx, parsed);
    if (c == &tab_rename_command) return try tabRename(ctx, parsed);
    if (c == &tab_close_command or c == &tab_remove_command) return try tabClose(ctx, parsed);
    if (c == &pane_list_command) return try paneList(ctx, parsed);
    if (c == &pane_focus_command) return try paneFocus(ctx, parsed);
    if (c == &pane_close_command) return try paneClose(ctx, parsed);
    if (c == &pane_zoom_command) return try paneZoom(ctx, parsed);
    if (c == &pane_resize_split_command) return try paneResizeSplit(ctx, parsed);
    return null;
}

// ── The rows ────────────────────────────────────────────────────────────────

/// One project, with the JSON keys of v1 (`ControlProjectInfo`). `parent`
/// is the path of names of the parent (`Work > api`, `panes.pathName`), empty
/// at the top level.
pub const ProjectRow = struct {
    index: ?usize = null,
    id: []const u8,
    name: []const u8,
    path: []const u8,
    active: bool,
    tabCount: ?usize = null,
    parent: ?[]const u8 = null,
    parentID: ?[]const u8 = null,
};

/// One tab, with the JSON keys of v1 (`ControlTabInfo`). `title` is the
/// title that the app shows in the sidebar. With no app, it is the name that
/// the user gave the tab: the server does not have the title that a program
/// sets. `parent` is the path of names of the project (`panes.pathName`).
pub const TabRow = struct {
    index: usize,
    id: []const u8,
    title: ?[]const u8 = null,
    active: bool,
    paneCount: usize,
    parent: ?[]const u8 = null,
    parentID: ?[]const u8 = null,
};

/// The tree projects in sidebar order. Each string is a copy.
fn projectRows(a: std.mem.Allocator, data: *const model.ModelData) error{OutOfMemory}![]ProjectRow {
    const order = try model.treeOrder(a, data.projects);
    const rows = try a.alloc(ProjectRow, order.len);
    for (order, rows, 1..) |p, *row, i| {
        const up = if (model.parentIn(data.projects, p)) |id| findProject(data, id) else null;
        row.* = .{
            .index = i,
            .id = try a.dupe(u8, p.id.text),
            .name = try a.dupe(u8, p.name),
            .path = try a.dupe(u8, p.path),
            .active = if (data.selection.active_project) |s| s.eql(p.id) else false,
            .tabCount = p.tabs.len,
            .parent = if (up) |u| try panes.pathName(a, data.projects, u) else "",
            .parentID = if (up) |u| try a.dupe(u8, u.id.text) else "",
        };
    }
    return rows;
}

/// The row of project `id`, also of a project that the tree does not list
/// (Pinned, Scratch Tabs): it has no index, as in v1.
fn projectRowOf(a: std.mem.Allocator, data: *const model.ModelData, id: []const u8) error{OutOfMemory}!?ProjectRow {
    for (try projectRows(a, data)) |row| if (std.mem.eql(u8, row.id, id)) return row;
    for (data.projects) |*p| if (std.mem.eql(u8, p.id.text, id)) return .{
        .id = try a.dupe(u8, p.id.text),
        .name = try a.dupe(u8, p.name),
        .path = try a.dupe(u8, p.path),
        .active = if (data.selection.active_project) |s| s.eql(p.id) else false,
        .tabCount = p.tabs.len,
        .parent = "",
        .parentID = "",
    };
    return null;
}

/// The name of the Markdown file that the focused pane of `t` shows, or null
/// for a terminal pane: with no app, the title of a tab that has no name.
fn fileName(t: *const model.Tab) ?[]const u8 {
    const pane = tree.findPane(&t.root, t.focused orelse return null) orelse return null;
    return std.fs.path.basename(pane.markdown orelse return null);
}

fn tabRow(a: std.mem.Allocator, projects: []const model.Project, p: *const model.Project, t: *const model.Tab, index: usize, view: ?m.ProjectView.Result) error{OutOfMemory}!TabRow {
    const shown: ?[]const u8 = if (view) |v| for (v.tabs) |x| {
        if (std.ascii.eqlIgnoreCase(x.id, t.id.text)) break x.title;
    } else null else null;
    return .{
        .index = index,
        .id = try a.dupe(u8, t.id.text),
        .title = if (shown orelse t.custom_title orelse fileName(t)) |x| try a.dupe(u8, x) else null,
        .active = if (p.active_tab) |x| x.eql(t.id) else false,
        .paneCount = tree.paneCount(&t.root),
        .parent = try panes.pathName(a, projects, p),
        .parentID = try a.dupe(u8, p.id.text),
    };
}

/// v1's `renderProjects`: a tree on a terminal, and one line with the path
/// of names of the parent for each project to a pipe.
pub fn writeProjects(ctx: Context, rows: []const ProjectRow, json: bool) Error!void {
    if (json) return cli.writeJsonList(ctx, "projects", rows);
    const a = ctx.arena;
    var depths: std.StringHashMapUnmanaged(usize) = .empty;
    const table = try a.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| {
        const depth = if (nonEmpty(row.parentID)) |id| (if (depths.get(id)) |d| d + 1 else 0) else 0;
        try depths.put(a, row.id, depth);
        const n = row.tabCount;
        const tabs = if (n) |x| try std.fmt.allocPrint(a, "{d} tab{s}", .{ x, if (x == 1) "" else "s" }) else "\u{2014}";
        const ref = if (row.index) |i| try std.fmt.allocPrint(a, "project:{d}", .{i}) else row.id;
        var list: std.ArrayList([]const u8) = .empty;
        try list.appendSlice(a, &.{ ref, if (row.active) "*" else " " });
        if (ctx.tty) {
            try list.append(a, try std.mem.concat(a, u8, &.{ try indent(a, depth), row.name }));
        } else {
            try list.appendSlice(a, &.{ row.name, nonEmpty(row.parent) orelse "-" });
        }
        try list.appendSlice(a, &.{ tabs, row.path });
        cells.* = list.items;
    }
    try output.writeColumns(a, ctx.out, table);
}

fn indent(a: std.mem.Allocator, depth: usize) error{OutOfMemory}![]const u8 {
    const out = try a.alloc(u8, depth * 2);
    @memset(out, ' ');
    return out;
}

/// v1's `renderTabs`: to a pipe, each tab has the path of names of its
/// project after its title.
pub fn writeTabs(ctx: Context, rows: []const TabRow, json: bool) Error!void {
    if (json) return cli.writeJsonList(ctx, "tabs", rows);
    const a = ctx.arena;
    const table = try a.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| {
        var list: std.ArrayList([]const u8) = .empty;
        try list.appendSlice(a, &.{ try std.fmt.allocPrint(a, "tab:{d}", .{row.index}), if (row.active) "*" else " ", row.title orelse "-" });
        if (!ctx.tty) try list.append(a, nonEmpty(row.parent) orelse "-");
        try list.append(a, try std.fmt.allocPrint(a, "{d} pane{s}", .{ row.paneCount, if (row.paneCount == 1) "" else "s" }));
        cells.* = list.items;
    }
    try output.writeColumns(a, ctx.out, table);
}

/// v1 printed nothing for a change with no data, and `{}` with `--json`.
fn writeNothing(ctx: Context, parsed: command.Parsed) Error!u8 {
    if (parsed.flag("--json")) try output.writeJson(ctx.arena, ctx.out, .{ .object = .empty });
    return 0;
}

// ── The connection ──────────────────────────────────────────────────────────

const Read = union(enum) { ok: State, exit: u8 };

/// The model, read with no status read (the CLI shows no exit status). Its
/// strings stay valid as long as the arena (`Connection.request`).
fn readModel(ctx: Context, conn: *client.Connection) Error!Read {
    const state = switch (conn.request(m.StateSubscribe, .{ .status_read = false }) catch |err| return .{ .exit = try cli.requestFailed(ctx, conn.*, err) }) {
        .ok => |r| r,
        .err => |e| return .{ .exit = try fail(ctx, e) },
    };
    if (state.model == null) {
        try output.writeError(ctx.err, "this server has no model", null);
        return .{ .exit = 1 };
    }
    return .{ .ok = state };
}

/// Sends a change. Null when it worked, else the exit code.
fn send(ctx: Context, conn: *client.Connection, comptime M: type, args: M.Args) Error!?u8 {
    return switch (conn.request(M, args) catch |err| return try cli.requestFailed(ctx, conn.*, err)) {
        .ok => null,
        .err => |e| try fail(ctx, e),
    };
}

fn fail(ctx: Context, e: m.ErrorInfo) Error!u8 {
    try output.writeError(ctx.err, e.message, e.hint);
    return 1;
}

fn refuse(ctx: Context, f: panes.Failure) Error!u8 {
    try output.writeError(ctx.err, f.message, f.action);
    return 1;
}

/// What the app shows of `project`: its tab titles and the fields of its
/// panes (`cli.appView`). `none` with no app: the rows then have only what
/// the model has.
const View = union(enum) { ok: ?m.ProjectView.Result, exit: u8 };

fn appView(ctx: Context, conn: *client.Connection, project: []const u8) Error!View {
    return switch (try cli.appView(ctx, conn, project)) {
        .view => |v| .{ .ok = v },
        .none => .{ .ok = null },
        .failed => .{ .exit = 1 },
    };
}

/// The view for the row after a change. The change is made: an app that
/// fails gives a row with only what the model has, and the verb still
/// exits 0, so that a script does not do the change again.
fn viewAfterChange(ctx: Context, conn: *client.Connection, project: []const u8) Error!?m.ProjectView.Result {
    return switch (try cli.appView(ctx, conn, project)) {
        .view => |v| v,
        .none, .failed => null,
    };
}

/// The view of `project` when `tab` can be a title that only the app has.
fn titlesFor(ctx: Context, conn: *client.Connection, project: *const model.Project, tab: []const u8) Error!View {
    if (!panes.needsTabTitles(.{ .tab = tab })) return .{ .ok = null };
    return appView(ctx, conn, project.id.text);
}

fn titlesOf(view: ?m.ProjectView.Result) []const m.TabView {
    return if (view) |v| v.tabs else &.{};
}

/// The sessions of the panes of `tab`, to check before a close. A pane that
/// shows a Markdown file has none. The strings are copies.
fn paneSessions(a: std.mem.Allocator, tab: *const model.Tab, out: *std.ArrayList([]const u8)) error{OutOfMemory}!void {
    var list: std.ArrayList(*const model.Pane) = .empty;
    try tree.collectPanes(a, &tab.root, &list);
    for (list.items) |p| if (p.markdown == null) try out.append(a, try a.dupe(u8, p.session));
}

const Busy = union(enum) { busy: bool, exit: u8 };

/// The verdict on the close of `target`: the app's (`close.judge`), so that
/// the CLI refuses when the app's close would ask. The app reads
/// `confirm-close-surface` and asks the host of a plain shell. Only with no
/// app does the server's reading of `sessions` decide (`serverBusy`). Any other
/// error of the app stops the verb.
fn judgeClose(ctx: Context, conn: *client.Connection, target: m.CloseJudge.Args, sessions: []const []const u8) Error!Busy {
    return switch (conn.request(m.CloseJudge, target) catch |err| return .{ .exit = try cli.requestFailed(ctx, conn.*, err) }) {
        .ok => |r| .{ .busy = r.ask },
        .err => |e| if (std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app)))
            try serverBusy(ctx, conn, sessions)
        else
            .{ .exit = try cli.appError(ctx, e) },
    };
}

/// The verdict with no app, from the server's state: a pane is busy when a
/// program other than the shell holds its pty. The server sends the inspect
/// of a remote pane to the host's server (`forward.zig`). A pane that the CLI
/// cannot read is busy (fail closed): a session that does not answer, or a
/// host that is not connected. `not_found` (the server or the host has no
/// session with the id) is not busy: there is nothing to end.
fn serverBusy(ctx: Context, conn: *client.Connection, sessions: []const []const u8) Error!Busy {
    for (sessions) |session| {
        switch (conn.request(m.SessionInspect, .{ .id = session }) catch |err| return .{ .exit = try cli.requestFailed(ctx, conn.*, err) }) {
            .ok => |res| if (!res.terminal.exited and (res.terminal.busy orelse true)) return .{ .busy = true },
            .err => |e| if (!std.mem.eql(u8, e.code, "not_found")) return .{ .busy = true },
        }
    }
    return .{ .busy = false };
}

// ── project ─────────────────────────────────────────────────────────────────

fn projectList(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    try writeProjects(ctx, try projectRows(ctx.arena, &state.model.?), parsed.flag("--json"));
    return 0;
}

/// Why `name` cannot name a project (v1's `checkName`), or null. A `>`
/// separates the names of a path (`Model.nameAllowed`); a slash is allowed.
pub fn nameRefusal(name: []const u8) ?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, model.Model.name_separator) != null) return "a project name cannot contain \">\"";
    var buf: [32]u8 = undefined;
    if (name.len <= buf.len) {
        const folded = std.ascii.lowerString(&buf, name);
        if (std.mem.eql(u8, folded, "pinned")) return "\"Pinned\" is a reserved name for the pinned tabs";
        if (std.mem.eql(u8, folded, "scratch tabs") or std.mem.eql(u8, folded, "scratch")) return "\"Scratch Tabs\" is a reserved name for the tabs without a project";
    }
    return null;
}

const blank = " \t\r\n";

fn projectRename(ctx: Context, parsed: command.Parsed) Error!u8 {
    const selector = parsed.positionals[0];
    if (std.mem.trim(u8, selector, blank).len == 0)
        return refuse(ctx, .{ .message = "project.rename requires a project selector", .action = "run `macterm project list` for targets" });
    const name = std.mem.trim(u8, parsed.positionals[1], blank);
    if (name.len == 0) return refuse(ctx, .{ .message = "project name cannot be empty" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const p = switch (try panes.resolveProject(ctx.arena, &state.model.?, selector)) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    if (p.sidebar != .tree) return refuse(ctx, .{ .message = try std.fmt.allocPrint(ctx.arena, "the {s} section cannot be renamed", .{p.name}) });
    if (nameRefusal(name)) |message| return refuse(ctx, .{ .message = message, .action = "select another name" });
    const id = try ctx.arena.dupe(u8, p.id.text);
    if (try send(ctx, &conn, m.ProjectSet, .{ .id = .of(id), .name = name })) |code| return code;
    const after = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    for (try projectRows(ctx.arena, &after.model.?)) |row| if (std.mem.eql(u8, row.id, id)) {
        try writeProjects(ctx, &.{row}, parsed.flag("--json"));
        return 0;
    };
    return writeNothing(ctx, parsed);
}

/// The app shows the project (`window.select`): the model has no selection
/// for each window. The row is read from the model after the app answers,
/// and the app sets the key window's selection (`select.set`) before it
/// answers.
fn projectSelect(ctx: Context, parsed: command.Parsed) Error!u8 {
    const selector = parsed.positionals[0];
    if (std.mem.trim(u8, selector, blank).len == 0)
        return refuse(ctx, .{ .message = "project.select requires a project selector" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const p = switch (try panes.resolveProject(ctx.arena, &state.model.?, selector)) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    const id = try ctx.arena.dupe(u8, p.id.text);
    if (try sendApp(ctx, &conn, m.WindowSelect, .{ .window = parsed.value("--window"), .project = id })) |code| return code;
    const after = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const row = (try projectRowOf(ctx.arena, &after.model.?, id)) orelse return writeNothing(ctx, parsed);
    try writeProjects(ctx, &.{row}, parsed.flag("--json"));
    return 0;
}

/// Sends an app action. Null when it worked, else the exit code: 2 when no
/// app answers, as for the other app verbs.
fn sendApp(ctx: Context, conn: *client.Connection, comptime M: type, args: M.Args) Error!?u8 {
    return switch (conn.request(M, args) catch |err| return try cli.requestFailed(ctx, conn.*, err)) {
        .ok => null,
        .err => |e| try cli.appError(ctx, e),
    };
}

/// Removes the project and each project in it, the deepest first: the
/// server refuses a project that holds a project.
fn projectRemove(ctx: Context, parsed: command.Parsed) Error!u8 {
    const selector = parsed.positionals[0];
    if (std.mem.trim(u8, selector, blank).len == 0)
        return refuse(ctx, .{ .message = "project.remove requires a project selector", .action = "run `macterm project list` for targets" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const data = &state.model.?;
    const a = ctx.arena;
    const p = switch (try panes.resolveProject(a, data, selector)) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    if (!p.removable or p.sidebar != .tree) return refuse(ctx, .{ .message = try std.fmt.allocPrint(a, "the {s} section cannot be removed", .{p.name}) });
    var ids: std.ArrayList([]const u8) = .empty;
    var sessions: std.ArrayList([]const u8) = .empty;
    for (try panes.withDescendants(a, data, p)) |x| {
        // Check each one before the first request: a removal that stops
        // halfway leaves the projects that it removed removed.
        if (!x.removable) return refuse(ctx, .{ .message = try std.fmt.allocPrint(a, "the {s} section cannot be removed", .{x.name}) });
        try ids.append(a, try a.dupe(u8, x.id.text));
        for (x.tabs) |*t| try paneSessions(a, t, &sessions);
    }
    if (!parsed.flag("--force")) switch (try judgeClose(ctx, &conn, .{ .project = p.id.text }, sessions.items)) {
        .exit => |code| return code,
        .busy => |busy| if (busy) return refuse(ctx, .{
            .message = "a pane in that project or in a project inside it has a running program (removing kills its sessions)",
            .action = "re-run with --force to remove anyway",
        }),
    };
    var i = ids.items.len;
    while (i > 0) {
        i -= 1;
        if (try send(ctx, &conn, m.ProjectRemove, .{ .id = .of(ids.items[i]) })) |code| return code;
    }
    return writeNothing(ctx, parsed);
}

/// The order of the children of the destination after `project` moves
/// there: the others in their order, and `project` at `slot` (from 1), or
/// at the end. Null when the slot is out of range.
fn moveOrder(a: std.mem.Allocator, siblings: []const *const model.Project, project: *const model.Project, slot: ?usize) error{OutOfMemory}!?[]const model.ProjectId {
    var order: std.ArrayList(model.ProjectId) = .empty;
    for (siblings) |p| if (!p.id.eql(project.id)) try order.append(a, .of(try a.dupe(u8, p.id.text)));
    const at = if (slot) |s| (if (s >= 1 and s <= order.items.len + 1) s - 1 else return null) else order.items.len;
    try order.insert(a, at, .of(try a.dupe(u8, project.id.text)));
    return order.items;
}

/// `project.set` with the new parent puts the project at the end of that
/// parent. A slot is a second request, `project.reorder` of the parent:
/// when it fails, the project stays at the end of its new parent.
fn projectMove(ctx: Context, parsed: command.Parsed) Error!u8 {
    const a = ctx.arena;
    const selector = parsed.positionals[0];
    if (std.mem.trim(u8, selector, blank).len == 0)
        return refuse(ctx, .{ .message = "project move requires a project selector", .action = "run `macterm project list` for targets" });
    var slot: ?usize = null;
    if (parsed.value("--slot")) |word| {
        slot = std.fmt.parseInt(usize, word, 10) catch {
            const message = try std.fmt.allocPrint(a, "The value '{s}' is invalid for '--slot <slot>'", .{word});
            try command.writeUsageError(ctx.err, parsed.path, message);
            return command.usage_exit;
        };
    }
    const to_selector: ?[]const u8 = if (parsed.value("--to")) |t| std.mem.trim(u8, t, blank) else null;
    if (to_selector) |t| if (t.len == 0) return refuse(ctx, .{ .message = "--to requires a project, or root for the top level" });
    if (slot == null and to_selector == null) return refuse(ctx, .{ .message = "project move requires --to, --slot, or both" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const data = &state.model.?;
    const p = switch (try panes.resolveProject(a, data, selector)) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    if (p.sidebar != .tree) return refuse(ctx, .{ .message = try std.fmt.allocPrint(a, "the {s} section cannot be moved", .{p.name}) });
    const p_path = try panes.pathName(a, data.projects, p);
    const old_parent: ?model.ProjectId = if (model.parentIn(data.projects, p)) |up| .of(try a.dupe(u8, up.text)) else null;
    var new_parent = old_parent;
    if (to_selector) |sel| {
        if (std.mem.eql(u8, sel, "root")) {
            new_parent = null;
        } else {
            const d = switch (try panes.resolveProject(a, data, sel)) {
                .found => |d| d,
                .failed => |f| return refuse(ctx, f),
            };
            if (d.sidebar != .tree) return refuse(ctx, .{ .message = try std.fmt.allocPrint(a, "{s} is not a project of the tree, so it cannot be the destination", .{d.name}) });
            const d_path = try panes.pathName(a, data.projects, d);
            for (try panes.withDescendants(a, data, p)) |x| if (x == d) return refuse(ctx, .{
                .message = if (x == p)
                    try std.fmt.allocPrint(a, "cannot move \"{s}\" into itself", .{p_path})
                else
                    try std.fmt.allocPrint(a, "cannot move \"{s}\" into \"{s}\": \"{s}\" is inside \"{s}\"", .{ p_path, d_path, d_path, p_path }),
                .action = "select a destination outside the project",
            });
            new_parent = .of(try a.dupe(u8, d.id.text));
        }
    }
    const moves = if (new_parent == null or old_parent == null) !(new_parent == null and old_parent == null) else !new_parent.?.eql(old_parent.?);
    const siblings = try model.childrenIn(a, data.projects, new_parent);
    const order = (try moveOrder(a, siblings, p, slot)) orelse {
        const count = if (moves) siblings.len + 1 else siblings.len;
        return refuse(ctx, .{
            .message = try std.fmt.allocPrint(a, "slot must be between 1 and {d}", .{count}),
            .action = "run `macterm project list` for the current order",
        });
    };
    const id = try a.dupe(u8, p.id.text);
    if (moves) if (try send(ctx, &conn, m.ProjectSet, .{ .id = .of(id), .parent = new_parent orelse .of("") })) |code| return code;
    if (slot != null) if (try send(ctx, &conn, m.ProjectReorder, .{ .parent = new_parent, .ids = order })) |code| return code;
    const after = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    for (try projectRows(a, &after.model.?)) |row| if (std.mem.eql(u8, row.id, id)) {
        try writeProjects(ctx, &.{row}, parsed.flag("--json"));
        return 0;
    };
    return writeNothing(ctx, parsed);
}

// ── tab ─────────────────────────────────────────────────────────────────────

const TabTarget = struct { project: *const model.Project, tab: *const model.Tab, index: usize };

/// The tab that `tab` names in the project that `project` names. A title
/// can be one that a program set: the CLI asks the app for the titles.
fn resolveTab(ctx: Context, conn: *client.Connection, data: *const model.ModelData, project: ?[]const u8, tab: []const u8) Error!?TabTarget {
    const p = switch (try panes.resolveProject(ctx.arena, data, project)) {
        .found => |p| p,
        .failed => |f| {
            _ = try refuse(ctx, f);
            return null;
        },
    };
    const view = switch (try titlesFor(ctx, conn, p, tab)) {
        .ok => |v| v,
        .exit => return null,
    };
    return switch (try panes.resolveTab(ctx.arena, p, tab, titlesOf(view))) {
        .found => |t| .{ .project = p, .tab = t.tab, .index = t.index },
        .failed => |f| {
            _ = try refuse(ctx, f);
            return null;
        },
    };
}

/// After a change: the row of tab `id` from the model as it is now, with
/// the title that the app shows.
pub fn writeTabAfter(ctx: Context, parsed: command.Parsed, conn: *client.Connection, id: []const u8) Error!u8 {
    const after = switch (try readModel(ctx, conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    for (after.model.?.projects) |*p| for (p.tabs, 1..) |*t, i| if (std.mem.eql(u8, t.id.text, id)) {
        const view = try viewAfterChange(ctx, conn, p.id.text);
        try writeTabs(ctx, &.{try tabRow(ctx.arena, after.model.?.projects, p, t, i, view)}, parsed.flag("--json"));
        return 0;
    };
    return writeNothing(ctx, parsed);
}

fn tabList(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const p = switch (try panes.resolveProject(ctx.arena, &state.model.?, parsed.value("--project"))) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    const view = switch (try appView(ctx, &conn, p.id.text)) {
        .ok => |v| v,
        .exit => |code| return code,
    };
    const rows = try ctx.arena.alloc(TabRow, p.tabs.len);
    for (p.tabs, rows, 1..) |*t, *row, i| row.* = try tabRow(ctx.arena, state.model.?.projects, p, t, i, view);
    try writeTabs(ctx, rows, parsed.flag("--json"));
    return 0;
}

/// The app selects the tab in the window (`window.select`). The tab
/// selector matches the app's title of a tab (`project.view`), as v1 did.
fn tabSelect(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const a = ctx.arena;
    const p = switch (try panes.resolveProject(a, &state.model.?, parsed.value("--project"))) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    const project = try a.dupe(u8, p.id.text);
    const view = switch (try appView(ctx, &conn, project)) {
        .ok => |v| v,
        .exit => |code| return code,
    };
    const t = switch (try panes.resolveTab(a, p, parsed.positionals[0], titlesOf(view))) {
        .found => |t| t,
        .failed => |f| return refuse(ctx, f),
    };
    const id = try a.dupe(u8, t.tab.id.text);
    if (try sendApp(ctx, &conn, m.WindowSelect, .{ .window = parsed.value("--window"), .project = project, .tab = id })) |code| return code;
    const after = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const ap = findProject(&after.model.?, .of(project)) orelse return writeNothing(ctx, parsed);
    for (ap.tabs, 1..) |*x, i| if (std.mem.eql(u8, x.id.text, id)) {
        try writeTabs(ctx, &.{try tabRow(a, after.model.?.projects, ap, x, i, view)}, parsed.flag("--json"));
        return 0;
    };
    return writeNothing(ctx, parsed);
}

fn tabRename(ctx: Context, parsed: command.Parsed) Error!u8 {
    const reset = parsed.flag("--reset");
    const raw: ?[]const u8 = if (parsed.positionals.len > 1) parsed.positionals[1] else null;
    if (reset and raw != null) return refuse(ctx, .{ .message = "cannot specify both a title and --reset" });
    var title: ?[]const u8 = null;
    if (!reset) {
        const t = raw orelse return refuse(ctx, .{ .message = "tab.rename requires a title or --reset", .action = "pass a title or --reset to restore automatic naming" });
        title = std.mem.trim(u8, t, blank);
        if (title.?.len == 0) return refuse(ctx, .{ .message = "tab title cannot be empty", .action = "pass --reset to restore automatic naming" });
    }
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const target = (try resolveTab(ctx, &conn, &state.model.?, parsed.value("--project"), parsed.positionals[0])) orelse return 1;
    const id = try ctx.arena.dupe(u8, target.tab.id.text);
    if (try send(ctx, &conn, m.TabSet, .{ .id = .of(id), .title = title })) |code| return code;
    return writeTabAfter(ctx, parsed, &conn, id);
}

fn tabClose(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const target = (try resolveTab(ctx, &conn, &state.model.?, parsed.value("--project"), parsed.positionals[0])) orelse return 1;
    const id = try ctx.arena.dupe(u8, target.tab.id.text);
    var sessions: std.ArrayList([]const u8) = .empty;
    try paneSessions(ctx.arena, target.tab, &sessions);
    if (!parsed.flag("--force")) switch (try judgeClose(ctx, &conn, .{ .tab = id }, sessions.items)) {
        .exit => |code| return code,
        .busy => |busy| if (busy) return refuse(ctx, .{
            .message = "a pane in that tab has a running program (closing kills its session)",
            .action = "re-run with --force to close anyway",
        }),
    };
    if (try send(ctx, &conn, m.TabClose, .{ .id = .of(id) })) |code| return code;
    return writeNothing(ctx, parsed);
}

fn checkSlot(ctx: Context, slot: usize, count: usize) Error!?u8 {
    if (slot >= 1 and slot <= count) return null;
    return try refuse(ctx, .{
        .message = try std.fmt.allocPrint(ctx.arena, "slot must be between 1 and {d}", .{count}),
        .action = "run `macterm tab list` for the current order",
    });
}

/// `slot` is the final place of the tab, from 1: the server's index is the
/// place after the tab left its old place, so it is `slot - 1`.
fn tabMove(ctx: Context, parsed: command.Parsed) Error!u8 {
    var slot: ?usize = null;
    if (parsed.positionals.len > 1) {
        const word = parsed.positionals[1];
        slot = std.fmt.parseInt(usize, word, 10) catch {
            const message = try std.fmt.allocPrint(ctx.arena, "The value '{s}' is invalid for '<slot>'", .{word});
            try command.writeUsageError(ctx.err, parsed.path, message);
            return command.usage_exit;
        };
    }
    const to_selector = parsed.value("--to-project");
    if (slot == null and to_selector == null) return refuse(ctx, .{ .message = "tab.move requires a destination slot or project" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const data = &state.model.?;
    const a = ctx.arena;
    const target = (try resolveTab(ctx, &conn, data, parsed.value("--project"), parsed.positionals[0])) orelse return 1;
    const id = try a.dupe(u8, target.tab.id.text);
    var destination: ?*const model.Project = null;
    if (to_selector) |sel| {
        const d = switch (try panes.resolveProject(a, data, sel)) {
            .found => |d| d,
            .failed => |f| return refuse(ctx, f),
        };
        if (d.sidebar != .tree) return refuse(ctx, .{
            .message = try std.fmt.allocPrint(a, "{s} is not a project of the tree, so it cannot be the destination", .{d.name}),
            .action = "pin a tab or move it to Scratch Tabs in the app",
        });
        if (d != target.project) destination = d;
    }
    if (destination) |d| {
        if (slot) |s| if (try checkSlot(ctx, s, d.tabs.len + 1)) |code| return code;
        const to = try a.dupe(u8, d.id.text);
        const index: ?u32 = if (slot) |s| @intCast(s - 1) else null;
        if (try send(ctx, &conn, m.TabMove, .{ .id = .of(id), .to_project = .of(to), .index = index })) |code| return code;
    } else {
        const s = slot orelse return refuse(ctx, .{ .message = try std.fmt.allocPrint(a, "the tab is already in \"{s}\"", .{target.project.name}) });
        if (try checkSlot(ctx, s, target.project.tabs.len)) |code| return code;
        const project = try a.dupe(u8, target.project.id.text);
        if (try send(ctx, &conn, m.TabReorder, .{ .project = .of(project), .id = .of(id), .index = @intCast(s - 1) })) |code| return code;
    }
    return writeTabAfter(ctx, parsed, &conn, id);
}

// ── pane ────────────────────────────────────────────────────────────────────

fn paneList(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const a = ctx.arena;
    const p = switch (try panes.resolveProject(a, &state.model.?, parsed.value("--project"))) {
        .found => |p| p,
        .failed => |f| return refuse(ctx, f),
    };
    const view = switch (try appView(ctx, &conn, p.id.text)) {
        .ok => |v| v,
        .exit => |code| return code,
    };
    var rows: std.ArrayList(cli.PaneRow) = .empty;
    var only: ?*const model.Tab = null;
    if (parsed.value("--tab")) |sel| only = switch (try panes.resolveTab(a, p, sel, titlesOf(view))) {
        .found => |t| t.tab,
        .failed => |f| return refuse(ctx, f),
    };
    for (p.tabs, 1..) |*t, ti| {
        if (only) |o| if (o != t) continue;
        var list: std.ArrayList(*const model.Pane) = .empty;
        try tree.collectPanes(a, &t.root, &list);
        for (list.items, 1..) |pane, pi| try rows.append(a, try cli.rowOf(a, .{ .project = p, .tab = t, .tab_index = ti, .pane = pane, .pane_index = pi }, view));
    }
    try cli.writePanes(ctx, rows.items, parsed.flag("--json"));
    return 0;
}

/// The pane of the selectors in `state`, or null after the error. A `--tab`
/// can be a title that only the app has.
fn resolvePane(ctx: Context, conn: *client.Connection, state: *const State, parsed: command.Parsed) Error!?panes.Found {
    var s = cli.selectorsOf(ctx.env, parsed);
    if (panes.needsTabTitles(s)) if (try panes.projectOf(ctx.arena, &state.model.?, s)) |project| {
        switch (try appView(ctx, conn, project.id.text)) {
            .ok => |v| s.tab_titles = titlesOf(v),
            .exit => return null,
        }
    };
    return switch (try panes.resolve(ctx.arena, &state.model.?, s)) {
        .found => |f| f,
        .failed => |f| {
            _ = try refuse(ctx, f);
            return null;
        },
    };
}

/// After a change: the row of pane `id` from the model as it is now, with
/// the app's fields.
fn writePaneAfter(ctx: Context, parsed: command.Parsed, conn: *client.Connection, id: []const u8) Error!u8 {
    return writePanesAfter(ctx, parsed, conn, &.{id});
}

/// After a change: the rows of panes `ids` from the model as it is now,
/// with what the app shows of them (`project.view`).
pub fn writePanesAfter(ctx: Context, parsed: command.Parsed, conn: *client.Connection, ids: []const []const u8) Error!u8 {
    const after = switch (try readModel(ctx, conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    const a = ctx.arena;
    var found: std.ArrayList(panes.Found) = .empty;
    for (ids) |id| if (try panes.findPane(a, &after.model.?, id)) |f| try found.append(a, f);
    if (found.items.len == 0) return writeNothing(ctx, parsed);
    // The panes are in one project. Copy before the next request.
    var rows: std.ArrayList(cli.PaneRow) = .empty;
    for (found.items) |f| try rows.append(a, try cli.rowOf(a, f, null));
    const project = try a.dupe(u8, found.items[0].project.id.text);
    if (try viewAfterChange(ctx, conn, project)) |v| for (rows.items) |*row| cli.addView(row, v);
    try cli.writePanes(ctx, rows.items, parsed.flag("--json"));
    return 0;
}

/// After a change: the row of project `id` from the model as it is now.
pub fn writeProjectAfter(ctx: Context, parsed: command.Parsed, conn: *client.Connection, id: []const u8) Error!u8 {
    const after = switch (try readModel(ctx, conn)) {
        .ok => |s| s,
        .exit => |code| return code,
    };
    for (try projectRows(ctx.arena, &after.model.?)) |row| if (std.mem.eql(u8, row.id, id)) {
        try writeProjects(ctx, &.{row}, parsed.flag("--json"));
        return 0;
    };
    return writeNothing(ctx, parsed);
}

/// The app focuses the pane (`pane.reveal`): it selects the tab, brings the
/// window to the front and makes the pane the first responder. With
/// `--direction`, the app finds the neighbor with the same rule as the focus
/// keybinds, so the CLI and a keybind cannot pick different panes. No
/// neighbor in that direction is not an error: the pane keeps the focus.
fn paneFocus(ctx: Context, parsed: command.Parsed) Error!u8 {
    var direction: ?m.PaneDirection = null;
    if (parsed.value("--direction")) |word| direction = std.meta.stringToEnum(m.PaneDirection, word) orelse
        return refuse(ctx, .{ .message = "direction must be left, down, up, or right" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |x| x,
        .exit => |code| return code,
    };
    const a = ctx.arena;
    var s = cli.selectorsOf(ctx.env, parsed);
    // The app's view gives the row its fields, and `--tab` the app's titles.
    var view: ?m.ProjectView.Result = null;
    if (try panes.projectOf(a, &state.model.?, s)) |project| switch (try cli.appView(ctx, &conn, try a.dupe(u8, project.id.text))) {
        .view => |v| view = v,
        .none => {},
        .failed => return 1,
    };
    if (view) |v| s.tab_titles = v.tabs;
    const f = switch (try panes.resolve(a, &state.model.?, s)) {
        .found => |f| f,
        .failed => |f| return refuse(ctx, f),
    };
    const reply = switch (conn.request(m.PaneReveal, .{ .id = try a.dupe(u8, f.pane.id.text), .direction = direction }) catch |err| return cli.requestFailed(ctx, conn, err)) {
        .ok => |r| r,
        .err => |e| return cli.appError(ctx, e),
    };
    const focused = try a.dupe(u8, reply.id);
    const after = switch (try readModel(ctx, &conn)) {
        .ok => |x| x,
        .exit => |code| return code,
    };
    const shown = (try panes.findPane(a, &after.model.?, focused)) orelse return writeNothing(ctx, parsed);
    try cli.writePanes(ctx, &.{try cli.rowOf(a, shown, view)}, parsed.flag("--json"));
    return 0;
}

/// Closes the pane that `--pane` or `--session` names. A close never
/// defaults to `MACTERM_SESSION`, as in v1 (issue 1395). With that
/// default, a close with no target ends the shell that runs it.
fn paneClose(ctx: Context, parsed: command.Parsed) Error!u8 {
    if (nonEmpty(parsed.value("--pane")) == null and nonEmpty(parsed.value("--session")) == null)
        return refuse(ctx, .{ .message = "pane close requires --pane or --session", .action = "run `macterm pane list` for targets" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |x| x,
        .exit => |code| return code,
    };
    const f = (try resolvePane(ctx, &conn, &state, parsed)) orelse return 1;
    const id = try ctx.arena.dupe(u8, f.pane.id.text);
    const sessions: []const []const u8 = if (f.pane.markdown == null) &.{try ctx.arena.dupe(u8, f.pane.session)} else &.{};
    if (!parsed.flag("--force")) switch (try judgeClose(ctx, &conn, .{ .pane = id }, sessions)) {
        .exit => |code| return code,
        .busy => |busy| if (busy) return refuse(ctx, .{
            .message = "that pane has a running program (closing kills its session)",
            .action = "re-run with --force to close anyway",
        }),
    };
    if (try send(ctx, &conn, m.PaneClose, .{ .id = .of(id) })) |code| return code;
    return writeNothing(ctx, parsed);
}

/// Zooms the pane, or ends the zoom when it is the zoomed pane of its tab.
fn paneZoom(ctx: Context, parsed: command.Parsed) Error!u8 {
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |x| x,
        .exit => |code| return code,
    };
    const f = (try resolvePane(ctx, &conn, &state, parsed)) orelse return 1;
    const a = ctx.arena;
    const id = try a.dupe(u8, f.pane.id.text);
    const tab = try a.dupe(u8, f.tab.id.text);
    var zoomed = false;
    for (state.zoomed) |z| if (z.tab.eql(f.tab.id) and z.pane.eql(f.pane.id)) {
        zoomed = true;
    };
    if (try send(ctx, &conn, m.PaneZoom, .{ .tab = .of(tab), .pane = if (zoomed) null else .of(id) })) |code| return code;
    return writePaneAfter(ctx, parsed, &conn, id);
}

fn paneResizeSplit(ctx: Context, parsed: command.Parsed) Error!u8 {
    const axis_word = parsed.value("--axis").?;
    const dir: tree.Dir = if (std.mem.eql(u8, axis_word, "horizontal") or std.mem.eql(u8, axis_word, "h"))
        .horizontal
    else if (std.mem.eql(u8, axis_word, "vertical") or std.mem.eql(u8, axis_word, "v"))
        .vertical
    else
        return refuse(ctx, .{ .message = "axis must be horizontal or vertical" });
    const ratio_word = parsed.value("--ratio").?;
    const ratio = std.fmt.parseFloat(f64, ratio_word) catch {
        const message = try std.fmt.allocPrint(ctx.arena, "The value '{s}' is invalid for '--ratio <ratio>'", .{ratio_word});
        try command.writeUsageError(ctx.err, parsed.path, message);
        return command.usage_exit;
    };
    // The tree keeps a ratio from 0.15 to 0.85. Refuse a ratio out of that
    // range: the server would change it and say nothing.
    if (!(ratio >= 0.15 and ratio <= 0.85)) return refuse(ctx, .{ .message = "ratio must be between 0.15 and 0.85" });
    var conn = switch (try cli.connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = switch (try readModel(ctx, &conn)) {
        .ok => |x| x,
        .exit => |code| return code,
    };
    const f = (try resolvePane(ctx, &conn, &state, parsed)) orelse return 1;
    const a = ctx.arena;
    const split = panes.nearestSplit(&f.tab.root, f.pane.id, dir) orelse return refuse(ctx, .{
        .message = try std.fmt.allocPrint(a, "no {s} split around that pane to resize", .{@tagName(dir)}),
        .action = "the pane must be inside a split on that axis",
    });
    const id = try a.dupe(u8, f.pane.id.text);
    const split_id = try a.dupe(u8, split.id.text);
    if (try send(ctx, &conn, m.SplitRatio, .{ .id = .of(split_id), .ratio = ratio })) |code| return code;
    return writePaneAfter(ctx, parsed, &conn, id);
}

fn findProject(data: *const model.ModelData, id: model.ProjectId) ?*const model.Project {
    for (data.projects) |*p| if (p.id.eql(id)) return p;
    return null;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

test "a project name has no > and is not a reserved name" {
    try testing.expectEqualStrings("a project name cannot contain \">\"", nameRefusal("Work>api").?);
    try testing.expectEqual(@as(?[]const u8, null), nameRefusal("client/server"));
    try testing.expectEqualStrings("\"Pinned\" is a reserved name for the pinned tabs", nameRefusal("pinned").?);
    try testing.expectEqualStrings("\"Scratch Tabs\" is a reserved name for the tabs without a project", nameRefusal("Scratch tabs").?);
    // The short name finds the scratch project first (`panes.resolveProject`).
    try testing.expect(nameRefusal("scratch") != null);
    try testing.expectEqual(@as(?[]const u8, null), nameRefusal("backend"));
}

test "a moved project takes its slot, or the end, among the children of its new parent" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x: model.Project = .{ .id = .of("X"), .name = "x", .path = "/x" };
    const y: model.Project = .{ .id = .of("Y"), .name = "y", .path = "/y" };
    const z: model.Project = .{ .id = .of("Z"), .name = "z", .path = "/z" };
    const siblings = [_]*const model.Project{ &x, &y };
    const ids = struct {
        fn text(al: std.mem.Allocator, order: []const model.ProjectId) ![]const u8 {
            var out: std.ArrayList(u8) = .empty;
            for (order) |o| try out.appendSlice(al, o.text);
            return out.items;
        }
    };
    // From another parent: the end, or a slot from 1 to the count + 1.
    try testing.expectEqualStrings("XYZ", try ids.text(a, (try moveOrder(a, &siblings, &z, null)).?));
    try testing.expectEqualStrings("ZXY", try ids.text(a, (try moveOrder(a, &siblings, &z, 1)).?));
    try testing.expectEqualStrings("XYZ", try ids.text(a, (try moveOrder(a, &siblings, &z, 3)).?));
    try testing.expectEqual(null, try moveOrder(a, &siblings, &z, 4));
    try testing.expectEqual(null, try moveOrder(a, &siblings, &z, 0));
    // In the same parent: the slot is the final place.
    try testing.expectEqualStrings("YX", try ids.text(a, (try moveOrder(a, &siblings, &x, 2)).?));
    try testing.expectEqual(null, try moveOrder(a, &siblings, &x, 3));
}

test "project list shows a tree on a terminal and the parent's path to a pipe" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_]ProjectRow{
        .{ .index = 1, .id = "P1", .name = "Work", .path = "/w", .active = true, .tabCount = 1, .parent = "", .parentID = "" },
        .{ .index = 2, .id = "P2", .name = "api", .path = "/w/api", .active = false, .tabCount = 0, .parent = "Work", .parentID = "P1" },
    };
    var env: std.process.Environ.Map = .init(a);
    var tty_out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try writeProjects(.{ .arena = a, .io = testing.io, .env = &env, .out = &tty_out.writer, .err = &err.writer, .tty = true }, &rows, false);
    try testing.expectEqualStrings("project:1  *  Work   1 tab   /w\nproject:2       api  0 tabs  /w/api\n", tty_out.written());
    var pipe_out: std.Io.Writer.Allocating = .init(a);
    try writeProjects(.{ .arena = a, .io = testing.io, .env = &env, .out = &pipe_out.writer, .err = &err.writer }, &rows, false);
    try testing.expectEqualStrings("project:1  *  Work  -     1 tab   /w\nproject:2     api   Work  0 tabs  /w/api\n", pipe_out.written());
}

test "the parent of a project row and of a tab row is its path of names" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tabs = try a.dupe(model.Tab, &.{.{ .id = .of("T1"), .root = .{ .pane = .{ .id = .of("A1"), .session = "s" } }, .focused = .of("A1") }});
    const data: model.ModelData = .{ .projects = try a.dupe(model.Project, &.{
        .{ .id = .of("W"), .name = "Work", .path = "/w" },
        .{ .id = .of("A"), .name = "client/api", .path = "/w/api", .parent = .of("W") },
        .{ .id = .of("L"), .name = "lib", .path = "/w/api/lib", .parent = .of("A"), .tabs = tabs },
    }) };
    const rows = try projectRows(a, &data);
    try testing.expectEqualStrings("", rows[0].parent.?);
    try testing.expectEqualStrings("Work", rows[1].parent.?);
    try testing.expectEqualStrings("Work > client/api", rows[2].parent.?);
    const tab = try tabRow(a, data.projects, &data.projects[2], &data.projects[2].tabs[0], 1, null);
    try testing.expectEqualStrings("Work > client/api > lib", tab.parent.?);
}
