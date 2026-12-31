//! The `macterm` CLI in the server binary (design 011). It keeps the grammar,
//! the output and the exit codes of the v1 CLI (`golden/`):
//!
//! - 0: the command worked.
//! - 1: the server refused the command, or it failed.
//! - 2: no server answered.
//! - 64: a usage error (ArgumentParser's `EX_USAGE`).
//!
//! The app ships this binary as `Contents/Resources/bin/macterm` (design 011
//! §3, issue 0236). The golden tests below check each verb against the
//! contract.

const std = @import("std");
const command = @import("command.zig");
const client = @import("client.zig");
const output = @import("output.zig");
const m = @import("../protocol/messages.zig");
const chord = @import("../chord.zig");
const api = @import("api.zig");
const mcp = @import("mcp.zig");
const ssh = @import("ssh.zig");
const palette_exec = @import("palette_exec.zig");
const askpass = @import("askpass.zig");
const model_verbs = @import("model_verbs.zig");
const make_verbs = @import("make_verbs.zig");
const debug_verbs = @import("debug_verbs.zig");
const panes = @import("panes.zig");
const model = @import("../model/model.zig");

const Command = command.Command;
const Option = command.Option;

/// Where a run reads and writes.
pub const Context = struct {
    /// An arena: the CLI is short-lived.
    arena: std.mem.Allocator,
    /// For files: the cache of `ssh`.
    io: std.Io,
    env: *const std.process.Environ.Map,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// stdin, for `api call --args -`.
    in: ?*std.Io.Reader = null,
    /// stdout is a terminal: `project list` shows a tree.
    tty: bool = false,
};

pub const socket_option: Option = .{ .names = &.{"--socket"}, .value = "socket", .abstract = "Server socket path. It overrides discovery." };
pub const json_option: Option = .{ .names = &.{"--json"}, .abstract = "Print the raw JSON payload instead of a table." };

const status_command: Command = .{
    .name = "status",
    .abstract = "Show whether the Macterm app and its server are running.",
    .options = &.{ socket_option, json_option },
};

/// `macterm help <subcommand>`: ArgumentParser's own help command.
const help_command: Command = .{ .name = "help", .abstract = "Show subcommand help information.", .hidden = true };

// ── The pane and session verbs (design 011 issue 5) ─────────────────────────

pub const project_option: Option = .{ .names = &.{"--project"}, .value = "project", .abstract = "Project scope (name, UUID, or index). The default is the active project." };
pub const tab_option: Option = .{ .names = &.{"--tab"}, .value = "tab", .abstract = "Tab scope (title, UUID, or index)." };
pub const pane_option: Option = .{ .names = &.{"--pane"}, .value = "pane", .abstract = "Target pane by UUID, or index within the tab (pane:2)." };
pub const session_option: Option = .{ .names = &.{"--session"}, .value = "session", .abstract = "Target pane by session name (restart-stable)." };
pub const target_and_connection = [_]Option{ project_option, tab_option, pane_option, session_option, socket_option, json_option };

const pane_inspect_command: Command = .{
    .name = "inspect",
    .abstract = "Show the live terminal state of a pane: grid, scrollback and foreground process.",
    .options = &target_and_connection,
};

const pane_dump_command: Command = .{
    .name = "dump",
    .abstract = "Print the terminal text of a pane: the viewport, or the full scrollback with --scrollback.",
    .options = &([_]Option{.{ .names = &.{"--scrollback"}, .abstract = "Include the full scrollback, not only the visible viewport." }} ++ target_and_connection),
};

const pane_run_command: Command = .{
    .name = "run",
    .abstract = "Type a command into the shell of a live pane. Add a newline.",
    .usage = "macterm pane run [<options>] [--] <command> ...",
    .discussion =
    \\Pastes a command line into an existing pane's shell and submits it.
    \\
    \\Put the command line after `--`: everything after it is typed verbatim, dashes included, so `macterm pane run --session X -- ls -la` types `ls -la` into X. Before `--`, this command's flags are parsed wherever they appear and words with no leading dash are typed, so `macterm pane run ls` needs no `--`. Any other dash-prefixed word before `--` is an error and nothing is typed: `macterm pane run ls -la` refuses rather than guess whose flag `-la` is. `--help` or `-h` before `--` shows this help.
    \\
    \\`--no-submit` withholds the trailing newline, so the text lands on the prompt unsubmitted — pre-filling a command for a human to inspect, or feeding a TUI that submits on its own terms. Follow it with `macterm pane key return` to execute; that Return registers as a real command submission, exactly as if the text had been typed.
    \\
    \\Both forms ride the terminal's paste path. Reach for `pane key` instead when you need a real key *event* — a control byte (`ctrl+c`) or a named key (`escape`, `up`) — which no text can express.
    \\
    \\With no project/pane/tab/session selector it targets the current pane via $MACTERM_SESSION.
    ,
    .options = &([_]Option{.{ .names = &.{"--no-submit"}, .abstract = "Leave the text at the shell prompt. Do not run it. (This leaves out the newline at the end.)" }} ++ target_and_connection),
    .arguments = &.{.{ .name = "command", .abstract = "The command line to type, after `--`, exactly as you wrote it.", .optional = true, .repeating = true, .unrecognized = true }},
};

const pane_key_command: Command = .{
    .name = "key",
    .abstract = "Send a single key press to a live pane.",
    .discussion =
    \\Delivers one key press through the terminal's key-encoding path — the counterpart to `pane run`, which pastes a whole command line. Use it for control keys, named keys, and single printable keys a TUI reads as keystrokes rather than as pasted text.
    \\
    \\The chord grammar matches keybinds: modifiers ctrl/cmd/shift/opt joined with '+', then one key token. Examples:
    \\
    \\  macterm pane key ctrl+c          # interrupt the foreground process
    \\  macterm pane key escape          # send Esc to a TUI
    \\  macterm pane key up              # arrow key (mode-aware encoding)
    \\  macterm pane key j               # a bare printable key (vim-style nav)
    \\  macterm pane key shift+1         # the shifted character ('!')
    \\  macterm pane key space           # space bar
    \\  macterm pane key 'ctrl+\'        # SIGQUIT char (quote for the shell)
    \\  macterm pane key enter           # submit (alias of 'return')
    \\
    \\Option chords stay on the raw encoding path — their character is a keyboard-layout translation this path can't resolve — so use `pane run` when you need the literal text Option would compose.
    \\
    \\With no project/pane/tab/session selector it targets the current pane via $MACTERM_SESSION.
    ,
    .options = &target_and_connection,
    .arguments = &.{.{ .name = "chord", .abstract = "The key combination, for example a, space, ctrl+c, escape, up or ctrl+\\." }},
};

/// A debug verb (design/012 §4): only a Debug build of the app does it, so
/// help does not show it and v1 had no line for it.
const pane_pinch_command: Command = .{
    .name = "pinch",
    .abstract = "[debug] Zoom the picture of a pane as a pinch does: <factor>@<x>,<y> in points from the top left, or reset.",
    .hidden = true,
    .options = &target_and_connection,
    .arguments = &.{.{ .name = "zoom", .abstract = "<factor>@<x>,<y>, for example 2@100,50, or reset." }},
};

/// A debug verb (design/012 §4, the sharpness check), as `pane pinch`.
const pane_capture_command: Command = .{
    .name = "capture",
    .abstract = "[debug] Write the next frame of a pane to a file, as a binary PPM (P6).",
    .hidden = true,
    .options = &([_]Option{
        .{ .names = &.{"--font-size"}, .value = "points", .abstract = "Draw the frame at this font size, then set the font size of the config again." },
        .{ .names = &.{"--cell"}, .value = "WxH", .abstract = "With --font-size, draw each cell at this size in pixels, as the zoomed picture does." },
    } ++ target_and_connection),
    .arguments = &.{.{ .name = "file", .abstract = "The file to write." }},
};

/// A debug verb (design/012 §4, the hit test), as `pane pinch`.
const pane_hit_command: Command = .{
    .name = "hit",
    .abstract = "[debug] Show the word that the terminal finds under a point of a pane, as for a mouse event.",
    .hidden = true,
    .options = &target_and_connection,
    .arguments = &.{.{ .name = "point", .abstract = "<x>,<y> in points from the top left, for example 100,50." }},
};

/// A debug verb (`pane.type`, design/011 §8): a stand-in for the keyboard
/// in the e2e suite. The text goes through the pane's surface, as typed keys
/// do, so the password monitor sees it. `pane run` does not go through a
/// surface.
const pane_type_command: Command = .{
    .name = "type",
    .abstract = "[debug] Type text into a pane through its surface, as the keyboard does. A newline ends the line.",
    .hidden = true,
    .options = &target_and_connection,
    .arguments = &.{.{ .name = "text", .abstract = "The text to type, as it is." }},
};

/// A debug verb (`pane.scroll`): only a Debug build of the app does it.
/// A negative value must be one word with the option (`--pixels=-20`),
/// because a word that starts with a dash is an option.
const pane_scroll_command: Command = .{
    .name = "scroll",
    .abstract = "[debug] Send one precise (pixel) scroll event to a pane and show its scroll state. With no --pixels, only show the state.",
    .hidden = true,
    .options = &([_]Option{.{ .names = &.{"--pixels"}, .value = "dy", .abstract = "The vertical delta in whole points, as a trackpad reports it. The app rounds a fraction. Positive scrolls back. Write a negative value as --pixels=-20." }} ++ target_and_connection),
};

/// A debug verb (`pane.explain`): v1's debug verb of the same name, with where
/// the popover points.
const pane_explain_command: Command = .{
    .name = "explain",
    .abstract = "[debug] Start or close Explain Output in a pane, and show the popover's state and where it points.",
    .hidden = true,
    .options = &target_and_connection,
    .arguments = &.{.{ .name = "action", .abstract = "start or close. With none, only show the state.", .optional = true }},
};

/// A debug verb (`pane.quicklook`).
const pane_quicklook_command: Command = .{
    .name = "quicklook",
    .abstract = "[debug] Open Quick Look for the word at the start of the selection of a pane, and show where its popover points.",
    .hidden = true,
    .options = &target_and_connection,
};

const pane_command: Command = .{
    .name = "pane",
    .abstract = "List, inspect, split, focus and close panes, and run commands in them.",
    .subcommands = &.{ &model_verbs.pane_list_command, &pane_inspect_command, &pane_dump_command, &make_verbs.pane_split_command, &model_verbs.pane_focus_command, &model_verbs.pane_close_command, &pane_run_command, &pane_key_command, &model_verbs.pane_zoom_command, &model_verbs.pane_resize_split_command, &debug_verbs.pane_resize_command, &debug_verbs.pane_password_command, &debug_verbs.pane_copy_mode_command, &debug_verbs.pane_read_only_command, &debug_verbs.pane_restart_command, &pane_pinch_command, &pane_capture_command, &pane_hit_command, &pane_scroll_command, &pane_explain_command, &pane_quicklook_command, &pane_type_command },
    .default = &model_verbs.pane_list_command,
};

const session_name_argument: command.Argument = .{ .name = "name", .abstract = "Session name (macterm-<slug>-<hex>)." };

const session_list_command: Command = .{
    .name = "list",
    .abstract = "List live sessions.",
    .options = &.{ socket_option, json_option },
};

const session_info_command: Command = .{
    .name = "info",
    .abstract = "Show one session.",
    .options = &.{ socket_option, json_option },
    .arguments = &.{session_name_argument},
};

const session_kill_command: Command = .{
    .name = "kill",
    .abstract = "Kill a session. Its shell ends, and the shell of a connected pane exits.",
    .options = &.{ socket_option, json_option },
    .arguments = &.{session_name_argument},
};

const session_command: Command = .{
    .name = "session",
    .abstract = "Inspect and kill terminal sessions.",
    .subcommands = &.{ &session_list_command, &session_info_command, &session_kill_command },
    .default = &session_list_command,
};

// ── The app actions (design 011, Decision) ─────────────────────────────────

pub const connection_options = [_]Option{ socket_option, json_option };

const window_list_command: Command = .{
    .name = "list",
    .abstract = "List the open windows and the project that each window shows.",
    .options = &connection_options,
};

const window_new_command: Command = .{
    .name = "new",
    .abstract = "Open another window.",
    .options = &connection_options,
};

const window_focus_command: Command = .{
    .name = "focus",
    .abstract = "Bring a window to the front. It becomes the key window.",
    .options = &connection_options,
    .arguments = &.{.{ .name = "window", .abstract = "Window to focus (index or id)." }},
};

const window_close_command: Command = .{
    .name = "close",
    .abstract = "Close a window. The last visible window hides instead.",
    .options = &([_]Option{.{ .names = &.{"--window"}, .value = "window", .abstract = "Window to close (index or id). The default is the focused window." }} ++ connection_options),
};

const window_command: Command = .{
    .name = "window",
    .abstract = "List, open and close terminal windows.",
    .subcommands = &.{ &window_list_command, &window_new_command, &window_focus_command, &window_close_command },
    .default = &window_list_command,
};

const widget_size_help = "Size as a grid span, COLUMNSxROWS, for example 3x2.";
const widget_argument: command.Argument = .{ .name = "widget", .abstract = "Widget (index, widget:N, or id)." };

const widget_list_command: Command = .{
    .name = "list",
    .abstract = "List desktop widgets.",
    .options = &connection_options,
};

const widget_new_command: Command = .{
    .name = "new",
    .abstract = "Add a locked desktop widget that runs your login shell, in the middle of the desktop.",
    .options = &([_]Option{
        .{ .names = &.{"--size"}, .value = "size", .abstract = widget_size_help ++ " The default is 3x3." },
        .{ .names = &.{"--name"}, .value = "name", .abstract = "A name for the widget. Settings and widgets.yaml show it." },
        .{ .names = &.{"--run"}, .value = "run", .abstract = "Command to type into the shell of the widget each time that it starts a shell." },
    } ++ connection_options),
};

const widget_set_command: Command = .{
    .name = "set",
    .abstract = "Resize a desktop widget. It snaps to the desktop grid.",
    .options = &([_]Option{.{ .names = &.{"--size"}, .value = "size", .abstract = widget_size_help }} ++ connection_options),
    .arguments = &.{widget_argument},
};

const widget_edit_command: Command = .{
    .name = "edit",
    .abstract = "Unlock a widget, so it takes input and you can move it and change its size. You can edit one widget at a time.",
    .options = &connection_options,
    .arguments = &.{widget_argument},
};

const widget_done_command: Command = .{
    .name = "done",
    .abstract = "Lock the widget being edited.",
    .options = &connection_options,
};

const widget_remove_command: Command = .{
    .name = "remove",
    .abstract = "Remove a desktop widget and end its shell and session.",
    .options = &([_]Option{.{ .names = &.{"--force"}, .abstract = "Remove even if a program is running in it. While the app runs, you need this only if Ask before closing is When a program runs or Always in Settings." }} ++ connection_options),
    .arguments = &.{widget_argument},
};

const widget_command: Command = .{
    .name = "widget",
    .abstract = "List, add, edit and remove desktop widgets.",
    .subcommands = &.{ &widget_list_command, &widget_new_command, &widget_set_command, &widget_edit_command, &widget_done_command, &widget_remove_command },
    .default = &widget_list_command,
};

const palette_list_command: Command = .{
    .name = "list",
    .abstract = "List the palettes of the extensions in ~/.config/macterm/extensions with their name, state and any error.",
    .options = &connection_options,
};

const palette_command: Command = .{
    .name = "palette",
    .abstract = "List the palettes of the installed extensions and show if Macterm can read each one.",
    .subcommands = &.{&palette_list_command},
    .default = &palette_list_command,
};

const layout_project_option: Option = .{ .names = &.{"--project"}, .value = "project", .abstract = "Project (name, UUID, or index). The default is the active project." };

const layout_apply_command: Command = .{
    .name = "apply",
    .abstract = "Change the tabs of the project to match its layout file.",
    .options = &([_]Option{ layout_project_option, .{ .names = &.{"--force"}, .abstract = "Apply even when it would close panes." } } ++ connection_options),
};

const layout_save_command: Command = .{
    .name = "save",
    .abstract = "Save the live tabs of the project as its layout file.",
    .options = &([_]Option{layout_project_option} ++ connection_options),
};

const layout_command: Command = .{
    .name = "layout",
    .abstract = "Apply or save the declarative layout file of a project.",
    .subcommands = &.{ &layout_apply_command, &layout_save_command },
};

const tutor_command: Command = .{
    .name = "tutor",
    .abstract = "Print a short tutorial. It uses your current keybinds.",
    .discussion = "Topics: project (projects, tabs, splits and the CLI) and pinned (what the pinned row above the projects is for). The default is project.",
    .options = &connection_options,
    .arguments = &.{.{ .name = "topic", .abstract = "Tutorial topic: project or pinned.", .default = "project", .optional = true }},
};

// ── skills: replaced by mcp (design 014 step H) ─────────────────────────────

/// How to add `macterm mcp` to each agent (design 014 §3). `mcp --help` and
/// the notice of `skills` print it, so the two cannot disagree. Each command
/// is one line, so that it copies whole.
const mcp_setup =
    \\To add the server to an agent, run the command for that agent:
    \\
    \\  Claude Code:
    \\    claude mcp add --scope user macterm -- /Applications/Macterm.app/Contents/Resources/bin/macterm mcp
    \\  Codex:
    \\    codex mcp add macterm -- /Applications/Macterm.app/Contents/Resources/bin/macterm mcp
    \\  Gemini CLI:
    \\    gemini mcp add -s user macterm /Applications/Macterm.app/Contents/Resources/bin/macterm mcp
    \\  OpenCode, in opencode.json:
    \\    "mcp": {"macterm": {"type": "local", "command": ["/Applications/Macterm.app/Contents/Resources/bin/macterm", "mcp"]}}
    \\
    \\For other agents (for example Cursor), add `/Applications/Macterm.app/Contents/Resources/bin/macterm mcp` to their MCP config as a stdio server.
;

/// The notice that `skills` prints in place of the skills, for one release
/// before the verb goes (design 014 §3).
const skills_notice =
    \\An MCP server, `macterm mcp`, replaces the Macterm skills. Remove the Macterm skills from the skills folder of your agent. Then add the server.
    \\
    \\
++ mcp_setup;

const skills_command: Command = .{
    .name = "skills",
    .abstract = "Show how to add the MCP server that replaces the skills for AI coding agents.",
    .discussion = skills_notice,
    .arguments = &.{.{ .name = "ignored", .abstract = "Ignored, so that an earlier script that gives a skill name, --list or --json gets this notice.", .optional = true, .repeating = true, .unrecognized = true }},
};

/// `skills`: the notice, on stdout with exit 0, so that a script that pipes
/// it into a skill file gets no stale skill.
fn skillsRun(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    _ = parsed;
    try command.writeText(ctx.out, skills_notice);
    return 0;
}

// ── ssh and askpass (design 011 issue 6) ────────────────────────────────────

const ssh_command: Command = .{
    .name = "ssh",
    .abstract = "Run ssh with terminfo install and environment forwarding. It works with no running app.",
    .discussion =
    \\Installs the bundled xterm-ghostty terminfo of Macterm on the destination at the first connection (the result is cached). Sets TERM to a value that the host can resolve. Requests SendEnv forwarding for COLORTERM, TERM_PROGRAM and TERM_PROGRAM_VERSION. Then it replaces itself with the real ssh. The flags and the destination of ssh pass through exactly as you wrote them:
    \\
    \\  macterm ssh user@example.com
    \\  macterm ssh -p 2222 -i ~/.ssh/id_ed25519 user@example.com
    \\  macterm ssh --terminfo=false user@example.com
    \\
    \\This is the engine behind the ssh wrapper of the shell integration (the ssh-env and ssh-terminfo features). It mirrors `ghostty +ssh`.
    ,
    .options = &.{
        .{ .names = &.{"--forward-env"}, .value = "forward-env", .default = "true", .abstract = "Set TERM and request SendEnv forwarding." },
        .{ .names = &.{"--terminfo"}, .value = "terminfo", .default = "true", .abstract = "Install the bundled xterm-ghostty terminfo at the first connection." },
        .{ .names = &.{"--cache"}, .value = "cache", .default = "true", .abstract = "Use the terminfo install cache." },
        .{ .names = &.{"--ssh"}, .value = "ssh", .default = "ssh", .abstract = "Path to the ssh binary. The default is the first `ssh` in PATH." },
        .{ .names = &.{"--verbose"}, .abstract = "Print status lines to stderr." },
    },
    .arguments = &.{.{ .name = "ssh-args", .abstract = "Arguments for ssh, exactly as you wrote them (flags, destination, command).", .optional = true, .repeating = true, .passthrough = true }},
};

/// `ssh`: needs no server. It ends in the exec of ssh.
fn sshRun(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const options = (try ssh.readOptions(ctx.err, parsed)) orelse return command.usage_exit;
    const tmp = ctx.env.get("TMPDIR") orelse "/tmp/";
    const env: ssh.Env = .{
        .arena = ctx.arena,
        .io = ctx.io,
        .home = ctx.env.get("HOME") orelse home: {
            // As `NSHomeDirectory`: the user's record.
            const pw = std.c.getpwuid(std.c.getuid()) orelse break :home null;
            break :home if (pw.dir) |d| std.mem.span(d) else null;
        },
        .tmp = if (std.mem.endsWith(u8, tmp, "/")) tmp else try std.mem.concat(ctx.arena, u8, &.{ tmp, "/" }),
        .err = ctx.err,
    };
    const argv = switch (try ssh.plan(env, options, parsed.positionals)) {
        .exec => |argv| argv,
        .exit => |code| return code,
    };
    try ctx.out.flush();
    try ctx.err.flush();
    const reason = try ssh.exec(ctx.arena, argv);
    try output.writeError(ctx.err, try std.fmt.allocPrint(ctx.arena, "failed to run {s}: {s}", .{ argv[0], reason }), null);
    return 1;
}

// ── _internal ──────────────────────────────────────────────────────────────

/// `_internal askpass`: the `SSH_ASKPASS` of an ssh master of the app, through
/// the `macterm-askpass` shim (`askpass.zig`).
const askpass_command: Command = .{
    .name = "askpass",
    .abstract = "Ask Macterm what an ssh login asks. ssh runs it; you do not.",
    .hidden = true,
    .arguments = &.{.{ .name = "prompt", .abstract = "The prompt that ssh gives.", .optional = true }},
};

/// `_internal palette-exec`: the runner of a palette `run:` action
/// (`palette_exec.zig`). It needs no server.
const palette_exec_command: Command = .{
    .name = "palette-exec",
    .abstract = "Run the command of a palette action, then the shell of the pane. Macterm uses this command.",
    .hidden = true,
    .arguments = &.{.{ .name = "arguments", .abstract = "", .optional = true, .repeating = true, .passthrough = true, .raw = true }},
};

/// The commands that Macterm, ssh or the server runs and a person does not
/// (`command.internal_group`). The group and each command in it are hidden,
/// so no help lists them. `main.zig` runs the server's own verbs of the group.
const internal_command: Command = .{
    .name = command.internal_group,
    .abstract = "Commands that Macterm runs. You do not.",
    .hidden = true,
    .subcommands = &.{ &askpass_command, &palette_exec_command },
};

// ── api (design 011 §4) ─────────────────────────────────────────────────────

const method_argument: command.Argument = .{ .name = "method", .abstract = "The name of the method, as `macterm api list` prints it." };

const api_list_command: Command = .{
    .name = "list",
    .abstract = "List the methods of the server that this CLI can call. It works with no server.",
    .options = &.{.{ .names = &.{"--json"}, .abstract = "Print JSON: the name, level and description of each method." }},
};

const api_describe_command: Command = .{
    .name = "describe",
    .abstract = "Print a method as JSON: its arguments and its result as JSON Schema. It works with no server.",
    .arguments = &.{method_argument},
};

const api_call_command: Command = .{
    .name = "call",
    .abstract = "Send one request to the server and print its result as JSON.",
    .options = &.{
        .{ .names = &.{"--args"}, .value = "json", .abstract = "The arguments as a JSON object, or - to read them from stdin. The default is {}." },
        socket_option,
    },
    .arguments = &.{method_argument},
};

const api_command: Command = .{
    .name = "api",
    .abstract = "List, describe and call the methods of the server's protocol.",
    .discussion =
    \\The methods and their types come from the protocol of this build. The arguments and the result use the keys of the protocol (snake_case). Bytes are JSON strings.
    ,
    .subcommands = &.{ &api_list_command, &api_describe_command, &api_call_command },
};

fn apiList(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    if (parsed.flag("--json")) {
        try output.writeJson(ctx.arena, ctx.out, try api.listJson(ctx.arena));
    } else try output.writeColumns(ctx.arena, ctx.out, try api.listRows(ctx.arena));
    return 0;
}

fn apiMethod(ctx: Context, name: []const u8) error{ OutOfMemory, WriteFailed }!?api.Method {
    if (api.find(name)) |method| return method;
    try output.writeError(ctx.err, try std.fmt.allocPrint(ctx.arena, "no method named \"{s}\"", .{name}), "run `macterm api list` for their names");
    return null;
}

fn apiDescribe(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const method = (try apiMethod(ctx, parsed.positionals[0])) orelse return 1;
    try output.writeJson(ctx.arena, ctx.out, try api.describe(ctx.arena, method));
    return 0;
}

fn apiCall(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const method = (try apiMethod(ctx, parsed.positionals[0])) orelse return 1;
    const text = parsed.value("--args") orelse "{}";
    const json = if (!std.mem.eql(u8, text, "-")) text else read: {
        const in = ctx.in orelse break :read "";
        // A request that is larger than one frame cannot go.
        break :read in.allocRemaining(ctx.arena, .limited(server_frame_max)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StreamTooLong => {
                try output.writeError(ctx.err, "the arguments on stdin are larger than one request holds (1 MiB)", null);
                return 1;
            },
            else => {
                try output.writeError(ctx.err, "could not read the arguments from stdin", null);
                return 1;
            },
        };
    };
    const value = std.json.parseFromSliceLeaky(std.json.Value, ctx.arena, json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try output.writeError(ctx.err, "the arguments are not JSON", "give a JSON object, for example --args '{\"id\": \"macterm-x\"}'");
            return 1;
        },
    };
    inline for (m.methods) |M| {
        if (comptime m.maySend(M, .local)) if (std.mem.eql(u8, method.name, M.name)) return apiSend(ctx, parsed, M, value);
    }
    unreachable;
}

/// `server.frame_max`: the server reads no larger request.
const server_frame_max = 1024 * 1024;

fn apiSend(ctx: Context, parsed: command.Parsed, comptime M: type, value: std.json.Value) error{ OutOfMemory, WriteFailed }!u8 {
    var fault: api.Fault = .{};
    const args = api.fromJson(M.Args, ctx.arena, value, &fault) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => {
            const message = try std.fmt.allocPrint(ctx.arena, "args{s}: {s}", .{ fault.path.items, fault.message });
            try output.writeError(ctx.err, message, "run `macterm api describe " ++ M.name ++ "` for the arguments");
            return 1;
        },
    };
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    switch (conn.request(M, args) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => |result| try output.writeJson(ctx.arena, ctx.out, try api.toJson(ctx.arena, result)),
        .err => |e| {
            try output.writeError(ctx.err, try std.fmt.allocPrint(ctx.arena, "{s} ({s})", .{ e.message, e.code }), null);
            return 1;
        },
    }
    return 0;
}

// ── mcp (design 014) ────────────────────────────────────────────────────────

const mcp_command: Command = .{
    .name = "mcp",
    .abstract = "Run an MCP server on stdin and stdout for AI coding agents. It works with no running app.",
    .discussion =
    \\The agent starts this command and sends JSON-RPC messages, one on each line. Each tool is one method of the server's protocol (see `macterm api list`). The tools connect to Macterm at each call. While Macterm is not running, a tool call fails and tells the agent so.
    \\
    \\
    ++ mcp_setup,
    .options = &.{socket_option},
};

fn mcpRun(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const in = ctx.in orelse return 0;
    mcp.serve(std.heap.page_allocator, .{ .env = ctx.env, .socket = parsed.value("--socket") }, in, ctx.out) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.ReadFailed => return 1,
    };
    return 0;
}

pub const root: Command = .{
    .name = "macterm",
    .abstract = "Control a running Macterm: projects, tabs, panes, sessions.",
    .subcommands = &.{ &status_command, &model_verbs.project_command, &model_verbs.tab_command, &window_command, &widget_command, &palette_command, &pane_command, &make_verbs.grid_command, &make_verbs.open_command, &session_command, &layout_command, &tutor_command, &ssh_command, &skills_command, &internal_command, &debug_verbs.host_command, &api_command, &mcp_command, &help_command },
};

/// Runs one argument line (without the program name) and returns the exit
/// code.
pub fn run(ctx: Context, words: []const []const u8) error{ OutOfMemory, WriteFailed }!u8 {
    switch (try command.parse(ctx.arena, &root, words)) {
        .help => |path| {
            try command.writeHelp(ctx.out, path);
            return 0;
        },
        .usage_error => |e| {
            try command.writeUsageError(ctx.err, e.path, e.message);
            return command.usage_exit;
        },
        .run => |parsed| {
            const c = parsed.command();
            if (c == &status_command) return status(ctx, parsed);
            if (try model_verbs.run(ctx, parsed)) |code| return code;
            if (try make_verbs.run(ctx, parsed)) |code| return code;
            if (try debug_verbs.run(ctx, parsed)) |code| return code;
            if (c == &pane_run_command) return paneRun(ctx, parsed);
            if (c == &pane_key_command) return paneKey(ctx, parsed);
            if (c == &pane_dump_command) return paneDump(ctx, parsed);
            if (c == &pane_inspect_command) return paneInspect(ctx, parsed);
            if (c == &pane_pinch_command) return panePinch(ctx, parsed);
            if (c == &pane_capture_command) return paneCapture(ctx, parsed);
            if (c == &pane_hit_command) return paneHit(ctx, parsed);
            if (c == &pane_scroll_command) return paneScroll(ctx, parsed);
            if (c == &pane_explain_command) return paneExplain(ctx, parsed);
            if (c == &pane_quicklook_command) return paneQuickLook(ctx, parsed);
            if (c == &pane_type_command) return paneType(ctx, parsed);
            if (c == &session_list_command) return sessionList(ctx, parsed);
            if (c == &session_info_command) return sessionInfo(ctx, parsed);
            if (c == &session_kill_command) return sessionKill(ctx, parsed);
            if (c == &skills_command) return skillsRun(ctx, parsed);
            if (c == &api_list_command) return apiList(ctx, parsed);
            if (c == &api_describe_command) return apiDescribe(ctx, parsed);
            if (c == &api_call_command) return apiCall(ctx, parsed);
            if (c == &mcp_command) return mcpRun(ctx, parsed);
            if (c == &ssh_command) return sshRun(ctx, parsed);
            if (c == &palette_exec_command) {
                try ctx.out.flush();
                return palette_exec.run(ctx.arena, ctx.err, parsed.positionals);
            }
            if (try appVerb(ctx, parsed)) |code| return code;
            if (c == &askpass_command) return askpass.run(ctx.arena, ctx.env, ctx.out, ctx.err, if (parsed.positionals.len > 0) parsed.positionals[0] else "");
            unreachable;
        },
    }
}

// ── status ──────────────────────────────────────────────────────────────────

/// What `status` prints. `version` and `pid` are the app's, with the JSON
/// keys of v1; they are null with no app. `server` is the server that
/// answers. There is no active project: `window list` gives the project of
/// each window.
pub const Status = struct {
    version: ?[]const u8 = null,
    pid: ?i64 = null,
    server: ?Server = null,

    pub const Server = struct { version: []const u8, pid: ?i64 = null };
};

/// `status`: the app's version and pid, then the server's build and pid.
/// With no app, the server line only, and exit 2 (as v1 with no app), so
/// that `until macterm status; do sleep 0.2; done` waits for the app.
fn status(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const server: Status.Server = .{ .version = conn.hello.build, .pid = if (conn.pid) |p| p else null };
    const app: AppAnswer = switch (conn.request(m.AppInfo, .{}) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => |info| .{ .ok = info },
        .err => |e| .{ .err = .{ .code = e.code, .message = e.message, .hint = e.hint } },
    };
    return reportStatus(ctx, server, app, parsed.flag("--json"));
}

/// The server's answer to `app.info`.
const AppAnswer = union(enum) {
    ok: m.AppInfo.Result,
    err: struct { code: []const u8, message: []const u8, hint: ?[]const u8 = null },
};

/// Prints the status of `server` and `app`, and returns the exit code.
fn reportStatus(ctx: Context, server: Status.Server, app: AppAnswer, json: bool) error{ OutOfMemory, WriteFailed }!u8 {
    switch (app) {
        .ok => |info| {
            try writeStatus(ctx, .{ .version = info.version, .pid = info.pid, .server = server }, true, json);
            return 0;
        },
        .err => |e| {
            if (!std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app))) {
                try output.writeError(ctx.err, e.message, e.hint);
                return 1;
            }
            try writeStatus(ctx, .{ .server = server }, false, json);
            return 2;
        },
    }
}

/// `app` is false with no app: then only the server line prints.
fn writeStatus(ctx: Context, s: Status, app: bool, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var fields: std.json.ObjectMap = .empty;
        if (s.version) |v| try fields.put(ctx.arena, "version", .{ .string = v });
        if (s.pid) |pid| try fields.put(ctx.arena, "pid", .{ .integer = pid });
        if (s.server) |server| {
            var info: std.json.ObjectMap = .empty;
            try info.put(ctx.arena, "version", .{ .string = server.version });
            if (server.pid) |pid| try info.put(ctx.arena, "pid", .{ .integer = pid });
            try fields.put(ctx.arena, "server", .{ .object = info });
        }
        var data: std.json.ObjectMap = .empty;
        try data.put(ctx.arena, "status", .{ .object = fields });
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    if (app) {
        try ctx.out.writeAll("Macterm");
        if (s.version) |v| try ctx.out.print(" {s}", .{v});
        if (s.pid) |pid| try ctx.out.print(" (pid {d})", .{pid});
        try ctx.out.writeByte('\n');
    }
    if (s.server) |server| {
        try ctx.out.print("Server {s}", .{server.version});
        if (server.pid) |pid| try ctx.out.print(" (pid {d})", .{pid});
        try ctx.out.writeByte('\n');
    }
}

// ── Pane targets ────────────────────────────────────────────────────────────

/// The selectors of a pane verb (v1's `PaneTarget`). `MACTERM_SESSION`
/// counts only when no `--session`, `--project`, `--tab` or `--pane` is
/// given: each one names another place than this pane. So `--project` alone
/// is the active tab of that project, inside a pane as outside. `--session ""`
/// is given, and selects no session. `--project ""` is not given: it names no
/// project.
pub fn selectorsOf(env: *const std.process.Environ.Map, parsed: command.Parsed) panes.Selectors {
    const elsewhere = nonEmpty(parsed.value("--project")) != null or parsed.value("--tab") != null or parsed.value("--pane") != null;
    return .{
        .project = parsed.value("--project"),
        .tab = parsed.value("--tab"),
        .pane = parsed.value("--pane"),
        .session = parsed.value("--session") orelse if (elsewhere) null else nonEmpty(env.get("MACTERM_SESSION")),
    };
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

/// The pane that a pane verb acts on: its session, and its row when the
/// model has the pane.
/// `pane`: the id of a pane that shows a Markdown file, with an empty
/// session. Only `resolveTargetOrDocument` gives one.
pub const Target = struct { session: []const u8, row: ?PaneRow = null, pane: []const u8 = "" };

/// The pane that the selectors name, from the model, or null after the
/// error is printed (exit 1). A session that no pane of the model shows is
/// still a target when only `--session` names it: the session verbs act on
/// any session. `row`: the verb prints the pane's row, so the CLI asks the
/// app for its fields. It also asks when `--tab` can be a title that only
/// the app has. A pane that shows a Markdown file has no session, so no verb
/// that needs a terminal acts on it.
pub fn resolveTarget(ctx: Context, conn: *client.Connection, parsed: command.Parsed, row: bool) error{ OutOfMemory, WriteFailed }!?Target {
    return resolveTargetOf(ctx, conn, parsed, row, false);
}

/// `resolveTarget`, and a pane that shows a Markdown file is a target too:
/// its `pane` is the pane's id, and its session is empty. For a verb that
/// acts on the view of either kind of pane (`pane pinch`).
fn resolveTargetOrDocument(ctx: Context, conn: *client.Connection, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!?Target {
    return resolveTargetOf(ctx, conn, parsed, false, true);
}

fn resolveTargetOf(ctx: Context, conn: *client.Connection, parsed: command.Parsed, row: bool, documents: bool) error{ OutOfMemory, WriteFailed }!?Target {
    var s = selectorsOf(ctx.env, parsed);
    const state = switch (conn.request(m.StateSubscribe, .{ .status_read = false }) catch |err| {
        _ = try requestFailed(ctx, conn.*, err);
        return null;
    }) {
        .ok => |r| r,
        .err => |e| {
            try output.writeError(ctx.err, e.message, null);
            return null;
        },
    };
    const only_session = nonEmpty(s.session) != null and nonEmpty(s.project) == null and nonEmpty(s.tab) == null and nonEmpty(s.pane) == null;
    const data = state.model orelse {
        if (only_session) return .{ .session = s.session.? };
        try output.writeError(ctx.err, "this server has no model: name the pane with --session <name>", "run `macterm session list` to see live sessions");
        return null;
    };
    if (only_session) {
        const found = (try panes.findSession(ctx.arena, &data, s.session.?)) orelse return .{ .session = s.session.? };
        const view = if (row) switch (try appView(ctx, conn, found.project.id.text)) {
            .view => |v| v,
            .none => null,
            .failed => return null,
        } else null;
        return .{ .session = s.session.?, .row = try rowOf(ctx.arena, found, view) };
    }
    var view: ?m.ProjectView.Result = null;
    if (row or panes.needsTabTitles(s)) if (try panes.projectOf(ctx.arena, &data, s)) |project| {
        switch (try appView(ctx, conn, project.id.text)) {
            .view => |v| view = v,
            .none => {},
            .failed => return null,
        }
    };
    if (view) |v| s.tab_titles = v.tabs;
    switch (try panes.resolve(ctx.arena, &data, s)) {
        .found => |f| {
            if (f.pane.markdown != null) {
                if (documents) return .{ .session = "", .pane = f.pane.id.text };
                try output.writeError(ctx.err, "that pane shows a Markdown file, so it has no terminal", "run `macterm pane list` to find a pane with a session");
                return null;
            }
            return .{ .session = f.pane.session, .row = try rowOf(ctx.arena, f, view) };
        },
        .failed => |f| {
            try output.writeError(ctx.err, f.message, f.action);
            return null;
        },
    }
}

/// What the app shows of the tabs and panes of a project (`project.view`).
pub const AppView = union(enum) {
    view: m.ProjectView.Result,
    /// No app, an app of an older build, or an app that does not have the
    /// project yet: the row has no title, process, state, mirror or leader,
    /// and `--tab` matches only the name that the user gave.
    none,
    /// Any other error, printed: the verb stops, so that a slow app never
    /// gives a wrong "no tab matches".
    failed,
};

pub fn appView(ctx: Context, conn: *client.Connection, project: []const u8) error{ OutOfMemory, WriteFailed }!AppView {
    const reply = conn.request(m.ProjectView, .{ .project = project }) catch |err| {
        _ = try requestFailed(ctx, conn.*, err);
        return .failed;
    };
    return switch (reply) {
        .ok => |r| .{ .view = r },
        .err => |e| {
            for ([_][]const u8{ "no_app", "unknown_method", "not_found" }) |quiet|
                if (std.mem.eql(u8, e.code, quiet)) return .none;
            try output.writeError(ctx.err, e.message, e.hint);
            return .failed;
        },
    };
}

/// One pane, with the JSON keys of v1 (`ControlPaneInfo`). The title, the
/// process, the run state, mirror, leader and outdated are the app's: null
/// when no app answers. A pane that shows a Markdown file has `markdown`, its path,
/// and the file name as `title`; it has no session, process or state.
pub const PaneRow = struct {
    index: usize,
    id: []const u8,
    session: ?[]const u8 = null,
    tabIndex: usize,
    tabID: []const u8,
    title: ?[]const u8 = null,
    process: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    focused: bool,
    state: ?[]const u8 = null,
    mirror: ?bool = null,
    leader: ?bool = null,
    outdated: ?bool = null,
    markdown: ?[]const u8 = null,
};

pub fn rowOf(a: std.mem.Allocator, f: panes.Found, view: ?m.ProjectView.Result) error{OutOfMemory}!PaneRow {
    // v1 gave the live folder, else the folder of the project.
    const cwd = f.pane.cwd orelse if (f.pane.origin_path.len > 0) f.pane.origin_path else null;
    if (f.pane.markdown) |file| {
        const path = try a.dupe(u8, file);
        return .{
            .title = std.fs.path.basename(path),
            .markdown = path,
            .index = f.pane_index,
            .id = try a.dupe(u8, f.pane.id.text),
            .tabIndex = f.tab_index,
            .tabID = try a.dupe(u8, f.tab.id.text),
            .cwd = if (cwd) |c| try a.dupe(u8, c) else null,
            .focused = panes.isFocused(f),
        };
    }
    const shown: ?m.PaneView = if (view) |v| for (v.panes) |p| {
        if (std.ascii.eqlIgnoreCase(p.id, f.pane.id.text)) break p;
    } else null else null;
    return .{
        .title = if (shown) |p| p.title else null,
        .process = if (shown) |p| p.process else null,
        .state = if (shown) |p| stateName(p) else null,
        .mirror = if (shown) |p| p.mirror else null,
        .leader = if (shown) |p| p.leader else null,
        .outdated = if (shown) |p| p.outdated else null,
        .index = f.pane_index,
        .id = try a.dupe(u8, f.pane.id.text),
        .session = try a.dupe(u8, f.pane.session),
        .tabIndex = f.tab_index,
        .tabID = try a.dupe(u8, f.tab.id.text),
        .cwd = if (cwd) |c| try a.dupe(u8, c) else null,
        .focused = panes.isFocused(f),
    };
}

/// The run state of a row: `failed` for a run that ended with the red
/// Failed mark that nobody saw (`m.PaneView.failed`), else the app's state.
/// It clears as the mark clears.
fn stateName(p: m.PaneView) []const u8 {
    return if (p.state == .done and p.failed) "failed" else @tagName(p.state);
}

/// Adds what the app shows of the pane to `row`. The strings point into
/// the reply: print the row before the next request.
pub fn addView(row: *PaneRow, view: m.ProjectView.Result) void {
    if (row.markdown != null) return;
    for (view.panes) |p| if (std.ascii.eqlIgnoreCase(p.id, row.id)) {
        row.title = p.title;
        row.process = p.process;
        row.state = stateName(p);
        row.mirror = p.mirror;
        row.leader = p.leader;
        row.outdated = p.outdated;
        return;
    };
}

/// v1's pane table (`renderPanes`): `tab:N  pane:M  *  session  process
/// cwd  state`. A pane that shows a Markdown file has the file name in the
/// place of the process.
pub fn writePanes(ctx: Context, rows: []const PaneRow, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var data: std.json.ObjectMap = .empty;
        if (rows.len > 0) {
            var list: std.json.Array = .init(ctx.arena);
            for (rows) |row| try list.append(try toJson(ctx.arena, row));
            try data.put(ctx.arena, "panes", .{ .array = list });
        }
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    if (rows.len == 0) return;
    const table = try ctx.arena.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| {
        const all = [_][]const u8{
            try std.fmt.allocPrint(ctx.arena, "tab:{d}", .{row.tabIndex}),
            try std.fmt.allocPrint(ctx.arena, "pane:{d}", .{row.index}),
            if (row.focused) "*" else " ",
            row.session orelse "-",
            if (row.markdown) |file| std.fs.path.basename(file) else row.process orelse "-",
            row.cwd orelse "-",
            row.state orelse "-",
        };
        // A file has no run state: its row ends at the folder, not in a lone
        // `-` (UI review 1049).
        cells.* = try ctx.arena.dupe([]const u8, if (row.markdown != null) all[0 .. all.len - 1] else &all);
    }
    try output.writeColumns(ctx.arena, ctx.out, table);
}

// ── pane run ────────────────────────────────────────────────────────────────

/// What `pane run` types, or the usage error of a stray flag.
pub const RunLine = union(enum) { text: []const u8, stray: []const u8 };

/// The words of `pane run`: plain words before `--` and every word after it
/// are typed. A word with a dash before `--` is refused: it is a mistyped
/// flag or a flag of the typed command, and a guess types into the wrong
/// place. A lone `-` is a word.
pub fn runLine(arena: std.mem.Allocator, words: []const []const u8) error{OutOfMemory}!RunLine {
    var typed: std.ArrayList([]const u8) = .empty;
    var after = false;
    for (words) |word| {
        if (!after and std.mem.eql(u8, word, "--")) {
            after = true;
            continue;
        }
        if (!after and word.len > 1 and word[0] == '-') return .{ .stray = word };
        try typed.append(arena, word);
    }
    return .{ .text = try std.mem.join(arena, " ", typed.items) };
}

/// `word` quoted for a POSIX shell, bare when it needs no quotes (v1's
/// `shellQuoted`).
fn writeShellWord(w: *std.Io.Writer, word: []const u8) std.Io.Writer.Error!void {
    var bare = word.len > 0;
    for (word) |c| {
        if (!(std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "@%+=:,./_-", c) != null)) bare = false;
    }
    if (bare) return w.writeAll(word);
    try w.writeByte('\'');
    for (word) |c| if (c == '\'') try w.writeAll("'\\''") else try w.writeByte(c);
    try w.writeByte('\'');
}

/// The usage error of a stray flag, with the same line moved after `--`.
fn writeStray(ctx: Context, parsed: command.Parsed, stray: []const u8) error{ OutOfMemory, WriteFailed }!void {
    var fix: std.Io.Writer.Allocating = .init(ctx.arena);
    const w = &fix.writer;
    try w.writeAll("macterm pane run");
    if (parsed.flag("--no-submit")) try w.writeAll(" --no-submit");
    for ([_][]const u8{ "--project", "--tab", "--pane", "--session", "--socket" }) |name| {
        if (parsed.value(name)) |v| {
            try w.print(" {s} ", .{name});
            try writeShellWord(w, v);
        }
    }
    if (parsed.flag("--json")) try w.writeAll(" --json");
    try w.writeAll(" --");
    var typed: std.ArrayList([]const u8) = .empty;
    var after = false;
    for (parsed.positionals) |word| {
        if (!after and std.mem.eql(u8, word, "--")) {
            after = true;
            continue;
        }
        try typed.append(ctx.arena, word);
    }
    for (typed.items) |word| {
        try w.writeByte(' ');
        try writeShellWord(w, word);
    }
    const message = try std.fmt.allocPrint(ctx.arena, "`{s}` is not a `pane run` option, so nothing was typed. To type it, put the command line after `--`:\n  {s}", .{ stray, fix.written() });
    try command.writeUsageError(ctx.err, parsed.path, message);
}

fn paneRun(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const text = switch (try runLine(ctx.arena, parsed.positionals)) {
        .text => |t| t,
        .stray => |word| {
            try writeStray(ctx, parsed, word);
            return command.usage_exit;
        },
    };
    if (text.len == 0) {
        try output.writeError(ctx.err, "nothing to run", null);
        return 1;
    }
    return paneVerb(ctx, parsed, m.SessionSend, .{ .id = "", .text = .{ .bytes = text }, .submit = !parsed.flag("--no-submit") });
}

// ── pane key ────────────────────────────────────────────────────────────────

fn paneKey(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const raw = parsed.positionals[0];
    if (chord.parse(raw) == null) {
        const message = try std.fmt.allocPrint(ctx.arena, "unrecognized key combination '{s}'", .{raw});
        try output.writeError(ctx.err, message, "use a name such as ctrl+c, escape, up or ctrl+\\ (see `macterm pane key --help`)");
        return 1;
    }
    return paneVerb(ctx, parsed, m.SessionKey, .{ .id = "", .chord = raw });
}

/// Sends `args` to the session of the target pane, then prints the pane's
/// row, as v1 did.
fn paneVerb(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try resolveTarget(ctx, &conn, parsed, true)) orelse return 1;
    var sent = args;
    sent.id = target.session;
    switch (conn.request(M, sent) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => {},
        .err => |e| return serverError(ctx, e, target.session),
    }
    const rows: []const PaneRow = if (target.row) |r| &.{r} else &.{};
    try writePanes(ctx, rows, parsed.flag("--json"));
    return 0;
}

/// Sends a request whose result has nothing to print. `--json` prints the
/// empty payload, as v1 printed a reply with no data.
fn simple(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    switch (conn.request(M, args) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => {},
        .err => |e| return serverError(ctx, e, sessionArg(M, args)),
    }
    if (parsed.flag("--json")) try output.writeJson(ctx.arena, ctx.out, .{ .object = .empty });
    return 0;
}

fn sessionArg(comptime M: type, args: M.Args) ?[]const u8 {
    return if (@hasField(M.Args, "id")) args.id else null;
}

/// The server's error. `not_found` for a session name gets v1's hint, and a
/// text with no "zmx". `no_app` exits 2, as for no server: the app quit while
/// the input waited for a new pane's session.
fn serverError(ctx: Context, e: m.ErrorInfo, session: ?[]const u8) error{ OutOfMemory, WriteFailed }!u8 {
    if (std.mem.eql(u8, e.code, "not_found")) if (session) |name| {
        try writeNoSession(ctx, name);
        return 1;
    };
    try output.writeError(ctx.err, e.message, e.hint);
    return if (std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app))) 2 else 1;
}

fn writeNoSession(ctx: Context, name: []const u8) error{ OutOfMemory, WriteFailed }!void {
    const message = try std.fmt.allocPrint(ctx.arena, "no session named \"{s}\"", .{name});
    try output.writeError(ctx.err, message, "run `macterm session list` to see live sessions");
}

// ── pane dump ───────────────────────────────────────────────────────────────

/// What `pane dump` prints, with the JSON keys of v1. `id` is the pane's,
/// from the model: absent for a session that no pane shows.
pub const Dump = struct {
    id: ?[]const u8 = null,
    session: []const u8,
    scrollback: bool,
    bytes: usize,
    text: []const u8,
};

fn paneDump(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try resolveTarget(ctx, &conn, parsed, false)) orelse return 1;
    const id = target.session;
    const scrollback = parsed.flag("--scrollback");
    const result = switch (conn.request(m.SessionHistory, .{ .id = id, .scrollback = scrollback }) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => |r| r,
        .err => |e| return serverError(ctx, e, id),
    };
    const text = result.text.bytes;
    try writeDump(ctx, .{ .id = if (target.row) |r| r.id else null, .session = id, .scrollback = scrollback, .bytes = text.len, .text = text }, parsed.flag("--json"));
    if (result.truncated)
        try ctx.err.print("macterm: the text is longer than one reply holds: this is its last {d} KiB\n", .{text.len / 1024});
    return 0;
}

/// The text as it is, with one newline at the end (v1's `renderDump`).
fn writeDump(ctx: Context, d: Dump, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var data: std.json.ObjectMap = .empty;
        try data.put(ctx.arena, "dump", try toJson(ctx.arena, d));
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    if (d.text.len == 0) return;
    try ctx.out.writeAll(d.text);
    if (d.text[d.text.len - 1] != '\n') try ctx.out.writeByte('\n');
}

// ── pane pinch ──────────────────────────────────────────────────────────────

/// The argument of `pane pinch`: a factor about a point, or reset.
pub const PinchSpec = union(enum) {
    reset,
    pinch: struct { factor: f64, x: f64, y: f64 },

    /// Null for text that is neither `reset` nor `<factor>@<x>,<y>` with a
    /// factor above 0.
    pub fn parse(text: []const u8) ?PinchSpec {
        if (std.mem.eql(u8, text, "reset")) return .reset;
        const at = std.mem.indexOfScalar(u8, text, '@') orelse return null;
        const comma = std.mem.indexOfScalarPos(u8, text, at, ',') orelse return null;
        const factor = std.fmt.parseFloat(f64, text[0..at]) catch return null;
        const x = std.fmt.parseFloat(f64, text[at + 1 .. comma]) catch return null;
        const y = std.fmt.parseFloat(f64, text[comma + 1 ..]) catch return null;
        if (!(factor > 0) or !std.math.isFinite(factor) or !std.math.isFinite(x) or !std.math.isFinite(y)) return null;
        return .{ .pinch = .{ .factor = factor, .x = x, .y = y } };
    }
};

/// The answer of a debug pane verb, or the exit code.
fn DebugReply(comptime M: type) type {
    return union(enum) { ok: M.Result, exit: u8 };
}

/// Send a debug action for the pane that the options name: `args` with the
/// pane's session as its `id`.
fn debugPaneRequest(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!DebugReply(M) {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return .{ .exit = code },
    };
    defer conn.close();
    const target = (try resolveTarget(ctx, &conn, parsed, false)) orelse return .{ .exit = 1 };
    var sent = args;
    sent.id = target.session;
    return switch (conn.request(M, sent) catch |err| return .{ .exit = try requestFailed(ctx, conn, err) }) {
        .ok => |r| .{ .ok = r },
        .err => |e| .{ .exit = try appError(ctx, e) },
    };
}

/// Print a debug verb's result as JSON under `key`.
fn writeDebugJson(ctx: Context, key: []const u8, value: anytype) error{ OutOfMemory, WriteFailed }!u8 {
    var data: std.json.ObjectMap = .empty;
    try data.put(ctx.arena, key, try toJson(ctx.arena, value));
    try output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    return 0;
}

fn panePinch(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const spec = PinchSpec.parse(parsed.positionals[0]) orelse {
        try command.writeUsageError(ctx.err, parsed.path, "the zoom must be <factor>@<x>,<y> with a factor above 0, or reset");
        return command.usage_exit;
    };
    const args: m.PanePinch.Args = switch (spec) {
        .reset => .{ .id = "", .reset = true },
        .pinch => |p| .{ .id = "", .factor = p.factor, .x = p.x, .y = p.y },
    };
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    // A Markdown pane zooms too. It has no session, so the app finds it by
    // its pane id.
    const target = (try resolveTargetOrDocument(ctx, &conn, parsed)) orelse return 1;
    var sent = args;
    sent.id = target.session;
    if (target.pane.len > 0) sent.pane = target.pane;
    const zoom = switch (conn.request(m.PanePinch, sent) catch |err| return try requestFailed(ctx, conn, err)) {
        .ok => |r| r.zoom,
        .err => |e| return try appError(ctx, e),
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "zoom", zoom);
    try ctx.out.print("scale {d}, offset {d},{d}\n", .{ zoom.scale, zoom.offset_x, zoom.offset_y });
    return 0;
}

fn paneType(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const text = parsed.positionals[0];
    if (text.len == 0) {
        try command.writeUsageError(ctx.err, parsed.path, "the text must not be empty");
        return command.usage_exit;
    }
    return switch (try debugPaneRequest(ctx, parsed, m.PaneType, .{ .id = "", .text = text })) {
        .ok => 0,
        .exit => |code| code,
    };
}

// ── pane capture and pane hit ───────────────────────────────────────────────

fn paneCapture(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const font_size: ?f64 = if (parsed.value("--font-size")) |text| size: {
        const size = std.fmt.parseFloat(f64, text) catch null;
        if (size == null or !(size.? > 0) or !std.math.isFinite(size.?)) {
            try command.writeUsageError(ctx.err, parsed.path, "the font size must be a number above 0");
            return command.usage_exit;
        }
        break :size size.?;
    } else null;
    const cell: ?[2]u32 = if (parsed.value("--cell")) |text| cell: {
        const size = parseCell(text) orelse {
            try command.writeUsageError(ctx.err, parsed.path, "the cell must be <width>x<height>, in whole pixels above 0");
            return command.usage_exit;
        };
        if (font_size == null) {
            try command.writeUsageError(ctx.err, parsed.path, "--cell needs --font-size");
            return command.usage_exit;
        }
        break :cell size;
    } else null;
    // The app writes the file, and its folder is not the CLI's.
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
    const picture = switch (try debugPaneRequest(ctx, parsed, m.PaneCapture, .{
        .id = "",
        .path = path,
        .font_size = font_size,
        .cell_width = if (cell) |c| c[0] else null,
        .cell_height = if (cell) |c| c[1] else null,
    })) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "capture", picture);
    try ctx.out.print("{d}x{d} pixels, scale {d}\n", .{ picture.width, picture.height, picture.scale });
    return 0;
}

/// The value of `pane capture --cell`: `<width>x<height>`, whole pixels
/// above 0.
pub fn parseCell(text: []const u8) ?[2]u32 {
    const x = std.mem.indexOfScalar(u8, text, 'x') orelse return null;
    const width = std.fmt.parseInt(u32, text[0..x], 10) catch return null;
    const height = std.fmt.parseInt(u32, text[x + 1 ..], 10) catch return null;
    if (width == 0 or height == 0) return null;
    return .{ width, height };
}

/// The argument of `pane hit`: `<x>,<y>`, finite.
pub fn parsePoint(text: []const u8) ?struct { x: f64, y: f64 } {
    const comma = std.mem.indexOfScalar(u8, text, ',') orelse return null;
    const x = std.fmt.parseFloat(f64, text[0..comma]) catch return null;
    const y = std.fmt.parseFloat(f64, text[comma + 1 ..]) catch return null;
    if (!std.math.isFinite(x) or !std.math.isFinite(y)) return null;
    return .{ .x = x, .y = y };
}

fn paneHit(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const point = parsePoint(parsed.positionals[0]) orelse {
        try command.writeUsageError(ctx.err, parsed.path, "the point must be <x>,<y>");
        return command.usage_exit;
    };
    const hit = switch (try debugPaneRequest(ctx, parsed, m.PaneHit, .{ .id = "", .x = point.x, .y = point.y })) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "hit", hit);
    try ctx.out.print("{s} at {d},{d}\n", .{ hit.text, hit.x, hit.y });
    return 0;
}

// ── pane scroll, pane explain, pane quicklook ───────────────────────────────

/// The `--pixels` of `pane scroll`: null with no option, an error for text
/// that is not a finite number.
pub fn parsePixels(text: ?[]const u8) error{Invalid}!?f64 {
    const t = text orelse return null;
    const value = std.fmt.parseFloat(f64, t) catch return error.Invalid;
    if (!std.math.isFinite(value)) return error.Invalid;
    return value;
}

/// The action of `pane explain`: null with no argument, an error for a word
/// that is not `start` or `close`.
pub fn parseExplainAction(positionals: []const []const u8) error{Invalid}!?m.ExplainAction {
    if (positionals.len == 0) return null;
    return std.meta.stringToEnum(m.ExplainAction, positionals[0]) orelse error.Invalid;
}

fn writeRect(w: *std.Io.Writer, label: []const u8, rect: ?m.ViewRect) std.Io.Writer.Error!void {
    const r = rect orelse return w.print("{s: <14}-\n", .{label});
    try w.print("{s: <14}{d},{d} {d}x{d}\n", .{ label, r.x, r.y, r.width, r.height });
}

fn paneScroll(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const pixels = parsePixels(parsed.value("--pixels")) catch {
        try command.writeUsageError(ctx.err, parsed.path, "--pixels must be a number of points, for example 20 or --pixels=-20");
        return command.usage_exit;
    };
    const state = switch (try debugPaneRequest(ctx, parsed, m.PaneScroll, .{ .id = "", .pixels = pixels })) {
        .ok => |r| r.scroll,
        .exit => |code| return code,
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "scroll", state);
    if (state.offset) |offset| {
        try ctx.out.print("row {d} of {d}, {d} on screen\n", .{ offset, state.total.?, state.visible.? });
    } else try ctx.out.writeAll("rows -\n");
    try ctx.out.print("sub-row {d} pt, row height {d} pt\n", .{ state.sub_row, state.cell_height });
    return 0;
}

fn paneExplain(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const action = parseExplainAction(parsed.positionals) catch {
        try command.writeUsageError(ctx.err, parsed.path, "the action must be start or close");
        return command.usage_exit;
    };
    const r = switch (try debugPaneRequest(ctx, parsed, m.PaneExplain, .{ .id = "", .action = action })) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "explain", r);
    try ctx.out.print("{s: <14}{}\n{s: <14}{s}\n{s: <14}{s}\n", .{ "shown", r.shown, "phase", r.phase, "source", r.source });
    try writeRect(ctx.out, "anchor", r.anchor);
    try writeRect(ctx.out, "selection-row", r.selection_row);
    if (r.text.len > 0) try ctx.out.print("\n{s}\n", .{r.text});
    return 0;
}

fn paneQuickLook(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const r = switch (try debugPaneRequest(ctx, parsed, m.PaneQuickLook, .{ .id = "" })) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    if (parsed.flag("--json")) return writeDebugJson(ctx, "quicklook", r);
    try ctx.out.print("{s: <14}{s}\n", .{ "word", r.word });
    try writeRect(ctx.out, "anchor", r.anchor);
    try writeRect(ctx.out, "selection-row", r.selection_row);
    return 0;
}

// ── pane inspect ────────────────────────────────────────────────────────────

/// What `pane inspect` prints, with the JSON keys of v1. The cell and
/// surface sizes, the content scale and read-only are the app's: null when
/// no app answers. `id` is the pane's, from the model: null for a session
/// that no pane shows.
pub const Inspect = struct {
    id: ?[]const u8 = null,
    session: []const u8,
    cols: i64,
    rows: i64,
    cellWidthPx: ?i64 = null,
    cellHeightPx: ?i64 = null,
    widthPx: ?i64 = null,
    heightPx: ?i64 = null,
    scrollbackTotal: ?u64 = null,
    scrollbackOffset: ?u64 = null,
    scrollbackLen: ?u64 = null,
    altScreen: ?bool = null,
    contentScale: ?f64 = null,
    foregroundPID: ?i64 = null,
    foregroundArgv: ?[]const []const u8 = null,
    processExited: bool,
    /// The verdict of `pane close` without `--force`: the app's
    /// (`close.judge`) for a pane of the model. With no app, or for a
    /// session that no pane shows, the server's reading. Null when the app
    /// gives another error, or when the session cannot read the foreground.
    needsConfirmQuit: ?bool = null,
    readOnly: ?bool = null,
};

fn paneInspect(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const target = (try resolveTarget(ctx, &conn, parsed, false)) orelse return 1;
    const id = target.session;
    const r = switch (conn.request(m.SessionInspect, .{ .id = id }) catch |err| return requestFailed(ctx, conn, err)) {
        .ok => |r| r,
        .err => |e| return serverError(ctx, e, id),
    };
    var inspect = try inspectOf(ctx.arena, id, r.terminal, r.surface);
    if (target.row) |row| {
        inspect.id = row.id;
        inspect.needsConfirmQuit = switch (conn.request(m.CloseJudge, .{ .pane = row.id }) catch |err| return requestFailed(ctx, conn, err)) {
            .ok => |j| j.ask,
            .err => |e| if (std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app))) inspect.needsConfirmQuit else null,
        };
    }
    try writeInspect(ctx, inspect, parsed.flag("--json"));
    return 0;
}

pub fn inspectOf(arena: std.mem.Allocator, session: []const u8, t: m.TerminalState, surface: ?m.SurfaceState) error{OutOfMemory}!Inspect {
    var argv: ?[]const []const u8 = null;
    if (t.foreground_argv) |words| {
        const list = try arena.alloc([]const u8, words.len);
        for (words, list) |word, *out| out.* = try arena.dupe(u8, word.bytes);
        argv = list;
    }
    return .{
        .session = try arena.dupe(u8, session),
        .cols = t.cols,
        .rows = t.rows,
        .scrollbackTotal = t.scrollback_total,
        .scrollbackOffset = t.scrollback_offset,
        .scrollbackLen = t.scrollback_len,
        .altScreen = t.alt_screen,
        .foregroundPID = t.foreground_pid,
        .foregroundArgv = argv,
        .processExited = t.exited,
        .needsConfirmQuit = if (t.exited) false else t.busy,
        .cellWidthPx = if (surface) |v| if (v.cell_width_px) |x| x else null else null,
        .cellHeightPx = if (surface) |v| if (v.cell_height_px) |x| x else null else null,
        .widthPx = if (surface) |v| if (v.width_px) |x| x else null else null,
        .heightPx = if (surface) |v| if (v.height_px) |x| x else null else null,
        .contentScale = if (surface) |v| v.content_scale else null,
        .readOnly = if (surface) |v| v.read_only else null,
    };
}

fn writeInspect(ctx: Context, i: Inspect, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var data: std.json.ObjectMap = .empty;
        try data.put(ctx.arena, "inspect", try toJson(ctx.arena, i));
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    const a = ctx.arena;
    const dash = "-";
    const pair = struct {
        fn f(arena: std.mem.Allocator, x: ?i64, y: ?i64) ![]const u8 {
            if (x == null or y == null) return "-";
            return std.fmt.allocPrint(arena, "{d}\u{d7}{d}", .{ x.?, y.? });
        }
    }.f;
    const scrollback = if (i.scrollbackTotal) |total|
        try std.fmt.allocPrint(a, "{d} total, {s} offset, {s} len", .{ total, try optText(a, i.scrollbackOffset), try optText(a, i.scrollbackLen) })
    else
        dash;
    const fg = if (i.foregroundPID) |pid| fg: {
        const argv = if (i.foregroundArgv) |words| try std.mem.join(a, " ", words) else "";
        break :fg if (argv.len == 0) try std.fmt.allocPrint(a, "{d}", .{pid}) else try std.fmt.allocPrint(a, "{d} ({s})", .{ pid, argv });
    } else dash;
    // Swift prints a whole Double with ".0".
    const scale = if (i.contentScale) |v|
        (if (v == @floor(v)) try std.fmt.allocPrint(a, "{d}.0", .{v}) else try std.fmt.allocPrint(a, "{d}", .{v}))
    else
        dash;
    try output.writeColumns(a, ctx.out, &.{
        &.{ "session", i.session },
        &.{ "grid", try pair(a, i.cols, i.rows) },
        &.{ "cell px", try pair(a, i.cellWidthPx, i.cellHeightPx) },
        &.{ "surface px", try pair(a, i.widthPx, i.heightPx) },
        &.{ "scrollback", scrollback },
        &.{ "alt-screen", try optText(a, i.altScreen) },
        &.{ "content scale", scale },
        &.{ "foreground", fg },
        &.{ "process exited", if (i.processExited) "true" else "false" },
        &.{ "needs confirm quit", try optText(a, i.needsConfirmQuit) },
        &.{ "read-only", try optText(a, i.readOnly) },
    });
}

fn optText(arena: std.mem.Allocator, v: anytype) error{OutOfMemory}![]const u8 {
    const x = v orelse return "-";
    return switch (@TypeOf(x)) {
        bool => if (x) "true" else "false",
        else => std.fmt.allocPrint(arena, "{d}", .{x}),
    };
}

// ── session list, info, kill ────────────────────────────────────────────────

/// One session, with the JSON keys of v1. `paneID` is the pane of the
/// model that shows it.
pub const SessionRow = struct {
    name: []const u8,
    clients: ?i64 = null,
    leaderPID: ?i64 = null,
    paneID: ?[]const u8 = null,
};

/// `panes`: the rows say which pane shows each session. A server with no
/// model cannot say, and the last column is `-`.
fn writeSessions(ctx: Context, rows: []const SessionRow, panes_known: bool, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var list: std.json.Array = .init(ctx.arena);
        for (rows) |row| try list.append(try toJson(ctx.arena, row));
        var data: std.json.ObjectMap = .empty;
        try data.put(ctx.arena, "sessions", .{ .array = list });
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    const table = try ctx.arena.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| {
        const pane: []const u8 = if (!panes_known) "-" else if (row.paneID != null) "attached-pane" else "orphan";
        cells.* = try ctx.arena.dupe([]const u8, &.{
            row.name,
            try std.fmt.allocPrint(ctx.arena, "clients:{s}", .{if (row.clients) |n| try std.fmt.allocPrint(ctx.arena, "{d}", .{n}) else "?"}),
            if (row.leaderPID) |pid| try std.fmt.allocPrint(ctx.arena, "pid:{d}", .{pid}) else "pid:-",
            pane,
        });
    }
    try output.writeColumns(ctx.arena, ctx.out, table);
}

fn rowOfSession(arena: std.mem.Allocator, s: m.Session, data: ?*const model.ModelData) error{OutOfMemory}!SessionRow {
    const found = if (data) |d| try panes.findSession(arena, d, s.id) else null;
    return .{
        .name = try arena.dupe(u8, s.id),
        .clients = if (s.clients) |n| n else null,
        .leaderPID = s.shell_pid,
        .paneID = if (found) |f| try arena.dupe(u8, f.pane.id.text) else null,
    };
}

/// `state.subscribe` gives the sessions and the model in one reply. The CLI
/// shows no exit status, so its read ends no exited session.
fn sessionState(ctx: Context, conn: *client.Connection, missing: ?[]const u8) error{ OutOfMemory, WriteFailed }!?m.StateSubscribe.Result {
    return switch (conn.request(m.StateSubscribe, .{ .status_read = false }) catch |err| {
        _ = try requestFailed(ctx, conn.*, err);
        return null;
    }) {
        .ok => |r| r,
        .err => |e| {
            _ = try serverError(ctx, e, missing);
            return null;
        },
    };
}

fn sessionList(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = (try sessionState(ctx, &conn, null)) orelse return 1;
    const data: ?*const model.ModelData = if (state.model) |*d| d else null;
    // Only running sessions, as v1 listed them.
    var rows: std.ArrayList(SessionRow) = .empty;
    for (state.sessions) |s| if (s.state == .running) try rows.append(ctx.arena, try rowOfSession(ctx.arena, s, data));
    try writeSessions(ctx, rows.items, data != null, parsed.flag("--json"));
    return 0;
}

fn sessionInfo(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const name = parsed.positionals[0];
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return code,
    };
    defer conn.close();
    const state = (try sessionState(ctx, &conn, name)) orelse return 1;
    const data: ?*const model.ModelData = if (state.model) |*d| d else null;
    for (state.sessions) |s| if (s.state == .running and std.mem.eql(u8, s.id, name)) {
        try writeSessions(ctx, &.{try rowOfSession(ctx.arena, s, data)}, data != null, parsed.flag("--json"));
        return 0;
    };
    try writeNoSession(ctx, name);
    return 1;
}

fn sessionKill(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    return simple(ctx, parsed, m.SessionKill, .{ .id = parsed.positionals[0] });
}

/// A struct as a JSON object: a null field is left out, as `JSONEncoder`
/// leaves out a nil optional.
pub fn toJson(arena: std.mem.Allocator, value: anytype) error{OutOfMemory}!std.json.Value {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var map: std.json.ObjectMap = .empty;
            inline for (info.field_names, info.field_types) |name, F| {
                const v = @field(value, name);
                if (@typeInfo(F) == .optional) {
                    if (v) |inner| try map.put(arena, name, try toJson(arena, inner));
                } else try map.put(arena, name, try toJson(arena, v));
            }
            return .{ .object = map };
        },
        .bool => return .{ .bool = value },
        .int, .comptime_int => return .{ .integer = @intCast(value) },
        .float => return .{ .float = value },
        .pointer => {
            if (T == []const u8) return .{ .string = value };
            var list: std.json.Array = .init(arena);
            for (value) |item| try list.append(try toJson(arena, item));
            return .{ .array = list };
        },
        else => @compileError("no JSON form for " ++ @typeName(T)),
    }
}

// ── The app actions ─────────────────────────────────────────────────────────

/// A window, with the JSON keys of v1.
pub const WindowRow = struct {
    index: i64,
    id: []const u8,
    projectID: ?[]const u8 = null,
    project: ?[]const u8 = null,
    focused: bool,
    sidebarWidth: ?f64 = null,
    tabID: ?[]const u8 = null,
    mirrored: ?bool = null,
};

/// A desktop widget, with the JSON keys of v1.
pub const WidgetRow = struct {
    index: i64,
    id: []const u8,
    name: ?[]const u8 = null,
    session: []const u8,
    size: []const u8,
    columns: i64,
    rows: i64,
    editing: bool,
    x: f64,
    y: f64,
    command: ?[]const u8 = null,
};

/// A palette file, with the JSON keys of v1.
pub const PaletteRow = struct {
    id: []const u8,
    file: []const u8,
    name: ?[]const u8 = null,
    description: ?[]const u8 = null,
    keybind: ?[]const u8 = null,
    @"error": ?[]const u8 = null,
    problems: ?[]const []const u8 = null,
};

pub const Tutorial = struct { topic: []const u8, text: []const u8 };

fn windowRow(w: m.WindowInfo) WindowRow {
    return .{ .index = w.index, .id = w.id, .projectID = w.project_id, .project = w.project, .focused = w.focused, .sidebarWidth = w.sidebar_width, .tabID = w.tab_id, .mirrored = w.mirrored };
}

fn widgetRow(w: m.WidgetInfo) WidgetRow {
    return .{ .index = w.index, .id = w.id, .name = w.name, .session = w.session, .size = w.size, .columns = w.columns, .rows = w.rows, .editing = w.editing, .x = w.x, .y = w.y, .command = w.command };
}

fn paletteRow(p: m.PaletteInfo) PaletteRow {
    return .{ .id = p.id, .file = p.file, .name = p.name, .description = p.description, .keybind = p.keybind, .@"error" = p.@"error", .problems = p.problems };
}

/// `{"<key>": [rows]}`, as v1 printed a list.
pub fn writeJsonList(ctx: Context, key: []const u8, rows: anytype) error{ OutOfMemory, WriteFailed }!void {
    var list: std.json.Array = .init(ctx.arena);
    for (rows) |row| try list.append(try toJson(ctx.arena, row));
    var data: std.json.ObjectMap = .empty;
    try data.put(ctx.arena, key, .{ .array = list });
    return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
}

fn writeWindows(ctx: Context, rows: []const WindowRow, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) return writeJsonList(ctx, "windows", rows);
    const table = try ctx.arena.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| cells.* = try ctx.arena.dupe([]const u8, &.{
        try std.fmt.allocPrint(ctx.arena, "window:{d}", .{row.index}),
        if (row.focused) "*" else " ",
        row.project orelse "(no project)",
    });
    try output.writeColumns(ctx.arena, ctx.out, table);
}

fn writeWidgets(ctx: Context, rows: []const WidgetRow, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) return writeJsonList(ctx, "widgets", rows);
    const table = try ctx.arena.alloc([]const []const u8, rows.len);
    for (rows, table) |row, *cells| cells.* = try ctx.arena.dupe([]const u8, &.{
        try std.fmt.allocPrint(ctx.arena, "widget:{d}", .{row.index}),
        row.name orelse "-",
        row.size,
        if (row.editing) "editing" else "locked",
        row.session,
        row.command orelse "-",
    });
    try output.writeColumns(ctx.arena, ctx.out, table);
}

fn writePalettes(ctx: Context, rows: []const PaletteRow, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) return writeJsonList(ctx, "palettes", rows);
    if (rows.len == 0) return ctx.out.writeAll("No palettes. Install an extension in Settings \u{2192} Extensions.\n");
    // Each problem of a palette that reads is a line of its own under the
    // name of the palette.
    var table: std.ArrayList([]const []const u8) = .empty;
    for (rows) |row| {
        try table.append(ctx.arena, try ctx.arena.dupe([]const u8, &.{
            row.id,
            row.keybind orelse "-",
            if (row.@"error") |e| try std.fmt.allocPrint(ctx.arena, "error: {s}", .{e}) else row.name orelse "-",
        }));
        for (row.problems orelse &.{}) |problem| try table.append(ctx.arena, try ctx.arena.dupe([]const u8, &.{
            "",
            "",
            try std.fmt.allocPrint(ctx.arena, "problem: {s}", .{problem}),
        }));
    }
    try output.writeColumns(ctx.arena, ctx.out, table.items);
}

fn writeTutorial(ctx: Context, t: Tutorial, json: bool) error{ OutOfMemory, WriteFailed }!void {
    if (json) {
        var data: std.json.ObjectMap = .empty;
        try data.put(ctx.arena, "tutorial", try toJson(ctx.arena, t));
        return output.writeJson(ctx.arena, ctx.out, .{ .object = data });
    }
    try ctx.out.writeAll(t.text);
    try ctx.out.writeByte('\n');
}

/// The result of an app action, or the exit code after the error is
/// printed.
pub fn AppReply(comptime M: type) type {
    return union(enum) { ok: M.Result, exit: u8 };
}

/// Sends an app action. The server relays it to the app; with no app the
/// server answers `no_app`, and the CLI exits 2 as for no server.
fn appRequest(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!AppReply(M) {
    var conn = switch (try connect(ctx, parsed)) {
        .ok => |c| c,
        .exit => |code| return .{ .exit = code },
    };
    defer conn.close();
    return appAsk(ctx, &conn, M, args);
}

/// Sends an app action on a connection that is open.
pub fn appAsk(ctx: Context, conn: *client.Connection, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!AppReply(M) {
    return switch (conn.request(M, args) catch |err| return .{ .exit = try requestFailed(ctx, conn.*, err) }) {
        .ok => |r| .{ .ok = r },
        .err => |e| .{ .exit = try appError(ctx, e) },
    };
}

/// No app, or an app that did not answer, exits 2: v1 exited 2 when the app
/// did not answer.
pub fn appError(ctx: Context, e: m.ErrorInfo) error{ OutOfMemory, WriteFailed }!u8 {
    try output.writeError(ctx.err, e.message, e.hint);
    const unreachable_app = std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app)) or std.mem.eql(u8, e.code, @tagName(m.ErrorCode.timeout));
    return if (unreachable_app) 2 else 1;
}

/// An action whose result has nothing to print: `--json` prints the empty
/// payload, as v1 did.
fn appSimple(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!u8 {
    switch (try appRequest(ctx, parsed, M, args)) {
        .ok => {},
        .exit => |code| return code,
    }
    if (parsed.flag("--json")) try output.writeJson(ctx.arena, ctx.out, .{ .object = .empty });
    return 0;
}

/// `layout save` says what it left out on stderr, so that the file is not
/// taken to hold every command.
fn appLayoutSave(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const r = switch (try appRequest(ctx, parsed, m.LayoutSave, .{ .project = parsed.value("--project") })) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    for (r.unwritten orelse &.{}) |name| {
        try ctx.err.print("macterm: not in the layout file: {s}\n", .{name});
    }
    if (parsed.flag("--json")) {
        var object: std.json.ObjectMap = .empty;
        if (r.unwritten) |names| {
            var array = std.json.Array.init(ctx.arena);
            for (names) |name| try array.append(.{ .string = name });
            try object.put(ctx.arena, "unwritten", .{ .array = array });
        }
        try output.writeJson(ctx.arena, ctx.out, .{ .object = object });
    }
    return 0;
}

/// An action that answers one widget: v1 printed it as a list of one.
fn appWidget(ctx: Context, parsed: command.Parsed, comptime M: type, args: M.Args) error{ OutOfMemory, WriteFailed }!u8 {
    const r = switch (try appRequest(ctx, parsed, M, args)) {
        .ok => |r| r,
        .exit => |code| return code,
    };
    try writeWidgets(ctx, &.{widgetRow(r.widget)}, parsed.flag("--json"));
    return 0;
}

/// The exit code of an app verb, or null for a command that is not one.
fn appVerb(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!?u8 {
    const c = parsed.command();
    const json = parsed.flag("--json");
    if (c == &window_list_command) {
        const r = switch (try appRequest(ctx, parsed, m.WindowList, .{})) {
            .ok => |r| r,
            .exit => |code| return code,
        };
        const rows = try ctx.arena.alloc(WindowRow, r.windows.len);
        for (r.windows, rows) |w, *row| row.* = windowRow(w);
        try writeWindows(ctx, rows, json);
        return 0;
    }
    if (c == &window_new_command) return try appSimple(ctx, parsed, m.WindowNew, .{});
    if (c == &window_focus_command) return try appSimple(ctx, parsed, m.WindowFocus, .{ .window = parsed.positionals[0] });
    if (c == &window_close_command) return try appSimple(ctx, parsed, m.WindowClose, .{ .window = parsed.value("--window") });
    if (c == &widget_list_command) {
        const r = switch (try appRequest(ctx, parsed, m.WidgetList, .{})) {
            .ok => |r| r,
            .exit => |code| return code,
        };
        const rows = try ctx.arena.alloc(WidgetRow, r.widgets.len);
        for (r.widgets, rows) |w, *row| row.* = widgetRow(w);
        try writeWidgets(ctx, rows, json);
        return 0;
    }
    if (c == &widget_new_command) return try appWidget(ctx, parsed, m.WidgetNew, .{ .size = parsed.value("--size"), .name = parsed.value("--name"), .run = parsed.value("--run") });
    if (c == &widget_set_command) return try appWidget(ctx, parsed, m.WidgetSet, .{ .widget = parsed.positionals[0], .size = parsed.value("--size") });
    if (c == &widget_edit_command) return try appWidget(ctx, parsed, m.WidgetEdit, .{ .widget = parsed.positionals[0] });
    if (c == &widget_done_command) return try appSimple(ctx, parsed, m.WidgetDone, .{});
    if (c == &widget_remove_command) return try appSimple(ctx, parsed, m.WidgetRemove, .{ .widget = parsed.positionals[0], .force = parsed.flag("--force") });
    if (c == &palette_list_command) {
        const r = switch (try appRequest(ctx, parsed, m.PaletteList, .{})) {
            .ok => |r| r,
            .exit => |code| return code,
        };
        const rows = try ctx.arena.alloc(PaletteRow, r.palettes.len);
        for (r.palettes, rows) |p, *row| row.* = paletteRow(p);
        try writePalettes(ctx, rows, json);
        return 0;
    }
    if (c == &layout_apply_command) return try appSimple(ctx, parsed, m.LayoutApply, .{ .project = parsed.value("--project"), .force = parsed.flag("--force") });
    if (c == &layout_save_command) return try appLayoutSave(ctx, parsed);
    if (c == &tutor_command) return try tutor(ctx, parsed);
    return null;
}

/// How many times `tutor` asks again while the app starts, and the time
/// between. The first-run seed runs `macterm tutor` in a pane that can start
/// before the app answers app actions. A `tutor` that runs with no app also
/// waits these 5 s before it exits 2.
const tutor_retries = 20;
const tutor_retry_ms = 250;

fn tutor(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!u8 {
    const topic = if (parsed.positionals.len > 0) parsed.positionals[0] else "project";
    // The app writes the text; only the CLI knows if it goes to a terminal.
    const styled = std.c.isatty(1) == 1;
    var attempt: usize = 0;
    while (true) : (attempt += 1) {
        var conn = switch (try connect(ctx, parsed)) {
            .ok => |c| c,
            .exit => |code| return code,
        };
        defer conn.close();
        const reply = conn.request(m.TutorRender, .{ .topic = topic, .styled = styled }) catch |err| return requestFailed(ctx, conn, err);
        switch (reply) {
            .ok => |r| {
                try writeTutorial(ctx, .{ .topic = r.topic, .text = r.text }, parsed.flag("--json"));
                return 0;
            },
            .err => |e| {
                const waits = std.mem.eql(u8, e.code, "starting") or std.mem.eql(u8, e.code, @tagName(m.ErrorCode.no_app));
                if (!waits or attempt >= tutor_retries) return appError(ctx, e);
                std.Io.sleep(ctx.io, .fromMilliseconds(tutor_retry_ms), .real) catch {};
            },
        }
    }
}

// ── The connection ──────────────────────────────────────────────────────────

pub const Connected = union(enum) { ok: client.Connection, exit: u8 };

/// Connects as `--socket` and the environment say, or prints why not and
/// gives the exit code.
pub fn connect(ctx: Context, parsed: command.Parsed) error{ OutOfMemory, WriteFailed }!Connected {
    const pin = parsed.value("--socket");
    const paths = try client.candidates(ctx.arena, ctx.env, pin);
    switch (try client.connect(ctx.arena, paths)) {
        .ok => |c| return .{ .ok = c },
        .failed => |message| {
            try output.writeError(ctx.err, message, null);
            return .{ .exit = 1 };
        },
        .no_server => |attempts| {
            var text: std.Io.Writer.Allocating = .init(ctx.arena);
            const w = &text.writer;
            if (attempts.len == 0) {
                try output.writeError(ctx.err, "no runtime folder: set MACTERM_RUNTIME_DIR, or use --socket", null);
                return .{ .exit = 2 };
            }
            try w.writeAll("could not reach the Macterm server:");
            var busy = false;
            for (attempts) |a| {
                try w.print("\n  {s}: {s}", .{ a.path, a.reason });
                busy = busy or a.reason.ptr == client.busy_reason.ptr;
            }
            if (busy)
                try w.writeAll("\nWait until fewer commands run at the same time, then try again.")
            else if (pin == null or pin.?.len == 0)
                try w.writeAll("\nIs Macterm running? Start it, or use --socket for a different location.");
            try output.writeError(ctx.err, text.written(), null);
            return .{ .exit = 2 };
        },
    }
}

pub fn requestFailed(ctx: Context, conn: client.Connection, err: client.Connection.RequestError) error{ OutOfMemory, WriteFailed }!u8 {
    switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoReply => {
            try ctx.err.print("macterm: the server at {s} stopped answering\n", .{conn.path});
            return 2;
        },
        error.Protocol => {
            try ctx.err.print("macterm: the server at {s} sent a reply that does not decode\n", .{conn.path});
            return 1;
        },
    }
}

// ── Tests: the golden files ─────────────────────────────────────────────────

const testing = std.testing;
const contract = @import("contract.zig");

const golden_cases_json = @embedFile("golden/cases.json");

/// The golden help text of each command that prints it byte for byte. A
/// group prints only the subcommands that are ported, so its help is checked
/// by structure alone.
const golden_help = .{
    .{ [_]*const Command{&status_command}, @embedFile("golden/help/status.txt") },
    .{ [_]*const Command{ &pane_command, &pane_inspect_command }, @embedFile("golden/help/pane-inspect.txt") },
    .{ [_]*const Command{ &pane_command, &pane_dump_command }, @embedFile("golden/help/pane-dump.txt") },
    .{ [_]*const Command{ &pane_command, &pane_run_command }, @embedFile("golden/help/pane-run.txt") },
    .{ [_]*const Command{ &pane_command, &pane_key_command }, @embedFile("golden/help/pane-key.txt") },
    .{ [_]*const Command{&session_command}, @embedFile("golden/help/session.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &model_verbs.project_list_command }, @embedFile("golden/help/project-list.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &model_verbs.project_select_command }, @embedFile("golden/help/project-select.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &model_verbs.project_rename_command }, @embedFile("golden/help/project-rename.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &model_verbs.project_move_command }, @embedFile("golden/help/project-move.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &model_verbs.project_remove_command }, @embedFile("golden/help/project-remove.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_list_command }, @embedFile("golden/help/tab-list.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_select_command }, @embedFile("golden/help/tab-select.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_move_command }, @embedFile("golden/help/tab-move.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_rename_command }, @embedFile("golden/help/tab-rename.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_close_command }, @embedFile("golden/help/tab-close.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &model_verbs.tab_remove_command }, @embedFile("golden/help/tab-remove.txt") },
    .{ [_]*const Command{ &pane_command, &model_verbs.pane_list_command }, @embedFile("golden/help/pane-list.txt") },
    .{ [_]*const Command{ &pane_command, &model_verbs.pane_focus_command }, @embedFile("golden/help/pane-focus.txt") },
    .{ [_]*const Command{ &pane_command, &model_verbs.pane_close_command }, @embedFile("golden/help/pane-close.txt") },
    .{ [_]*const Command{ &pane_command, &model_verbs.pane_zoom_command }, @embedFile("golden/help/pane-zoom.txt") },
    .{ [_]*const Command{ &pane_command, &model_verbs.pane_resize_split_command }, @embedFile("golden/help/pane-resize-split.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &make_verbs.project_create_command }, @embedFile("golden/help/project-create.txt") },
    .{ [_]*const Command{ &model_verbs.tab_command, &make_verbs.tab_new_command }, @embedFile("golden/help/tab-new.txt") },
    .{ [_]*const Command{ &pane_command, &make_verbs.pane_split_command }, @embedFile("golden/help/pane-split.txt") },
    .{ [_]*const Command{&make_verbs.grid_command}, @embedFile("golden/help/grid.txt") },
    .{ [_]*const Command{&make_verbs.open_command}, @embedFile("golden/help/open.txt") },
    .{ [_]*const Command{ &session_command, &session_list_command }, @embedFile("golden/help/session-list.txt") },
    .{ [_]*const Command{ &session_command, &session_info_command }, @embedFile("golden/help/session-info.txt") },
    .{ [_]*const Command{ &session_command, &session_kill_command }, @embedFile("golden/help/session-kill.txt") },
    .{ [_]*const Command{&ssh_command}, @embedFile("golden/help/ssh.txt") },
    .{ [_]*const Command{ &internal_command, &askpass_command }, @embedFile("golden/help/_internal-askpass.txt") },
    .{ [_]*const Command{&window_command}, @embedFile("golden/help/window.txt") },
    .{ [_]*const Command{ &window_command, &window_list_command }, @embedFile("golden/help/window-list.txt") },
    .{ [_]*const Command{ &window_command, &window_new_command }, @embedFile("golden/help/window-new.txt") },
    .{ [_]*const Command{ &window_command, &window_focus_command }, @embedFile("golden/help/window-focus.txt") },
    .{ [_]*const Command{ &window_command, &window_close_command }, @embedFile("golden/help/window-close.txt") },
    .{ [_]*const Command{&widget_command}, @embedFile("golden/help/widget.txt") },
    .{ [_]*const Command{ &widget_command, &widget_list_command }, @embedFile("golden/help/widget-list.txt") },
    .{ [_]*const Command{ &widget_command, &widget_new_command }, @embedFile("golden/help/widget-new.txt") },
    .{ [_]*const Command{ &widget_command, &widget_set_command }, @embedFile("golden/help/widget-set.txt") },
    .{ [_]*const Command{ &widget_command, &widget_edit_command }, @embedFile("golden/help/widget-edit.txt") },
    .{ [_]*const Command{ &widget_command, &widget_done_command }, @embedFile("golden/help/widget-done.txt") },
    .{ [_]*const Command{ &widget_command, &widget_remove_command }, @embedFile("golden/help/widget-remove.txt") },
    .{ [_]*const Command{ &palette_command, &palette_list_command }, @embedFile("golden/help/palette-list.txt") },
    .{ [_]*const Command{&layout_command}, @embedFile("golden/help/layout.txt") },
    .{ [_]*const Command{ &layout_command, &layout_apply_command }, @embedFile("golden/help/layout-apply.txt") },
    .{ [_]*const Command{ &layout_command, &layout_save_command }, @embedFile("golden/help/layout-save.txt") },
    .{ [_]*const Command{&tutor_command}, @embedFile("golden/help/tutor.txt") },
    .{ [_]*const Command{ &model_verbs.project_command, &debug_verbs.project_memory_command }, @embedFile("golden/help/project-memory.txt") },
    .{ [_]*const Command{ &pane_command, &debug_verbs.pane_password_command }, @embedFile("golden/help/pane-password.txt") },
    .{ [_]*const Command{ &pane_command, &debug_verbs.pane_read_only_command }, @embedFile("golden/help/pane-read-only.txt") },
    .{ [_]*const Command{ &pane_command, &debug_verbs.pane_resize_command }, @embedFile("golden/help/pane-resize.txt") },
    .{ [_]*const Command{&debug_verbs.host_command}, @embedFile("golden/help/host.txt") },
    .{ [_]*const Command{ &debug_verbs.host_command, &debug_verbs.host_connect_command }, @embedFile("golden/help/host-connect.txt") },
    .{ [_]*const Command{ &debug_verbs.host_command, &debug_verbs.host_server_command }, @embedFile("golden/help/host-server.txt") },
    .{ [_]*const Command{ &debug_verbs.host_command, &debug_verbs.host_disconnect_command }, @embedFile("golden/help/host-disconnect.txt") },
};

fn collapse(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    while (words.next()) |word| {
        if (out.items.len > 0) try out.append(arena, ' ');
        try out.appendSlice(arena, word);
    }
    return out.items;
}

/// The commands that v1 did not have (design 011 §4; the debug verbs `pane
/// pinch`, `capture` and `hit`, design 012 §4; the debug verbs `pane scroll`
/// and `pane quicklook`; `project move`, which only this CLI has), `pane
/// explain` and `pane copy-mode`, debug verbs of v1 that the contract does
/// not check (`copy-mode` takes a key since design/011 §8), `pane type`, and
/// `skills`, which v2 replaced with a notice (design 014 step H). The
/// contract has no line for them, or a line that no longer holds.
const new_in_v2 = [_]*const Command{ &api_command, &mcp_command, &skills_command, &pane_pinch_command, &pane_capture_command, &pane_hit_command, &pane_scroll_command, &pane_explain_command, &pane_quicklook_command, &pane_type_command, &debug_verbs.pane_copy_mode_command, &debug_verbs.pane_restart_command, &model_verbs.project_move_command };

fn expectCommandMatchesContract(arena: std.mem.Allocator, spec: contract.Contract, path: []const *const Command) !void {
    const c = path[path.len - 1];
    const words = try arena.alloc([]const u8, path.len - 1);
    for (path[1..], words) |p, *w| w.* = p.name;
    const golden = spec.find(words) orelse {
        std.debug.print("macterm {f}: not in the contract\n", .{std.json.fmt(words, .{})});
        return error.NotInContract;
    };
    try testing.expectEqualStrings(golden.abstract, c.abstract);
    // A debug verb of v1 was only in a Debug build of the Swift CLI. This CLI
    // has one build: it hides the verb, or the group of the verb, because a
    // Release app refuses it.
    if (golden.debug) {
        const group = path[path.len - 2];
        try testing.expect(isDebugVerb(c) and (c.hidden or (group.hidden and isDebugVerb(group))));
    } else try testing.expectEqual(golden.hidden, c.hidden);
    if (c == &help_command) return;

    // The contract has no usage line for `_internal palette-exec`: it has no help.
    if (c == &palette_exec_command) {
        try testing.expect(golden.usage == null);
    } else {
        var usage: std.Io.Writer.Allocating = .init(arena);
        try command.writeUsage(&usage.writer, path);
        try testing.expectEqualStrings(golden.usage.?, usage.written());
    }
    // A group's default, when the default is ported.
    if (c.default) |d| try testing.expectEqualStrings(golden.default.?, d.name);
    if (golden.default) |name| for (c.subcommands) |sub| {
        if (std.mem.eql(u8, sub.name, name)) try testing.expect(c.default == sub);
    };
    try testing.expectEqualStrings(golden.discussion orelse "", c.discussion orelse "");

    // Options: the same names, values and abstracts, in the same order.
    var visible: std.ArrayList(contract.Contract.Option) = .empty;
    for (golden.options) |o| if (!o.hidden) try visible.append(arena, o);
    var all: std.ArrayList(Option) = .empty;
    try all.appendSlice(arena, c.options);
    try all.append(arena, command.help_option);
    var n: usize = 0;
    for (all.items) |o| {
        defer n += 1;
        try testing.expect(n < visible.items.len);
        const g = visible.items[n];
        try testing.expectEqual(g.names.len, o.names.len);
        for (g.names, o.names) |a, b| try testing.expectEqualStrings(a, b);
        try testing.expectEqualStrings(g.value orelse "", o.value orelse "");
        try testing.expectEqualStrings(g.default orelse "", o.default orelse "");
        try testing.expectEqualStrings(try collapse(arena, g.abstract), try collapse(arena, o.abstract));
    }
    try testing.expectEqual(visible.items.len, n);

    try testing.expectEqual(golden.arguments.len, c.arguments.len);
    for (golden.arguments, c.arguments) |g, a| {
        try testing.expectEqualStrings(g.name, a.name);
        try testing.expectEqual(g.optional, a.optional);
        try testing.expectEqual(g.repeating, a.repeating);
        try testing.expectEqual(std.mem.eql(u8, g.takes orelse "", "unrecognized"), a.unrecognized);
        try testing.expectEqual(std.mem.eql(u8, g.takes orelse "", "all"), a.passthrough);
        try testing.expectEqualStrings(try collapse(arena, g.abstract), try collapse(arena, a.abstract));
    }

    // Subcommands: each ported one is in the contract, in the same order.
    var last: usize = 0;
    for (c.subcommands) |sub| {
        if (std.mem.indexOfScalar(*const Command, &new_in_v2, sub) != null) continue;
        var at: ?usize = null;
        for (golden.subcommands, 0..) |name, k| {
            if (std.mem.eql(u8, name, sub.name)) at = k;
        }
        try testing.expect(at != null and at.? >= last);
        last = at.?;
        const child = try arena.alloc(*const Command, path.len + 1);
        @memcpy(child[0..path.len], path);
        child[path.len] = sub;
        try expectCommandMatchesContract(arena, spec, child);
    }
}

test "every ported command has the abstract, usage, options and arguments of the contract" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const spec = try contract.parseContract(arena.allocator());
    try expectCommandMatchesContract(arena.allocator(), spec, &.{&root});
}

test "the help of a ported leaf command is the golden text" {
    inline for (golden_help) |entry| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try command.writeHelp(&out.writer, &([_]*const Command{&root} ++ entry[0]));
        try testing.expectEqualStrings(entry[1], out.written());
    }
}

test "the overview of a group wraps as its golden help" {
    // The overview of `pane` ends at column 80 on one line; that of
    // `session` is short.
    inline for (.{ .{ &pane_command, @embedFile("golden/help/pane.txt") }, .{ &session_command, @embedFile("golden/help/session.txt") } }) |entry| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try command.writeHelp(&out.writer, &.{ &root, entry[0] });
        const golden = entry[1][0 .. std.mem.indexOf(u8, entry[1], "\n\n").? + 2];
        try testing.expect(std.mem.startsWith(u8, out.written(), golden));
    }
}

test "the root help lists the ported commands as the golden text does, and markdown, api and mcp" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try command.writeHelp(&out.writer, &.{&root});
    try testing.expectEqualStrings(
        \\OVERVIEW: Control a running Macterm: projects, tabs, panes, sessions.
        \\
        \\USAGE: macterm <subcommand>
        \\
        \\OPTIONS:
        \\  -h, --help              Show help information.
        \\
        \\SUBCOMMANDS:
        \\  status                  Show whether the Macterm app and its server are
        \\                          running.
        \\  project                 List, create, select, rename, move, and remove
        \\                          projects.
        \\  tab                     List, create, select, move, and close tabs.
        \\  window                  List, open and close terminal windows.
        \\  widget                  List, add, edit and remove desktop widgets.
        \\  palette                 List the palettes of the installed extensions and
        \\                          show if Macterm can read each one.
        \\  pane                    List, inspect, split, focus and close panes, and run
        \\                          commands in them.
        \\  grid                    Split a pane into an equal ROWSxCOLS grid.
        \\  open                    Open a text file in a pane, beside the focused pane
        \\                          or the pane that you are in.
        \\  session                 Inspect and kill terminal sessions.
        \\  layout                  Apply or save the declarative layout file of a
        \\                          project.
        \\  tutor                   Print a short tutorial. It uses your current keybinds.
        \\  ssh                     Run ssh with terminfo install and environment
        \\                          forwarding. It works with no running app.
        \\  skills                  Show how to add the MCP server that replaces the
        \\                          skills for AI coding agents.
        \\  api                     List, describe and call the methods of the server's
        \\                          protocol.
        \\  mcp                     Run an MCP server on stdin and stdout for AI coding
        \\                          agents. It works with no running app.
        \\
        \\  See 'macterm help <subcommand>' for detailed help.
        \\
    , out.written());
}

const GoldenCase = struct {
    arguments: []const []const u8,
    exit: u8,
    stdout: []const u8,
    stderr: []const u8,
    requests: []const std.json.Value,
};

/// The canned answer of `app.info` (`data`, or `error` in v1's form), and
/// the server that answers.
const CannedStatus = struct {
    server: Status.Server,
    ok: bool,
    data: ?m.AppInfo.Result = null,
    @"error": ?struct { code: []const u8, message: []const u8, action: ?[]const u8 = null } = null,
};

test "status and usage errors print the golden output" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const spec = try contract.parseContract(arena);
    const inputs = try contract.parseCases(arena);
    const goldens = try std.json.parseFromSliceLeaky([]const GoldenCase, arena, golden_cases_json, .{});
    try testing.expectEqual(inputs.len, goldens.len);

    var env: std.process.Environ.Map = .init(arena);
    try env.put("MACTERM_SESSION", env_session);
    var checked: usize = 0;
    for (inputs, goldens) |input, golden| {
        var out: std.Io.Writer.Allocating = .init(arena);
        var err: std.Io.Writer.Allocating = .init(arena);
        const ctx: Context = .{ .arena = arena, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer };
        const exit: u8 = switch (try command.parse(arena, &root, input.arguments)) {
            // A word that is not a command: the other verbs are not ported yet.
            // A usage error of a ported verb (its line has a method) too.
            .usage_error => if (spec.find(input.arguments[0..1]) == null or input.method != null) try run(ctx, input.arguments) else continue,
            // `_internal palette-exec` with no launch: it fails before it runs anything.
            .run => |parsed| if (parsed.command() == &palette_exec_command) exit: {
                try testing.expect(palette_exec.parse(parsed.positionals) == null);
                break :exit try run(ctx, input.arguments);
            } else if (try cannedVerb(ctx, parsed, input, golden)) |code| code else if (parsed.command() == &status_command) exit: {
                try testing.expectEqualStrings("app.info", input.method.?);
                const canned = try std.json.parseFromValueLeaky(CannedStatus, arena, input.responses.?.object.get("status").?, .{});
                const app: AppAnswer = if (canned.ok)
                    .{ .ok = .{ .version = canned.data.?.version, .pid = canned.data.?.pid } }
                else
                    .{ .err = .{ .code = canned.@"error".?.code, .message = canned.@"error".?.message, .hint = canned.@"error".?.action } };
                break :exit try reportStatus(ctx, canned.server, app, parsed.flag("--json"));
            } else continue,
            .help => continue,
        };
        testing.expectEqualStrings(golden.stdout, out.written()) catch |e| {
            std.debug.print("case {f}\n", .{std.json.fmt(input.arguments, .{})});
            return e;
        };
        try testing.expectEqualStrings(golden.stderr, err.written());
        try testing.expectEqual(golden.exit, exit);
        checked += 1;
    }
    // Five status lines, the unknown verb, the 16 lines of the session verbs,
    // the stray flag of `pane run`, the 20 lines of the app verbs, the 34
    // lines of the model verbs, the 11 lines of the verbs that make panes,
    // the line of `_internal palette-exec` and the 15 lines of the debug verbs.
    try testing.expectEqual(104, checked);
}

/// The session a golden line acts on when it names none.
const env_session = "macterm-env-session";

/// The model behind the golden lines that name a pane by project, tab and
/// pane: project "api" with tabs T1 (pane Z1) and T2 (A1, Z2).
fn goldenModel(a: std.mem.Allocator) !model.ModelData {
    const split = try a.create(model.tree.Split);
    split.* = .{
        .id = .of("S1"),
        .dir = .horizontal,
        .first = .{ .pane = .{ .id = .of("A1"), .session = "macterm-api-8f327ce4a3f8" } },
        .second = .{ .pane = .{ .id = .of("Z2"), .session = "macterm-api-0a1b2c3d4e5f" } },
    };
    const tabs = try a.dupe(model.Tab, &.{
        .{ .id = .of("T1"), .root = .{ .pane = .{ .id = .of("Z1"), .session = "macterm-api-ffffffffffff" } }, .focused = .of("Z1") },
        .{ .id = .of("T2"), .root = .{ .split = split }, .focused = .of("Z2") },
    });
    return .{
        .projects = try a.dupe(model.Project, &.{.{ .id = .of("P1"), .name = "api", .path = "/tmp/api", .tabs = tabs, .active_tab = .of("T1") }}),
        .selection = .{ .active_project = .of("P1") },
    };
}

/// The v2 method of each ported verb, and the v1 wire command of its line.
fn methodOf(c: *const Command) ?struct { v2: []const u8, v1: []const u8 } {
    if (c == &pane_run_command) return .{ .v2 = "session.send", .v1 = "pane.run" };
    if (c == &pane_key_command) return .{ .v2 = "session.key", .v1 = "pane.key" };
    if (c == &pane_dump_command) return .{ .v2 = "session.history", .v1 = "pane.dump" };
    if (c == &pane_inspect_command) return .{ .v2 = "session.inspect", .v1 = "pane.inspect" };
    if (c == &session_list_command) return .{ .v2 = "state.subscribe", .v1 = "session.list" };
    if (c == &session_info_command) return .{ .v2 = "state.subscribe", .v1 = "session.info" };
    if (c == &session_kill_command) return .{ .v2 = "session.kill", .v1 = "session.kill" };
    inline for (app_verbs) |entry| if (c == entry[0]) return .{ .v2 = entry[1], .v1 = entry[1] };
    inline for (model_verb_methods) |entry| if (c == entry[0]) return .{ .v2 = entry[1], .v1 = entry[2] };
    inline for (debug_verb_methods) |entry| if (c == entry[0]) return .{ .v2 = entry[1], .v1 = entry[2] };
    return null;
}

/// The debug verbs of v1, their app action and their v1 wire command.
const debug_verb_methods = .{
    .{ &debug_verbs.project_memory_command, "project.memory", "project.memory" },
    .{ &debug_verbs.pane_password_command, "pane.password", "pane.password" },
    .{ &debug_verbs.pane_copy_mode_command, "pane.copy_mode", "pane.copy-mode" },
    .{ &debug_verbs.pane_read_only_command, "pane.read_only", "pane.read-only" },
    .{ &debug_verbs.pane_restart_command, "pane.restart", "pane.restart" },
    .{ &debug_verbs.pane_resize_command, "pane.resize", "pane.resize" },
    .{ &debug_verbs.host_connect_command, "host.connect", "host.connect" },
    .{ &debug_verbs.host_server_command, "host.server", "host.server" },
    .{ &debug_verbs.host_disconnect_command, "host.disconnect", "host.disconnect" },
};

/// A debug verb of v1, or the group of the `host` verbs, which v1 had only
/// in a Debug build.
fn isDebugVerb(c: *const Command) bool {
    if (c == &debug_verbs.host_command) return true;
    inline for (debug_verb_methods) |entry| if (c == entry[0]) return true;
    return false;
}

/// A golden line of a debug verb: the v1 request carried what the v2
/// request carries, and the canned v1 data prints with this CLI's writers.
fn cannedDebug(ctx: Context, parsed: command.Parsed, v1: std.json.ObjectMap, canned: std.json.ObjectMap) !u8 {
    const c = parsed.command();
    const a = ctx.arena;
    if (c == &debug_verbs.project_memory_command) {
        try testing.expectEqualStrings(jsonString(v1.get("project")).?, parsed.positionals[0]);
        try testing.expectEqualDeep(parsed.value("--set"), jsonString(v1.get("memory")));
        try testing.expectEqualDeep(parsed.value("--panel"), jsonString(v1.get("panel")));
        try testing.expectEqualDeep(parsed.value("--summary"), jsonString(v1.get("summarize")));
    } else if (c.arguments.len > 0 and std.mem.eql(u8, c.arguments[0].name, "host")) {
        try testing.expectEqualStrings(jsonString(v1.get("host")).?, parsed.positionals[0]);
    } else {
        // The lines name the pane with --session alone: the CLI sends it as
        // it is.
        try testing.expectEqualStrings(jsonString(v1.get("session")).?, parsed.value("--session").?);
        if (c == &debug_verbs.pane_resize_command) {
            try testing.expectEqual(v1.get("cols").?.integer, try std.fmt.parseInt(i64, parsed.value("--cols").?, 10));
            try testing.expectEqual(v1.get("rows").?.integer, try std.fmt.parseInt(i64, parsed.value("--rows").?, 10));
        }
        try testing.expectEqualDeep(parsed.value("--answer"), jsonString(v1.get("answer")));
        try testing.expectEqualDeep(parsed.value("--keymap"), jsonString(v1.get("keymap")));
        const action: ?[]const u8 = if (parsed.positionals.len > 0) parsed.positionals[0] else null;
        try testing.expectEqualDeep(action, jsonString(v1.get("copyMode")));
    }

    const json = parsed.flag("--json");
    if (!canned.get("ok").?.bool) {
        const e = canned.get("error").?.object;
        try output.writeError(ctx.err, e.get("message").?.string, jsonString(e.get("action")));
        return 1;
    }
    const data = if (canned.get("data")) |d| d.object else std.json.ObjectMap.empty;
    if (data.get("host")) |v| {
        try debug_verbs.printHost(ctx, try std.json.parseFromValueLeaky(debug_verbs.HostState, a, v, .{}), json);
    } else if (data.get("hostServer")) |v| {
        try debug_verbs.printHostServer(ctx, try std.json.parseFromValueLeaky(debug_verbs.HostServerState, a, v, .{}), json);
    } else if (data.get("password")) |v| {
        try debug_verbs.printPassword(ctx, try std.json.parseFromValueLeaky(debug_verbs.PasswordState, a, v, .{}), json);
    } else if (data.get("copyMode")) |v| {
        try debug_verbs.printCopyMode(ctx, try std.json.parseFromValueLeaky(debug_verbs.CopyModeState, a, v, .{}), json);
    } else if (data.get("memory")) |v| {
        try debug_verbs.printMemory(ctx, try std.json.parseFromValueLeaky(debug_verbs.MemoryState, a, v, .{}), json);
    } else if (data.get("panes")) |v| {
        try writePanes(ctx, try std.json.parseFromValueLeaky([]const PaneRow, a, v, .{}), json);
    } else if (json) try output.writeJson(a, ctx.out, .{ .object = .empty });
    return 0;
}

/// The model verbs, the method that changes the model (or `state.subscribe`
/// for a list, or the app action for a verb that changes what a window
/// shows), and the v1 wire command of their lines. `tab move` sends
/// `tab.reorder` for a slot in the same project.
const model_verb_methods = .{
    .{ &model_verbs.project_list_command, "state.subscribe", "project.list" },
    .{ &model_verbs.project_select_command, "window.select", "project.select" },
    .{ &model_verbs.project_rename_command, "project.set", "project.rename" },
    .{ &model_verbs.project_remove_command, "project.remove", "project.remove" },
    .{ &model_verbs.tab_list_command, "state.subscribe", "tab.list" },
    .{ &model_verbs.tab_select_command, "window.select", "tab.select" },
    .{ &model_verbs.tab_rename_command, "tab.set", "tab.rename" },
    .{ &model_verbs.tab_close_command, "tab.close", "tab.close" },
    .{ &model_verbs.tab_remove_command, "tab.close", "tab.close" },
    .{ &model_verbs.tab_move_command, "tab.move", "tab.move" },
    .{ &model_verbs.pane_list_command, "state.subscribe", "pane.list" },
    .{ &model_verbs.pane_focus_command, "pane.reveal", "pane.focus" },
    .{ &model_verbs.pane_close_command, "pane.close", "pane.close" },
    .{ &model_verbs.pane_zoom_command, "pane.zoom", "pane.zoom" },
    .{ &model_verbs.pane_resize_split_command, "split.ratio", "pane.resize-split" },
    .{ &make_verbs.project_create_command, "project.new", "project.create" },
    .{ &make_verbs.tab_new_command, "tab.new", "tab.new" },
    .{ &make_verbs.pane_split_command, "pane.new", "pane.split" },
    .{ &make_verbs.grid_command, "grid", "grid" },
};

fn isModelVerb(c: *const Command) bool {
    inline for (model_verb_methods) |entry| if (c == entry[0]) return true;
    return false;
}

/// A golden line of a model verb: the canned v1 data prints with this CLI's
/// writers. The resolution and the requests are tested on a stand-in server
/// and in `panes.zig`.
fn cannedModel(ctx: Context, parsed: command.Parsed, canned: std.json.ObjectMap) !u8 {
    const a = ctx.arena;
    const json = parsed.flag("--json");
    if (!canned.get("ok").?.bool) {
        const e = canned.get("error").?.object;
        try output.writeError(ctx.err, e.get("message").?.string, jsonString(e.get("action")));
        return 1;
    }
    const data = if (canned.get("data")) |d| d.object else std.json.ObjectMap.empty;
    if (data.get("projects")) |v| {
        try model_verbs.writeProjects(ctx, try std.json.parseFromValueLeaky([]const model_verbs.ProjectRow, a, v, .{}), json);
    } else if (data.get("tabs")) |v| {
        try model_verbs.writeTabs(ctx, try std.json.parseFromValueLeaky([]const model_verbs.TabRow, a, v, .{}), json);
    } else if (data.get("panes")) |v| {
        const rows = try std.json.parseFromValueLeaky([]const PaneRow, a, v, .{});
        if (json) try writeJsonList(ctx, "panes", rows) else try writePanes(ctx, rows, false);
    } else if (json) try output.writeJson(a, ctx.out, .{ .object = .empty });
    return 0;
}

/// The app verbs and their method, which is also the v1 wire command.
const app_verbs = .{
    .{ &window_list_command, "window.list" },   .{ &window_new_command, "window.new" },
    .{ &window_focus_command, "window.focus" }, .{ &window_close_command, "window.close" },
    .{ &widget_list_command, "widget.list" },   .{ &widget_new_command, "widget.new" },
    .{ &widget_set_command, "widget.set" },     .{ &widget_edit_command, "widget.edit" },
    .{ &widget_done_command, "widget.done" },   .{ &widget_remove_command, "widget.remove" },
    .{ &palette_list_command, "palette.list" }, .{ &layout_apply_command, "layout.apply" },
    .{ &layout_save_command, "layout.save" },   .{ &tutor_command, "tutor.render" },
};

fn isAppVerb(c: *const Command) bool {
    inline for (app_verbs) |entry| if (c == entry[0]) return true;
    return false;
}

/// A golden line of an app verb: the v1 request carried what the v2 request
/// carries, and the canned v1 data prints with this CLI's writers.
fn cannedApp(ctx: Context, parsed: command.Parsed, v1: std.json.ObjectMap, canned: std.json.ObjectMap) !u8 {
    const c = parsed.command();
    const a = ctx.arena;
    // Each option of the line is in the v1 request with the same value, and
    // a flag that is not given is false or absent.
    for (c.options) |o| {
        if (std.mem.eql(u8, o.long(), "--json") or std.mem.eql(u8, o.long(), "--socket")) continue;
        const key = o.long()[2..];
        if (o.value == null) {
            const v = if (v1.get(key)) |b| b.bool else false;
            try testing.expectEqual(parsed.flag(o.long()), v);
        } else try testing.expectEqualDeep(parsed.value(o.long()), jsonString(v1.get(key)));
    }
    if (c == &window_focus_command) try testing.expectEqualStrings(jsonString(v1.get("window")).?, parsed.positionals[0]);
    if (c == &widget_set_command or c == &widget_edit_command or c == &widget_remove_command)
        try testing.expectEqualStrings(jsonString(v1.get("widget")).?, parsed.positionals[0]);
    if (c == &tutor_command) try testing.expectEqualStrings(jsonString(v1.get("topic")).?, parsed.positionals[0]);

    const json = parsed.flag("--json");
    if (!canned.get("ok").?.bool) {
        const e = canned.get("error").?.object;
        try output.writeError(ctx.err, e.get("message").?.string, jsonString(e.get("action")));
        return 1;
    }
    const data = if (canned.get("data")) |d| d.object else std.json.ObjectMap.empty;
    if (data.get("windows")) |v| {
        try writeWindows(ctx, try std.json.parseFromValueLeaky([]const WindowRow, a, v, .{}), json);
    } else if (data.get("widgets")) |v| {
        try writeWidgets(ctx, try std.json.parseFromValueLeaky([]const WidgetRow, a, v, .{}), json);
    } else if (data.get("palettes")) |v| {
        try writePalettes(ctx, try std.json.parseFromValueLeaky([]const PaletteRow, a, v, .{}), json);
    } else if (data.get("tutorial")) |v| {
        try writeTutorial(ctx, try std.json.parseFromValueLeaky(Tutorial, a, v, .{}), json);
    } else if (json) try output.writeJson(a, ctx.out, .{ .object = .empty });
    return 0;
}

fn jsonString(v: ?std.json.Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

/// A golden line of a ported session verb: checks that the v2 request
/// carries what the v1 request carried, and prints the canned v1 response
/// with this CLI's writers. Null for a line that is not one.
fn cannedVerb(ctx: Context, parsed: command.Parsed, input: contract.Case, golden: GoldenCase) !?u8 {
    const c = parsed.command();
    const names = methodOf(c) orelse return null;
    if (input.method == null) {
        // The stray flag of `pane run`: a usage error before any request.
        if (c != &pane_run_command or input.responses != null) return null;
        try testing.expect(try runLine(ctx.arena, parsed.positionals) == .stray);
        return try run(ctx, input.arguments);
    }
    if (!(c == &model_verbs.tab_move_command and std.mem.eql(u8, input.method.?, "tab.reorder")))
        try testing.expectEqualStrings(names.v2, input.method.?);
    if (isModelVerb(c)) return try cannedModel(ctx, parsed, input.responses.?.object.get(names.v1).?.object);

    // The request.
    try testing.expectEqual(1, golden.requests.len);
    const req = golden.requests[0].object;
    try testing.expectEqualStrings(names.v1, req.get("command").?.string);
    const v1 = if (req.get("args")) |a| a.object else std.json.ObjectMap.empty;
    if (isAppVerb(c)) return try cannedApp(ctx, parsed, v1, input.responses.?.object.get(names.v1).?.object);
    if (isDebugVerb(c)) return try cannedDebug(ctx, parsed, v1, input.responses.?.object.get(names.v1).?.object);
    if (c == &session_info_command or c == &session_kill_command) {
        try testing.expectEqualStrings(jsonString(v1.get("session")).?, parsed.positionals[0]);
    } else if (c != &session_list_command) {
        const s = selectorsOf(ctx.env, parsed);
        if (s.project == null and s.tab == null and s.pane == null) {
            try testing.expectEqualStrings(jsonString(v1.get("session")) orelse env_session, s.session.?);
        } else {
            // The selectors of v1 find the pane of v1's reply in the model.
            const data = try goldenModel(ctx.arena);
            const found = switch (try panes.resolve(ctx.arena, &data, s)) {
                .found => |f| f,
                .failed => return error.NoTarget,
            };
            const reply = input.responses.?.object.get(names.v1).?.object.get("data").?.object;
            const shown = reply.get("inspect") orelse reply.get("dump").?;
            try testing.expectEqualStrings(shown.object.get("id").?.string, found.pane.id.text);
            try testing.expectEqualStrings(shown.object.get("session").?.string, found.pane.session);
        }
    }
    if (c == &pane_run_command) {
        try testing.expectEqualStrings(jsonString(v1.get("run")).?, (try runLine(ctx.arena, parsed.positionals)).text);
        const submit = if (v1.get("submit")) |b| b.bool else true;
        try testing.expectEqual(submit, !parsed.flag("--no-submit"));
    }
    if (c == &pane_key_command) try testing.expectEqualStrings(jsonString(v1.get("key")).?, parsed.positionals[0]);
    if (c == &pane_dump_command) try testing.expectEqual(v1.get("scrollback").?.bool, parsed.flag("--scrollback"));

    // The output.
    const canned = input.responses.?.object.get(names.v1).?.object;
    const json = parsed.flag("--json");
    if (!canned.get("ok").?.bool) {
        const e = canned.get("error").?.object;
        try output.writeError(ctx.err, e.get("message").?.string, jsonString(e.get("action")));
        return 1;
    }
    const data = if (canned.get("data")) |d| d.object else std.json.ObjectMap.empty;
    if (c == &pane_dump_command) {
        try writeDump(ctx, try std.json.parseFromValueLeaky(Dump, ctx.arena, data.get("dump").?, .{}), json);
    } else if (c == &pane_inspect_command) {
        try writeInspect(ctx, try std.json.parseFromValueLeaky(Inspect, ctx.arena, data.get("inspect").?, .{}), json);
    } else if (c == &session_list_command or c == &session_info_command) {
        const rows = try std.json.parseFromValueLeaky([]const SessionRow, ctx.arena, data.get("sessions").?, .{});
        try writeSessions(ctx, rows, true, json);
    } else if (json) try output.writeJson(ctx.arena, ctx.out, .{ .object = .empty });
    return 0;
}

test "status with no server exits 2 and names the socket" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var env: std.process.Environ.Map = .init(arena);
    var out: std.Io.Writer.Allocating = .init(arena);
    var err: std.Io.Writer.Allocating = .init(arena);
    const ctx: Context = .{ .arena = arena, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer };
    try testing.expectEqual(2, try run(ctx, &.{ "status", "--socket", "/nonexistent/.server" }));
    try testing.expectEqualStrings("", out.written());
    try testing.expectEqualStrings("macterm: could not reach the Macterm server:\n  /nonexistent/.server: no socket file\n", err.written());
}

// ── Tests: status against a stand-in server ─────────────────────────────────

const lib_posix = @import("../posix.zig");
const socket = @import("../socket.zig");
const frame = @import("../protocol/frame.zig");
const msgpack = @import("../protocol/msgpack.zig");
const build_options = @import("build_options");

/// A server on a real socket that answers one connection, on a thread of
/// its own. It records the method of the request that it got.
const Stub = struct {
    listen_fd: i32,
    build: []const u8,
    reply: enum { ok, err, garbage },
    /// The encoded result of an `ok` reply. The default is an empty map.
    result: []const u8 = &.{0x80},
    err_code: []const u8 = "unavailable",
    err_hint: ?[]const u8 = null,
    arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    method: []const u8 = "",
    /// The encoded arguments of the request.
    args: []const u8 = &.{0x80},
    /// The encoded result of `state.subscribe`. Null: `state.subscribe` is
    /// answered as any request.
    state: ?[]const u8 = null,
    /// The encoded result of `project.view`, and the project that the CLI
    /// asked for. Null: `view_err`, `no_app` by default, as with no app.
    view: ?[]const u8 = null,
    view_err: []const u8 = "no_app",
    view_project: []const u8 = "",
    /// The app's answer to `close.judge`, and the encoded arguments that the
    /// CLI sent. Null: `judge_err`, `no_app` by default, as with no app.
    judge: ?bool = null,
    judge_err: []const u8 = "no_app",
    judge_args: ?[]const u8 = null,

    fn serve(s: *Stub) void {
        const a = s.arena.allocator();
        var fds = [_]lib_posix.pollfd{.{ .fd = s.listen_fd, .events = lib_posix.POLL.IN, .revents = 0 }};
        _ = lib_posix.poll(&fds, 5000) catch return;
        const fd = std.c.accept(s.listen_fd, null, null);
        if (fd < 0) return;
        defer _ = std.c.close(fd);
        if (s.reply == .garbage) {
            writeAll(fd, "this is not a frame");
            return drain(fd);
        }
        sendMessage(a, fd, m.Hello{ .level = m.level, .min_level = m.min_level, .build = s.build, .role = .server, .epoch = 1, .caps = &.{} });
        _ = readMessage(a, fd) orelse return; // the CLI's hello
        while (readMessage(a, fd)) |body| {
            const req = switch (m.decodeControl(a, body) catch return) {
                .request => |r| r,
                else => return,
            };
            if (s.state) |state| if (std.mem.eql(u8, req.m, m.StateSubscribe.name)) {
                sendMessage(a, fd, struct { re: u64, ok: msgpack.Raw }{ .re = req.id, .ok = .{ .bytes = state } });
                continue;
            };
            if (std.mem.eql(u8, req.m, m.ProjectView.name)) {
                if (req.a) |args| if (msgpack.decodeSlice(m.ProjectView.Args, a, args.bytes)) |v| {
                    s.view_project = v.project;
                } else |_| {};
                if (s.view) |view| {
                    sendMessage(a, fd, struct { re: u64, ok: msgpack.Raw }{ .re = req.id, .ok = .{ .bytes = view } });
                } else sendMessage(a, fd, struct { re: u64, err: m.ErrorInfo }{ .re = req.id, .err = .{ .code = s.view_err, .message = "the stand-in app refused" } });
                continue;
            }
            if (std.mem.eql(u8, req.m, m.CloseJudge.name)) {
                s.judge_args = if (req.a) |args| args.bytes else &.{0x80};
                if (s.judge) |ask| {
                    sendMessage(a, fd, struct { re: u64, ok: m.CloseJudge.Result }{ .re = req.id, .ok = .{ .ask = ask } });
                } else sendMessage(a, fd, struct { re: u64, err: m.ErrorInfo }{ .re = req.id, .err = .{ .code = s.judge_err, .message = "the stand-in app refused" } });
                continue;
            }
            s.method = req.m;
            if (req.a) |args| s.args = args.bytes;
            switch (s.reply) {
                .ok => sendMessage(a, fd, struct { re: u64, ok: msgpack.Raw }{ .re = req.id, .ok = .{ .bytes = s.result } }),
                .err => sendMessage(a, fd, struct { re: u64, err: m.ErrorInfo }{ .re = req.id, .err = .{ .code = s.err_code, .message = "the stand-in refused", .hint = s.err_hint } }),
                .garbage => unreachable,
            }
        }
    }

    fn sendMessage(a: std.mem.Allocator, fd: i32, value: anytype) void {
        const body = msgpack.encodeAlloc(a, value) catch return;
        var header: [frame.header_len]u8 = undefined;
        frame.writeHeader(&header, frame.control_channel, .msg, body.len) catch return;
        writeAll(fd, &header);
        writeAll(fd, body);
    }

    fn writeAll(fd: i32, data: []const u8) void {
        var rest = data;
        while (rest.len > 0) {
            const n = std.c.write(fd, rest.ptr, rest.len);
            if (n <= 0) return;
            rest = rest[@intCast(n)..];
        }
    }

    /// The body of the next frame, or null at the end of the stream.
    fn readMessage(a: std.mem.Allocator, fd: i32) ?[]const u8 {
        var header: [frame.header_len]u8 = undefined;
        if (!readExact(fd, &header)) return null;
        const len = std.mem.readInt(u32, header[0..4], .little);
        const body = a.alloc(u8, len) catch return null;
        if (!readExact(fd, body)) return null;
        return body;
    }

    fn readExact(fd: i32, buf: []u8) bool {
        var got: usize = 0;
        while (got < buf.len) {
            var fds = [_]lib_posix.pollfd{.{ .fd = fd, .events = lib_posix.POLL.IN, .revents = 0 }};
            const ready = lib_posix.poll(&fds, 5000) catch return false;
            if (ready == 0) return false;
            const n = std.c.read(fd, buf[got..].ptr, buf.len - got);
            if (n <= 0) return false;
            got += @intCast(n);
        }
        return true;
    }

    /// Waits until the CLI closes the connection.
    fn drain(fd: i32) void {
        var buf: [256]u8 = undefined;
        while (true) {
            var fds = [_]lib_posix.pollfd{.{ .fd = fd, .events = lib_posix.POLL.IN, .revents = 0 }};
            const ready = lib_posix.poll(&fds, 5000) catch return;
            if (ready == 0 or std.c.read(fd, &buf, buf.len) <= 0) return;
        }
    }
};

const StubRun = struct { exit: u8, out: []const u8, err: []const u8, method: []const u8, args: []const u8, path: []const u8, view_project: []const u8 = "", judge_args: ?[]const u8 = null };

fn runAgainstStub(arena: std.mem.Allocator, build: []const u8, reply: @FieldType(Stub, "reply"), json: bool) !StubRun {
    const words: []const []const u8 = if (json) &.{ "status", "--json" } else &.{"status"};
    const app = try msgpack.encodeAlloc(arena, m.AppInfo.Result{ .version = "1.34.0", .pid = 4242 });
    return runStub(arena, .{ .listen_fd = -1, .build = build, .reply = reply, .result = app }, words, &.{});
}

/// Runs `words` with `--socket <stand-in>` against a stand-in that answers as
/// `init` says, with `env` as the environment.
fn runStub(arena: std.mem.Allocator, init: Stub, words: []const []const u8, env_pairs: []const [2][]const u8) !StubRun {
    return runStubWith(arena, init, words, env_pairs, null);
}

/// `runStub` with `in` as stdin and no environment.
fn runStubIn(arena: std.mem.Allocator, init: Stub, words: []const []const u8, in: *std.Io.Reader) !StubRun {
    return runStubWith(arena, init, words, &.{}, in);
}

fn runStubWith(arena: std.mem.Allocator, init: Stub, words: []const []const u8, env_pairs: []const [2][]const u8, in: ?*std.Io.Reader) !StubRun {
    // Short: a socket path has at most 103 bytes on macOS.
    const path = try std.fmt.allocPrint(arena, "/tmp/macterm-cli-test-{d}.sock", .{std.c.getpid()});
    const path_z = try arena.dupeSentinel(u8, path, 0);
    _ = std.c.unlink(path_z);
    const listen_fd = try socket.createSocket(path);
    defer {
        lib_posix.close(listen_fd);
        _ = std.c.unlink(path_z);
    }
    var stub = init;
    stub.listen_fd = listen_fd;
    stub.arena = .init(std.heap.page_allocator);
    defer stub.arena.deinit();
    const thread = try std.Thread.spawn(.{}, Stub.serve, .{&stub});

    var env: std.process.Environ.Map = .init(arena);
    for (env_pairs) |pair| try env.put(pair[0], pair[1]);
    var out: std.Io.Writer.Allocating = .init(arena);
    var err: std.Io.Writer.Allocating = .init(arena);
    const ctx: Context = .{ .arena = arena, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer, .in = in };
    // Before a `--`, after which every word is typed.
    const at = for (words, 0..) |w, i| {
        if (std.mem.eql(u8, w, "--")) break i;
    } else words.len;
    const exit = try run(ctx, try std.mem.concat(arena, []const u8, &.{ words[0..at], &.{ "--socket", path }, words[at..] }));
    thread.join();
    return .{ .exit = exit, .out = out.written(), .err = err.written(), .method = try arena.dupe(u8, stub.method), .args = try arena.dupe(u8, stub.args), .path = path, .view_project = try arena.dupe(u8, stub.view_project), .judge_args = if (stub.judge_args) |j| try arena.dupe(u8, j) else null };
}

/// Runs `macterm _internal askpass <prompt>` with `MACTERM_ASKPASS_SOCKET` set to a
/// stand-in that answers as `init` says, and `SSH_ASKPASS_PROMPT` as `mode`.
fn runAskpass(arena: std.mem.Allocator, init: Stub, prompt: []const u8, mode: ?[]const u8) !StubRun {
    const path = try std.fmt.allocPrint(arena, "/tmp/macterm-askpass-test-{d}.sock", .{std.c.getpid()});
    const path_z = try arena.dupeSentinel(u8, path, 0);
    _ = std.c.unlink(path_z);
    const listen_fd = try socket.createSocket(path);
    defer {
        lib_posix.close(listen_fd);
        _ = std.c.unlink(path_z);
    }
    var stub = init;
    stub.listen_fd = listen_fd;
    stub.arena = .init(std.heap.page_allocator);
    defer stub.arena.deinit();
    const thread = try std.Thread.spawn(.{}, Stub.serve, .{&stub});

    var env: std.process.Environ.Map = .init(arena);
    try env.put(askpass.socket_variable, path);
    if (mode) |v| try env.put("SSH_ASKPASS_PROMPT", v);
    var out: std.Io.Writer.Allocating = .init(arena);
    var err: std.Io.Writer.Allocating = .init(arena);
    const exit = try askpass.run(arena, &env, &out.writer, &err.writer, prompt);
    thread.join();
    return .{ .exit = exit, .out = out.written(), .err = err.written(), .method = try arena.dupe(u8, stub.method), .args = try arena.dupe(u8, stub.args), .path = path };
}

test "no help names an internal command, and each one parses under _internal" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var env: std.process.Environ.Map = .init(a);
    for ([_][]const []const u8{ &.{"--help"}, &.{ "_internal", "--help" }, &.{ "help", "_internal" } }) |words| {
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        try testing.expectEqual(0, try run(.{ .arena = a, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer }, words));
        for (internal_command.subcommands) |c| try testing.expect(std.mem.indexOf(u8, out.written(), c.name) == null);
        if (words.len > 1) try testing.expect(std.mem.indexOf(u8, out.written(), "SUBCOMMANDS") == null);
        try testing.expect(words.len > 1 or std.mem.indexOf(u8, out.written(), command.internal_group) == null);
    }
    for (internal_command.subcommands) |c| try testing.expect(c.hidden);
    try testing.expect(internal_command.hidden);
    // The old names are gone.
    for ([_][]const []const u8{ &.{ "askpass", "x" }, &.{ "palette", "exec", "/bin/sh", "--", "x" } }) |words|
        try testing.expect(try command.parse(a, &root, words) == .usage_error);
    switch (try command.parse(a, &root, &.{ "_internal", "palette-exec", "/bin/sh", "-c", "--", "/bin/echo" })) {
        .run => |parsed| try testing.expect(parsed.command() == &palette_exec_command),
        else => return error.TestUnexpectedResult,
    }
    switch (try command.parse(a, &root, &.{ "_internal", "askpass", "Password: " })) {
        .run => |parsed| try testing.expect(parsed.command() == &askpass_command),
        else => return error.TestUnexpectedResult,
    }
}

test "askpass sends ssh.askpass to the server of MACTERM_ASKPASS_SOCKET and prints the answer" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const password = try runAskpass(a, try okStub(a, m.SshAskpass, .{ .answer = "s3cret" }), "alice@prod's password: ", null);
    try testing.expectEqual(0, password.exit);
    try testing.expectEqualStrings("s3cret\n", password.out);
    try testing.expectEqualStrings("", password.err);
    const args = try decodedArgs(a, m.SshAskpass, password);
    try testing.expectEqualStrings("alice@prod's password: ", args.prompt);
    try testing.expect(!args.confirm);
    // The server sets the pid, not the client.
    try testing.expectEqual(null, args.pid);

    // A yes is the exit status: askpass prints nothing.
    const yes = try runAskpass(a, try okStub(a, m.SshAskpass, .{ .answer = "" }), "Allow use of key?", "confirm");
    try testing.expectEqual(0, yes.exit);
    try testing.expectEqualStrings("", yes.out);
    try testing.expect((try decodedArgs(a, m.SshAskpass, yes)).confirm);
}

test "askpass exits 1 with the app's message when the user cancels or the app refuses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][]const u8{ "refused", "forbidden", "no_app" }) |code| {
        const r = try runAskpass(a, .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = code }, "Password: ", null);
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings("", r.out);
        try testing.expectEqualStrings("macterm: the stand-in refused\n", r.err);
    }
}

test "askpass answers a security key with nothing, and refuses with no socket" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var env: std.process.Environ.Map = .init(a);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try testing.expectEqual(1, try askpass.run(a, &env, &out.writer, &err.writer, "Password: "));
    try testing.expectEqualStrings("macterm: macterm _internal askpass runs only for an ssh that Macterm started\n", err.written());

    // "none": ssh ends the prompt itself (touch the key). No socket is needed.
    try env.put("SSH_ASKPASS_PROMPT", "none");
    try testing.expectEqual(0, try askpass.run(a, &env, &out.writer, &err.writer, "Confirm user presence"));
    try testing.expectEqualStrings("", out.written());
}

test "askpass exits 1 when no server answers at the socket" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var env: std.process.Environ.Map = .init(a);
    try env.put(askpass.socket_variable, "/nonexistent/.server");
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try testing.expectEqual(1, try askpass.run(a, &env, &out.writer, &err.writer, "Password: "));
    try testing.expectEqualStrings("macterm: could not reach the Macterm server:\n  /nonexistent/.server: no socket file\n", err.written());
}

test "status prints the app's version and pid, then the server's build and the pid of its socket" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The stand-in runs in this process, so its pid is ours.
    const r = try runAgainstStub(arena, build_options.version, .ok, false);
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("app.info", r.method);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "Macterm 1.34.0 (pid 4242)\nServer {s} (pid {d})\n", .{ build_options.version, std.c.getpid() }), r.out);
    try testing.expectEqualStrings("", r.err);

    const j = try runAgainstStub(arena, build_options.version, .ok, true);
    try testing.expectEqual(0, j.exit);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{{\n  \"status\" : {{\n    \"pid\" : 4242,\n    \"server\" : {{\n      \"pid\" : {d},\n      \"version\" : \"{s}\"\n    }},\n    \"version\" : \"1.34.0\"\n  }}\n}}\n", .{ std.c.getpid(), build_options.version }), j.out);
}

test "status with no app prints the server line only and exits 2" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const stub: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "no_app" };
    const r = try runStub(arena, stub, &.{"status"}, &.{});
    try testing.expectEqual(2, r.exit);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "Server {s} (pid {d})\n", .{ build_options.version, std.c.getpid() }), r.out);
    try testing.expectEqualStrings("", r.err);

    const j = try runStub(arena, stub, &.{ "status", "--json" }, &.{});
    try testing.expectEqual(2, j.exit);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{{\n  \"status\" : {{\n    \"server\" : {{\n      \"pid\" : {d},\n      \"version\" : \"{s}\"\n    }}\n  }}\n}}\n", .{ std.c.getpid(), build_options.version }), j.out);
}

test "status prints the server's error and exits 1" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const r = try runAgainstStub(arena_state.allocator(), build_options.version, .err, false);
    try testing.expectEqual(1, r.exit);
    try testing.expectEqualStrings("", r.out);
    try testing.expectEqualStrings("macterm: the stand-in refused\n", r.err);
}

test "status refuses a server of another build and exits 1" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const r = try runAgainstStub(arena, "0.0.0+other", .ok, false);
    try testing.expectEqual(1, r.exit);
    try testing.expectEqualStrings("", r.method);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "macterm: the server at {s} runs build 0.0.0+other, and this CLI is build {s}\n", .{ r.path, build_options.version }), r.err);
}

test "status exits 1 for a program that does not speak the protocol" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const r = try runAgainstStub(arena, build_options.version, .garbage, false);
    try testing.expectEqual(1, r.exit);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "macterm: the program at {s} does not speak the protocol of the Macterm server\n", .{r.path}), r.err);
}

test "status exits 2 for a path that is not a socket" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const path = try std.fmt.allocPrint(arena, "/tmp/macterm-cli-test-{d}.file", .{std.c.getpid()});
    const path_z = try arena.dupeSentinel(u8, path, 0);
    const fd = std.c.open(path_z, .{ .ACCMODE = .WRONLY, .CREAT = true, .TRUNC = true }, @as(std.c.mode_t, 0o600));
    try testing.expect(fd >= 0);
    _ = std.c.close(fd);
    defer _ = std.c.unlink(path_z);
    var env: std.process.Environ.Map = .init(arena);
    var out: std.Io.Writer.Allocating = .init(arena);
    var err: std.Io.Writer.Allocating = .init(arena);
    const ctx: Context = .{ .arena = arena, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer };
    try testing.expectEqual(2, try run(ctx, &.{ "status", "--socket", path }));
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "macterm: could not reach the Macterm server:\n  {s}: not a socket\n", .{path}), err.written());
}

// ── Tests: the session verbs against a stand-in server ─────────────────────

fn okStub(arena: std.mem.Allocator, comptime M: type, result: M.Result) !Stub {
    return .{ .listen_fd = -1, .build = build_options.version, .reply = .ok, .result = try msgpack.encodeAlloc(arena, result) };
}

/// `stub` with a `state.subscribe` reply of `data` and `sessions`.
fn withState(arena: std.mem.Allocator, stub: Stub, data: ?model.ModelData, sessions: []const m.Session) !Stub {
    var out = stub;
    out.state = try msgpack.encodeAlloc(arena, m.StateSubscribe.Result{ .epoch = 1, .seq = 0, .model = data, .sessions = sessions, .client = 1 });
    return out;
}

/// Project "api" (active) with tab T1 (pane A1 on macterm-x, in /tmp/api)
/// and tab T2 (pane B1 on macterm-y).
fn testModel(a: std.mem.Allocator) !model.ModelData {
    const tabs = try a.dupe(model.Tab, &.{
        .{ .id = .of("T1"), .root = .{ .pane = .{ .id = .of("A1"), .session = "macterm-x", .cwd = "/tmp/api" } }, .focused = .of("A1") },
        .{ .id = .of("T2"), .root = .{ .pane = .{ .id = .of("B1"), .session = "macterm-y", .origin_path = "/tmp/b" } }, .focused = .of("B1") },
    });
    return .{
        .projects = try a.dupe(model.Project, &.{.{ .id = .of("P1"), .name = "api", .path = "/tmp/api", .tabs = tabs, .active_tab = .of("T1") }}),
        .selection = .{ .active_project = .of("P1") },
    };
}

fn decodedArgs(arena: std.mem.Allocator, comptime M: type, r: StubRun) !M.Args {
    try testing.expectEqualStrings(M.name, r.method);
    return msgpack.decodeSlice(M.Args, arena, r.args);
}

test "pane run sends session.send to --session, or to MACTERM_SESSION, and prints the pane's row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "run", "--session", "macterm-x", "ls" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", r.out);
    const args = try decodedArgs(a, m.SessionSend, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqualStrings("ls", args.text.bytes);
    try testing.expect(args.submit);

    // Only the words after `--` are typed as they are, dashes too.
    const n = try runStub(a, stub, &.{ "pane", "run", "--no-submit", "--", "git", "commit", "-h" }, &.{.{ "MACTERM_SESSION", "macterm-env" }});
    try testing.expectEqual(0, n.exit);
    const nargs = try decodedArgs(a, m.SessionSend, n);
    try testing.expectEqualStrings("macterm-env", nargs.id);
    try testing.expectEqualStrings("git commit -h", nargs.text.bytes);
    try testing.expect(!nargs.submit);
    // No pane of the model shows macterm-env: the text is typed, and there is no row.
    try testing.expectEqualStrings("", n.out);

    const j = try runStub(a, stub, &.{ "pane", "run", "--json", "--session", "macterm-y", "ls" }, &.{});
    try testing.expectEqualStrings(
        \\{
        \\  "panes" : [
        \\    {
        \\      "cwd" : "\/tmp\/b",
        \\      "focused" : false,
        \\      "id" : "B1",
        \\      "index" : 1,
        \\      "session" : "macterm-y",
        \\      "tabID" : "T2",
        \\      "tabIndex" : 2
        \\    }
        \\  ]
        \\}
        \\
    , j.out);
}

test "a pane whose session is outdated says so in its JSON row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const view: m.ProjectView.Result = .{
        .tabs = &.{ .{ .id = "T1", .title = "top" }, .{ .id = "T2", .title = "cargo" } },
        .panes = &.{
            .{ .id = "A1", .title = "top", .process = "top", .state = .running, .mirror = false, .leader = true, .outdated = true },
            .{ .id = "B1", .title = "cargo", .process = "cargo", .state = .idle, .mirror = false, .leader = true },
        },
    };
    var stub = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});
    stub.view = try msgpack.encodeAlloc(a, view);
    const r = try runStub(a, stub, &.{ "pane", "run", "--session", "macterm-x", "ls" }, &.{});
    // The table keeps its columns: only --json has the field.
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  top  /tmp/api  running\n", r.out);
    const j = try runStub(a, stub, &.{ "pane", "run", "--session", "macterm-x", "--json", "ls" }, &.{});
    try testing.expect(std.mem.indexOf(u8, j.out, "\"outdated\" : true") != null);
    const other = try runStub(a, stub, &.{ "pane", "run", "--tab", "2", "--json", "ls" }, &.{});
    try testing.expect(std.mem.indexOf(u8, other.out, "\"outdated\" : false") != null);
}

test "with an app, pane run prints the app's fields of the row, and --tab matches the title that a program set" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const view: m.ProjectView.Result = .{
        .tabs = &.{ .{ .id = "T1", .title = "vim a.txt" }, .{ .id = "T2", .title = "cargo" } },
        .panes = &.{
            .{ .id = "A1", .title = "vim a.txt", .process = "vim", .state = .running, .mirror = false, .leader = true },
            .{ .id = "B1", .title = "cargo", .process = "cargo", .state = .done, .mirror = true, .leader = false },
        },
    };
    var stub = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});
    stub.view = try msgpack.encodeAlloc(a, view);

    const r = try runStub(a, stub, &.{ "pane", "run", "--session", "macterm-x", "ls" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  vim  /tmp/api  running\n", r.out);
    try testing.expectEqualStrings("P1", r.view_project);
    var key_stub = try withState(a, try okStub(a, m.SessionKey, .{}), try testModel(a), &.{});
    key_stub.view = stub.view;
    const key = try runStub(a, key_stub, &.{ "pane", "key", "ctrl+c", "--tab", "2" }, &.{});
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  cargo  /tmp/b  done\n", key.out);

    // The app does not show a pane of the model yet: the row has dashes.
    var short = stub;
    short.view = try msgpack.encodeAlloc(a, m.ProjectView.Result{ .tabs = view.tabs, .panes = view.panes[1..] });
    const missing = try runStub(a, short, &.{ "pane", "run", "--session", "macterm-x", "ls" }, &.{});
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", missing.out);

    // pane dump prints no row: it does not ask the app.
    var dump_stub = try withState(a, try okStub(a, m.SessionHistory, .{ .text = .{ .bytes = "x" } }), try testModel(a), &.{});
    dump_stub.view = stub.view;
    const dumped = try runStub(a, dump_stub, &.{ "pane", "dump", "--session", "macterm-x" }, &.{});
    try testing.expectEqualStrings("", dumped.view_project);

    // An app that fails is not taken for no app: nothing is typed.
    var slow = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});
    slow.view_err = "timeout";
    const late = try runStub(a, slow, &.{ "pane", "run", "--tab", "cargo", "ls" }, &.{});
    try testing.expectEqual(1, late.exit);
    try testing.expectEqualStrings("", late.method);
    try testing.expectEqualStrings("macterm: the stand-in app refused\n", late.err);

    // The title that the program of T2 set names the tab.
    const titled = try runStub(a, stub, &.{ "pane", "run", "--tab", "cargo", "--json", "ls" }, &.{});
    try testing.expectEqual(0, titled.exit);
    try testing.expectEqualStrings("macterm-y", (try decodedArgs(a, m.SessionSend, titled)).id);
    for ([_][]const u8{ "\"title\" : \"cargo\"", "\"process\" : \"cargo\"", "\"state\" : \"done\"", "\"mirror\" : true", "\"leader\" : false" }) |field|
        try testing.expect(std.mem.indexOf(u8, titled.out, field) != null);

    // With no app, the title that a program set names no tab.
    const plain = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});
    const untitled = try runStub(a, plain, &.{ "pane", "run", "--tab", "cargo", "ls" }, &.{});
    try testing.expectEqual(1, untitled.exit);
    try testing.expectEqualStrings("macterm: no tab matches \"cargo\"\n  hint: run `macterm tab list`\n", untitled.err);
}

test "pane run finds the pane by project, tab and pane, or the focused pane of the active tab" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.SessionSend, .{}), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "run", "--project", "api", "--tab", "2", "--pane", "1", "ls" }, &.{.{ "MACTERM_SESSION", "macterm-x" }});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("macterm-y", (try decodedArgs(a, m.SessionSend, r)).id);
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  -  /tmp/b  -\n", r.out);

    const active = try runStub(a, stub, &.{ "pane", "run", "ls" }, &.{});
    try testing.expectEqualStrings("macterm-x", (try decodedArgs(a, m.SessionSend, active)).id);

    // A selector that finds nothing types nothing.
    const missing = try runStub(a, stub, &.{ "pane", "run", "--tab", "3", "ls" }, &.{});
    try testing.expectEqual(1, missing.exit);
    try testing.expectEqualStrings("", missing.method);
    try testing.expectEqualStrings("macterm: no tab matches \"3\"\n  hint: run `macterm tab list`\n", missing.err);

    // A server with no model knows only sessions.
    const bare = try withState(a, try okStub(a, m.SessionSend, .{}), null, &.{});
    const none = try runStub(a, bare, &.{ "pane", "run", "ls" }, &.{});
    try testing.expectEqual(1, none.exit);
    try testing.expectEqualStrings("macterm: this server has no model: name the pane with --session <name>\n  hint: run `macterm session list` to see live sessions\n", none.err);
    const named = try runStub(a, bare, &.{ "pane", "run", "--session", "macterm-z", "ls" }, &.{});
    try testing.expectEqual(0, named.exit);
    try testing.expectEqualStrings("macterm-z", (try decodedArgs(a, m.SessionSend, named)).id);
}

/// Runs a line that fails before it connects.
fn runOffline(arena: std.mem.Allocator, words: []const []const u8, env_pairs: []const [2][]const u8) !StubRun {
    var env: std.process.Environ.Map = .init(arena);
    for (env_pairs) |pair| try env.put(pair[0], pair[1]);
    var out: std.Io.Writer.Allocating = .init(arena);
    var err: std.Io.Writer.Allocating = .init(arena);
    const ctx: Context = .{ .arena = arena, .io = testing.io, .env = &env, .out = &out.writer, .err = &err.writer };
    const exit = try run(ctx, words);
    return .{ .exit = exit, .out = out.written(), .err = err.written(), .method = "", .args = "", .path = "" };
}

test "pane run types nothing for a stray flag or an empty line" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stray = try runOffline(a, &.{ "pane", "run", "--session", "it's", "ls", "-la" }, &.{});
    try testing.expectEqual(64, stray.exit);
    try testing.expect(std.mem.indexOf(u8, stray.err, "  macterm pane run --session 'it'\\''s' -- ls -la\n") != null);
    const empty = try runOffline(a, &.{ "pane", "run", "--session", "x", "--" }, &.{});
    try testing.expectEqual(1, empty.exit);
    try testing.expectEqualStrings("macterm: nothing to run\n", empty.err);
}

test "pane key sends the chord, and refuses one that does not parse" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try runStub(a, try withState(a, try okStub(a, m.SessionKey, .{}), try testModel(a), &.{}), &.{ "pane", "key", "ctrl+c", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    const args = try decodedArgs(a, m.SessionKey, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqualStrings("ctrl+c", args.chord);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", r.out);

    const bad = try runOffline(a, &.{ "pane", "key", "hyper+q", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(1, bad.exit);
    try testing.expectEqualStrings("macterm: unrecognized key combination 'hyper+q'\n  hint: use a name such as ctrl+c, escape, up or ctrl+\\ (see `macterm pane key --help`)\n", bad.err);
}

test "pane dump prints the session's text with one newline at the end" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try runStub(a, try withState(a, try okStub(a, m.SessionHistory, .{ .text = .{ .bytes = "$ ls\nREADME.md\n$" } }), try testModel(a), &.{}), &.{ "pane", "dump", "--scrollback", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("$ ls\nREADME.md\n$\n", r.out);
    const args = try decodedArgs(a, m.SessionHistory, r);
    try testing.expect(args.scrollback);

    const cut = try runStub(a, try withState(a, try okStub(a, m.SessionHistory, .{ .text = .{ .bytes = "end\n" }, .truncated = true }), try testModel(a), &.{}), &.{ "pane", "dump", "--json", "--session", "macterm-x" }, &.{});
    try testing.expectEqualStrings("{\n  \"dump\" : {\n    \"bytes\" : 4,\n    \"id\" : \"A1\",\n    \"scrollback\" : false,\n    \"session\" : \"macterm-x\",\n    \"text\" : \"end\\n\"\n  }\n}\n", cut.out);
    try testing.expectEqualStrings("macterm: the text is longer than one reply holds: this is its last 0 KiB\n", cut.err);
}

test "pane inspect prints the session's state and - for the GUI's fields" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const argv = [_]msgpack.Bin{ .{ .bytes = "vim" }, .{ .bytes = "a.txt" } };
    const state: m.TerminalState = .{ .cols = 120, .rows = 40, .scrollback_total = 500, .scrollback_offset = 460, .scrollback_len = 40, .alt_screen = false, .foreground_pid = 901, .foreground_argv = &argv, .busy = true };
    const stub = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = state }), try testModel(a), &.{});
    const r = try runStub(a, stub, &.{ "pane", "inspect", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings(
        \\session             macterm-x
        \\grid                120×40
        \\cell px             -
        \\surface px          -
        \\scrollback          500 total, 460 offset, 40 len
        \\alt-screen          false
        \\content scale       -
        \\foreground          901 (vim a.txt)
        \\process exited      false
        \\needs confirm quit  true
        \\read-only           -
        \\
    , r.out);
    try testing.expectEqualStrings("macterm-x", (try decodedArgs(a, m.SessionInspect, r)).id);
    const j = try runStub(a, stub, &.{ "pane", "inspect", "--json", "--tab", "1" }, &.{});
    try testing.expect(std.mem.indexOf(u8, j.out, "\"id\" : \"A1\",") != null);
}

test "pane inspect prints the verdict of the close: the app's, else the server's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const idle: m.TerminalState = .{ .cols = 80, .rows = 24, .scrollback_total = 24, .scrollback_offset = 0, .scrollback_len = 24, .alt_screen = false, .busy = false };
    // The app would ask (a shell with no integration): the server's idle
    // reading does not decide.
    var asks = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = idle }), try testModel(a), &.{});
    asks.judge = true;
    const r = try runStub(a, asks, &.{ "pane", "inspect", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expect(std.mem.indexOf(u8, r.out, "needs confirm quit  true\n") != null);
    const args = try msgpack.decodeSlice(m.CloseJudge.Args, a, r.judge_args.?);
    try testing.expectEqualStrings("A1", args.pane.?);
    try testing.expect(args.tab == null and args.project == null);

    // The app would not ask, also when the server reads a program.
    var closes = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = .{ .cols = 80, .rows = 24, .scrollback_total = 24, .scrollback_offset = 0, .scrollback_len = 24, .alt_screen = false, .busy = true } }), try testModel(a), &.{});
    closes.judge = false;
    const free = try runStub(a, closes, &.{ "pane", "inspect", "--json", "--tab", "1" }, &.{});
    try testing.expect(std.mem.indexOf(u8, free.out, "\"needsConfirmQuit\" : false,") != null);

    // Another error of the app: no guess.
    var slow = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = idle }), try testModel(a), &.{});
    slow.judge_err = "timeout";
    const unknown = try runStub(a, slow, &.{ "pane", "inspect", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, unknown.exit);
    try testing.expect(std.mem.indexOf(u8, unknown.out, "needs confirm quit  -\n") != null);

    // A session that no pane shows: the app is not asked.
    const bare = try runStub(a, asks, &.{ "pane", "inspect", "--session", "macterm-other" }, &.{});
    try testing.expectEqual(0, bare.exit);
    try testing.expect(bare.judge_args == null);
    try testing.expect(std.mem.indexOf(u8, bare.out, "needs confirm quit  false\n") != null);
}

test "pane inspect prints the app's view of the pane, and pane run prints a read-only refusal with its hint" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const state: m.TerminalState = .{ .cols = 120, .rows = 40, .scrollback_total = 500, .scrollback_offset = 460, .scrollback_len = 40, .alt_screen = false };
    const view: m.SurfaceState = .{ .read_only = true, .cell_width_px = 16, .cell_height_px = 34, .width_px = 1920, .height_px = 1360, .content_scale = 2.0, .option_as_alt = .true };
    const stub = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = state, .surface = view }), try testModel(a), &.{});
    const r = try runStub(a, stub, &.{ "pane", "inspect", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expect(std.mem.indexOf(u8, r.out, "cell px             16\u{d7}34\nsurface px          1920\u{d7}1360\n") != null);
    try testing.expect(std.mem.indexOf(u8, r.out, "content scale       2.0\n") != null);
    try testing.expect(std.mem.endsWith(u8, r.out, "read-only           true\n"));
    const j = try runStub(a, stub, &.{ "pane", "inspect", "--json", "--session", "macterm-x" }, &.{});
    try testing.expect(std.mem.indexOf(u8, j.out, "\"cellWidthPx\" : 16,") != null);
    try testing.expect(std.mem.indexOf(u8, j.out, "\"contentScale\" : 2,") != null or std.mem.indexOf(u8, j.out, "\"contentScale\" : 2.0,") != null);
    try testing.expect(std.mem.indexOf(u8, j.out, "\"readOnly\" : true") != null);

    const refused: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "read_only", .err_hint = "run Read-Only Mode" };
    const typed = try runStub(a, try withState(a, refused, try testModel(a), &.{}), &.{ "pane", "run", "--session", "macterm-x", "--", "ls" }, &.{});
    try testing.expectEqual(1, typed.exit);
    try testing.expectEqualStrings("macterm: the stand-in refused\n  hint: run Read-Only Mode\n", typed.err);
}

test "session list prints running sessions and the panes that show them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const sessions = [_]m.Session{
        .{ .id = "macterm-api-1", .state = .running, .build = "b", .level = 3, .pid = 10, .shell_pid = 777, .clients = 1 },
        .{ .id = "macterm-old-2", .state = .exited, .build = "b", .level = 3 },
        .{ .id = "macterm-new-3", .state = .running, .build = "b", .level = 3 },
    };
    const bare = try withState(a, try okStub(a, m.Ping, .{}), null, &sessions);
    const r = try runStub(a, bare, &.{ "session", "list" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("macterm-api-1  clients:1  pid:777  -\nmacterm-new-3  clients:?  pid:-    -\n", r.out);
    // With a model, a session is on a pane or an orphan.
    var data = try testModel(a);
    data.projects[0].tabs[0].root.pane.session = "macterm-api-1";
    const shown = try withState(a, try okStub(a, m.Ping, .{}), data, &sessions);
    const p = try runStub(a, shown, &.{ "session", "list" }, &.{});
    try testing.expectEqualStrings("macterm-api-1  clients:1  pid:777  attached-pane\nmacterm-new-3  clients:?  pid:-    orphan\n", p.out);
    // `session` alone runs `list`.
    const alone = try runStub(a, shown, &.{ "session", "--json" }, &.{});
    try testing.expectEqualStrings("", alone.method);
    try testing.expect(std.mem.startsWith(u8, alone.out, "{\n  \"sessions\" : [\n    {\n      \"clients\" : 1,\n      \"leaderPID\" : 777,\n      \"name\" : \"macterm-api-1\",\n      \"paneID\" : \"A1\"\n"));
}

test "project list prints the tree projects, and rename sends project.set after the name rules" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.ProjectSet, .{}), try testModel(a), &.{});
    const list = try runStub(a, stub, &.{ "project", "list" }, &.{});
    try testing.expectEqual(0, list.exit);
    try testing.expectEqualStrings("project:1  *  api  -  2 tabs  /tmp/api\n", list.out);

    const tabs = try runStub(a, stub, &.{ "tab", "list", "--project", "api" }, &.{});
    try testing.expectEqualStrings("tab:1  *  -  api  1 pane\ntab:2     -  api  1 pane\n", tabs.out);
    const panes_out = try runStub(a, stub, &.{ "pane", "list", "--tab", "2" }, &.{});
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  -  /tmp/b  -\n", panes_out.out);

    const r = try runStub(a, stub, &.{ "project", "rename", "1", " backend " }, &.{});
    try testing.expectEqual(0, r.exit);
    const args = try decodedArgs(a, m.ProjectSet, r);
    try testing.expectEqualStrings("P1", args.id.text);
    try testing.expectEqualStrings("backend", args.name.?);

    const separator = try runStub(a, stub, &.{ "project", "rename", "api", "Work>api" }, &.{});
    try testing.expectEqual(1, separator.exit);
    try testing.expectEqualStrings("", separator.method);
    try testing.expectEqualStrings("macterm: a project name cannot contain \">\"\n  hint: select another name\n", separator.err);
    // A slash is part of a name.
    const slash = try runStub(a, stub, &.{ "project", "rename", "api", "client/server" }, &.{});
    try testing.expectEqual(0, slash.exit);
    try testing.expectEqualStrings("client/server", (try decodedArgs(a, m.ProjectSet, slash)).name.?);
    const pinned = try runStub(a, stub, &.{ "project", "rename", "api", "Pinned" }, &.{});
    try testing.expectEqualStrings("macterm: \"Pinned\" is a reserved name for the pinned tabs\n  hint: select another name\n", pinned.err);
}

test "project remove and tab close refuse a busy pane without --force" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const removed = try runStub(a, try withState(a, try okStub(a, m.ProjectRemove, .{}), try testModel(a), &.{}), &.{ "project", "remove", "api", "--force" }, &.{});
    try testing.expectEqual(0, removed.exit);
    try testing.expectEqualStrings("P1", (try decodedArgs(a, m.ProjectRemove, removed)).id.text);

    const closed = try runStub(a, try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{}), &.{ "tab", "close", "2", "--force" }, &.{});
    try testing.expectEqual(0, closed.exit);
    try testing.expectEqualStrings("T2", (try decodedArgs(a, m.TabClose, closed)).id.text);

    // The stand-in says that a program holds the pty: nothing is closed.
    const busy: m.TerminalState = .{ .cols = 80, .rows = 24, .scrollback_total = 24, .scrollback_offset = 0, .scrollback_len = 24, .alt_screen = false, .busy = true };
    const stub = try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = busy }), try testModel(a), &.{});
    const tab = try runStub(a, stub, &.{ "tab", "close", "1" }, &.{});
    try testing.expectEqual(1, tab.exit);
    try testing.expectEqualStrings("session.inspect", tab.method);
    try testing.expectEqualStrings("macterm: a pane in that tab has a running program (closing kills its session)\n  hint: re-run with --force to close anyway\n", tab.err);
    const project = try runStub(a, stub, &.{ "project", "remove", "api" }, &.{});
    try testing.expectEqual(1, project.exit);
    try testing.expectEqualStrings("session.inspect", project.method);
    const pane = try runStub(a, stub, &.{ "pane", "close", "--session", "macterm-x" }, &.{});
    try testing.expectEqualStrings("macterm: that pane has a running program (closing kills its session)\n  hint: re-run with --force to close anyway\n", pane.err);
    // pane close names its pane: the focused pane is not a default.
    const none = try runOffline(a, &.{ "pane", "close" }, &.{});
    try testing.expectEqualStrings("macterm: pane close requires --pane or --session\n  hint: run `macterm pane list` for targets\n", none.err);
}

test "pane close never closes the pane of MACTERM_SESSION with no target" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Inside a pane, as v1: a close with no --pane or --session sends nothing.
    const inside: []const [2][]const u8 = &.{.{ "MACTERM_SESSION", "macterm-x" }};
    for ([_][]const []const u8{
        &.{ "pane", "close" },
        &.{ "pane", "close", "--force" },
        &.{ "pane", "close", "--project", "api" },
        &.{ "pane", "close", "--tab", "1" },
        &.{ "pane", "close", "--pane", "" },
        &.{ "pane", "close", "--session", "" },
    }) |words| {
        const r = try runOffline(a, words, inside);
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings("macterm: pane close requires --pane or --session\n  hint: run `macterm pane list` for targets\n", r.err);
    }
    // An explicit session still closes, also the one that the variable names.
    const stub = try withState(a, try okStub(a, m.PaneClose, .{}), try testModel(a), &.{});
    const own = try runStub(a, stub, &.{ "pane", "close", "--session", "macterm-x", "--force" }, inside);
    try testing.expectEqual(0, own.exit);
    try testing.expectEqualStrings("pane.close", own.method);
}

/// `testModel` with tab T3: pane C1 shows a Markdown file.
fn markdownModel(a: std.mem.Allocator) !model.ModelData {
    const data = try testModel(a);
    const shown: model.Tab = .{ .id = .of("T3"), .root = .{ .pane = .{ .id = .of("C1"), .session = "", .origin_path = "/tmp/api", .markdown = "/tmp/api/docs/README.md" } }, .focused = .of("C1") };
    data.projects[0].tabs = try std.mem.concat(a, model.Tab, &.{ data.projects[0].tabs, &.{shown} });
    return data;
}

test "a pane that shows a Markdown file is in the lists with its file name, and no session, process or state" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var stub = try withState(a, try okStub(a, m.PaneClose, .{}), try markdownModel(a), &.{});
    const row = "tab:3  pane:1     -  README.md  /tmp/api\n";
    const tabs = try runStub(a, stub, &.{ "tab", "list", "--project", "api" }, &.{});
    try testing.expectEqualStrings("tab:1  *  -          api  1 pane\ntab:2     -          api  1 pane\ntab:3     README.md  api  1 pane\n", tabs.out);
    try testing.expectEqualStrings(row, (try runStub(a, stub, &.{ "pane", "list", "--tab", "3" }, &.{})).out);
    // The app's process and state of the pane are not a terminal's.
    const app_panes = [_]m.PaneView{.{ .id = "C1", .title = "README.md", .process = "nu", .state = .idle, .failed = false, .mirror = false, .leader = true }};
    stub.view = try msgpack.encodeAlloc(a, m.ProjectView.Result{ .tabs = &.{}, .panes = &app_panes });
    try testing.expectEqualStrings(row, (try runStub(a, stub, &.{ "pane", "list", "--tab", "3" }, &.{})).out);
    const json = try runStub(a, stub, &.{ "pane", "list", "--tab", "3", "--json" }, &.{});
    try testing.expectEqualStrings(
        \\{
        \\  "panes" : [
        \\    {
        \\      "cwd" : "\/tmp\/api",
        \\      "focused" : false,
        \\      "id" : "C1",
        \\      "index" : 1,
        \\      "markdown" : "\/tmp\/api\/docs\/README.md",
        \\      "tabID" : "T3",
        \\      "tabIndex" : 3,
        \\      "title" : "README.md"
        \\    }
        \\  ]
        \\}
        \\
    , json.out);
}

test "open sends file.open with an absolute path and the options of pane split, and prints the pane's row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.FileOpen, .{ .id = "C1" }), try markdownModel(a), &.{});

    const r = try runStub(a, stub, &.{ "open", "--tab", "2", "--direction", "down", "--no-focus", "/tmp/api/docs/README.md" }, &.{.{ "MACTERM_SESSION", "macterm-x" }});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("tab:3  pane:1     -  README.md  /tmp/api\n", r.out);
    const args = try decodedArgs(a, m.FileOpen, r);
    try testing.expectEqualStrings("/tmp/api/docs/README.md", args.file);
    try testing.expectEqualStrings("2", args.tab.?);
    try testing.expectEqualStrings("down", args.direction.?);
    try testing.expect(!args.focus);
    // With --tab, MACTERM_SESSION does not name the pane (v1's rule).
    try testing.expect(args.session == null);

    // A relative path is from the CLI's folder: the app's folder is another.
    const relative = try runStub(a, stub, &.{ "open", "docs/README.md" }, &.{.{ "MACTERM_SESSION", "macterm-x" }});
    try testing.expectEqual(0, relative.exit);
    const sent = try decodedArgs(a, m.FileOpen, relative);
    try testing.expect(std.fs.path.isAbsolute(sent.file));
    try testing.expect(std.mem.endsWith(u8, sent.file, "/docs/README.md"));
    try testing.expectEqualStrings("macterm-x", sent.session.?);
    try testing.expect(sent.direction == null);
    try testing.expect(sent.focus);

    // A pane with the editor has the row of a terminal pane.
    const editor = try withState(a, try okStub(a, m.FileOpen, .{ .id = "A1" }), try markdownModel(a), &.{});
    const text = try runStub(a, editor, &.{ "open", "--project", "api", "--pane", "1", "/tmp/api/notes.txt" }, &.{});
    try testing.expectEqual(0, text.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", text.out);
    const target = try decodedArgs(a, m.FileOpen, text);
    try testing.expectEqualStrings("api", target.project.?);
    try testing.expectEqualStrings("1", target.pane.?);
    const named = try runStub(a, editor, &.{ "open", "--session", "macterm-y", "--json", "/tmp/api/notes.txt" }, &.{});
    try testing.expectEqual(0, named.exit);
    try testing.expectEqualStrings("macterm-y", (try decodedArgs(a, m.FileOpen, named)).session.?);
    try testing.expect(std.mem.indexOf(u8, named.out, "\"session\" : \"macterm-x\"") != null);
}

test "open prints the app's refusal and exits 1" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const refused: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "invalid_args", .err_hint = "use the macOS command open to open it with its default app" };
    const r = try runStub(a, refused, &.{ "open", "/tmp/logo.png" }, &.{});
    try testing.expectEqual(1, r.exit);
    try testing.expectEqualStrings("file.open", r.method);
    try testing.expectEqualStrings("macterm: the stand-in refused\n  hint: use the macOS command open to open it with its default app\n", r.err);
}

/// `testModel` with project "web": tab W1 (panes Wa and Wb, on macterm-wa and
/// macterm-wb, Wb focused) and tab W2. W1 is its active tab.
fn twoProjectModel(a: std.mem.Allocator) !model.ModelData {
    var data = try testModel(a);
    const split = try a.create(model.tree.Split);
    split.* = .{
        .id = .of("SW"),
        .dir = .horizontal,
        .first = .{ .pane = .{ .id = .of("Wa"), .session = "macterm-wa" } },
        .second = .{ .pane = .{ .id = .of("Wb"), .session = "macterm-wb" } },
    };
    const web: model.Project = .{ .id = .of("P2"), .name = "web", .path = "/tmp/web", .active_tab = .of("W1"), .tabs = try a.dupe(model.Tab, &.{
        .{ .id = .of("W1"), .root = .{ .split = split }, .focused = .of("Wb") },
        .{ .id = .of("W2"), .root = .{ .pane = .{ .id = .of("Wc"), .session = "macterm-wc" } }, .focused = .of("Wc") },
    }) };
    data.projects = try std.mem.concat(a, model.Project, &.{ data.projects, &.{web} });
    return data;
}

test "--project alone is the active tab of that project, from inside a pane as from outside" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const data = try twoProjectModel(a);
    // Outside a pane, inside a pane of another project, and inside a pane of
    // the project itself that has no focus.
    const places = [_][]const [2][]const u8{ &.{}, &.{.{ "MACTERM_SESSION", "macterm-x" }}, &.{.{ "MACTERM_SESSION", "macterm-wa" }} };
    const terminal: m.TerminalState = .{ .cols = 80, .rows = 24, .scrollback_total = 24, .scrollback_offset = 0, .scrollback_len = 24, .alt_screen = false, .busy = false };
    for (places) |env| {
        // The verbs that find the pane in the model.
        const run_r = try runStub(a, try withState(a, try okStub(a, m.SessionSend, .{}), data, &.{}), &.{ "pane", "run", "--project", "web", "ls" }, env);
        try testing.expectEqualStrings("", run_r.err);
        try testing.expectEqualStrings("macterm-wb", (try decodedArgs(a, m.SessionSend, run_r)).id);
        const key = try runStub(a, try withState(a, try okStub(a, m.SessionKey, .{}), data, &.{}), &.{ "pane", "key", "--project", "web", "up" }, env);
        try testing.expectEqualStrings("macterm-wb", (try decodedArgs(a, m.SessionKey, key)).id);
        const dump = try runStub(a, try withState(a, try okStub(a, m.SessionHistory, .{ .text = .{ .bytes = "x" } }), data, &.{}), &.{ "pane", "dump", "--project", "web" }, env);
        try testing.expectEqualStrings("macterm-wb", (try decodedArgs(a, m.SessionHistory, dump)).id);
        const inspect = try runStub(a, try withState(a, try okStub(a, m.SessionInspect, .{ .terminal = terminal }), data, &.{}), &.{ "pane", "inspect", "--project", "web" }, env);
        try testing.expectEqualStrings("macterm-wb", (try decodedArgs(a, m.SessionInspect, inspect)).id);
        const zoom = try runStub(a, try withState(a, try okStub(a, m.PaneZoom, .{}), data, &.{}), &.{ "pane", "zoom", "--project", "web" }, env);
        try testing.expectEqualStrings("Wb", (try decodedArgs(a, m.PaneZoom, zoom)).pane.?.text);
        const ratio = try runStub(a, try withState(a, try okStub(a, m.SplitRatio, .{}), data, &.{}), &.{ "pane", "resize-split", "--project", "web", "--axis", "horizontal", "--ratio", "0.3" }, env);
        try testing.expectEqualStrings("SW", (try decodedArgs(a, m.SplitRatio, ratio)).id.text);
        try testing.expect(std.mem.indexOf(u8, ratio.out, "macterm-wb") != null);
        const focus = try runStub(a, try withState(a, try okStub(a, m.PaneReveal, .{ .id = "Wb" }), data, &.{}), &.{ "pane", "focus", "--project", "web" }, env);
        try testing.expectEqualStrings("Wb", (try decodedArgs(a, m.PaneReveal, focus)).id);

        // The verbs that make panes: the app finds the pane, with no session.
        const split = try decodedArgs(a, m.PaneNew, try runStub(a, try withState(a, try okStub(a, m.PaneNew, .{ .id = "Wb" }), data, &.{}), &.{ "pane", "split", "--project", "web" }, env));
        try testing.expectEqualStrings("web", split.project.?);
        try testing.expect(split.session == null);
        const grid = try decodedArgs(a, m.Grid, try runStub(a, try withState(a, try okStub(a, m.Grid, .{ .ids = &.{"Wb"} }), data, &.{}), &.{ "grid", "1x2", "--project", "web" }, env));
        try testing.expectEqualStrings("web", grid.project.?);
        try testing.expect(grid.session == null);
        const open = try decodedArgs(a, m.FileOpen, try runStub(a, try withState(a, try okStub(a, m.FileOpen, .{ .id = "Wb" }), data, &.{}), &.{ "open", "--project", "web", "/tmp/a.txt" }, env));
        try testing.expectEqualStrings("web", open.project.?);
        try testing.expect(open.session == null);

        // `pane close` names its pane: a project alone closes nothing.
        const close = try runOffline(a, &.{ "pane", "close", "--project", "web" }, env);
        try testing.expectEqual(1, close.exit);
        try testing.expectEqualStrings("macterm: pane close requires --pane or --session\n  hint: run `macterm pane list` for targets\n", close.err);

        // A pane that is not in the named project stays an error.
        const other = try runStub(a, try withState(a, try okStub(a, m.SessionSend, .{}), data, &.{}), &.{ "pane", "run", "--project", "web", "--session", "macterm-x", "ls" }, env);
        try testing.expectEqual(1, other.exit);
        try testing.expectEqualStrings("macterm: no pane in this project runs session \"macterm-x\"\n  hint: run `macterm pane list` for live panes\n", other.err);
    }
    // An empty --project names no project: the pane of the command stays the target.
    const own = try runStub(a, try withState(a, try okStub(a, m.SessionSend, .{}), data, &.{}), &.{ "pane", "run", "--project", "", "ls" }, &.{.{ "MACTERM_SESSION", "macterm-wa" }});
    try testing.expectEqualStrings("macterm-wa", (try decodedArgs(a, m.SessionSend, own)).id);
}

test "preview is an unknown command: open replaced it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try okStub(a, m.FileOpen, .{ .id = "C1" });
    const r = try runStub(a, stub, &.{ "preview", "open", "/tmp/README.md" }, &.{});
    try testing.expectEqual(64, r.exit);
    try testing.expectEqualStrings("", r.out);
}

test "a verb that needs a terminal refuses a pane that shows a Markdown file, and sends nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.SessionSend, .{}), try markdownModel(a), &.{});
    for ([_][]const []const u8{
        &.{ "pane", "run", "--tab", "3", "ls" },
        &.{ "pane", "key", "--tab", "3", "ctrl+c" },
        &.{ "pane", "dump", "--tab", "3" },
        &.{ "pane", "inspect", "--tab", "3" },
        &.{ "pane", "read-only", "--tab", "3" },
    }) |line| {
        const r = try runStub(a, stub, line, &.{});
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings("", r.method);
        try testing.expectEqualStrings("macterm: that pane shows a Markdown file, so it has no terminal\n  hint: run `macterm pane list` to find a pane with a session\n", r.err);
    }
    // With no app, its close reads no session: nothing runs in it.
    const close = try withState(a, try okStub(a, m.PaneClose, .{}), try markdownModel(a), &.{});
    const closed = try runStub(a, close, &.{ "pane", "close", "--tab", "3", "--pane", "1" }, &.{});
    try testing.expectEqual(0, closed.exit);
    try testing.expectEqualStrings("C1", (try decodedArgs(a, m.PaneClose, closed)).id.text);
    const tab = try withState(a, try okStub(a, m.TabClose, .{}), try markdownModel(a), &.{});
    try testing.expectEqualStrings("tab.close", (try runStub(a, tab, &.{ "tab", "close", "3" }, &.{})).method);
}

test "a close asks the app for its verdict and refuses when the app would ask" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    // The app would ask: nothing is closed, and the CLI reads no session.
    var asks = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    asks.judge = true;
    const tab = try runStub(a, asks, &.{ "tab", "close", "2" }, &.{});
    try testing.expectEqual(1, tab.exit);
    try testing.expectEqualStrings("", tab.method);
    try testing.expectEqualStrings("macterm: a pane in that tab has a running program (closing kills its session)\n  hint: re-run with --force to close anyway\n", tab.err);
    const tab_args = try msgpack.decodeSlice(m.CloseJudge.Args, a, tab.judge_args.?);
    try testing.expectEqualStrings("T2", tab_args.tab.?);
    try testing.expect(tab_args.project == null and tab_args.pane == null);
    const project = try runStub(a, asks, &.{ "project", "remove", "api" }, &.{});
    try testing.expectEqual(1, project.exit);
    try testing.expectEqualStrings("", project.method);
    try testing.expectEqualStrings("P1", (try msgpack.decodeSlice(m.CloseJudge.Args, a, project.judge_args.?)).project.?);
    const pane = try runStub(a, asks, &.{ "pane", "close", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(1, pane.exit);
    try testing.expectEqualStrings("", pane.method);
    try testing.expect((try msgpack.decodeSlice(m.CloseJudge.Args, a, pane.judge_args.?)).pane != null);
    // --force asks nothing.
    const forced = try runStub(a, asks, &.{ "tab", "close", "2", "--force" }, &.{});
    try testing.expectEqual(0, forced.exit);
    try testing.expect(forced.judge_args == null);
    const forced_pane = try runStub(a, asks, &.{ "pane", "close", "--session", "macterm-x", "--force" }, &.{});
    try testing.expectEqualStrings("pane.close", forced_pane.method);
    try testing.expect(forced_pane.judge_args == null);
    const forced_project = try runStub(a, asks, &.{ "project", "remove", "api", "--force" }, &.{});
    try testing.expectEqualStrings("project.remove", forced_project.method);
    try testing.expect(forced_project.judge_args == null);

    // The app would not ask: the close goes, also for a pane that the
    // server would read as busy (confirm-close-surface = false, or a plain
    // shell that its host calls idle).
    var closes = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    closes.judge = false;
    const closed = try runStub(a, closes, &.{ "tab", "close", "2" }, &.{});
    try testing.expectEqual(0, closed.exit);
    try testing.expectEqualStrings("T2", (try decodedArgs(a, m.TabClose, closed)).id.text);
    const removed = try runStub(a, closes, &.{ "project", "remove", "api" }, &.{});
    try testing.expectEqual(0, removed.exit);
    try testing.expectEqualStrings("project.remove", removed.method);
    const pane_closed = try runStub(a, closes, &.{ "pane", "close", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, pane_closed.exit);
    try testing.expectEqualStrings("pane.close", pane_closed.method);

    // Another error of the app stops the verb: no guess, no close.
    var slow = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    slow.judge_err = "timeout";
    const timed_out = try runStub(a, slow, &.{ "tab", "close", "2" }, &.{});
    try testing.expectEqual(2, timed_out.exit);
    try testing.expectEqualStrings("", timed_out.method);
    slow.judge_err = "unknown_method";
    const unknown = try runStub(a, slow, &.{ "pane", "close", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(1, unknown.exit);
    try testing.expectEqualStrings("", unknown.method);
}

test "tab move sends a reorder in its project and checks the slot" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.TabReorder, .{}), try testModel(a), &.{});
    const r = try runStub(a, stub, &.{ "tab", "move", "2", "1" }, &.{});
    try testing.expectEqual(0, r.exit);
    const args = try decodedArgs(a, m.TabReorder, r);
    try testing.expectEqualStrings("T2", args.id.text);
    try testing.expectEqual(@as(u32, 0), args.index);
    try testing.expectEqualStrings("tab:2     -  api  1 pane\n", r.out);

    const far = try runStub(a, stub, &.{ "tab", "move", "2", "3" }, &.{});
    try testing.expectEqual(1, far.exit);
    try testing.expectEqualStrings("macterm: slot must be between 1 and 2\n  hint: run `macterm tab list` for the current order\n", far.err);
    const same = try runStub(a, stub, &.{ "tab", "move", "2", "--to-project", "api" }, &.{});
    try testing.expectEqualStrings("macterm: the tab is already in \"api\"\n", same.err);
    const word = try runOffline(a, &.{ "tab", "move", "2", "x" }, &.{});
    try testing.expectEqual(64, word.exit);
}

test "pane list says failed for a run that failed and nobody saw, in text and JSON" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const view: m.ProjectView.Result = .{
        .tabs = &.{ .{ .id = "T1", .title = "vim a.txt" }, .{ .id = "T2", .title = "cargo" } },
        .panes = &.{
            // `failed` counts only with done: the app sends it with done.
            .{ .id = "A1", .title = "vim a.txt", .process = "vim", .state = .running, .failed = true, .mirror = false, .leader = true },
            .{ .id = "B1", .title = "cargo", .process = "cargo", .state = .done, .failed = true, .mirror = false, .leader = true },
        },
    };
    var stub = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    stub.view = try msgpack.encodeAlloc(a, view);

    const text = try runStub(a, stub, &.{ "pane", "list" }, &.{});
    try testing.expectEqual(0, text.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  vim    /tmp/api  running\ntab:2  pane:1     macterm-y  cargo  /tmp/b    failed\n", text.out);

    const json = try runStub(a, stub, &.{ "pane", "list", "--tab", "cargo", "--json" }, &.{});
    try testing.expectEqual(0, json.exit);
    try testing.expect(std.mem.indexOf(u8, json.out, "\"state\" : \"failed\"") != null);
    try testing.expect(std.mem.indexOf(u8, json.out, "\"failed\" :") == null);

    // The mark is seen: the app sends idle, and the row says idle.
    var seen = stub;
    seen.view = try msgpack.encodeAlloc(a, m.ProjectView.Result{ .tabs = view.tabs, .panes = &.{
        view.panes[0],
        .{ .id = "B1", .title = "cargo", .process = "cargo", .state = .idle, .mirror = false, .leader = true },
    } });
    const cleared = try runStub(a, seen, &.{ "pane", "list", "--tab", "cargo" }, &.{});
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  cargo  /tmp/b  idle\n", cleared.out);
}

test "with an app, tab list and pane list print the app's titles and fields, and --tab of the model verbs matches a program's title" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const view: m.ProjectView.Result = .{
        .tabs = &.{ .{ .id = "T1", .title = "vim a.txt" }, .{ .id = "T2", .title = "cargo" } },
        .panes = &.{
            .{ .id = "A1", .title = "vim a.txt", .process = "vim", .state = .running, .mirror = false, .leader = true },
            .{ .id = "B1", .title = "cargo", .process = "cargo", .state = .done, .mirror = true, .leader = false },
        },
    };
    const encoded = try msgpack.encodeAlloc(a, view);
    var stub = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    stub.view = encoded;

    const tabs = try runStub(a, stub, &.{ "tab", "list" }, &.{});
    try testing.expectEqual(0, tabs.exit);
    try testing.expectEqualStrings("P1", tabs.view_project);
    try testing.expectEqualStrings("tab:1  *  vim a.txt  api  1 pane\ntab:2     cargo      api  1 pane\n", tabs.out);

    const all = try runStub(a, stub, &.{ "pane", "list" }, &.{});
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  vim    /tmp/api  running\ntab:2  pane:1     macterm-y  cargo  /tmp/b    done\n", all.out);
    const one = try runStub(a, stub, &.{ "pane", "list", "--tab", "cargo" }, &.{});
    try testing.expectEqual(0, one.exit);
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  cargo  /tmp/b  done\n", one.out);

    // The tab verbs find a tab by the title that its program set.
    const closed = try runStub(a, stub, &.{ "tab", "close", "--force", "cargo" }, &.{});
    try testing.expectEqual(0, closed.exit);
    try testing.expectEqualStrings("T2", (try decodedArgs(a, m.TabClose, closed)).id.text);

    // With no app, a tab has only the name that the user gave it.
    const plain = try withState(a, try okStub(a, m.TabClose, .{}), try testModel(a), &.{});
    const bare = try runStub(a, plain, &.{ "tab", "list" }, &.{});
    try testing.expectEqualStrings("tab:1  *  -  api  1 pane\ntab:2     -  api  1 pane\n", bare.out);
    const untitled = try runStub(a, plain, &.{ "tab", "close", "--force", "cargo" }, &.{});
    try testing.expectEqual(1, untitled.exit);
    try testing.expectEqualStrings("", untitled.method);

    // An app that fails stops the verb: it does not print a list with no titles.
    var slow = stub;
    slow.view = null;
    slow.view_err = "timeout";
    const late = try runStub(a, slow, &.{ "tab", "list" }, &.{});
    try testing.expectEqual(1, late.exit);
    try testing.expectEqualStrings("", late.out);
    try testing.expectEqualStrings("macterm: the stand-in app refused\n", late.err);
    const late_close = try runStub(a, slow, &.{ "tab", "close", "--force", "cargo" }, &.{});
    try testing.expectEqual(1, late_close.exit);
    try testing.expectEqualStrings("", late_close.method);

    // The row after a change has the app's fields, and a pane verb finds
    // the tab by a program's title.
    var zoom = try withState(a, try okStub(a, m.PaneZoom, .{}), try testModel(a), &.{});
    zoom.view = encoded;
    const zoomed = try runStub(a, zoom, &.{ "pane", "zoom", "--tab", "cargo" }, &.{});
    try testing.expectEqual(0, zoomed.exit);
    try testing.expectEqualStrings("B1", (try decodedArgs(a, m.PaneZoom, zoomed)).pane.?.text);
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  cargo  /tmp/b  done\n", zoomed.out);
    var rename = try withState(a, try okStub(a, m.TabSet, .{}), try testModel(a), &.{});
    rename.view = encoded;
    const renamed = try runStub(a, rename, &.{ "tab", "rename", "1", "edit" }, &.{});
    try testing.expectEqual(0, renamed.exit);
    try testing.expectEqualStrings("tab:1  *  vim a.txt  api  1 pane\n", renamed.out);

    // An app that fails after the change: the change is made, so the verb
    // prints the row of the model and exits 0.
    var late_zoom = zoom;
    late_zoom.view = null;
    late_zoom.view_err = "timeout";
    const after = try runStub(a, late_zoom, &.{ "pane", "zoom", "--session", "macterm-y" }, &.{});
    try testing.expectEqual(0, after.exit);
    try testing.expectEqualStrings("B1", (try decodedArgs(a, m.PaneZoom, after)).pane.?.text);
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  -  /tmp/b  -\n", after.out);
    try testing.expectEqualStrings("macterm: the stand-in app refused\n", after.err);
}

test "pane zoom turns zoom on, and resize-split needs a split on its axis" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const zoom = try runStub(a, try withState(a, try okStub(a, m.PaneZoom, .{}), try testModel(a), &.{}), &.{ "pane", "zoom", "--session", "macterm-y" }, &.{});
    try testing.expectEqual(0, zoom.exit);
    const args = try decodedArgs(a, m.PaneZoom, zoom);
    try testing.expectEqualStrings("T2", args.tab.text);
    try testing.expectEqualStrings("B1", args.pane.?.text);

    const stub = try withState(a, try okStub(a, m.SplitRatio, .{}), try testModel(a), &.{});
    const lone = try runStub(a, stub, &.{ "pane", "resize-split", "--axis", "h", "--ratio", "0.3" }, &.{});
    try testing.expectEqual(1, lone.exit);
    try testing.expectEqualStrings("macterm: no horizontal split around that pane to resize\n  hint: the pane must be inside a split on that axis\n", lone.err);
    const wide = try runOffline(a, &.{ "pane", "resize-split", "--axis", "vertical", "--ratio", "0.9" }, &.{});
    try testing.expectEqualStrings("macterm: ratio must be between 0.15 and 0.85\n", wide.err);
    const missing = try runOffline(a, &.{ "pane", "resize-split", "--ratio", "0.5" }, &.{});
    try testing.expectEqual(64, missing.exit);
    try testing.expect(std.mem.startsWith(u8, missing.err, "Error: Missing expected argument '--axis <axis>'\nHelp:  --axis <axis>  Split axis to resize: horizontal or vertical.\n"));
}

test "project select and tab select ask the app to show the target, and print its row from the model" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const project = try runStub(a, try withState(a, try okStub(a, m.WindowSelect, .{}), try testModel(a), &.{}), &.{ "project", "select", "api", "--window", "2" }, &.{});
    try testing.expectEqual(0, project.exit);
    const pargs = try decodedArgs(a, m.WindowSelect, project);
    try testing.expectEqualStrings("P1", pargs.project);
    try testing.expectEqualStrings("2", pargs.window.?);
    try testing.expect(pargs.tab == null);
    try testing.expectEqualStrings("project:1  *  api  -  2 tabs  /tmp/api\n", project.out);

    // The tab selector matches the title that the app shows.
    var stub = try withState(a, try okStub(a, m.WindowSelect, .{}), try testModel(a), &.{});
    stub.view = try msgpack.encodeAlloc(a, m.ProjectView.Result{ .tabs = &.{ .{ .id = "T1", .title = "zsh" }, .{ .id = "T2", .title = "cargo" } }, .panes = &.{} });
    const tab = try runStub(a, stub, &.{ "tab", "select", "cargo" }, &.{});
    try testing.expectEqual(0, tab.exit);
    const targs = try decodedArgs(a, m.WindowSelect, tab);
    try testing.expectEqualStrings("P1", targs.project);
    try testing.expectEqualStrings("T2", targs.tab.?);
    try testing.expect(targs.window == null);
    try testing.expectEqualStrings("tab:2     cargo  api  1 pane\n", tab.out);

    // With no app, the title that a program set matches nothing, and the
    // index still needs the app to show the tab.
    const plain = try withState(a, try okStub(a, m.WindowSelect, .{}), try testModel(a), &.{});
    const unknown = try runStub(a, plain, &.{ "tab", "select", "cargo" }, &.{});
    try testing.expectEqual(1, unknown.exit);
    try testing.expectEqualStrings("", unknown.method);
    var no_app = plain;
    no_app.reply = .err;
    no_app.err_code = "no_app";
    const refused = try runStub(a, no_app, &.{ "tab", "select", "2" }, &.{});
    try testing.expectEqual(2, refused.exit);
    try testing.expectEqualStrings("window.select", refused.method);
    try testing.expectEqualStrings("", refused.out);
    try testing.expectEqualStrings("macterm: the stand-in refused\n", refused.err);
}

test "project select of the pinned project prints its row with no index, as v1 did" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var data = try testModel(a);
    data.projects = try std.mem.concat(a, model.Project, &.{ data.projects, &.{.{ .id = .of("PIN"), .name = "Pinned", .path = "", .sidebar = .top, .removable = false, .alias = "pinned" }} });
    const r = try runStub(a, try withState(a, try okStub(a, m.WindowSelect, .{}), data, &.{}), &.{ "project", "select", "pinned", "--json" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("PIN", (try decodedArgs(a, m.WindowSelect, r)).project);
    try testing.expect(std.mem.indexOf(u8, r.out, "\"id\" : \"PIN\"") != null);
    try testing.expect(std.mem.indexOf(u8, r.out, "\"index\"") == null);
}

test "pane focus asks the app to reveal the pane, and prints the row of the pane that got the focus" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var stub = try withState(a, try okStub(a, m.PaneReveal, .{ .id = "B1" }), try testModel(a), &.{});
    stub.view = try msgpack.encodeAlloc(a, m.ProjectView.Result{
        .tabs = &.{ .{ .id = "T1", .title = "vim a.txt" }, .{ .id = "T2", .title = "cargo" } },
        .panes = &.{.{ .id = "B1", .title = "cargo", .process = "cargo", .state = .done, .mirror = false, .leader = true }},
    });
    const r = try runStub(a, stub, &.{ "pane", "focus", "--session", "macterm-x", "--direction", "right" }, &.{});
    try testing.expectEqual(0, r.exit);
    const args = try decodedArgs(a, m.PaneReveal, r);
    try testing.expectEqualStrings("A1", args.id);
    try testing.expectEqual(m.PaneDirection.right, args.direction.?);
    try testing.expectEqualStrings("P1", r.view_project);
    // The app answered with B1: the row is B1's, from the model.
    try testing.expectEqualStrings("tab:2  pane:1     macterm-y  cargo  /tmp/b  done\n", r.out);

    // MACTERM_SESSION is the default target, and --tab matches the app's title.
    const own = try runStub(a, stub, &.{ "pane", "focus", "--tab", "cargo" }, &.{.{ "MACTERM_SESSION", "macterm-x" }});
    try testing.expectEqualStrings("B1", (try decodedArgs(a, m.PaneReveal, own)).id);
    try testing.expect((try decodedArgs(a, m.PaneReveal, own)).direction == null);

    // With no app, nothing is focused, and the verb exits 2.
    var no_app = try withState(a, try okStub(a, m.PaneReveal, .{ .id = "A1" }), try testModel(a), &.{});
    no_app.reply = .err;
    no_app.err_code = "no_app";
    const refused = try runStub(a, no_app, &.{ "pane", "focus", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(2, refused.exit);
    try testing.expectEqualStrings("pane.reveal", refused.method);
    try testing.expectEqualStrings("", refused.out);

    const bad = try runOffline(a, &.{ "pane", "focus", "--direction", "sideways" }, &.{});
    try testing.expectEqual(1, bad.exit);
    try testing.expectEqualStrings("macterm: direction must be left, down, up, or right\n", bad.err);
}

test "session info and kill name a missing session with v1's hint" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const missing = try withState(a, try okStub(a, m.Ping, .{}), try testModel(a), &.{});
    const info = try runStub(a, missing, &.{ "session", "info", "macterm-gone" }, &.{});
    try testing.expectEqual(1, info.exit);
    try testing.expectEqualStrings("macterm: no session named \"macterm-gone\"\n  hint: run `macterm session list` to see live sessions\n", info.err);

    const kill = try runStub(a, try okStub(a, m.SessionKill, .{}), &.{ "session", "kill", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, kill.exit);
    try testing.expectEqualStrings("{\n\n}\n", kill.out);
    try testing.expectEqualStrings("macterm-x", (try decodedArgs(a, m.SessionKill, kill)).id);

    // A session whose shell exited is not live, as v1 listed none.
    const gone = [_]m.Session{.{ .id = "macterm-x", .state = .exited, .build = "b", .level = 3 }};
    const exited = try runStub(a, try withState(a, try okStub(a, m.Ping, .{}), try testModel(a), &gone), &.{ "session", "info", "macterm-x" }, &.{});
    try testing.expectEqual(1, exited.exit);
    const live = [_]m.Session{.{ .id = "macterm-x", .state = .running, .build = "b", .level = 3, .clients = 1 }};
    const found = try runStub(a, try withState(a, try okStub(a, m.Ping, .{}), try testModel(a), &live), &.{ "session", "info", "macterm-x" }, &.{});
    try testing.expectEqualStrings("macterm-x  clients:1  pid:-  attached-pane\n", found.out);
}

// ── Tests: the app actions ──────────────────────────────────────────────────

test "widget new sends widget.new and prints the new widget as v1 did" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const widget: m.WidgetInfo = .{ .index = 3, .id = "G3", .session = "macterm-widget-3", .size = "2x2", .columns = 2, .rows = 2, .editing = false, .x = 10.5, .y = 0, .command = "btop" };
    const r = try runStub(a, try okStub(a, m.WidgetNew, .{ .widget = widget }), &.{ "widget", "new", "--size", "2x2", "--run", "btop" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("widget.new", r.method);
    const args = try decodedArgs(a, m.WidgetNew, r);
    try testing.expectEqualStrings("2x2", args.size.?);
    try testing.expectEqualStrings("btop", args.run.?);
    try testing.expect(args.name == null);
    try testing.expectEqualStrings("widget:3  -  2x2  locked  macterm-widget-3  btop\n", r.out);

    const j = try runStub(a, try okStub(a, m.WidgetNew, .{ .widget = widget }), &.{ "widget", "new", "--json" }, &.{});
    try testing.expectEqualStrings(
        \\{
        \\  "widgets" : [
        \\    {
        \\      "columns" : 2,
        \\      "command" : "btop",
        \\      "editing" : false,
        \\      "id" : "G3",
        \\      "index" : 3,
        \\      "rows" : 2,
        \\      "session" : "macterm-widget-3",
        \\      "size" : "2x2",
        \\      "x" : 10.5,
        \\      "y" : 0
        \\    }
        \\  ]
        \\}
        \\
    , j.out);
}

test "window close and layout apply send their options, and a refusal prints the app's hint" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const close = try runStub(a, try okStub(a, m.WindowClose, .{}), &.{ "window", "close", "--window", "2" }, &.{});
    try testing.expectEqual(0, close.exit);
    try testing.expectEqualStrings("2", (try decodedArgs(a, m.WindowClose, close)).window.?);
    try testing.expectEqualStrings("", close.out);

    const busy: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "busy", .err_hint = "re-run with --force to apply anyway" };
    const apply = try runStub(a, busy, &.{ "layout", "apply", "--project", "api" }, &.{});
    try testing.expectEqual(1, apply.exit);
    try testing.expectEqualStrings("layout.apply", apply.method);
    const args = try decodedArgs(a, m.LayoutApply, apply);
    try testing.expectEqualStrings("api", args.project.?);
    try testing.expect(!args.force);
    try testing.expectEqualStrings("macterm: the stand-in refused\n  hint: re-run with --force to apply anyway\n", apply.err);
}

test "each app verb sends its method with its arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const widget: m.WidgetInfo = .{ .index = 2, .id = "G2", .session = "macterm-widget-2", .size = "4x4", .columns = 4, .rows = 4, .editing = true, .x = 0, .y = 0 };
    const row = "widget:2  -  4x4  editing  macterm-widget-2  -\n";

    const focus = try runStub(a, try okStub(a, m.WindowFocus, .{}), &.{ "window", "focus", "window:2" }, &.{});
    try testing.expectEqualStrings("window.focus", focus.method);
    try testing.expectEqualStrings("window:2", (try decodedArgs(a, m.WindowFocus, focus)).window);

    const set = try runStub(a, try okStub(a, m.WidgetSet, .{ .widget = widget }), &.{ "widget", "set", "2", "--size", "4x4" }, &.{});
    try testing.expectEqualStrings("widget.set", set.method);
    const set_args = try decodedArgs(a, m.WidgetSet, set);
    try testing.expectEqualStrings("2", set_args.widget);
    try testing.expectEqualStrings("4x4", set_args.size.?);
    try testing.expectEqualStrings(row, set.out);

    const edit = try runStub(a, try okStub(a, m.WidgetEdit, .{ .widget = widget }), &.{ "widget", "edit", "2" }, &.{});
    try testing.expectEqualStrings("widget.edit", edit.method);
    try testing.expectEqualStrings("2", (try decodedArgs(a, m.WidgetEdit, edit)).widget);
    try testing.expectEqualStrings(row, edit.out);

    const done = try runStub(a, try okStub(a, m.WidgetDone, .{}), &.{ "widget", "done" }, &.{});
    try testing.expectEqualStrings("widget.done", done.method);
    try testing.expectEqualStrings("", done.out);

    const remove = try runStub(a, try okStub(a, m.WidgetRemove, .{}), &.{ "widget", "remove", "widget:2", "--force" }, &.{});
    try testing.expectEqualStrings("widget.remove", remove.method);
    const remove_args = try decodedArgs(a, m.WidgetRemove, remove);
    try testing.expectEqualStrings("widget:2", remove_args.widget);
    try testing.expect(remove_args.force);

    const palettes = try runStub(a, try okStub(a, m.PaletteList, .{ .palettes = &.{
        .{ .id = "git/branches", .file = "/x/branches.yaml", .name = "Git Branches", .keybind = "cmd+shift+b" },
        .{ .id = "mine/broken", .file = "/x/broken.yaml", .@"error" = "line 3: no such key" },
        .{ .id = "mine/icons", .file = "/x/icons.yaml", .name = "Icons", .problems = &.{ "root: icon: foldr is not an SF Symbol on this Mac", "root item 1 (One): icon: pluss is not an SF Symbol on this Mac" } },
    } }), &.{ "palette", "list" }, &.{});
    try testing.expectEqualStrings("palette.list", palettes.method);
    try testing.expectEqualStrings(
        "git/branches  cmd+shift+b  Git Branches\n" ++
            "mine/broken   -            error: line 3: no such key\n" ++
            "mine/icons    -            Icons\n" ++
            "                           problem: root: icon: foldr is not an SF Symbol on this Mac\n" ++
            "                           problem: root item 1 (One): icon: pluss is not an SF Symbol on this Mac\n",
        palettes.out,
    );
    const palettes_json = try runStub(a, try okStub(a, m.PaletteList, .{ .palettes = &.{
        .{ .id = "mine/icons", .file = "/x/icons.yaml", .name = "Icons", .problems = &.{"root: icon: foldr is not an SF Symbol on this Mac"} },
    } }), &.{ "palette", "list", "--json" }, &.{});
    try testing.expect(std.mem.indexOf(u8, palettes_json.out, "\"problems\"") != null);
    try testing.expect(std.mem.indexOf(u8, palettes_json.out, "foldr is not an SF Symbol") != null);
    // `palette` with no word is `palette list`.
    const default = try runStub(a, try okStub(a, m.PaletteList, .{ .palettes = &.{} }), &.{"palette"}, &.{});
    try testing.expectEqualStrings("No palettes. Install an extension in Settings \u{2192} Extensions.\n", default.out);

    const save = try runStub(a, try okStub(a, m.LayoutSave, .{}), &.{ "layout", "save", "--project", "2" }, &.{});
    try testing.expectEqualStrings("layout.save", save.method);
    try testing.expectEqualStrings("2", (try decodedArgs(a, m.LayoutSave, save)).project.?);

    const windows = try runStub(a, try okStub(a, m.WindowList, .{ .windows = &.{
        .{ .index = 1, .id = "W1", .project_id = "P1", .project = "api", .focused = true },
        .{ .index = 2, .id = "W2", .focused = false },
    } }), &.{"window"}, &.{});
    try testing.expectEqualStrings("window.list", windows.method);
    try testing.expectEqualStrings("window:1  *  api\nwindow:2     (no project)\n", windows.out);
}

test "an app that does not answer in time exits 2" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const late: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "timeout" };
    const r = try runStub(arena_state.allocator(), late, &.{ "widget", "list" }, &.{});
    try testing.expectEqual(2, r.exit);
}

test "an app verb exits 2 when no app answers app actions" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const no_app: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "no_app", .err_hint = "Start Macterm and try again." };
    const r = try runStub(a, no_app, &.{ "window", "list" }, &.{});
    try testing.expectEqual(2, r.exit);
    try testing.expectEqualStrings("window.list", r.method);
    try testing.expectEqualStrings("macterm: the stand-in refused\n  hint: Start Macterm and try again.\n", r.err);
}

test "pane pinch reads <factor>@<x>,<y> or reset" {
    const pinch = PinchSpec.parse("2.5@100,40.5").?.pinch;
    try testing.expectEqual(2.5, pinch.factor);
    try testing.expectEqual(100, pinch.x);
    try testing.expectEqual(40.5, pinch.y);
    try testing.expect(PinchSpec.parse("reset").? == .reset);
    for ([_][]const u8{ "", "2", "2@1", "0@1,1", "-1@1,1", "nan@1,1", "inf@1,1", "2@x,1", "2@1,1,1", "Reset" }) |text| {
        try testing.expect(PinchSpec.parse(text) == null);
    }
}

test "pane pinch sends pane.pinch for the pane's session and prints the zoom" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PanePinch, .{ .zoom = .{ .scale = 2, .offset_x = -100, .offset_y = -40 } }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "pinch", "2@100,40", "--tab", "2" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("scale 2, offset -100,-40\n", r.out);
    const args = try decodedArgs(a, m.PanePinch, r);
    try testing.expectEqualStrings("macterm-y", args.id);
    try testing.expectEqual(2, args.factor.?);
    try testing.expectEqual(100, args.x);
    try testing.expectEqual(40, args.y);
    try testing.expect(!args.reset);

    const reset = try runStub(a, stub, &.{ "pane", "pinch", "reset", "--session", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, reset.exit);
    const reset_args = try decodedArgs(a, m.PanePinch, reset);
    try testing.expectEqualStrings("macterm-x", reset_args.id);
    try testing.expect(reset_args.reset);
    try testing.expect(reset_args.factor == null);
    const zoom = (try std.json.parseFromSliceLeaky(struct { zoom: m.PictureZoom }, a, reset.out, .{})).zoom;
    try testing.expectEqual(2, zoom.scale);

    // A bad zoom is a usage error, and nothing is sent.
    const bad = try runStub(a, stub, &.{ "pane", "pinch", "2@1", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, bad.exit);
    try testing.expectEqualStrings("", bad.method);
}

test "pane pinch sends the pane id of a pane that shows a Markdown file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PanePinch, .{ .zoom = .{ .scale = 2, .offset_x = -100, .offset_y = -340 } }), try markdownModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "pinch", "2@100,40", "--tab", "3" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("scale 2, offset -100,-340\n", r.out);
    const args = try decodedArgs(a, m.PanePinch, r);
    try testing.expectEqualStrings("", args.id);
    try testing.expectEqualStrings("C1", args.pane.?);
    try testing.expectEqual(2, args.factor.?);

    // A pane of a session sends no pane id.
    const terminal = try runStub(a, stub, &.{ "pane", "pinch", "reset", "--tab", "2" }, &.{});
    const terminal_args = try decodedArgs(a, m.PanePinch, terminal);
    try testing.expectEqualStrings("macterm-y", terminal_args.id);
    try testing.expect(terminal_args.pane == null);
}

test "pane capture sends an absolute path and the font size, and prints the frame" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneCapture, .{ .width = 800, .height = 600, .scale = 2 }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "capture", "/tmp/frame.ppm", "--font-size", "26", "--tab", "2" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("800x600 pixels, scale 2\n", r.out);
    const args = try decodedArgs(a, m.PaneCapture, r);
    try testing.expectEqualStrings("macterm-y", args.id);
    try testing.expectEqualStrings("/tmp/frame.ppm", args.path);
    try testing.expectEqual(26, args.font_size.?);

    // The app writes the file, so a relative path goes as an absolute one.
    const relative = try runStub(a, stub, &.{ "pane", "capture", "frame.ppm", "--session", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, relative.exit);
    const relative_args = try decodedArgs(a, m.PaneCapture, relative);
    try testing.expect(std.fs.path.isAbsolute(relative_args.path));
    try testing.expect(std.mem.endsWith(u8, relative_args.path, "/frame.ppm"));
    try testing.expect(relative_args.font_size == null);
    const picture = (try std.json.parseFromSliceLeaky(struct { capture: m.PaneCapture.Result }, a, relative.out, .{})).capture;
    try testing.expectEqual(800, picture.width);

    for ([_][]const u8{ "0", "-1", "nan", "inf", "x" }) |size| {
        const bad = try runStub(a, stub, &.{ "pane", "capture", "/tmp/f.ppm", "--font-size", size, "--session", "macterm-x" }, &.{});
        try testing.expectEqual(command.usage_exit, bad.exit);
        try testing.expectEqualStrings("", bad.method);
    }

    // --cell sends the size of a cell, and needs --font-size.
    const sized = try runStub(a, stub, &.{ "pane", "capture", "/tmp/f.ppm", "--font-size", "32", "--cell", "20x42", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, sized.exit);
    const sized_args = try decodedArgs(a, m.PaneCapture, sized);
    try testing.expectEqual(20, sized_args.cell_width.?);
    try testing.expectEqual(42, sized_args.cell_height.?);
    try testing.expect(args.cell_width == null and args.cell_height == null);
    for ([_][]const u8{ "", "20", "20x", "x42", "0x42", "20x0", "-1x2", "20x42x1", "2.5x3" }) |text| {
        try testing.expect(parseCell(text) == null);
        const bad = try runStub(a, stub, &.{ "pane", "capture", "/tmp/f.ppm", "--font-size", "32", "--cell", text, "--session", "macterm-x" }, &.{});
        try testing.expectEqual(command.usage_exit, bad.exit);
        try testing.expectEqualStrings("", bad.method);
    }
    const alone = try runStub(a, stub, &.{ "pane", "capture", "/tmp/f.ppm", "--cell", "20x42", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, alone.exit);
    try testing.expectEqualStrings("", alone.method);
}

test "pane hit reads <x>,<y> and prints the word" {
    try testing.expectEqual(12.5, parsePoint("12.5,40").?.x);
    try testing.expectEqual(40, parsePoint("12.5,40").?.y);
    for ([_][]const u8{ "", "1", "1,", ",1", "x,1", "1,1,1", "nan,1", "1,inf" }) |text| {
        try testing.expect(parsePoint(text) == null);
    }

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneHit, .{ .text = "Q", .x = 20, .y = 34 }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "hit", "25,40", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("Q at 20,34\n", r.out);
    const args = try decodedArgs(a, m.PaneHit, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqual(25, args.x);
    try testing.expectEqual(40, args.y);

    const json = try runStub(a, stub, &.{ "pane", "hit", "25,40", "--session", "macterm-x", "--json" }, &.{});
    const hit = (try std.json.parseFromSliceLeaky(struct { hit: m.PaneHit.Result }, a, json.out, .{})).hit;
    try testing.expectEqualStrings("Q", hit.text);

    const bad = try runStub(a, stub, &.{ "pane", "hit", "25", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, bad.exit);
    try testing.expectEqualStrings("", bad.method);
}

test "the debug pane verbs are hidden, and a Release app refuses them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var help: std.Io.Writer.Allocating = .init(a);
    try command.writeHelp(&help.writer, &.{ &root, &pane_command });
    for ([_][]const u8{ "pinch", "capture", "hit" }) |verb| {
        try testing.expect(std.mem.indexOf(u8, help.written(), verb) == null);
    }

    var release: Stub = try withState(a, .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "unknown_method" }, try testModel(a), &.{});
    release.result = &.{0x80};
    const cases = [_]struct { words: []const []const u8, method: []const u8 }{
        .{ .words = &.{ "pane", "pinch", "reset", "--session", "macterm-x" }, .method = "pane.pinch" },
        .{ .words = &.{ "pane", "capture", "/tmp/f.ppm", "--session", "macterm-x" }, .method = "pane.capture" },
        .{ .words = &.{ "pane", "hit", "1,1", "--session", "macterm-x" }, .method = "pane.hit" },
    };
    for (cases) |case| {
        const r = try runStub(a, release, case.words, &.{});
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings(case.method, r.method);
    }
}

test "pane password sends pane.password for the pane's session and prints v1's state" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const state: m.PasswordState = .{ .phase = "prompting", .prompt = "Password:", .command = "sudo", .saved = true, .bubble = "autofill" };
    const stub = try withState(a, try okStub(a, m.PanePassword, .{ .password = state }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "password", "--tab", "2", "--answer", "autofill" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("phase=prompting saved=true bubble=autofill prompt=Password: command=sudo\n", r.out);
    const args = try decodedArgs(a, m.PanePassword, r);
    try testing.expectEqualStrings("macterm-y", args.id);
    try testing.expectEqualStrings("autofill", args.answer.?);

    const j = try runStub(a, stub, &.{ "pane", "password", "--session", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, j.exit);
    try testing.expect((try decodedArgs(a, m.PanePassword, j)).answer == null);
    try testing.expectEqualStrings(
        \\{
        \\  "password" : {
        \\    "bubble" : "autofill",
        \\    "command" : "sudo",
        \\    "phase" : "prompting",
        \\    "prompt" : "Password:",
        \\    "saved" : true
        \\  }
        \\}
        \\
    , j.out);
}

test "pane copy-mode sends the action and the keymap, and prints v1's state" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneCopyMode, .{ .copy_mode = .{ .active = true, .select_mode = false, .selection = "ab" } }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "copy-mode", "enter", "--keymap", "vim", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("active=true select=false selection=ab\n", r.out);
    const args = try decodedArgs(a, m.PaneCopyMode, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqualStrings("enter", args.action.?);
    try testing.expectEqualStrings("vim", args.keymap.?);

    const j = try runStub(a, stub, &.{ "pane", "copy-mode", "--session", "macterm-x", "--json" }, &.{});
    const jargs = try decodedArgs(a, m.PaneCopyMode, j);
    try testing.expect(jargs.action == null and jargs.keymap == null);
    try testing.expectEqualStrings(
        \\{
        \\  "copyMode" : {
        \\    "active" : true,
        \\    "selectMode" : false,
        \\    "selection" : "ab"
        \\  }
        \\}
        \\
    , j.out);
}

test "pane copy-mode key sends the chord, and only key takes a chord" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneCopyMode, .{ .copy_mode = .{ .active = true, .select_mode = true } }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "copy-mode", "key", "shift+v", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("pane.copy_mode", r.method);
    try testing.expectEqualStrings("active=true select=true\n", r.out);
    const args = try decodedArgs(a, m.PaneCopyMode, r);
    try testing.expectEqualStrings("key", args.action.?);
    try testing.expectEqualStrings("shift+v", args.chord.?);

    // A key with no chord, or a chord with another action, is a usage
    // error, and nothing is sent.
    for ([_][]const []const u8{
        &.{ "pane", "copy-mode", "key", "--session", "macterm-x" },
        &.{ "pane", "copy-mode", "enter", "k", "--session", "macterm-x" },
    }) |line| {
        const bad = try runStub(a, stub, line, &.{});
        try testing.expectEqual(command.usage_exit, bad.exit);
        try testing.expectEqualStrings("", bad.method);
    }
}

test "pane type sends pane.type with the text as it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneType, .{}), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "type", "pw-1 2\n", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("pane.type", r.method);
    try testing.expectEqualStrings("", r.out);
    const args = try decodedArgs(a, m.PaneType, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqualStrings("pw-1 2\n", args.text);

    const empty = try runStub(a, stub, &.{ "pane", "type", "", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, empty.exit);
    try testing.expectEqualStrings("", empty.method);
}

test "pane read-only sends pane.read_only and prints the pane's row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneReadOnly, .{}), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "read-only", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", r.out);
    try testing.expectEqualStrings("macterm-x", (try decodedArgs(a, m.PaneReadOnly, r)).id);
}

test "pane restart sends pane.restart and prints the session of the new pane" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneRestart, .{ .id = "macterm-y" }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "restart", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("macterm-y\n", r.out);
    try testing.expectEqualStrings("macterm-x", (try decodedArgs(a, m.PaneRestart, r)).id);

    const j = try runStub(a, stub, &.{ "pane", "restart", "--session", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, j.exit);
    try testing.expect(std.mem.indexOf(u8, j.out, "\"session\" : \"macterm-y\"") != null);
}

test "project memory sends the project's id and the changes, and prints v1's state" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const memory: m.MemoryState = .{
        .recording = true,
        .entries = &.{.{ .command = "make", .directory = "/tmp/api", .exit_code = 2, .failure_tail = "error" }},
        .unresolved_failure = "make",
        .actions = &.{},
    };
    const stub = try withState(a, try okStub(a, m.ProjectMemory, .{ .memory = memory }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "project", "memory", "api", "--set", "on", "--panel", "show" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("recording=true entries=1\n2\tmake\nunresolved: make\n", r.out);
    const args = try decodedArgs(a, m.ProjectMemory, r);
    try testing.expectEqualStrings("P1", args.project);
    try testing.expectEqualStrings("on", args.set.?);
    try testing.expectEqualStrings("show", args.panel.?);
    try testing.expect(args.summary == null);

    const j = try runStub(a, stub, &.{ "project", "memory", "1", "--json" }, &.{});
    try testing.expectEqualStrings(
        \\{
        \\  "memory" : {
        \\    "actions" : [
        \\
        \\    ],
        \\    "entries" : [
        \\      {
        \\        "command" : "make",
        \\        "directory" : "\/tmp\/api",
        \\        "exitCode" : 2,
        \\        "failureTail" : "error"
        \\      }
        \\    ],
        \\    "recording" : true,
        \\    "unresolvedFailure" : "make"
        \\  }
        \\}
        \\
    , j.out);

    // A project that the model does not have: nothing is sent.
    const none = try runStub(a, stub, &.{ "project", "memory", "nope" }, &.{});
    try testing.expectEqual(1, none.exit);
    try testing.expectEqualStrings("", none.method);
}

test "the debug verbs of v1 are hidden, and a Release app refuses them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    for ([_][]const *const Command{ &.{ &root, &pane_command }, &.{ &root, &model_verbs.project_command } }) |path| {
        var help: std.Io.Writer.Allocating = .init(a);
        try command.writeHelp(&help.writer, path);
        for ([_][]const u8{ "password", "copy-mode", "read-only", "restart", "memory" }) |verb|
            try testing.expect(std.mem.indexOf(u8, help.written(), verb) == null);
    }

    var release: Stub = try withState(a, .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "unknown_method" }, try testModel(a), &.{});
    release.result = &.{0x80};
    const lines = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "pane", "password", "--session", "macterm-x" }, "pane.password" },
        .{ &.{ "pane", "copy-mode", "--session", "macterm-x" }, "pane.copy_mode" },
        .{ &.{ "pane", "type", "x", "--session", "macterm-x" }, "pane.type" },
        .{ &.{ "pane", "read-only", "--session", "macterm-x" }, "pane.read_only" },
        .{ &.{ "pane", "restart", "--session", "macterm-x" }, "pane.restart" },
        .{ &.{ "project", "memory", "api" }, "project.memory" },
    };
    for (lines) |line| {
        const r = try runStub(a, release, line[0], &.{});
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings(line[1], r.method);
    }
}

test "pane resize sends the size for the pane's session and prints the pane's row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneResize, .{}), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "resize", "--cols", "100", "--rows", "30", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("tab:1  pane:1  *  macterm-x  -  /tmp/api  -\n", r.out);
    const args = try decodedArgs(a, m.PaneResize, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expectEqual(100, args.cols);
    try testing.expectEqual(30, args.rows);

    // A size that is not a whole number, or that the wire cannot carry, is
    // a usage error. A size under 1 gets v1's refusal. Nothing is sent.
    const word = try runStub(a, stub, &.{ "pane", "resize", "--cols", "wide", "--rows", "30", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, word.exit);
    try testing.expectEqualStrings("", word.method);
    const huge = try runStub(a, stub, &.{ "pane", "resize", "--cols", "5000000000", "--rows", "30", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, huge.exit);
    try testing.expectEqualStrings("", huge.method);
    for ([_][]const u8{ "--rows=-1", "--rows=0" }) |rows| {
        const small = try runStub(a, stub, &.{ "pane", "resize", "--cols", "80", rows, "--session", "macterm-x" }, &.{});
        try testing.expectEqual(1, small.exit);
        try testing.expectEqualStrings("macterm: pane.resize requires cols and rows ≥ 1\n", small.err);
        try testing.expectEqualStrings("", small.method);
    }
}

test "the host verbs send the host and print v1's state" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const host: m.HostState = .{ .host = "dev@example.com", .control_path = "/tmp/cm", .users_own = false, .logins = 1 };
    const login = try runStub(a, try okStub(a, m.HostConnect, .{ .host = host }), &.{ "host", "connect", "dev@example.com" }, &.{});
    try testing.expectEqual(0, login.exit);
    try testing.expectEqualStrings("host=dev@example.com controlPath=/tmp/cm usersOwn=false logins=1\n", login.out);
    try testing.expectEqualStrings("dev@example.com", (try decodedArgs(a, m.HostConnect, login)).host);

    const server: m.HostServerState = .{ .host = "dev@example.com", .build = "abc", .level = 3, .installed = true, .commands = 4 };
    const s = try runStub(a, try okStub(a, m.HostServer, .{ .server = server }), &.{ "host", "server", "dev@example.com", "--json" }, &.{});
    try testing.expectEqual(0, s.exit);
    try testing.expectEqualStrings(
        \\{
        \\  "hostServer" : {
        \\    "build" : "abc",
        \\    "commands" : 4,
        \\    "host" : "dev@example.com",
        \\    "installed" : true,
        \\    "level" : 3
        \\  }
        \\}
        \\
    , s.out);

    const end = try runStub(a, try okStub(a, m.HostDisconnect, .{}), &.{ "host", "disconnect", "dev@example.com", "--json" }, &.{});
    try testing.expectEqual(0, end.exit);
    try testing.expectEqualStrings("{\n\n}\n", end.out);
    try testing.expectEqualStrings("dev@example.com", (try decodedArgs(a, m.HostDisconnect, end)).host);
}

test "pane resize and the host verbs are hidden, and a Release app refuses them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var root_help: std.Io.Writer.Allocating = .init(a);
    try command.writeHelp(&root_help.writer, &.{&root});
    try testing.expect(std.mem.indexOf(u8, root_help.written(), "host") == null);
    var pane_help: std.Io.Writer.Allocating = .init(a);
    try command.writeHelp(&pane_help.writer, &.{ &root, &pane_command });
    try testing.expect(std.mem.indexOf(u8, pane_help.written(), "  resize ") == null);

    var release: Stub = try withState(a, .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "unknown_method" }, try testModel(a), &.{});
    release.result = &.{0x80};
    const lines = [_]struct { []const []const u8, []const u8 }{
        .{ &.{ "pane", "resize", "--cols", "80", "--rows", "24", "--session", "macterm-x" }, "pane.resize" },
        .{ &.{ "host", "connect", "dev@example.com" }, "host.connect" },
        .{ &.{ "host", "server", "dev@example.com" }, "host.server" },
        .{ &.{ "host", "disconnect", "dev@example.com" }, "host.disconnect" },
    };
    for (lines) |line| {
        const r = try runStub(a, release, line[0], &.{});
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings(line[1], r.method);
    }
}

test "pane scroll reads --pixels, sends pane.scroll and prints the state" {
    try testing.expectEqual(null, try parsePixels(null));
    try testing.expectEqual(-20.5, (try parsePixels("-20.5")).?);
    for ([_][]const u8{ "", "x", "nan", "inf", "2px" }) |text| try testing.expectError(error.Invalid, parsePixels(text));

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneScroll, .{ .scroll = .{ .total = 300, .offset = 250, .visible = 40, .sub_row = 6.5, .cell_height = 17 } }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "scroll", "--pixels=-12.5", "--tab", "2" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("row 250 of 300, 40 on screen\nsub-row 6.5 pt, row height 17 pt\n", r.out);
    const args = try decodedArgs(a, m.PaneScroll, r);
    try testing.expectEqualStrings("macterm-y", args.id);
    try testing.expectEqual(-12.5, args.pixels.?);

    // No --pixels only reads.
    const read = try runStub(a, stub, &.{ "pane", "scroll", "--session", "macterm-x", "--json" }, &.{});
    try testing.expectEqual(0, read.exit);
    try testing.expect((try decodedArgs(a, m.PaneScroll, read)).pixels == null);
    const state = (try std.json.parseFromSliceLeaky(struct { scroll: m.PaneScrollState }, a, read.out, .{})).scroll;
    try testing.expectEqual(250, state.offset.?);
    try testing.expectEqual(6.5, state.sub_row);

    // A bad value is a usage error, and nothing is sent.
    const bad = try runStub(a, stub, &.{ "pane", "scroll", "--pixels", "up", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, bad.exit);
    try testing.expectEqualStrings("", bad.method);

    // Before libghostty reports the rows.
    const empty = try withState(a, try okStub(a, m.PaneScroll, .{ .scroll = .{ .sub_row = 0, .cell_height = 0 } }), try testModel(a), &.{});
    const none = try runStub(a, empty, &.{ "pane", "scroll", "--session", "macterm-x" }, &.{});
    try testing.expectEqualStrings("rows -\nsub-row 0 pt, row height 0 pt\n", none.out);
}

test "pane explain sends the action and prints the popover's anchor and the selection's row" {
    try testing.expectEqual(null, try parseExplainAction(&.{}));
    try testing.expectEqual(m.ExplainAction.start, (try parseExplainAction(&.{"start"})).?);
    try testing.expectEqual(m.ExplainAction.close, (try parseExplainAction(&.{"close"})).?);
    try testing.expectError(error.Invalid, parseExplainAction(&.{"open"}));

    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneExplain, .{
        .shown = true,
        .phase = "done",
        .source = "selection",
        .selection = "ok",
        .text = "It says ok.",
        .anchor = .{ .x = 8, .y = 34, .width = 1, .height = 17 },
        .selection_row = .{ .x = 8, .y = 34, .width = 592, .height = 17 },
    }), try testModel(a), &.{});

    const r = try runStub(a, stub, &.{ "pane", "explain", "start", "--tab", "2" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings(
        \\shown         true
        \\phase         done
        \\source        selection
        \\anchor        8,34 1x17
        \\selection-row 8,34 592x17
        \\
        \\It says ok.
        \\
    , r.out);
    const args = try decodedArgs(a, m.PaneExplain, r);
    try testing.expectEqualStrings("macterm-y", args.id);
    try testing.expectEqual(m.ExplainAction.start, args.action.?);

    const read = try runStub(a, stub, &.{ "pane", "explain", "--session", "macterm-x", "--json" }, &.{});
    try testing.expect((try decodedArgs(a, m.PaneExplain, read)).action == null);
    const explain = (try std.json.parseFromSliceLeaky(struct { explain: m.PaneExplain.Result }, a, read.out, .{})).explain;
    try testing.expectEqual(592, explain.selection_row.?.width);

    const bad = try runStub(a, stub, &.{ "pane", "explain", "open", "--session", "macterm-x" }, &.{});
    try testing.expectEqual(command.usage_exit, bad.exit);
    try testing.expectEqualStrings("", bad.method);

    // A popover that is not up has no anchor.
    const closed = try withState(a, try okStub(a, m.PaneExplain, .{ .shown = false, .phase = "waiting", .source = "output", .text = "" }), try testModel(a), &.{});
    const c = try runStub(a, closed, &.{ "pane", "explain", "close", "--session", "macterm-x" }, &.{});
    try testing.expectEqualStrings(
        \\shown         false
        \\phase         waiting
        \\source        output
        \\anchor        -
        \\selection-row -
        \\
    , c.out);
}

test "pane quicklook sends pane.quicklook and prints the word, the anchor and the row" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try withState(a, try okStub(a, m.PaneQuickLook, .{
        .word = "hello",
        .anchor = .{ .x = 8, .y = 51, .width = 0, .height = 0 },
        .selection_row = .{ .x = 8, .y = 34, .width = 592, .height = 17 },
    }), try testModel(a), &.{});
    const r = try runStub(a, stub, &.{ "pane", "quicklook", "--tab", "2" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings(
        \\word          hello
        \\anchor        8,51 0x0
        \\selection-row 8,34 592x17
        \\
    , r.out);
    try testing.expectEqualStrings("macterm-y", (try decodedArgs(a, m.PaneQuickLook, r)).id);
}

test "pane scroll, explain and quicklook are hidden, and a Release app refuses them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    var help: std.Io.Writer.Allocating = .init(a);
    try command.writeHelp(&help.writer, &.{ &root, &pane_command });
    // A subcommand row starts with two spaces ("scroll" alone is in "scrollback").
    for ([_][]const u8{ "\n  scroll ", "\n  explain ", "\n  quicklook " }) |row| try testing.expect(std.mem.indexOf(u8, help.written(), row) == null);

    var release: Stub = try withState(a, .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "unknown_method" }, try testModel(a), &.{});
    release.result = &.{0x80};
    inline for (.{ .{ "scroll", "pane.scroll" }, .{ "explain", "pane.explain" }, .{ "quicklook", "pane.quicklook" } }) |verb| {
        const r = try runStub(a, release, &.{ "pane", verb[0], "--session", "macterm-x" }, &.{});
        try testing.expectEqual(1, r.exit);
        try testing.expectEqualStrings(verb[1], r.method);
    }
}

test "tutor sends the topic and prints the text with a newline" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const r = try runStub(a, try okStub(a, m.TutorRender, .{ .topic = "pinned", .text = "Pinned tabs stay." }), &.{ "tutor", "pinned" }, &.{});
    try testing.expectEqual(0, r.exit);
    try testing.expectEqualStrings("pinned", (try decodedArgs(a, m.TutorRender, r)).topic.?);
    try testing.expectEqualStrings("Pinned tabs stay.\n", r.out);
    const default = try runStub(a, try okStub(a, m.TutorRender, .{ .topic = "project", .text = "x" }), &.{"tutor"}, &.{});
    try testing.expectEqualStrings("project", (try decodedArgs(a, m.TutorRender, default)).topic.?);
}

// ── Tests: skills ───────────────────────────────────────────────────────────

test "skills prints the notice with exit 0 and no server, whatever the arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var notice: std.Io.Writer.Allocating = .init(arena);
    try command.writeText(&notice.writer, skills_notice);
    try testing.expect(std.mem.startsWith(u8, notice.written(), "An MCP server, `macterm mcp`, replaces the Macterm skills."));
    // Each command line of the setup is one line, so that it copies whole.
    for ([_][]const u8{
        "claude mcp add --scope user macterm -- /Applications/Macterm.app/Contents/Resources/bin/macterm mcp",
        "codex mcp add macterm -- /Applications/Macterm.app/Contents/Resources/bin/macterm mcp",
        "gemini mcp add -s user macterm /Applications/Macterm.app/Contents/Resources/bin/macterm mcp",
        "\"mcp\": {\"macterm\": {\"type\": \"local\", \"command\": [\"/Applications/Macterm.app/Contents/Resources/bin/macterm\", \"mcp\"]}}",
    }) |line| {
        const at = std.mem.indexOf(u8, notice.written(), try std.mem.concat(arena, u8, &.{ "\n    ", line, "\n" }));
        try testing.expect(at != null);
    }

    // The words of v1 still parse, so a script gets the notice, not a usage error.
    for ([_][]const []const u8{ &.{"skills"}, &.{ "skills", "macterm-panes" }, &.{ "skills", "--list" }, &.{ "skills", "--json" }, &.{ "skills", "--list", "--json" }, &.{ "skills", "nope" } }) |words| {
        const r = try runOffline(arena, words, &.{});
        try testing.expectEqual(0, r.exit);
        try testing.expectEqualStrings(notice.written(), r.out);
        try testing.expectEqualStrings("", r.err);
    }
}

test "the help of mcp tells how to add the server to each agent" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try command.writeHelp(&out.writer, &.{ &root, &mcp_command });
    var setup: std.Io.Writer.Allocating = .init(testing.allocator);
    defer setup.deinit();
    try command.writeText(&setup.writer, mcp_setup);
    try testing.expect(std.mem.indexOf(u8, out.written(), setup.written()) != null);
}

// ── Tests: api ──────────────────────────────────────────────────────────────

test "api list and describe need no server" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const list = try runOffline(a, &.{ "api", "list" }, &.{});
    try testing.expectEqual(0, list.exit);
    try testing.expect(std.mem.indexOf(u8, list.out, "session.send ") != null);
    try testing.expectEqual(api.methods.len, std.mem.count(u8, list.out, "\n"));
    const json = try runOffline(a, &.{ "api", "list", "--json" }, &.{});
    const Payload = struct { methods: []const struct { name: []const u8, since: u32, doc: []const u8, debug_only: bool = false } };
    try testing.expectEqual(api.methods.len, (try std.json.parseFromSliceLeaky(Payload, a, json.out, .{})).methods.len);

    const d = try runOffline(a, &.{ "api", "describe", "session.history" }, &.{});
    try testing.expectEqual(0, d.exit);
    const described = try std.json.parseFromSliceLeaky(std.json.Value, a, d.out, .{});
    try testing.expectEqualStrings("session.history", described.object.get("name").?.string);

    const unknown = try runOffline(a, &.{ "api", "describe", "session.nope" }, &.{});
    try testing.expectEqual(1, unknown.exit);
    try testing.expectEqualStrings("macterm: no method named \"session.nope\"\n  hint: run `macterm api list` for their names\n", unknown.err);
}

test "api call sends the method with the JSON args and prints the result" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const stub = try okStub(a, m.SessionHistory, .{ .text = .{ .bytes = "$ ls" } });
    const r = try runStub(a, stub, &.{ "api", "call", "session.history", "--args", "{\"id\": \"macterm-x\", \"scrollback\": true}" }, &.{});
    try testing.expectEqual(0, r.exit);
    const args = try decodedArgs(a, m.SessionHistory, r);
    try testing.expectEqualStrings("macterm-x", args.id);
    try testing.expect(args.scrollback);
    try testing.expectEqualStrings("{\n  \"lines_cut\" : 0,\n  \"text\" : \"$ ls\",\n  \"truncated\" : false\n}\n", r.out);

    // No --args is {}.
    const ping = try runStub(a, try okStub(a, m.Ping, .{}), &.{ "api", "call", "ping" }, &.{});
    try testing.expectEqual(0, ping.exit);
    try testing.expectEqualStrings("ping", ping.method);
    try testing.expectEqualStrings("{\n\n}\n", ping.out);

    // --args - reads stdin.
    var in: std.Io.Reader = .fixed("{\"id\": \"macterm-in\"}");
    const piped = try runStubIn(a, try okStub(a, m.SessionKill, .{}), &.{ "api", "call", "session.kill", "--args", "-" }, &in);
    try testing.expectEqual(0, piped.exit);
    try testing.expectEqualStrings("macterm-in", (try decodedArgs(a, m.SessionKill, piped)).id);
}

test "api call refuses bad args before it connects, and prints the server's error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const bad = try runOffline(a, &.{ "api", "call", "session.send", "--args", "{\"id\": \"x\"}" }, &.{});
    try testing.expectEqual(1, bad.exit);
    try testing.expectEqualStrings("macterm: args.text: expected a value: the key is required\n  hint: run `macterm api describe session.send` for the arguments\n", bad.err);
    const typo = try runOffline(a, &.{ "api", "call", "session.kill", "--args", "{\"id\": \"x\", \"force\": true}" }, &.{});
    try testing.expectEqualStrings("macterm: args.force: not a key of this type\n  hint: run `macterm api describe session.kill` for the arguments\n", typo.err);
    const not_json = try runOffline(a, &.{ "api", "call", "ping", "--args", "{" }, &.{});
    try testing.expectEqual(1, not_json.exit);
    try testing.expect(std.mem.startsWith(u8, not_json.err, "macterm: the arguments are not JSON\n"));

    const missing: Stub = .{ .listen_fd = -1, .build = build_options.version, .reply = .err, .err_code = "not_found" };
    const r = try runStub(a, missing, &.{ "api", "call", "session.info", "--args", "{\"id\": \"macterm-gone\"}" }, &.{});
    try testing.expectEqual(1, r.exit);
    try testing.expectEqualStrings("", r.out);
    try testing.expectEqualStrings("macterm: the stand-in refused (not_found)\n", r.err);
}
