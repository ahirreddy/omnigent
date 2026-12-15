#if os(macOS)
  import Foundation
  import OmnigentViewTesting
  import OmnigentPlatform
  import AppKit
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("QuickPick actions from the visible page", .serialized)
  struct PagePaletteActionTests {
    private var quickPick: PaletteViewState {
      var state = PaletteViewState(scope: "Server", sessions: [])
      state.quickPickAvailable = true
      return state
    }

    @Test("The mounted Inbox contributes card actions that run its own handlers")
    func inboxCommands() async throws {
      let bed = try InboxTestBed()
      var item = InboxItem(
        id: "item", kind: .unread, sessionId: "s", sessionTitle: "Roadmap", preview: "Done",
        date: .now)
      item.canReply = true
      let sources = PagePaletteSources()
      let context = NativeViewContext().setting(\.pagePaletteSources, sources)
      let inbox = InboxView(
        state: InboxViewState(items: [item]), actions: bed.actions, store: bed.store)
      let screen = OffscreenWindow(inbox.makeView(in: context), width: 720, height: 620)
      defer { screen.close() }
      try #require(await screen.waitUntil { !sources.visible.isEmpty })
      let entries = sources.entries(for: quickPick)
      #expect(entries.contains { $0.title == "Inbox filter: All" })
      let action = try #require(entries.first { $0.title == "Mark “Roadmap” as read" })
      guard case .pageCommand(let source, let id) = action.target else {
        Issue.record("Missing page action")
        return
      }
      sources.perform(source: source, id: id, state: quickPick)
      #expect(bed.log.entries == ["read item"])
      #expect(entries.contains { $0.title == "Reply to “Roadmap”…" })
    }

    @Test("Window session commands preserve the active page’s own actions")
    func bothSources() async throws {
      let sources = PagePaletteSources()
      let context = NativeViewContext().setting(\.pagePaletteSources, sources)
      let page = NSTextField(labelWithString: "Inbox")
      context.pagePaletteActions(on: page) {
        [PagePaletteAction("page", "Mark all read", symbol: "envelope.open") {}]
      }
      var sessions = SessionListActions()
      var opened: String?
      sessions.openInNewWindow = { opened = $0.id }
      context.sessionPaletteActions(
        state: { SidebarViewState(list: SessionListViewState(sessions: [])) },
        actions: SidebarActions(sessions: sessions),
        row: { SidebarRowContent(session: SessionSummary(id: $0, title: $0)) })
      let screen = OffscreenWindow(page, width: 320, height: 240)
      defer { screen.close() }
      try #require(await screen.waitUntil { sources.visible.count == 2 })
      #expect(sources.entries(for: quickPick).map(\.title) == ["Mark all read"])
      let commands = sources.sessionEntries("chosen", state: quickPick)
      let open = try #require(commands.first { $0.title == "Open in new window" })
      guard case .sessionCommand(let source, let session, let id) = open.target else {
        Issue.record("Missing session action")
        return
      }
      sources.perform(source: source, id: id, state: quickPick, session: session)
      #expect(opened == "chosen")
      page.isHidden = true
      #expect(sources.entries(for: quickPick).isEmpty)
      #expect(!sources.sessionEntries("chosen", state: quickPick).isEmpty)
    }

    @Test("A changed permission, disabled flag or removed page prevents a previously listed action")
    func staleCommands() {
      let source = PagePaletteSource()
      let sources = PagePaletteSources()
      sources.visible = [source]
      var calls = 0
      func updatePermission(_ permitted: Bool) {
        source.actions = {
          [PagePaletteAction("edit", "Edit", symbol: "pencil", enabled: permitted) { calls += 1 }]
        }
      }
      updatePermission(true)
      #expect(sources.entries(for: quickPick).first?.isEnabled == true)
      updatePermission(false)
      sources.perform(source: source.id, id: "edit", state: quickPick)
      #expect(calls == 0)
      updatePermission(true)
      var disabled = quickPick
      disabled.usesFuzzySearch = false
      #expect(sources.entries(for: disabled).isEmpty)
      sources.perform(source: source.id, id: "edit", state: disabled)
      sources.visible = []
      sources.perform(source: source.id, id: "edit", state: quickPick)
      #expect(calls == 0)
    }

    @Test("Project commands target the selected folder and preserve the delete confirmation")
    func projectCommands() throws {
      let folder = SessionProject(id: "project", name: "Design", sessionIds: ["session"])
      let state = SidebarViewState(list: SessionListViewState(sessions: []), projects: [folder])
      #expect(ProjectMenu.inView(.session("session"), state: state) == folder)
      #expect(ProjectMenu.inView(.session("other"), state: state) == nil)
      var actions = SidebarActions(sessions: SessionListActions())
      var deletes = 0
      var confirmations = 0
      actions.deleteProject = { _ in deletes += 1 }
      let menu = ProjectMenu(
        project: folder, projects: [folder], sort: .custom, actions: actions, rename: {},
        confirmDelete: { confirmations += 1 })
      try #require(
        menu.paletteActions(newSession: true).first { $0.title == "Delete project Design…" }
      ).run()
      #expect(confirmations == 1)
      #expect(deletes == 0)
    }

    @Test("Automation permissions and trigger mode follow the visible controls")
    func automationCommands() {
      var calls = 0
      let actions = AutomationPaletteActions(
        id: "task", name: "Weekly", paused: true, trigger: true, editable: false, shareable: false,
        shareReason: "Sharing unavailable", edit: { calls += 1 }, runNow: { calls += 1 },
        togglePaused: {}, share: {}, clone: {})
      #expect(!actions.commands.contains { $0.title.contains("now") })
      #expect(actions.commands.contains { $0.title == "Resume “Weekly”" })
      #expect(actions.commands.allSatisfy { !$0.isEnabled })
      #expect(calls == 0)
    }
  }
#endif
