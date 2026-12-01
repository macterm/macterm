//! The pane that a pane verb names, read from the server's model (design
//! 010), with v1's rules and texts (`ControlHandler.resolvePane`):
//!
//! - `--session` with no `--project`: the pane of that session, in the active
//!   project first, then in every project.
//! - `--project` (else the active project), then `--pane` as a UUID or an
//!   index in the tab, else `--tab` (else the active tab) and its focused
//!   pane.
//!
//! A tab title is the title that the app shows in the sidebar (v1's
//! `sidebarTitle`): the name that the user gave the tab, else the title that
//! its program set. The server has only the first (`custom_title`), so the
//! CLI asks the app for the titles (`project.view`). With no app, only the
//! name that the user gave matches.

const std = @import("std");
const model = @import("../model/model.zig");
const tree = @import("../model/tree.zig");
const m = @import("../protocol/messages.zig");

const Allocator = std.mem.Allocator;
const ModelData = model.ModelData;
const Project = model.Project;
const Tab = model.Tab;
const Pane = model.Pane;

/// The selectors of a pane verb. Null or empty is not given.
pub const Selectors = struct {
    project: ?[]const u8 = null,
    tab: ?[]const u8 = null,
    pane: ?[]const u8 = null,
    session: ?[]const u8 = null,
    /// The titles of the tabs of the project of the pane, as the app shows
    /// them (`projectOf`). Empty: the app gave none.
    tab_titles: []const m.TabView = &.{},
};

/// The project that `resolve` looks in, or null when it finds none (its
/// error is then `resolve`'s).
pub fn projectOf(a: Allocator, data: *const ModelData, s: Selectors) Allocator.Error!?*const Project {
    return switch (try pickProject(a, data, s)) {
        .session => |f| f.project,
        .project => |p| p,
        .failed => null,
    };
}

/// `--tab` can name a tab by a title that only the app has: it is not a
/// UUID.
pub fn needsTabTitles(s: Selectors) bool {
    const text = given(s.tab) orelse return false;
    return !isUuid(text);
}

const ProjectChoice = union(enum) {
    /// `--session` with no `--project`: the pane of that session.
    session: Found,
    project: *const Project,
    failed: Failure,
};

/// v1 first finds the project that holds the session, then checks the
/// pane selectors.
fn pickProject(a: Allocator, data: *const ModelData, s: Selectors) Allocator.Error!ProjectChoice {
    if (given(s.project) == null) if (given(s.session)) |name| {
        const f = (try findSession(a, data, name)) orelse
            return .{ .failed = .{ .message = try std.fmt.allocPrint(a, "no pane runs session \"{s}\"", .{name}), .action = "run `macterm session list` for live sessions" } };
        return .{ .session = f };
    };
    return switch (try resolveProject(a, data, s.project)) {
        .found => |p| .{ .project = p },
        .failed => |f| .{ .failed = f },
    };
}

/// A pane and where it is. The pointers are into the model.
pub const Found = struct {
    project: *const Project,
    tab: *const Tab,
    /// 1-based.
    tab_index: usize,
    pane: *const Pane,
    /// 1-based, in tree order.
    pane_index: usize,
};

/// v1's error text and its hint.
pub const Failure = struct { message: []const u8, action: ?[]const u8 = null };

pub const Resolved = union(enum) { found: Found, failed: Failure };

pub fn resolve(a: Allocator, data: *const ModelData, s: Selectors) Allocator.Error!Resolved {
    const session = given(s.session);
    const pane = given(s.pane);
    const conflict = "pass either --session or --pane, not both";
    const project = switch (try pickProject(a, data, s)) {
        .session => |f| {
            if (pane != null) return fail(conflict, null);
            return .{ .found = f };
        },
        .project => |p| p,
        .failed => |f| return .{ .failed = f },
    };
    if (session != null and pane != null) return fail(conflict, null);
    if (session) |name| {
        for (project.tabs, 1..) |*t, ti| if (try paneOfSession(a, t, name)) |hit|
            return .{ .found = .{ .project = project, .tab = t, .tab_index = ti, .pane = hit.pane, .pane_index = hit.index } };
        return fail(try std.fmt.allocPrint(a, "no pane in this project runs session \"{s}\"", .{name}), "run `macterm pane list` for live panes");
    }
    if (pane) |selector| {
        if (isUuid(selector)) {
            for (project.tabs, 1..) |*t, ti| {
                const panes = try panesOf(a, t);
                for (panes, 1..) |p, pi| if (std.ascii.eqlIgnoreCase(p.id.text, selector))
                    return .{ .found = .{ .project = project, .tab = t, .tab_index = ti, .pane = p, .pane_index = pi } };
            }
            return fail(try std.fmt.allocPrint(a, "no pane with id {s}", .{selector}), null);
        }
        const tab = switch (try resolveTab(a, project, s.tab, s.tab_titles)) {
            .found => |t| t,
            .failed => |f| return .{ .failed = f },
        };
        const panes = try panesOf(a, tab.tab);
        const index = parseIndex(selector, "pane") orelse 0;
        if (index == 0 or index > panes.len)
            return fail(try std.fmt.allocPrint(a, "no pane {s} in that tab", .{selector}), "run `macterm pane list` for indexes");
        return .{ .found = .{ .project = project, .tab = tab.tab, .tab_index = tab.index, .pane = panes[index - 1], .pane_index = index } };
    }
    const tab = switch (try resolveTab(a, project, s.tab, s.tab_titles)) {
        .found => |t| t,
        .failed => |f| return .{ .failed = f },
    };
    const focused = tab.tab.focused orelse return fail("the tab has no focused pane", null);
    const panes = try panesOf(a, tab.tab);
    for (panes, 1..) |p, pi| if (p.id.eql(focused))
        return .{ .found = .{ .project = project, .tab = tab.tab, .tab_index = tab.index, .pane = p, .pane_index = pi } };
    return fail("the tab has no focused pane", null);
}

/// The pane of session `name`: in the active project first, then in each
/// project in the order of the model, the hidden ones too.
pub fn findSession(a: Allocator, data: *const ModelData, name: []const u8) Allocator.Error!?Found {
    if (data.selection.active_project) |id| if (findProject(data, id)) |p| {
        if (try findSessionIn(a, p, name)) |f| return f;
    };
    for (data.projects) |*p| if (try findSessionIn(a, p, name)) |f| return f;
    return null;
}

fn findSessionIn(a: Allocator, project: *const Project, name: []const u8) Allocator.Error!?Found {
    for (project.tabs, 1..) |*t, ti| if (try paneOfSession(a, t, name)) |hit|
        return .{ .project = project, .tab = t, .tab_index = ti, .pane = hit.pane, .pane_index = hit.index };
    return null;
}

fn paneOfSession(a: Allocator, tab: *const Tab, name: []const u8) Allocator.Error!?struct { pane: *const Pane, index: usize } {
    const panes = try panesOf(a, tab);
    for (panes, 1..) |p, pi| if (std.mem.eql(u8, p.session, name)) return .{ .pane = p, .index = pi };
    return null;
}

fn panesOf(a: Allocator, tab: *const Tab) Allocator.Error![]const *const Pane {
    var list: std.ArrayList(*const Pane) = .empty;
    try tree.collectPanes(a, &tab.root, &list);
    return list.items;
}

/// Whether the pane shows in its window now: its tab is the project's
/// active tab, and it is the tab's focused pane.
pub fn isFocused(f: Found) bool {
    const active = f.project.active_tab orelse return false;
    const focused = f.tab.focused orelse return false;
    return active.eql(f.tab.id) and focused.eql(f.pane.id);
}

pub const ProjectPick = union(enum) { found: *const Project, failed: Failure };

/// An alias (or the name of the pinned or the scratch tabs), a UUID, an
/// index in tree order (`project:N`), a name of the tree, or a path of names
/// from the top level (`Work>api` or `Work > api`, each name trimmed). A
/// name has no `>` (`Model.nameAllowed`), so the split is never ambiguous; a
/// name with a slash is one name.
pub fn resolveProject(a: Allocator, data: *const ModelData, selector: ?[]const u8) Allocator.Error!ProjectPick {
    const text = given(selector) orelse {
        const id = data.selection.active_project orelse return .{ .failed = noActive() };
        return .{ .found = findProject(data, id) orelse return .{ .failed = noActive() } };
    };
    const folded = try std.ascii.allocLowerString(a, std.mem.trim(u8, text, " \t\r\n"));
    const alias = if (std.mem.eql(u8, folded, "scratch tabs")) "scratch" else folded;
    for (data.projects) |*p| if (p.alias) |x| if (std.mem.eql(u8, x, alias)) return .{ .found = p };
    if (isUuid(text)) for (data.projects) |*p| if (std.ascii.eqlIgnoreCase(p.id.text, text)) return .{ .found = p };
    const order = try model.treeOrder(a, data.projects);
    if (parseIndex(text, "project")) |i| if (i <= order.len) return .{ .found = order[i - 1] };
    var match: ?*const Project = null;
    var count: usize = 0;
    const parts = try splitPath(a, text);
    for (order) |p| {
        // The last name first: it is cheap, and it rules out most projects.
        const same = if (parts.len == 1)
            std.mem.eql(u8, p.name, text)
        else
            std.mem.eql(u8, p.name, parts[parts.len - 1]) and try pathEquals(a, data.projects, p, parts);
        if (!same) continue;
        match = p;
        count += 1;
    }
    return switch (count) {
        0 => .{ .failed = .{ .message = try std.fmt.allocPrint(a, "no project matches \"{s}\"", .{text}), .action = "run `macterm project list`" } },
        1 => .{ .found = match.? },
        else => .{ .failed = .{ .message = try std.fmt.allocPrint(a, "{d} projects are named \"{s}\"", .{ count, text }), .action = "target by UUID from `macterm project list --json`" } },
    };
}

/// The path of names of `p` from the top level, joined by ` > `
/// (`Work > api`). A project at the top level is its name.
pub fn pathName(a: Allocator, projects: []const Project, p: *const Project) Allocator.Error![]const u8 {
    const names = try namesOf(a, projects, p);
    return std.mem.join(a, " " ++ [_]u8{model.Model.name_separator} ++ " ", names);
}

/// The names from the top level down to `p`.
fn namesOf(a: Allocator, projects: []const Project, p: *const Project) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    try names.append(a, p.name);
    var at = p;
    // `parentIn` breaks a loop, and the count bounds the walk.
    while (names.items.len <= projects.len) {
        const id = model.parentIn(projects, at) orelse break;
        at = for (projects) |*x| {
            if (x.id.eql(id)) break x;
        } else break;
        try names.append(a, at.name);
    }
    std.mem.reverse([]const u8, names.items);
    return names.items;
}

/// `text` split at each `>`, each name trimmed.
fn splitPath(a: Allocator, text: []const u8) Allocator.Error![]const []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, model.Model.name_separator);
    while (it.next()) |part| try parts.append(a, std.mem.trim(u8, part, " \t\r\n"));
    return parts.items;
}

fn pathEquals(a: Allocator, projects: []const Project, p: *const Project, parts: []const []const u8) Allocator.Error!bool {
    const names = try namesOf(a, projects, p);
    if (names.len != parts.len) return false;
    for (names, parts) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn noActive() Failure {
    return .{ .message = "no active project", .action = "pass --project or select one in the app" };
}

pub const TabPick = union(enum) { found: struct { tab: *const Tab, index: usize }, failed: Failure };

/// A UUID, an index (`tab:N`), or the title of the tab: the app's title in
/// `titles`, else the name that the user gave the tab. None is the active
/// tab.
pub fn resolveTab(a: Allocator, project: *const Project, selector: ?[]const u8, titles: []const m.TabView) Allocator.Error!TabPick {
    const text = given(selector) orelse {
        const id = project.active_tab orelse return .{ .failed = .{ .message = "the project has no active tab" } };
        for (project.tabs, 1..) |*t, i| if (t.id.eql(id)) return .{ .found = .{ .tab = t, .index = i } };
        return .{ .failed = .{ .message = "the project has no active tab" } };
    };
    if (isUuid(text)) for (project.tabs, 1..) |*t, i| if (std.ascii.eqlIgnoreCase(t.id.text, text)) return .{ .found = .{ .tab = t, .index = i } };
    if (parseIndex(text, "tab")) |i| if (i <= project.tabs.len) return .{ .found = .{ .tab = &project.tabs[i - 1], .index = i } };
    var match: usize = 0;
    var count: usize = 0;
    for (project.tabs, 1..) |t, i| if (titleOf(t, titles)) |title| if (std.mem.eql(u8, title, text)) {
        match = i;
        count += 1;
    };
    return switch (count) {
        0 => .{ .failed = .{ .message = try std.fmt.allocPrint(a, "no tab matches \"{s}\"", .{text}), .action = "run `macterm tab list`" } },
        1 => .{ .found = .{ .tab = &project.tabs[match - 1], .index = match } },
        else => .{ .failed = .{ .message = try std.fmt.allocPrint(a, "{d} tabs are titled \"{s}\"", .{ count, text }), .action = "target by index or UUID from `macterm tab list --json`" } },
    };
}

/// The app's title of `tab`, else the name that the user gave it.
fn titleOf(tab: Tab, titles: []const m.TabView) ?[]const u8 {
    for (titles) |t| if (std.ascii.eqlIgnoreCase(t.id, tab.id.text)) return t.title;
    return tab.custom_title;
}

/// The pane `id` wherever it is.
pub fn findPane(a: Allocator, data: *const ModelData, id: []const u8) Allocator.Error!?Found {
    for (data.projects) |*p| for (p.tabs, 1..) |*t, ti| {
        const list = try panesOf(a, t);
        for (list, 1..) |pane, pi| if (std.mem.eql(u8, pane.id.text, id))
            return .{ .project = p, .tab = t, .tab_index = ti, .pane = pane, .pane_index = pi };
    };
    return null;
}

/// `project` and each project in it, in sidebar order: a parent before
/// its children.
pub fn withDescendants(a: Allocator, data: *const ModelData, project: *const Project) Allocator.Error![]const *const Project {
    var out: std.ArrayList(*const Project) = .empty;
    try out.append(a, project);
    for (try model.treeOrder(a, data.projects)) |p| {
        var at = model.parentIn(data.projects, p);
        var steps: usize = 0;
        while (at) |id| : (steps += 1) {
            if (steps > data.projects.len) break;
            if (id.eql(project.id)) {
                try out.append(a, p);
                break;
            }
            const up = findProject(data, id) orelse break;
            at = model.parentIn(data.projects, up);
        }
    }
    return out.items;
}

/// The nearest split around pane `id` whose direction is `dir` (v1's
/// `SplitNode.nearestBranch`): a deeper split wins.
pub fn nearestSplit(node: *const tree.SplitNode, id: model.PaneId, dir: tree.Dir) ?*tree.Split {
    const s = switch (node.*) {
        .pane => return null,
        .split => |s| s,
    };
    if (!tree.contains(node, id)) return null;
    if (nearestSplit(&s.first, id, dir) orelse nearestSplit(&s.second, id, dir)) |deeper| return deeper;
    return if (s.dir == dir) s else null;
}

fn findProject(data: *const ModelData, id: model.ProjectId) ?*const Project {
    for (data.projects) |*p| if (p.id.eql(id)) return p;
    return null;
}

/// `3` or `prefix:3`, at least 1 (v1's `parseIndex`).
fn parseIndex(selector: []const u8, comptime prefix: []const u8) ?usize {
    const digits = if (std.mem.startsWith(u8, selector, prefix ++ ":")) selector[prefix.len + 1 ..] else selector;
    const value = std.fmt.parseInt(usize, digits, 10) catch return null;
    return if (value >= 1) value else null;
}

/// The text form of a UUID, as Foundation's `UUID(uuidString:)` reads it.
fn isUuid(text: []const u8) bool {
    if (text.len != 36) return false;
    for (text, 0..) |c, i| switch (i) {
        8, 13, 18, 23 => if (c != '-') return false,
        else => if (!std.ascii.isHex(c)) return false,
    };
    return true;
}

fn given(value: ?[]const u8) ?[]const u8 {
    const v = value orelse return null;
    return if (v.len == 0) null else v;
}

fn fail(message: []const u8, action: ?[]const u8) Resolved {
    return .{ .failed = .{ .message = message, .action = action } };
}

// ── Tests ───────────────────────────────────────────────────────────────────

const testing = std.testing;

/// Project "api" (active, tab 2 active) with tabs T1 (pane A1) and T2
/// ("build": B1 | B2, focus B2); project "web" under "api" with tab W1
/// (pane C1); the pinned project with tab P1 (pane D1).
fn sample(a: Allocator) !ModelData {
    const pane = struct {
        fn f(id: []const u8, session: []const u8) tree.SplitNode {
            return .{ .pane = .{ .id = .of(id), .session = session } };
        }
    }.f;
    const split = try a.create(tree.Split);
    split.* = .{ .id = .of("S1"), .dir = .horizontal, .first = pane("B1", "s-b1"), .second = pane("B2", "s-b2") };
    const api_tabs = try a.dupe(Tab, &.{
        .{ .id = .of("T1"), .root = pane("A1", "s-a1"), .focused = .of("A1") },
        .{ .id = .of("T2"), .custom_title = "build", .root = .{ .split = split }, .focused = .of("B2") },
    });
    const web_tabs = try a.dupe(Tab, &.{.{ .id = .of("W1"), .root = pane("C1", "s-c1"), .focused = .of("C1") }});
    const pin_tabs = try a.dupe(Tab, &.{.{ .id = .of("P1"), .root = pane("D1", "s-d1"), .focused = .of("D1") }});
    return .{
        .projects = try a.dupe(Project, &.{
            .{ .id = .of("PIN"), .name = "Pinned", .path = "", .sidebar = .top, .alias = "pinned", .tabs = pin_tabs, .active_tab = .of("P1") },
            .{ .id = .of("P2"), .name = "web", .path = "/w", .parent = .of("P1"), .tabs = web_tabs, .active_tab = .of("W1") },
            .{ .id = .of("P1"), .name = "api", .path = "/a", .tabs = api_tabs, .active_tab = .of("T2") },
        }),
        .selection = .{ .active_project = .of("P1") },
    };
}

fn expectPane(r: Resolved, id: []const u8, tab_index: usize, pane_index: usize) !void {
    if (r == .failed) {
        std.debug.print("failed: {s}\n", .{r.failed.message});
        return error.TestUnexpectedResult;
    }
    try testing.expectEqualStrings(id, r.found.pane.id.text);
    try testing.expectEqual(tab_index, r.found.tab_index);
    try testing.expectEqual(pane_index, r.found.pane_index);
}

fn expectFailure(r: Resolved, message: []const u8) !void {
    try testing.expect(r == .failed);
    try testing.expectEqualStrings(message, r.failed.message);
}

test "no selector is the focused pane of the active tab of the active project" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    const r = try resolve(a, &data, .{});
    try expectPane(r, "B2", 2, 2);
    try testing.expect(isFocused(r.found));
    var none = data;
    none.selection = .{};
    try expectFailure(try resolve(a, &none, .{}), "no active project");
}

test "a tab title is the app's title of the tab, and with no app the name that the user gave it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    // The app shows the title that the program of T1 set, and the name that
    // the user gave T2.
    const titles = [_]m.TabView{ .{ .id = "T1", .title = "vim" }, .{ .id = "T2", .title = "build" } };
    try expectPane(try resolve(a, &data, .{ .tab = "vim", .tab_titles = &titles }), "A1", 1, 1);
    try expectPane(try resolve(a, &data, .{ .tab = "build", .tab_titles = &titles }), "B2", 2, 2);
    try expectFailure(try resolve(a, &data, .{ .tab = "vim" }), "no tab matches \"vim\"");
    const twice = [_]m.TabView{ .{ .id = "T1", .title = "build" }, .{ .id = "T2", .title = "build" } };
    try expectFailure(try resolve(a, &data, .{ .tab = "build", .tab_titles = &twice }), "2 tabs are titled \"build\"");
    try testing.expectEqualStrings("api", (try projectOf(a, &data, .{ .tab = "vim" })).?.name);
    try testing.expectEqualStrings("Pinned", (try projectOf(a, &data, .{ .session = "s-d1" })).?.name);
    try testing.expectEqual(null, try projectOf(a, &data, .{ .project = "nope" }));
    try testing.expect(needsTabTitles(.{ .tab = "vim" }) and needsTabTitles(.{ .tab = "2" }));
    try testing.expect(!needsTabTitles(.{}) and !needsTabTitles(.{ .tab = "6F9619FF-8B86-D011-B42D-00C04FC964FF" }));
}

test "a project is an alias, a UUID, a tree index or a name" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    try expectPane(try resolve(a, &data, .{ .project = "Pinned" }), "D1", 1, 1);
    // Tree order: api, then web under it. The pinned project has no index.
    try expectPane(try resolve(a, &data, .{ .project = "2" }), "C1", 1, 1);
    try expectPane(try resolve(a, &data, .{ .project = "project:1" }), "B2", 2, 2);
    try expectPane(try resolve(a, &data, .{ .project = "web" }), "C1", 1, 1);
    try expectFailure(try resolve(a, &data, .{ .project = "3" }), "no project matches \"3\"");
    try expectFailure(try resolve(a, &data, .{ .project = "nope" }), "no project matches \"nope\"");
}

test "a project is a path of names joined by >, and a name can have a slash" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data: ModelData = .{ .projects = try a.dupe(Project, &.{
        .{ .id = .of("W"), .name = "Work", .path = "/w" },
        .{ .id = .of("A"), .name = "api", .path = "/w/api", .parent = .of("W") },
        .{ .id = .of("L"), .name = "lib", .path = "/w/api/lib", .parent = .of("A") },
        .{ .id = .of("H"), .name = "Home", .path = "/h" },
        .{ .id = .of("B"), .name = "api", .path = "/h/api", .parent = .of("H") },
        .{ .id = .of("S"), .name = "client/server", .path = "/s", .parent = .of("H") },
    }) };
    for ([_][]const u8{ "Work>api>lib", "Work > api > lib", " Work >api> lib " }) |text| {
        try testing.expectEqualStrings("L", (try resolveProject(a, &data, text)).found.id.text);
    }
    try testing.expectEqualStrings("B", (try resolveProject(a, &data, "Home > api")).found.id.text);
    try testing.expectEqualStrings("S", (try resolveProject(a, &data, "Home>client/server")).found.id.text);
    try testing.expectEqualStrings("S", (try resolveProject(a, &data, "client/server")).found.id.text);
    // A name alone is still a name: two projects have the name "api".
    try testing.expectEqualStrings("2 projects are named \"api\"", (try resolveProject(a, &data, "api")).failed.message);
    // Each name of the path must match, from the top level.
    try testing.expectEqualStrings("no project matches \"api>lib\"", (try resolveProject(a, &data, "api>lib")).failed.message);
    try testing.expectEqualStrings("no project matches \"Work>API\"", (try resolveProject(a, &data, "Work>API")).failed.message);
    // The path that the CLI prints.
    const lib = (try resolveProject(a, &data, "Work>api>lib")).found;
    try testing.expectEqualStrings("Work > api > lib", try pathName(a, data.projects, lib));
    try testing.expectEqualStrings("Work", try pathName(a, data.projects, &data.projects[0]));
}

test "a tab is an index or the name that the user gave it, and a pane an index or an id" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    try expectPane(try resolve(a, &data, .{ .project = "api", .tab = "2", .pane = "1" }), "B1", 2, 1);
    try expectPane(try resolve(a, &data, .{ .tab = "tab:1" }), "A1", 1, 1);
    try expectPane(try resolve(a, &data, .{ .tab = "build", .pane = "pane:2" }), "B2", 2, 2);
    const r = try resolve(a, &data, .{ .tab = "build", .pane = "pane:1" });
    try testing.expect(!isFocused(r.found));
    try expectFailure(try resolve(a, &data, .{ .tab = "3" }), "no tab matches \"3\"");
    try expectFailure(try resolve(a, &data, .{ .tab = "2", .pane = "3" }), "no pane 3 in that tab");
    const uuid = "6F9619FF-8B86-D011-B42D-00C04FC964FF";
    try expectFailure(try resolve(a, &data, .{ .pane = uuid }), "no pane with id " ++ uuid);
}

test "a project with its descendants, a pane by id, and the nearest split" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    const api = (try resolveProject(a, &data, "api")).found;
    const all = try withDescendants(a, &data, api);
    try testing.expectEqual(@as(usize, 2), all.len);
    try testing.expectEqualStrings("web", all[1].name);
    const b1 = (try findPane(a, &data, "B1")).?;
    try testing.expectEqual(@as(usize, 2), b1.tab_index);
    try testing.expectEqualStrings("S1", nearestSplit(&b1.tab.root, b1.pane.id, .horizontal).?.id.text);
    try testing.expectEqual(@as(?*tree.Split, null), nearestSplit(&b1.tab.root, b1.pane.id, .vertical));
}

test "a session is found in every project, or in the project that is given" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const data = try sample(a);
    try expectPane(try resolve(a, &data, .{ .session = "s-d1" }), "D1", 1, 1);
    try expectPane(try resolve(a, &data, .{ .session = "s-b1", .tab = "1" }), "B1", 2, 1);
    try expectFailure(try resolve(a, &data, .{ .session = "s-x" }), "no pane runs session \"s-x\"");
    try expectFailure(try resolve(a, &data, .{ .session = "s-d1", .project = "api" }), "no pane in this project runs session \"s-d1\"");
    try expectFailure(try resolve(a, &data, .{ .session = "s-a1", .pane = "1" }), "pass either --session or --pane, not both");
    try expectFailure(try resolve(a, &data, .{ .session = "s-x", .pane = "1" }), "no pane runs session \"s-x\"");
    try expectFailure(try resolve(a, &data, .{ .session = "s-x", .pane = "1", .project = "api" }), "pass either --session or --pane, not both");
    // An empty selector is not given.
    try expectPane(try resolve(a, &data, .{ .session = "" }), "B2", 2, 2);
}
