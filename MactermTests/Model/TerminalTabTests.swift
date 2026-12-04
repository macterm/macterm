import Foundation
@testable import Macterm
import Testing

/// The reads of a tab: its titles, its status badge and its agent icon. The
/// server changes the tree (`server/src/model/`), so these tests make a tab
/// from a tree and read it.
@MainActor
struct TerminalTabTests {
    private func makeTab(_ spec: TreeSpec, focused: String? = nil, title: String? = nil) -> (TerminalTab, [String: UUID]) {
        let (tree, ids) = build(spec)
        let tab = TerminalTab(
            id: UUID(),
            splitRoot: tree,
            focusedPaneID: focused.flatMap { ids[$0] } ?? tree.allPanes().first?.id,
            customTitle: title
        )
        return (tab, ids)
    }

    private func paneNamed(_ name: String, in tab: TerminalTab, _ ids: [String: UUID]) throws -> Pane {
        let id = try #require(ids[name])
        return try #require(tab.splitRoot.findPane(id: id))
    }

    // MARK: - programBadge

    @Test
    func programBadge_prefers_working_then_unseen_then_none() throws {
        let (tab, ids) = makeTab(H(pane("a"), H(pane("b"), pane("c"))), focused: "a")
        let b = try paneNamed("b", in: tab, ids)
        let c = try paneNamed("c", in: tab, ids)
        b.receiveAttention(MactermProtocol.Attention(unseen: true))
        c.receiveSessionStatus(MactermProtocol.Status(state: .running))
        #expect(tab.programBadge == .working)
        c.receiveSessionStatus(MactermProtocol.Status(state: .done))
        #expect(tab.programBadge == .done)
        b.receiveAttention(MactermProtocol.Attention())
        #expect(tab.programBadge == nil)
    }

    @Test
    func programBadge_failed_ranks_below_working_and_above_done() throws {
        let (tab, ids) = makeTab(H(pane("a"), H(pane("b"), pane("c"))), focused: "a")
        let a = try paneNamed("a", in: tab, ids)
        let b = try paneNamed("b", in: tab, ids)
        let c = try paneNamed("c", in: tab, ids)
        b.receiveAttention(MactermProtocol.Attention(unseen: true))
        c.receiveAttention(MactermProtocol.Attention(unseen: true, failed: true))
        // One pane passed and one failed: the failure shows.
        #expect(tab.programBadge == .failed)
        // Work still under way outranks both.
        a.receiveSessionStatus(MactermProtocol.Status(state: .running))
        #expect(tab.programBadge == .working)
        a.receiveSessionStatus(MactermProtocol.Status(state: .done))
        #expect(tab.programBadge == .failed)
        // Seeing the failed pane leaves the passing one's check.
        c.markSeen()
        #expect(tab.programBadge == .done)
    }

    /// A program that waits for the user outranks every other badge. The
    /// focused pane gives the kind when two panes wait.
    @Test
    func programBadge_blocked_ranks_first_and_the_focused_pane_gives_the_kind() throws {
        let (tab, ids) = makeTab(H(pane("a"), H(pane("b"), pane("c"))), focused: "c")
        let a = try paneNamed("a", in: tab, ids)
        let b = try paneNamed("b", in: tab, ids)
        let c = try paneNamed("c", in: tab, ids)
        a.receiveSessionStatus(MactermProtocol.Status(state: .running))
        b.receiveProgramStatus([MactermProtocol.ProgramRecord(id: "", state: .blocked, kind: .question)])
        #expect(tab.programBadge == .blocked(.question))
        c.receiveProgramStatus([MactermProtocol.ProgramRecord(id: "", state: .blocked, kind: .auth)])
        #expect(tab.programBadge == .blocked(.auth))
        // With the focused pane not blocked, the first blocked pane gives it.
        c.receiveProgramStatus([])
        #expect(tab.programBadge == .blocked(.question))
    }

    /// An agent that works shows the spinner badge on its logo: no rule
    /// keeps the logo and hides the spinner (Ethan, 2026-11-30).
    @Test
    func an_agent_that_works_has_its_logo_and_the_spinner_badge() throws {
        let (tab, ids) = makeTab(H(pane("a"), pane("b")), focused: "a")
        let a = try paneNamed("a", in: tab, ids)
        a.applyForeground(SessionForeground(comm: "2.1.207", isIdle: false, command: "claude"))
        a.receiveSessionStatus(MactermProtocol.Status(state: .running))
        #expect(tab.agentIcon == .claude)
        #expect(tab.programBadge == .working)
    }

    /// Ethan, UI review 0751: a look at the tab clears the marks of its
    /// focused pane only. The tab's badge falls to the next pane's badge.
    @Test
    func markFocusedPaneSeen_clears_the_focused_pane_only() throws {
        let (tab, ids) = makeTab(H(pane("a"), pane("b")), focused: "a")
        let a = try paneNamed("a", in: tab, ids)
        let b = try paneNamed("b", in: tab, ids)
        a.receiveAttention(MactermProtocol.Attention(unseen: true, failed: true))
        b.receiveAttention(MactermProtocol.Attention(bell: true, output: true))
        #expect(tab.programBadge == .failed)
        tab.markFocusedPaneSeen()
        #expect(a.attention == MactermProtocol.Attention())
        #expect(tab.programBadge == .output)
        #expect(tab.hasUnseenBell)
    }

    /// The pill of a pane and the tab's badge show the same state. A result
    /// or new output in an unfocused pane is in that pane's pill and on the
    /// tab until the pane gets the focus. Then the tab falls to the next
    /// pane's badge.
    @Test(arguments: [
        (MactermProtocol.Attention(unseen: true), ProgramBadge.done),
        (MactermProtocol.Attention(unseen: true, failed: true), ProgramBadge.failed),
        (MactermProtocol.Attention(output: true), ProgramBadge.output),
    ])
    func a_mark_in_an_unfocused_pane_is_in_its_pill_and_on_the_tab(
        attention: MactermProtocol.Attention,
        expected: ProgramBadge
    ) throws {
        let (tab, ids) = makeTab(H(pane("a"), V(pane("b"), pane("c"))), focused: "a")
        let a = try paneNamed("a", in: tab, ids)
        let b = try paneNamed("b", in: tab, ids)
        let c = try paneNamed("c", in: tab, ids)
        b.receiveAttention(attention)
        c.receiveAttention(MactermProtocol.Attention(output: true))
        tab.markFocusedPaneSeen()
        #expect(a.pillBadge == nil)
        #expect(b.pillBadge == expected)
        #expect(tab.programBadge == expected)
        // A focus change into b marks it seen (`TerminalPane`).
        b.markSeen()
        #expect(b.pillBadge == nil)
        #expect(c.pillBadge == .output)
        #expect(tab.programBadge == .output)
        c.markSeen()
        #expect(tab.programBadge == nil)
    }

    // MARK: - focusedPane

    @Test
    func focusedPane_is_the_pane_of_the_focused_id() {
        let (tab, ids) = makeTab(H(pane("a"), pane("b")), focused: "b")
        #expect(tab.focusedPane?.id == ids["b"])
        let (unfocused, _) = build(H(pane("c"), pane("d")))
        #expect(TerminalTab(id: UUID(), splitRoot: unfocused, focusedPaneID: nil).focusedPane == nil)
        #expect(TerminalTab(id: UUID(), splitRoot: unfocused, focusedPaneID: UUID()).focusedPane == nil)
    }

    // MARK: - sidebarRowTitle (#227)

    @Test
    func sidebarRowTitle_four_or_more_panes_counts_them() {
        let (tab, _) = makeTab(H(H(pane("a"), pane("b")), H(pane("c"), pane("d"))))
        #expect(tab.sidebarRowTitle == "4 panes")
    }

    @Test
    func sidebarRowTitle_rename_wins_over_pane_count() {
        let (tab, _) = makeTab(H(H(pane("a"), pane("b")), H(pane("c"), pane("d"))), title: "my workbench")
        #expect(tab.sidebarRowTitle == "my workbench")
    }

    @Test
    func sidebarRowTitle_below_four_panes_keeps_normal_title() {
        let (tab, _) = makeTab(H(pane("a"), H(pane("b"), pane("c"))))
        #expect(tab.sidebarRowTitle == tab.sidebarTitle)
    }

    // MARK: - autoTitle / sidebarTitle / customTitle

    @Test
    func sidebarTitle_returns_customTitle_when_set() {
        let (tab, _) = makeTab(pane("a"), title: "My Tab")
        #expect(tab.sidebarTitle == "My Tab")
    }

    @Test
    func sidebarTitle_falls_back_to_autoTitle_when_customTitle_nil() {
        let (tab, _) = makeTab(pane("a"))
        #expect(tab.sidebarTitle == tab.autoTitle)
    }

    @Test
    func autoTitle_is_unaffected_by_customTitle() {
        let (tree, _) = build(pane("a"))
        let plain = TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: nil)
        let renamed = TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: nil, customTitle: "My Tab")
        #expect(renamed.autoTitle == plain.autoTitle)
    }

    @Test
    func autoTitle_joins_multiple_pane_titles_with_separator() {
        let (tab, _) = makeTab(H(pane("a"), pane("b")))
        // Both panes have the same title in a test, so the test checks
        // only that the title has two segments.
        let parts = tab.autoTitle.components(separatedBy: " | ")
        #expect(parts.count == 2)
    }

    // MARK: - Agent icon

    @Test
    func tab_agentIcon_prefers_focused_pane() throws {
        let (tab, ids) = makeTab(H(pane("a"), pane("b")), focused: "b")
        try paneNamed("a", in: tab, ids).applyForegroundName("codex")
        try paneNamed("b", in: tab, ids).applyForegroundName("claude")
        #expect(tab.agentIcon == .claude)
    }

    @Test
    func tab_agentIcon_falls_back_to_any_pane_running_an_agent() throws {
        let (tab, ids) = makeTab(H(pane("a"), pane("b")), focused: "b")
        try paneNamed("a", in: tab, ids).applyForegroundName("grok")
        try paneNamed("b", in: tab, ids).applyForegroundName("zsh")
        #expect(tab.agentIcon == .grok)
    }

    @Test
    func tab_agentIcon_is_nil_when_no_agent_runs() throws {
        let (tab, ids) = makeTab(pane("a"))
        try paneNamed("a", in: tab, ids).applyForegroundName("zsh")
        #expect(tab.agentIcon == nil)
    }
}
