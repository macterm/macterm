const std = @import("std");
const util = @import("util.zig");
const testing = std.testing;
pub const ghostty_vt = @import("ghostty-vt");

/// True when a CSI carries a private marker (`?`, `>`, `=`, `<`). Keyboard
/// encodings never use one, but the replies a terminal sends on its own do:
/// kitty keyboard flags (`CSI ? flags u`), DA1 (`CSI ? 62;22 c`), DA2
/// (`CSI > 1;10;0 c`), DECRPM (`CSI ? 2026;2 $ y`), color scheme (`CSI ? 997;1 n`).
fn hasPrivateMarker(csi: ghostty_vt.Parser.Action.CSI) bool {
    for (csi.intermediates) |b| {
        if (b == '?' or b == '>' or b == '=' or b == '<') return true;
    }
    return false;
}

/// Detect if the payload contains user input that should be printed to the screen or
/// is a key combination like up-arrow, backspace, enter, ctrl+f, etc.
///
/// Terminal-generated replies must not count: every attached client's terminal
/// answers the queries the app broadcasts, so a reply from a passive viewer
/// would otherwise make it leader and resize the session to its window.
pub fn isUserInput(payload: []const u8) bool {
    var parser = ghostty_vt.Parser.init();
    var i: usize = 0;
    while (i < payload.len) {
        if (payload[i] == 0x1b and i + 2 < payload.len and payload[i + 1] == '[') {
            if (util.parseKittyCsiU(payload[i + 2 ..])) |kitty| {
                if (kitty.event_type != 3) return true;
                i += 2 + kitty.consumed;
                continue;
            }
        }

        const actions = parser.next(payload[i]);
        for (actions) |action_opt| {
            const action = action_opt orelse continue;
            switch (action) {
                .print => return true, // printable characters
                .csi_dispatch => |csi| {
                    // A reply, not a key: skip it and keep scanning, since a
                    // real keystroke can arrive in the same read.
                    if (hasPrivateMarker(csi)) continue;
                    // kitty keyboard: CSI ... u or CSI ... ~
                    // legacy modified keys: CSI 27 ; ... ~
                    // arrow/function keys with modifiers: CSI 1 ; <mod> A-D
                    // CSI ? flags u is the terminal's reply to a kitty keyboard status
                    // query, not a key press; skip it and keep scanning the payload
                    const status_reply = csi.final == 'u' and csi.intermediates.len > 0 and csi.intermediates[0] == '?';
                    if (!status_reply and (csi.final == 'u' or csi.final == '~')) return true;
                    // modified arrow keys (e.g., Ctrl+F sends CSI 1;5C in legacy mode)
                    if (csi.final >= 'A' and csi.final <= 'D' and csi.params.len > 1) return true;
                    // mouse events: CSI M (basic) or CSI < (SGR extended) - EXCLUDE these
                    // only intentional keyboard input should trigger leader switch
                    if (csi.final == 'M' or csi.final == '<') return false;
                    // focus events: CSI I (focus in) or CSI O (focus out) - EXCLUDE these
                    // these are automatic terminal events, not user typing
                    if (csi.final == 'I' or csi.final == 'O') return false;
                },
                .execute => |code| {
                    // looking for CR, LF, tab, and backspace
                    if (code == 0x0D or code == 0x0A or code == 0x09 or code == 0x08) return true;
                },
                else => {},
            }
        }
        i += 1;
    }
    return false;
}

/// Emit the terminal's pwd as OSC 7.
///
/// This replaces the formatter's own `extra.pwd`, which writes
/// `terminal.pwd.items` verbatim. `Terminal.setPwd` appends a NUL sentinel to
/// that buffer, so the formatter's OSC 7 carries a stray `\x00` before the
/// terminator. `getPwd()` returns the same bytes without the sentinel.
///
/// The NUL is not cosmetic: a client that records what it receives (kitty
/// writing its session file, for one) persists the NUL and then fails to parse
/// its own state back. See https://github.com/neurosnap/zmx/issues/222.
fn writePwd(writer: *std.Io.Writer, term: *const ghostty_vt.Terminal) void {
    const pwd = term.getPwd() orelse return;
    if (pwd.len == 0) return;
    writer.print("\x1b]7;{s}\x1b\\", .{pwd}) catch |err| {
        std.log.warn("failed to format pwd err={s}", .{@errorName(err)});
    };
}

/// The color that a program set (OSC 10, 11 or 12), else its reset (OSC
/// 110, 111 or 112). A client that connects again, or that missed output,
/// can still have a color that the program reset while the client was away.
/// The app's terminal reports a background reset with the config's color,
/// and the app's chrome keeps its sampled color for such a report. In a
/// terminal that `connect` runs in, the reset also resets that terminal's
/// own color until `connect` exits.
fn writeDynamicColor(
    writer: *std.Io.Writer,
    kind: ghostty_vt.color.Dynamic,
    dynamic: ghostty_vt.color.DynamicRGB,
) void {
    const code = @backingInt(kind);
    const result = if (dynamic.override) |c|
        writer.print("\x1b]{d};rgb:{x:0>2}/{x:0>2}/{x:0>2}\x1b\\", .{ code, c.r, c.g, c.b })
    else
        writer.print("\x1b]{d}\x1b\\", .{@as(u16, code) + 100});
    result catch |err| {
        std.log.warn("failed to format dynamic color err={s}", .{@errorName(err)});
    };
}

fn writeColorOverrides(writer: *std.Io.Writer, term: *const ghostty_vt.Terminal) void {
    const colors = &term.colors;
    writeDynamicColor(writer, .foreground, colors.foreground);
    writeDynamicColor(writer, .background, colors.background);
    writeDynamicColor(writer, .cursor, colors.cursor);
    writePalette(writer, term);
}

/// The palette entries that a program changed (OSC 4), one OSC for each, so
/// each one is far under the 2048 bytes of a client's OSC buffer. All 256
/// entries take about 5.5 KB. The rest of the palette is the client's own
/// theme, so the formatter's `palette` extra, which writes all 256, stays
/// off. An OSC 104 goes first: a client that connects again can have an
/// entry that the program reset while the client was away. In a terminal
/// that `connect` runs in, the OSC 104 also resets that terminal's own
/// entries until `connect` exits.
fn writePalette(writer: *std.Io.Writer, term: *const ghostty_vt.Terminal) void {
    const palette = &term.colors.palette;
    writer.writeAll("\x1b]104\x1b\\") catch |err| {
        std.log.warn("failed to format palette reset err={s}", .{@errorName(err)});
        return;
    };
    var it = palette.mask.iterator(.{});
    while (it.next()) |i| {
        const c = palette.current[i];
        writer.print("\x1b]4;{d};rgb:{x:0>2}/{x:0>2}/{x:0>2}\x1b\\", .{ i, c.r, c.g, c.b }) catch |err| {
            std.log.warn("failed to format palette color err={s}", .{@errorName(err)});
            return;
        };
    }
}

/// The VT formatter does not emit the cursor shape (DECSCUSR).
fn writeCursorStyle(writer: *std.Io.Writer, term: *ghostty_vt.Terminal) !void {
    if (term.cursor.is_default) return writer.writeAll("\x1b[0 q");
    const blink = term.modes.get(.cursor_blinking);
    const style: u8 = switch (term.screens.active.cursor.cursor_style) {
        .block, .block_hollow => if (blink) 1 else 2,
        .underline => if (blink) 3 else 4,
        .bar => if (blink) 5 else 6,
    };
    try writer.print("\x1b[{d} q", .{style});
}

/// Replays the mouse event mode and mouse format the program is actually
/// getting, after the formatter's mode replay.
///
/// DECSET 9/1000/1002/1003 each set `flags.mouse_event` and 1005/1006/1015/1016
/// each set `flags.mouse_format`, the last one set winning, but every mode also
/// keeps its own bit in `term.modes`. The formatter replays those bits in
/// numeric order, so a program that turned on several modes of a group gets the
/// highest-numbered one after a reattach rather than the one it set last.
/// crossterm's EnableMouseCapture sends `?1015h` before `?1006h` and gets SGR;
/// replayed, it got urxvt, whose releases don't name the button, so a right
/// button's release reached the program as a left one.
///
/// Setting the effective mode again makes it the last one set. When the
/// effective setting is the default (no events, X10 format) while some of the
/// group's bits are on, resetting a bit that is already off brings the client
/// back to the default without touching the replayed bits.
///
/// Drop this once ghostty's formatter replays the effective mouse modes itself.
fn writeMouseModes(writer: *std.Io.Writer, term: *const ghostty_vt.Terminal) void {
    const event: ?ghostty_vt.Mode = switch (term.flags.mouse_event) {
        .none => null,
        .x10 => .mouse_event_x10,
        .normal => .mouse_event_normal,
        .button => .mouse_event_button,
        .any => .mouse_event_any,
    };
    writeEffectiveMode(writer, term, &.{
        .mouse_event_x10,
        .mouse_event_normal,
        .mouse_event_button,
        .mouse_event_any,
    }, event);

    const format: ?ghostty_vt.Mode = switch (term.flags.mouse_format) {
        .x10 => null,
        .utf8 => .mouse_format_utf8,
        .sgr => .mouse_format_sgr,
        .urxvt => .mouse_format_urxvt,
        .sgr_pixels => .mouse_format_sgr_pixels,
    };
    writeEffectiveMode(writer, term, &.{
        .mouse_format_utf8,
        .mouse_format_sgr,
        .mouse_format_urxvt,
        .mouse_format_sgr_pixels,
    }, format);
}

fn writeEffectiveMode(
    writer: *std.Io.Writer,
    term: *const ghostty_vt.Terminal,
    group: []const ghostty_vt.Mode,
    effective: ?ghostty_vt.Mode,
) void {
    var mode: ghostty_vt.Mode = undefined;
    var suffix: u8 = 'h';
    if (effective) |m| {
        mode = m;
    } else {
        var any_set = false;
        var unset: ?ghostty_vt.Mode = null;
        for (group) |m| {
            if (term.modes.get(m)) {
                any_set = true;
            } else if (unset == null) {
                unset = m;
            }
        }
        if (!any_set) return;
        mode = unset orelse return;
        suffix = 'l';
    }

    const tag = ghostty_vt.modes.ModeTag.fromMode(mode);
    writer.print("\x1b[?{d}{c}", .{ tag.value, suffix }) catch |err| {
        std.log.warn("failed to format mouse mode err={s}", .{@errorName(err)});
    };
}

pub fn serializeTerminalState(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal) ?[]const u8 {
    return serializeState(alloc, term, true);
}

pub const PlainText = struct { text: []const u8, truncated: bool };

/// The text of the active screen (`session.history`): the viewport, or the
/// scrollback and the screen. Soft-wrapped rows are one line, and trailing
/// spaces go, as the app's `readText` gives them. Text over `max` bytes
/// keeps its end, from the start of a line.
pub fn plainText(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal, scrollback: bool, max: usize) !PlainText {
    var out: std.Io.Writer.Allocating = .init(alloc);
    var fmt = ghostty_vt.formatter.TerminalFormatter.init(term, .plain);
    fmt.opts.unwrap = true;
    if (!scrollback) {
        const pages = &term.screens.active.pages;
        const tl = pages.pin(.{ .viewport = .{ .x = 0, .y = 0 } });
        const br = pages.pin(.{ .viewport = .{ .x = @intCast(pages.cols - 1), .y = @intCast(pages.rows - 1) } });
        if (tl != null and br != null) fmt.content = .{ .selection = ghostty_vt.Selection.init(tl.?, br.?, false) };
    }
    try fmt.format(&out.writer);
    const text = out.written();
    if (text.len <= max) return .{ .text = text, .truncated = false };
    var start = text.len - max;
    if (text[start - 1] != '\n') if (std.mem.indexOfScalarPos(u8, text, start, '\n')) |nl| {
        start = nl + 1;
    };
    // A UTF-8 continuation byte is never a start.
    while (start < text.len and text[start] & 0xC0 == 0x80) start += 1;
    return .{ .text = text[start..], .truncated = true };
}

/// The visible screen and the terminal's modes, with no scrollback. A client
/// that fell behind already has the scrollback up to the point where its
/// output was dropped; the rows that it missed are read by range. The screen
/// is cleared first, because the client's screen still shows the old rows.
pub fn serializeScreenState(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal) ?[]const u8 {
    return serializeState(alloc, term, false);
}

fn serializeState(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal, with_scrollback: bool) ?[]const u8 {
    var builder: std.Io.Writer.Allocating = .init(alloc);
    defer builder.deinit();

    // Synchronized output (DECSET 2026) is a transient rendering handshake
    // between a program and its current terminal client. Replaying it to a
    // newly attached client can leave that client deferring renders until its
    // local timeout fires, so temporarily exclude it from restored state and
    // restore the original mode before returning.
    const had_synchronized_output = term.modes.get(.synchronized_output);
    if (had_synchronized_output) {
        term.modes.set(.synchronized_output, false);
    }
    defer if (had_synchronized_output) term.modes.set(.synchronized_output, true);

    // If state contains color override, restore it.
    writeColorOverrides(&builder.writer, term);

    const pages = &term.screens.active.pages;
    const screen_top = pages.getTopLeft(.screen);
    const active_top = pages.getTopLeft(.active);
    const has_scrollback = !screen_top.eql(active_top);
    if (!with_scrollback) builder.writer.writeAll("\x1b[H\x1b[2J\x1b[0m") catch return null;

    // Two-phase serialization to preserve scrollback without corrupting
    // cursor positions. This matters for nested zmx sessions (zmx→SSH→zmx)
    // where the outer daemon's ghostty-vt accumulates inner session scrollback.
    //
    // Phase 1: Emit scrollback content (plain text with styles, no terminal extras).
    // These lines scroll past the visible area into the terminal's scrollback buffer.
    // Phase 2: Clear visible screen, then emit visible content with full extras.
    // The clear ensures visible content starts from a clean slate regardless of
    // how much scrollback preceded it. CUP cursor positioning is then correct.
    //
    // See: https://github.com/neurosnap/zmx/issues/31

    // Phase 1: scrollback only (if any exists)
    if (with_scrollback and has_scrollback) {
        if (active_top.up(1)) |sb_bottom_row| {
            var sb_bottom = sb_bottom_row;
            sb_bottom.x = @intCast(pages.cols - 1);

            var scroll_fmt = ghostty_vt.formatter.TerminalFormatter.init(term, .vt);
            scroll_fmt.content = .{
                .selection = ghostty_vt.Selection.init(
                    screen_top,
                    sb_bottom,
                    false,
                ),
            };
            scroll_fmt.extra = .none; // no modes, cursor, keyboard — just content
            // Join soft-wrapped rows into their logical line. The client
            // wraps the line at its own width and reflows it on every later
            // resize. A row-per-line replay would hard-wrap the scrollback at
            // the width this terminal was resized to for the snapshot, and a
            // client that attaches before its window is laid out reports a
            // placeholder size there, not the one it renders at.
            scroll_fmt.opts.unwrap = true;
            scroll_fmt.format(&builder.writer) catch |err| {
                std.log.warn("failed to format scrollback err={s}", .{@errorName(err)});
            };
        }

        // The formatter leaves its final history rows in the viewport. Move
        // every one into scrollback before clearing that viewport, including
        // when the entire history is shorter than the terminal height.
        for (0..pages.rows) |_| builder.writer.writeAll("\r\n") catch |err| {
            std.log.warn("failed to preserve scrollback err={s}", .{@errorName(err)});
            return null;
        };

        // Clear visible screen after scrollback. \x1b[2J clears only the visible
        // rows (not the scrollback buffer). \x1b[H homes the cursor. \x1b[0m resets
        // SGR style so phase 1 styles don't bleed into phase 2.
        builder.writer.writeAll("\x1b[2J\x1b[H\x1b[0m") catch {};
    }

    // Phase 2: visible screen with full extras (modes, cursor, keyboard, etc.)
    var vis_fmt = ghostty_vt.formatter.TerminalFormatter.init(term, .vt);
    // Logical lines here too. The client has the width this terminal was
    // resized to for the snapshot, so a joined line wraps at the same cells
    // and the cursor lands on the same row; a later resize then reflows it,
    // where a row-per-line replay would have cut it at the attach width for
    // good. A client that attaches in a warm-up window and only then moves
    // into its real pane gets a visible screen it can reshape.
    vis_fmt.opts.unwrap = true;

    // Restrict content to the active viewport only
    const active_tl = pages.pin(.{ .active = .{ .x = 0, .y = 0 } });
    const active_br = pages.pin(.{
        .active = .{
            .x = @intCast(pages.cols - 1),
            .y = @intCast(pages.rows - 1),
        },
    });

    if (active_tl != null and active_br != null) {
        vis_fmt.content = .{
            .selection = ghostty_vt.Selection.init(
                active_tl.?,
                active_br.?,
                false,
            ),
        };
    }
    // Fallback: if pins are somehow invalid, use null selection (all content)

    vis_fmt.extra = .{
        .palette = false,
        .modes = true,
        .scrolling_region = true,
        .tabstops = false, // tabstop restoration moves cursor after CUP, corrupting position
        .pwd = false, // emitted below without the sentinel the formatter includes
        .keyboard = true,
        .screen = .all,
    };

    vis_fmt.format(&builder.writer) catch |err| {
        std.log.warn("failed to format terminal state err={s}", .{@errorName(err)});
        return null;
    };

    writeMouseModes(&builder.writer, term);
    writePwd(&builder.writer, term);

    // The formatter has no title extra and never emits OSC 0/1/2, so the title
    // has to be replayed separately or an attaching client shows whatever its
    // terminal defaults to, usually the client process name. OSC 2 does not
    // move the cursor, so this is safe to append after the content.
    if (term.getTitle()) |title| {
        builder.writer.print("\x1b]2;{s}\x07", .{title}) catch |err| {
            std.log.warn("failed to format title err={s}", .{@errorName(err)});
        };
    }

    writeCursorStyle(&builder.writer, term) catch |err| {
        std.log.warn("failed to restore cursor style err={s}", .{@errorName(err)});
    };

    const output = builder.writer.buffered();
    if (output.len == 0) return null;

    return alloc.dupe(u8, output) catch |err| {
        std.log.warn("failed to allocate terminal state err={s}", .{@errorName(err)});
        return null;
    };
}

test "serializeTerminalState excludes synchronized output replay" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 80,
        .rows = 24,
    });
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b[?2004h"); // Bracketed paste
    stream.nextSlice("\x1b[?2026h"); // Synchronized output
    stream.nextSlice("hello");

    try testing.expect(term.modes.get(.bracketed_paste));
    try testing.expect(term.modes.get(.synchronized_output));

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    // The serialized output should contain bracketed paste (DECSET 2004)
    // but NOT synchronized output (DECSET 2026)
    try testing.expect(std.mem.indexOf(u8, output, "\x1b[?2004h") != null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b[?2026h") == null);
}

test "serializeTerminalState replays the title" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 80,
        .rows = 24,
    });
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b]2;my title\x07");
    stream.nextSlice("hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]2;my title\x07") != null);
}

test "serializeTerminalState resets each dynamic color that no program set" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer term.deinit(alloc);
    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b]11;rgb:20/a0/40\x1b\\hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]110\x1b\\") != null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]11;rgb:20/a0/40\x1b\\") != null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]111\x1b\\") == null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]112\x1b\\") != null);

    // The program resets its background: a snapshot of the screen, as a
    // client that fell behind gets it, says so.
    stream.nextSlice("\x1b]111\x1b\\");
    const after = serializeScreenState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(after);
    try testing.expect(std.mem.indexOf(u8, after, "\x1b]111\x1b\\") != null);
    try testing.expect(std.mem.indexOf(u8, after, "\x1b]11;") == null);
}

test "serializeTerminalState clears a dynamic color that a client kept after the program reset it" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer term.deinit(alloc);
    var stream = term.vtStream();
    defer stream.deinit();

    // The client saw the program set three colors, then missed their reset.
    var client = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer client.deinit(alloc);
    var client_stream = client.vtStream();
    defer client_stream.deinit();
    const set = "\x1b]10;rgb:01/02/03\x1b\\\x1b]11;rgb:20/a0/40\x1b\\\x1b]12;rgb:04/05/06\x1b\\";
    stream.nextSlice(set);
    client_stream.nextSlice(set);
    stream.nextSlice("\x1b]110\x1b\\\x1b]111\x1b\\\x1b]12;rgb:07/08/09\x1b\\");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);
    client_stream.nextSlice(output);

    try testing.expect(client.colors.foreground.override == null);
    try testing.expect(client.colors.background.override == null);
    try testing.expectEqual(term.colors.cursor.override, client.colors.cursor.override);
}

test "serializeTerminalState replays only the palette entries that a program changed" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer term.deinit(alloc);
    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b]4;1;rgb:12/34/56;200;rgb:ab/cd/ef\x1b\\hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]104\x1b\\") != null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]4;1;rgb:12/34/56\x1b\\") != null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]4;200;rgb:ab/cd/ef\x1b\\") != null);
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, output, "\x1b]4;"));
}

test "serializeTerminalState does not replay a palette entry that the program reset" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer term.deinit(alloc);
    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b]4;1;rgb:12/34/56;2;rgb:65/43/21\x1b\\");
    stream.nextSlice("\x1b]104;1\x1b\\");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]4;1;") == null);
    try testing.expect(std.mem.indexOf(u8, output, "\x1b]4;2;rgb:65/43/21\x1b\\") != null);

    // A reset of the whole palette leaves no entry to replay.
    stream.nextSlice("\x1b]104\x1b\\");
    const after = serializeScreenState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(after);
    try testing.expectEqual(@as(usize, 0), std.mem.count(u8, after, "\x1b]4;"));
    try testing.expect(std.mem.indexOf(u8, after, "\x1b]104\x1b\\") != null);
}

test "serializeTerminalState gives a client every changed palette entry, and clears its old ones" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer term.deinit(alloc);
    var stream = term.vtStream();
    defer stream.deinit();

    var i: usize = 0;
    while (i < 256) : (i += 1) {
        var buf: [64]u8 = undefined;
        const seq = try std.fmt.bufPrint(&buf, "\x1b]4;{d};rgb:{x:0>2}/{x:0>2}/ff\x1b\\", .{ i, i, 255 - i });
        stream.nextSlice(seq);
    }

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);
    // The size of the colors with all 256 entries changed.
    const end = std.mem.lastIndexOf(u8, output, "\x1b]4;255;") orelse return error.TestUnexpectedNull;
    try testing.expect(end < 6 * 1024);

    // A client with an entry of its own that the program does not have.
    var client = try ghostty_vt.Terminal.init(io, alloc, .{ .cols = 80, .rows = 24 });
    defer client.deinit(alloc);
    var client_stream = client.vtStream();
    defer client_stream.deinit();
    client_stream.nextSlice("\x1b]4;7;rgb:01/02/03\x1b\\");
    stream.nextSlice("\x1b]104;7\x1b\\");

    const again = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(again);
    client_stream.nextSlice(again);

    try testing.expectEqual(term.colors.palette.mask.count(), client.colors.palette.mask.count());
    try testing.expect(!client.colors.palette.mask.isSet(7));
    try testing.expectEqual(client.colors.palette.original[7], client.colors.palette.current[7]);
    i = 0;
    while (i < 256) : (i += 1) {
        try testing.expectEqual(term.colors.palette.current[i], client.colors.palette.current[i]);
    }
}

test "serializeTerminalState omits the title when none is set" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 80,
        .rows = 24,
    });
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]2;") == null);
}

test "serializeTerminalState replays the pwd without a NUL sentinel" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 80,
        .rows = 24,
    });
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("\x1b]7;file://myhost/private/tmp\x1b\\");
    stream.nextSlice("hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]7;file://myhost/private/tmp\x1b\\") != null);
    try testing.expectEqual(@as(?usize, null), std.mem.indexOfScalar(u8, output, 0));
}

test "serializeTerminalState omits the pwd when none is set" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 80,
        .rows = 24,
    });
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    stream.nextSlice("hello");

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    try testing.expect(std.mem.indexOf(u8, output, "\x1b]7;") == null);
}

/// The terminal's whole text, scrollback included.
/// Resizes a session's terminal with the prompt redraw off: the shell's
/// redraw goes to the pty, not to this terminal. Does nothing for a size of 0.
pub fn resizeSessionTerminal(gpa: std.mem.Allocator, term: *ghostty_vt.Terminal, cols: u16, rows: u16) !void {
    if (cols == 0 or rows == 0) return;
    const saved = term.flags.shell_redraws_prompt;
    term.flags.shell_redraws_prompt = .false;
    defer term.flags.shell_redraws_prompt = saved;
    try term.resize(gpa, .{ .cols = cols, .rows = rows });
}

fn testPlainText(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal) ![]const u8 {
    var builder: std.Io.Writer.Allocating = .init(alloc);
    defer builder.deinit();
    var term_formatter = ghostty_vt.formatter.TerminalFormatter.init(term, .plain);
    term_formatter.content = .{ .selection = null };
    term_formatter.extra = .none;
    try term_formatter.format(&builder.writer);
    return builder.toOwnedSlice();
}

fn testCreateTerminal(alloc: std.mem.Allocator, io: std.Io, cols: u16, rows: u16, vt_data: []const u8) !ghostty_vt.Terminal {
    var term = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = cols,
        .rows = rows,
        .max_scrollback_lines = 2_000,
    });
    if (vt_data.len > 0) {
        var stream = term.vtStream();
        defer stream.deinit();
        stream.nextSlice(vt_data);
    }
    return term;
}

fn expectScreensMatch(alloc: std.mem.Allocator, expected: *ghostty_vt.Terminal, actual: *ghostty_vt.Terminal) !void {
    const exp_str = try expected.plainString(alloc);
    defer alloc.free(exp_str);
    const act_str = try actual.plainString(alloc);
    defer alloc.free(act_str);
    try testing.expectEqualStrings(exp_str, act_str);
}

fn expectCursorAt(term: *ghostty_vt.Terminal, row: usize, col: usize) !void {
    const cursor = &term.screens.active.cursor;
    try testing.expectEqual(col, cursor.x);
    try testing.expectEqual(row, cursor.y);
}

fn serializeRoundtrip(alloc: std.mem.Allocator, io: std.Io, source: *ghostty_vt.Terminal) !ghostty_vt.Terminal {
    const serialized = serializeTerminalState(alloc, source) orelse
        return error.SerializationFailed;
    defer alloc.free(serialized);

    var dest = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = source.screens.active.pages.cols,
        .rows = source.screens.active.pages.rows,
        .max_scrollback_lines = 2_000,
    });
    var stream = dest.vtStream();
    defer stream.deinit();
    stream.nextSlice(serialized);
    return dest;
}

fn expectMarkerAtRow(alloc: std.mem.Allocator, term: *ghostty_vt.Terminal, marker: []const u8, expected_row: usize) !void {
    const plain = try term.plainString(alloc);
    defer alloc.free(plain);
    var row: usize = 0;
    var iter = std.mem.splitScalar(u8, plain, '\n');
    while (iter.next()) |line| {
        if (std.mem.indexOf(u8, line, marker) != null) {
            try testing.expectEqual(expected_row, row);
            return;
        }
        row += 1;
    }
    std.debug.print("marker '{s}' not found in terminal output\n", .{marker});
    return error.TestExpectedEqual;
}

test "serializeTerminalState roundtrip preserves cursor position" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[2J" ++ // clear
        "\x1b[10;20H" // cursor at row 10, col 20 (1-indexed)
    );
    defer term.deinit(alloc);

    try expectCursorAt(&term, 9, 19); // 0-indexed

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try expectCursorAt(&client, 9, 19);
}

test "serializeTerminalState roundtrip preserves CUP-positioned markers" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[2J" ++
        "\x1b[2;5HMARK_A" ++
        "\x1b[6;15HMARK_B" ++
        "\x1b[10;30HMARK_C" ++
        "\x1b[14;50HMARK_D" ++
        "\x1b[16;20H");
    defer term.deinit(alloc);

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try expectScreensMatch(alloc, &term, &client);
    try expectMarkerAtRow(alloc, &client, "MARK_A", 1);
    try expectMarkerAtRow(alloc, &client, "MARK_B", 5);
    try expectMarkerAtRow(alloc, &client, "MARK_C", 9);
    try expectMarkerAtRow(alloc, &client, "MARK_D", 13);
    try expectCursorAt(&client, 15, 19);
}

test "serializeTerminalState preserves all scrollback rows before clearing viewport" {
    const alloc = testing.allocator;
    const io = testing.io;
    for ([_]u16{ 1, 3, 24 }) |rows| {
        for ([_]usize{ 1, 2, 23, 24, 25, 80 }) |lines| {
            var term = try testCreateTerminal(alloc, io, 40, rows, "");
            defer term.deinit(alloc);
            {
                var stream = term.vtStream();
                defer stream.deinit();
                var buf: [32]u8 = undefined;
                for (0..lines) |index| {
                    stream.nextSlice(try std.fmt.bufPrint(&buf, "ROW_{d}\r\n", .{index}));
                }
                stream.nextSlice("\x1b[2J\x1b[Hvisible");
            }
            var restored = try serializeRoundtrip(alloc, io, &term);
            defer restored.deinit(alloc);
            const expected = try term.screens.active.dumpStringAlloc(alloc, .{ .screen = .{ .x = 0, .y = 0 } });
            defer alloc.free(expected);
            const actual = try restored.screens.active.dumpStringAlloc(alloc, .{ .screen = .{ .x = 0, .y = 0 } });
            defer alloc.free(actual);
            try testing.expectEqualStrings(expected, actual);
            try expectCursorAt(&restored, term.screens.active.cursor.y, term.screens.active.cursor.x);
        }
    }
}

test "serializeTerminalState allocation failure preserves synchronized output mode" {
    const alloc = testing.allocator;
    var term = try testCreateTerminal(alloc, testing.io, 40, 3, "one\r\ntwo\r\nthree\r\nfour\r\n");
    defer term.deinit(alloc);
    term.modes.set(.synchronized_output, true);
    var failing = testing.FailingAllocator.init(alloc, .{ .fail_index = 0 });
    try testing.expect(serializeTerminalState(failing.allocator(), &term) == null);
    try testing.expect(term.modes.get(.synchronized_output));
}

test "serializeTerminalState with scrollback preserves visible content" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "");
    defer term.deinit(alloc);

    var stream = term.vtStream();
    defer stream.deinit();

    // Generate 80 lines of scrollback (more than 24 visible rows)
    var buf: [32]u8 = undefined;
    for (0..80) |i| {
        const line = std.fmt.bufPrint(&buf, "SCROLL_{d}\r\n", .{i}) catch unreachable;
        stream.nextSlice(line);
    }

    // Clear screen and place markers at specific positions
    stream.nextSlice("\x1b[2J" ++
        "\x1b[2;5HMARK_A" ++
        "\x1b[6;15HMARK_B" ++
        "\x1b[10;30HMARK_C" ++
        "\x1b[16;20H");

    // Verify source terminal has scrollback
    const pages = &term.screens.active.pages;
    const has_scrollback = !pages.getTopLeft(.screen).eql(pages.getTopLeft(.active));
    try testing.expect(has_scrollback);

    // Roundtrip: serialize → feed into fresh terminal
    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    // Visible content must match (this is the core cursor corruption test)
    try expectScreensMatch(alloc, &term, &client);
    try expectMarkerAtRow(alloc, &client, "MARK_A", 1);
    try expectMarkerAtRow(alloc, &client, "MARK_B", 5);
    try expectMarkerAtRow(alloc, &client, "MARK_C", 9);
    try expectCursorAt(&client, 15, 19);
}

test "serializeTerminalState nested roundtrip preserves content" {
    // Simulates: inner zmx → serialized state → outer ghostty-vt → serialized again → client
    // This is the exact nested session scenario (zmx → SSH → zmx).
    const alloc = testing.allocator;
    const io = testing.io;

    // "Inner" terminal with scrollback + markers
    var inner = try testCreateTerminal(alloc, io, 80, 24, "");
    defer inner.deinit(alloc);

    {
        var inner_stream = inner.vtStream();
        defer inner_stream.deinit();
        var buf: [32]u8 = undefined;
        for (0..60) |i| {
            const line = std.fmt.bufPrint(&buf, "SCROLL_{d}\r\n", .{i}) catch unreachable;
            inner_stream.nextSlice(line);
        }
        inner_stream.nextSlice("\x1b[2J" ++
            "\x1b[3;10HINNER_A" ++
            "\x1b[12;25HINNER_B" ++
            "\x1b[20;5H");
    }

    // Record inner's ground truth
    const inner_cursor_x = inner.screens.active.cursor.x;
    const inner_cursor_y = inner.screens.active.cursor.y;

    // Serialize inner (simulates inner daemon re-attach to inner client)
    const inner_serialized = serializeTerminalState(alloc, &inner) orelse
        return error.SerializationFailed;
    defer alloc.free(inner_serialized);

    // "Outer" terminal processes inner's serialized output
    var outer = try testCreateTerminal(alloc, io, 80, 24, "");
    defer outer.deinit(alloc);

    {
        var outer_stream = outer.vtStream();
        defer outer_stream.deinit();
        outer_stream.nextSlice(inner_serialized);
    }

    // Serialize outer (simulates outer daemon re-attach after detach)
    var client = try serializeRoundtrip(alloc, io, &outer);
    defer client.deinit(alloc);

    // Client must see the same content as inner's visible screen
    try expectScreensMatch(alloc, &inner, &client);
    try expectCursorAt(&client, inner_cursor_y, inner_cursor_x);
    try expectMarkerAtRow(alloc, &client, "INNER_A", 2);
    try expectMarkerAtRow(alloc, &client, "INNER_B", 11);
}

test "serializeTerminalState alternate screen not leaked" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[?1049h" ++ // enter alt screen
        "\x1b[2J\x1b[3;10HALT_MARK" ++ // write on alt screen
        "\x1b[?1049l" ++ // exit alt screen
        "\x1b[2J\x1b[2;5HMAIN_MARK\x1b[8;20H" // write on main screen
    );
    defer term.deinit(alloc);

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try expectScreensMatch(alloc, &term, &client);

    const plain = try client.plainString(alloc);
    defer alloc.free(plain);
    try testing.expect(std.mem.indexOf(u8, plain, "ALT_MARK") == null);
    try testing.expect(std.mem.indexOf(u8, plain, "MAIN_MARK") != null);
}

test "serializeTerminalState size mismatch roundtrip" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 30, "\x1b[2J" ++
        "\x1b[3;10HSIZE_A" ++
        "\x1b[12;20HSIZE_B" ++
        "\x1b[20;40HSIZE_C" ++
        "\x1b[15;15H");
    defer term.deinit(alloc);

    // Resize to 24 rows (simulates outer terminal being smaller)
    try term.resize(alloc, ghostty_vt.Terminal.Resize{ .cols = 80, .rows = 24 });

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try expectScreensMatch(alloc, &term, &client);
    try expectCursorAt(&client, term.screens.active.cursor.y, term.screens.active.cursor.x);
}

test "serializeTerminalState scrollback + size mismatch nested roundtrip" {
    const alloc = testing.allocator;
    const io = testing.io;

    var inner = try testCreateTerminal(alloc, io, 80, 30, "");
    defer inner.deinit(alloc);

    {
        var inner_stream = inner.vtStream();
        defer inner_stream.deinit();
        var buf: [32]u8 = undefined;
        for (0..80) |i| {
            const line = std.fmt.bufPrint(&buf, "LINE_{d}\r\n", .{i}) catch unreachable;
            inner_stream.nextSlice(line);
        }
        inner_stream.nextSlice("\x1b[2J" ++
            "\x1b[3;10HSTRESS_A" ++
            "\x1b[12;25HSTRESS_B" ++
            "\x1b[16;20H");
    }

    // Resize inner to 24 rows (outer terminal is smaller)
    try inner.resize(alloc, ghostty_vt.Terminal.Resize{ .cols = 80, .rows = 24 });

    const inner_cursor_x = inner.screens.active.cursor.x;
    const inner_cursor_y = inner.screens.active.cursor.y;

    // Inner serialize → outer processes → outer serialize → client
    const inner_ser = serializeTerminalState(alloc, &inner) orelse
        return error.SerializationFailed;
    defer alloc.free(inner_ser);

    var outer = try testCreateTerminal(alloc, io, 80, 24, "");
    defer outer.deinit(alloc);
    {
        var outer_stream = outer.vtStream();
        defer outer_stream.deinit();
        outer_stream.nextSlice(inner_ser);
    }

    var client = try serializeRoundtrip(alloc, io, &outer);
    defer client.deinit(alloc);

    try expectScreensMatch(alloc, &inner, &client);
    try expectCursorAt(&client, inner_cursor_y, inner_cursor_x);
}

test "isUserInput: printable characters" {
    // Regular text should be detected as user input
    try testing.expect(isUserInput("hello"));
    try testing.expect(isUserInput("Hello World!"));
    try testing.expect(isUserInput("12345"));
    try testing.expect(isUserInput("!@#$%^&*()"));
}

test "isUserInput: whitespace characters" {
    // Space character is printable
    try testing.expect(isUserInput(" "));
    try testing.expect(isUserInput("   "));
}

test "isUserInput: line feed (LF)" {
    // LF triggers .execute action
    try testing.expect(isUserInput("\n"));
    try testing.expect(isUserInput("test\n"));
}

test "isUserInput: carriage return (CR)" {
    // CR triggers .execute action
    try testing.expect(isUserInput("\r"));
    try testing.expect(isUserInput("test\r"));
}

test "isUserInput: tab" {
    // Tab triggers .execute action
    try testing.expect(isUserInput("\t"));
    try testing.expect(isUserInput("col1\tcol2"));
}

test "isUserInput: backspace" {
    // Backspace triggers .execute action
    try testing.expect(isUserInput("\x08"));
    try testing.expect(isUserInput("test\x08"));
}

test "isUserInput: arrow keys (CSI ~)" {
    // Arrow keys use CSI with ~ - these have params
    try testing.expect(isUserInput("\x1b[3~")); // delete
    try testing.expect(isUserInput("\x1b[5~")); // page up
    try testing.expect(isUserInput("\x1b[6~")); // page down
}

test "isUserInput: modified arrow keys with CSI u" {
    // Modified arrow keys with CSI ... u
    try testing.expect(isUserInput("\x1bOA")); // up with modifier
    try testing.expect(isUserInput("\x1bOB")); // down with modifier
    try testing.expect(isUserInput("\x1bOC")); // right with modifier
    try testing.expect(isUserInput("\x1bOD")); // left with modifier
}

test "isUserInput: up arrow legacy" {
    // Legacy up arrow: CSI A (with params for kitty-style)
    try testing.expect(isUserInput("\x1b[1;1A")); // kitty-style legacy
}

test "isUserInput: up arrow kitty" {
    // Kitty keyboard up arrow: CSI 1;1;1A (no colon format supported by parser)
    try testing.expect(isUserInput("\x1b[1;1;1A")); // kitty up arrow
}

test "isUserInput: arrow keys with modifier params CSI A-D" {
    // Modified arrow keys like Ctrl+Up: CSI 1;5A
    try testing.expect(isUserInput("\x1b[1;5A")); // Ctrl+Up
    try testing.expect(isUserInput("\x1b[1;5B")); // Ctrl+Down
    try testing.expect(isUserInput("\x1b[1;5C")); // Ctrl+Right
    try testing.expect(isUserInput("\x1b[1;5D")); // Ctrl+Left
    try testing.expect(isUserInput("\x1b[1;3A")); // Alt+Up
    try testing.expect(isUserInput("\x1b[1;3B")); // Alt+Down
}

test "isUserInput: function keys with modifiers CSI 27 ; ~" {
    // Legacy modified keys: CSI 27 ; ... ~
    try testing.expect(isUserInput("\x1b[15;2~")); // F4 with modifier
    try testing.expect(isUserInput("\x1b[17;2~")); // F5 with modifier
    try testing.expect(isUserInput("\x1b[18;2~")); // F6 with modifier
}

test "isUserInput: enter key" {
    // Enter is LF (0x0A)
    try testing.expect(isUserInput("\x0A"));
}

test "isUserInput: mixed content" {
    // Mix of printable and control sequences
    try testing.expect(isUserInput("hello\nworld"));
    try testing.expect(isUserInput("\x1b[3~\x1b[6~")); // multiple CSI ~ sequences
    try testing.expect(isUserInput("abc\x1b[3~def")); // text with CSI ~
}

test "isUserInput: non-user input (escape sequences only)" {
    // Cursor movement without user input
    try testing.expect(!isUserInput("\x1b[2;1H")); // CSI H cursor home
    // SGR color set (no printing)
    try testing.expect(!isUserInput("\x1b[0m"));
    // Cursor position report query
    try testing.expect(!isUserInput("\x1b[6n"));
}

test "isUserInput: empty string" {
    try testing.expect(!isUserInput(""));
}

test "isUserInput: only whitespace controls" {
    // Multiple control chars should return true
    try testing.expect(isUserInput("\n\r\t"));
}

test "isUserInput: kitty keyboard sequences" {
    // Kitty keyboard protocol uses CSI u
    try testing.expect(isUserInput("\x1b[11;2u")); // F1 with modifier
    try testing.expect(isUserInput("\x1b[12;2u")); // F2 with modifier
    try testing.expect(isUserInput("\x1b[102;1:1u")); // literal "f" press
    try testing.expect(isUserInput("\x1b[57444;1:1u")); // Kitty functional key press
    try testing.expect(!isUserInput("\x1b[102;1:3u")); // literal "f" release only
    try testing.expect(isUserInput("\x1b[102;1:1u\x1b[67;65;31M")); // key press with mouse noise
}

test "isUserInput: mouse events (CSI M) excluded" {
    // Basic mouse tracking (SGR disabled): CSI M Cb Cx Cy
    // Mouse events should NOT trigger leader switch
    try testing.expect(!isUserInput("\x1b[M@ 0 0")); // button 0, pos 0,0
    try testing.expect(!isUserInput("\x1b[M@ 1 1")); // button 1, pos 1,1
}

test "isUserInput: mouse events SGR mode CSI < excluded" {
    // SGR extended mouse tracking: CSI < Cb;Cx;Y M
    // Mouse events should NOT trigger leader switch
    try testing.expect(!isUserInput("\x1b[<0;1;1M")); // button release
    try testing.expect(!isUserInput("\x1b[<64;1;1M")); // button press
}

test "isUserInput: focus events excluded" {
    // Focus in/out are automatic terminal events, not user typing
    try testing.expect(!isUserInput("\x1b[I")); // focus in
    try testing.expect(!isUserInput("\x1b[O")); // focus out
}

test "isUserInput: terminal query replies excluded" {
    // Replies every attached terminal sends to queries the app broadcasts.
    try testing.expect(!isUserInput("\x1b[?5u")); // kitty keyboard flags
    try testing.expect(!isUserInput("\x1b[?0u"));
    try testing.expect(!isUserInput("\x1b[?62;22;52c")); // DA1
    try testing.expect(!isUserInput("\x1b[>1;10;0c")); // DA2
    try testing.expect(!isUserInput("\x1b[?2026;2$y")); // DECRPM
    try testing.expect(!isUserInput("\x1b[?997;1n")); // color scheme
    try testing.expect(!isUserInput("\x1b[12;40R")); // cursor position
    try testing.expect(!isUserInput("\x1b[6;32;14t")); // cell size
    // XTVERSION + kitty flags + DA1 in one read, as a passive Ghostty
    // client sent it in the wild (it made that viewer the leader).
    try testing.expect(!isUserInput("\x1bP>|ghostty 1.3.2-main+64f5cc175\x1b\\\x1b[?5u\x1b[?62;22;52c"));
}

test "isUserInput: key after a reply in the same read still counts" {
    try testing.expect(isUserInput("\x1b[?5ux"));
    try testing.expect(isUserInput("\x1b[?62;22c\x1b[99;5u")); // reply then kitty ctrl+c
    try testing.expect(isUserInput("\x1b[?5u\x1b[3~")); // reply then delete
}

test "isUserInput: bracketed paste included" {
    // Bracketed paste start/end are user-initiated paste operations
    try testing.expect(isUserInput("\x1b[200~")); // paste start
    try testing.expect(isUserInput("\x1b[201~")); // paste end
    // Content between start/end is also user input
    try testing.expect(isUserInput("\x1b[200~hello\x1b[201~"));
}

test "isUserInput: kitty keyboard status reply is a terminal response" {
    // CSI ? flags u answers the program's CSI ? u query; no key was pressed
    try testing.expect(!isUserInput("\x1b[?1u"));
    try testing.expect(!isUserInput("\x1b[?0u"));
    try testing.expect(!isUserInput("\x1b[?31u"));
    // a real key coalesced with the reply still counts
    try testing.expect(isUserInput("\x1b[?1ua"));
    try testing.expect(isUserInput("\x1b[?1u\r"));
    try testing.expect(isUserInput("\x1b[?1u\x1b[97;1u"));
    try testing.expect(!isUserInput("\x1b[?1u\x1b[97;1:3u"));
}

test "serializeTerminalState replays the mouse format set last" {
    const alloc = testing.allocator;
    const io = testing.io;

    // crossterm's EnableMouseCapture: urxvt before SGR, so SGR is in effect.
    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[?1000h\x1b[?1002h\x1b[?1003h\x1b[?1015h\x1b[?1006h");
    defer term.deinit(alloc);
    try testing.expect(term.flags.mouse_format == .sgr);
    try testing.expect(term.flags.mouse_event == .any);

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try testing.expect(client.flags.mouse_format == .sgr);
    try testing.expect(client.flags.mouse_event == .any);
    try testing.expect(client.modes.get(.mouse_format_urxvt));
}

test "serializeTerminalState replays the mouse event mode set last" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[?1003h\x1b[?1000h");
    defer term.deinit(alloc);
    try testing.expect(term.flags.mouse_event == .normal);

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try testing.expect(client.flags.mouse_event == .normal);
    try testing.expect(client.modes.get(.mouse_event_any));
}

test "serializeTerminalState replays default mouse modes left on by a later reset" {
    const alloc = testing.allocator;
    const io = testing.io;

    // Resetting any mode of a group returns it to its default, even with
    // another mode of the group still on.
    var term = try testCreateTerminal(alloc, io, 80, 24, "\x1b[?1006h\x1b[?1015h\x1b[?1015l" ++
        "\x1b[?1000h\x1b[?1002h\x1b[?1002l");
    defer term.deinit(alloc);
    try testing.expect(term.flags.mouse_format == .x10);
    try testing.expect(term.flags.mouse_event == .none);

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    try testing.expect(client.flags.mouse_format == .x10);
    try testing.expect(client.flags.mouse_event == .none);
    try testing.expect(client.modes.get(.mouse_format_sgr));
    try testing.expect(client.modes.get(.mouse_event_normal));
}

test "serializeTerminalState adds no mouse modes when mouse reporting is off" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 80, 24, "hello");
    defer term.deinit(alloc);

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    for ([_][]const u8{ "\x1b[?9", "\x1b[?100", "\x1b[?101" }) |prefix| {
        try testing.expect(std.mem.indexOf(u8, output, prefix) == null);
    }
}

test "serializeTerminalState keeps a soft-wrapped scrollback line whole" {
    const alloc = testing.allocator;
    const io = testing.io;

    // Ten columns: the 25-character line wraps over three rows. Two rows of
    // screen and two newlines push all three into scrollback.
    var term = try testCreateTerminal(alloc, io, 10, 2, "abcdefghijklmnopqrstuvwxy\r\n\r\nprompt");
    defer term.deinit(alloc);

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    // The line reaches the client as one, not as three rows that the
    // client's own grid can never join again.
    try testing.expect(std.mem.indexOf(u8, output, "abcdefghijklmnopqrstuvwxy") != null);
    try testing.expect(std.mem.indexOf(u8, output, "abcdefghij\r\n") == null);
}

test "serializeTerminalState keeps the scrollback rows that are on screen before the clear" {
    const alloc = testing.allocator;
    const io = testing.io;

    // Eleven lines on two rows: SCROLL_0..SCROLL_8 are scrollback, SCROLL_9
    // and the prompt are the screen.
    var term = try testCreateTerminal(alloc, io, 10, 2, "");
    defer term.deinit(alloc);
    {
        var stream = term.vtStream();
        defer stream.deinit();
        var buf: [16]u8 = undefined;
        for (0..10) |i| {
            const line = std.fmt.bufPrint(&buf, "SCROLL_{d}\r\n", .{i}) catch unreachable;
            stream.nextSlice(line);
        }
        stream.nextSlice("prompt");
    }

    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);

    // The last two scrollback rows were still on the client's screen when
    // the snapshot cleared it. They must end up in its scrollback, not
    // erased.
    const history = try testPlainText(alloc, &client);
    defer alloc.free(history);
    try testing.expect(std.mem.indexOf(u8, history, "SCROLL_7\nSCROLL_8\n") != null);
    try expectScreensMatch(alloc, &term, &client);
    try expectCursorAt(&client, 1, 6);
}

test "serializeTerminalState lets a wider client lay a wrapped line out on one row" {
    const alloc = testing.allocator;
    const io = testing.io;

    var term = try testCreateTerminal(alloc, io, 10, 2, "abcdefghijklmnopqrstuvwxy\r\n\r\nprompt");
    defer term.deinit(alloc);

    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);

    // The client reflows the logical line at its own width, and the row it
    // lands on was scrolled out before the clear.
    var wide = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 40,
        .rows = 2,
        .max_scrollback_lines = 2_000,
    });
    defer wide.deinit(alloc);
    var stream = wide.vtStream();
    defer stream.deinit();
    stream.nextSlice(output);
    const history = try testPlainText(alloc, &wide);
    defer alloc.free(history);
    try testing.expect(std.mem.indexOf(u8, history, "abcdefghijklmnopqrstuvwxy\n") != null);
}

test "serializeTerminalState keeps a soft-wrapped line on the visible screen whole" {
    const alloc = testing.allocator;
    const io = testing.io;

    // Four rows, no scrollback: the wrapped line and the prompt are the
    // visible screen.
    var term = try testCreateTerminal(alloc, io, 10, 4, "abcdefghijklmnopqrstuvwxy\r\nprompt");
    defer term.deinit(alloc);

    // At the same size the screen and the cursor come back as they were.
    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);
    try expectScreensMatch(alloc, &term, &client);
    try expectCursorAt(&client, 3, 6);

    // A wider client lays the line out on one row: it arrived as one.
    const output = serializeTerminalState(alloc, &term) orelse return error.TestUnexpectedNull;
    defer alloc.free(output);
    try testing.expect(std.mem.indexOf(u8, output, "abcdefghijklmnopqrstuvwxy") != null);
    var wide = try ghostty_vt.Terminal.init(io, alloc, .{
        .cols = 40,
        .rows = 4,
        .max_scrollback_lines = 2_000,
    });
    defer wide.deinit(alloc);
    var stream = wide.vtStream();
    defer stream.deinit();
    stream.nextSlice(output);
    const screen = try wide.plainString(alloc);
    defer alloc.free(screen);
    try testing.expect(std.mem.indexOf(u8, screen, "abcdefghijklmnopqrstuvwxy\n") != null);
}

test "plainText: the viewport alone, or the scrollback too" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var term = try testCreateTerminal(testing.allocator, testing.io, 10, 3, "one\r\ntwo\r\nthree\r\nfour   \r\n$ ");
    defer term.deinit(testing.allocator);
    const screen = try plainText(a, &term, false, 1024);
    try testing.expectEqualStrings("three\nfour\n$", screen.text);
    try testing.expect(!screen.truncated);
    const all = try plainText(a, &term, true, 1024);
    try testing.expectEqualStrings("one\ntwo\nthree\nfour\n$", all.text);
}

test "plainText: a soft-wrapped row is one line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var term = try testCreateTerminal(testing.allocator, testing.io, 5, 3, "abcdefgh");
    defer term.deinit(testing.allocator);
    try testing.expectEqualStrings("abcdefgh", (try plainText(arena.allocator(), &term, false, 1024)).text);
}

test "plainText: text over the limit keeps its end from a line start" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var term = try testCreateTerminal(testing.allocator, testing.io, 10, 5, "line1\r\nline2\r\nline3\r\nline4");
    defer term.deinit(testing.allocator);
    const cut = try plainText(arena.allocator(), &term, true, 13);
    try testing.expect(cut.truncated);
    try testing.expectEqualStrings("line3\nline4", cut.text);
    // A cut at a line start keeps that line.
    const exact = try plainText(arena.allocator(), &term, true, 11);
    try testing.expectEqualStrings("line3\nline4", exact.text);
}

// Issue 1325: zsh runs `clear` after a prompt whose command line wraps. macOS
// `clear` sends CSI 3J CSI H CSI 2J. A ghostty-vt without b3210e27a moved the
// cleared screen into the scrollback at the ED 2, and a narrower and then
// wider resize pulled the old command line back to the top of the screen.
// The bytes are those of zsh with Macterm's shell integration. The prompt is
// long, so that the command line wraps.
const clear_prompt = "\x1b[0m\x1b[27m\x1b[24m\x1b[J\x1b]133;A;cl=line\x07user@host ~/a/working/directory/with/a/long/name/for/this/test % \x1b]133;B\x07";
const clear_stream = "\x1b[?2004hLast login: Mon Dec 29 12:00:00 on ttys001\r\n" ++
    "\r" ++ clear_prompt ++
    "clear; for i in 1 2 3 4 5 6; do echo printed line $i; done" ++
    "\x1b[?2004l\r\r\n\x1b]133;C\x07\x1b[3J\x1b[H\x1b[2J" ++
    "printed line 1\r\nprinted line 2\r\nprinted line 3\r\nprinted line 4\r\nprinted line 5\r\nprinted line 6\r\n" ++
    "\x1b[1m\x1b[7m%\x1b[27m\x1b[1m\x1b[0m" ++ "                                                                                                   " ++ "\r \r\x1b]133;D;0\x07" ++
    "\r" ++ clear_prompt ++ "\x1b[K\x1b[?2004h";

/// Feeds `clear_stream` at 100x30, then resizes to each size as the session
/// does (`resizeSessionTerminal`), and lets zsh redraw its prompt after each
/// resize. Checks that no line of the cleared screen is in the terminal, that
/// the screen starts with the output, and that a snapshot draws the same
/// screen in a new terminal.
fn expectClearSurvivesResizes(sizes: []const ghostty_vt.Terminal.Resize) !void {
    const alloc = testing.allocator;
    const io = testing.io;
    var term = try testCreateTerminal(alloc, io, 100, 30, clear_stream);
    defer term.deinit(alloc);
    for (sizes) |size| {
        try resizeSessionTerminal(alloc, &term, size.cols, size.rows);
        var stream = term.vtStream();
        defer stream.deinit();
        stream.nextSlice("\r\r" ++ clear_prompt);
    }
    const history = try testPlainText(alloc, &term);
    defer alloc.free(history);
    try testing.expect(std.mem.indexOf(u8, history, "Last login") == null);
    try testing.expect(std.mem.indexOf(u8, history, "clear;") == null);
    try testing.expect(std.mem.indexOf(u8, history, "line $i") == null);
    try testing.expect(std.mem.startsWith(u8, history, "printed line 1\n"));
    var client = try serializeRoundtrip(alloc, io, &term);
    defer client.deinit(alloc);
    try expectScreensMatch(alloc, &term, &client);
    try testing.expectEqual(term.screens.active.cursor.y, client.screens.active.cursor.y);
}

test "a cleared command line does not come back after a narrower and then wider resize" {
    try expectClearSurvivesResizes(&.{ .{ .cols = 80, .rows = 30 }, .{ .cols = 100, .rows = 30 } });
    try expectClearSurvivesResizes(&.{ .{ .cols = 60, .rows = 30 }, .{ .cols = 100, .rows = 30 } });
}

test "a cleared command line does not come back in a taller pane" {
    try expectClearSurvivesResizes(&.{.{ .cols = 100, .rows = 40 }});
}

test "a cleared command line does not come back after a narrower and then wider and taller resize" {
    try expectClearSurvivesResizes(&.{ .{ .cols = 80, .rows = 30 }, .{ .cols = 120, .rows = 40 } });
}

// A guard for the change of the tag: a taller pane, and a wider and taller
// pane, keep a full screen's history and get no blank rows. Both tags pass.
test "a full screen keeps its history and gets no blank rows in a taller pane and in a wider and taller pane" {
    const alloc = testing.allocator;
    const io = testing.io;
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(alloc);
    for (1..61) |i| try output.print(alloc, "full row {d}\r\n", .{i});
    try output.appendSlice(alloc, "\r" ++ clear_prompt);
    for ([_]ghostty_vt.Terminal.Resize{ .{ .cols = 100, .rows = 40 }, .{ .cols = 120, .rows = 40 } }) |size| {
        var term = try testCreateTerminal(alloc, io, 100, 30, output.items);
        defer term.deinit(alloc);
        try resizeSessionTerminal(alloc, &term, size.cols, size.rows);
        const history = try testPlainText(alloc, &term);
        defer alloc.free(history);
        try testing.expect(std.mem.startsWith(u8, history, "full row 1\nfull row 2\n"));
        // The prompt stays on the last row: a taller pane pulls rows from the
        // scrollback, and adds no blank rows under the prompt.
        try testing.expectEqual(@as(usize, size.rows - 1), term.screens.active.cursor.y);
        try expectMarkerAtRow(alloc, &term, "full row 60", size.rows - 2);
        var client = try serializeRoundtrip(alloc, io, &term);
        defer client.deinit(alloc);
        try expectScreensMatch(alloc, &term, &client);
    }
}
