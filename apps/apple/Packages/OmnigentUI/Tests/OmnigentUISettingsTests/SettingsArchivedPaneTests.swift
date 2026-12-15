#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Observation
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor @Observable private final class ArchiveSettingsModel {
    var state: ServerSettingsViewState
    init(_ state: ServerSettingsViewState) { self.state = state }
  }

  private final class ArchiveSettingsScene: NativeSlot {
    private let updates = NativeObservation()

    init(model: ArchiveSettingsModel, actions: ServerSettingsActions, store: UserDefaults) {
      super.init(frame: .zero)
      var context = NativeViewContext(view: self)
      context.settingsDefaults = store
      updates.bind {
        model.state
      } update: { [weak self] state in
        guard let self else { return }
        let server = ServerSettingsView(
          state: state, selectedServer: .constant("one"),
          selectedPane: .constant(.archived), actions: actions)
        if let content {
          server.update(content, in: context)
        } else {
          content = server.makeView(in: context)
        }
      }
    }
  }

  extension OffscreenWindow {
    fileprivate var archiveButtonFrames: [CGRect] {
      buttonFrames { view in unsafe view is NSButton && view.superview is MacArchiveSessionCell }
    }
  }

  private enum ArchivedShown {
    case all
    case none
  }

  @Suite("Archived sessions, clicked", .serialized)
  @MainActor
  struct SettingsArchivedPaneTests {
    private let log = ActionLog()
    private let store: UserDefaults
    private let now = Int64(Date.now.timeIntervalSince1970)

    init() throws {
      store = try #require(UserDefaults(suiteName: "settings-archived-\(UUID())"))
    }

    private var actions: ServerSettingsActions {
      var actions = ServerSettingsActions()
      let log = log
      actions.unarchive = { log.record("unarchive \($0.sorted())") }
      actions.delete = { log.record("delete \($0.sorted())") }
      actions.openSession = { log.record("open \($0)") }
      actions.loadMoreArchived = { log.record("more") }
      return actions
    }

    private var sessions: [SessionSummary] {
      [
        SessionSummary(
          id: "mine", title: "My session", updatedAt: now, workspace: "repo", agentName: "Codex"),
        SessionSummary(id: "theirs", title: "Their session", updatedAt: now),
      ]
    }

    private var info: [String: ArchivedSessionInfo] {
      let old = now - 40 * 86_400
      return [
        "mine": ArchivedSessionInfo(projectID: "p1", archivedAt: old, canDelete: true),
        "theirs": ArchivedSessionInfo(projectID: "p2", archivedAt: old, canDelete: false),
      ]
    }

    private func screen(
      showing shownSessions: ArchivedShown = .all, hasMore: Bool = false,
      actions: ServerSettingsActions? = nil, projects: [SettingChoice] = []
    ) -> OffscreenWindow<NSView> {
      let sessions = shownSessions == .all ? self.sessions : []
      let info = info
      let actions = actions ?? self.actions
      SystemSideEffects.reset()
      let pane = ArchivedSessionsPane(
        sessions: sessions, info: info, projects: projects, hasMore: hasMore, actions: actions)
      let host = NativeSlot(frame: .zero)
      var context = NativeViewContext(view: host)
      context.settingsDefaults = store
      host.content = pane.makeView(in: context)
      return OffscreenWindow(host, width: 800, height: 800)
    }

    /// Reading order with no retention set: Select all, then each row's check, Unarchive and,
    /// for your own session, trash; the bulk buttons join once something is selected.
    private func click<Content>(_ index: Int, _ screen: OffscreenWindow<Content>) throws {
      let frames = screen.archiveButtonFrames
      try #require(frames.indices.contains(index))
      let frame = frames[index]
      try screen.click(CGPoint(x: frame.midX, y: frame.midY))
    }

    @Test("no sessions says so and offers no selection")
    func empty() throws {
      let screen = screen(showing: .none)
      defer { screen.close() }
      #expect(try screen.shows("No archived sessions."))
      #expect(try !screen.shows("Select all"))
      #expect(screen.archiveButtonFrames.isEmpty)
    }

    @Test("an empty archive page with a cursor offers the next page")
    func emptyPage() throws {
      let screen = screen(showing: .none, hasMore: true)
      defer { screen.close() }
      #expect(try screen.shows("No archived sessions on this page."))
      try click(0, screen)
      #expect(log.entries == ["more"])
    }

    @Test("a row shows what ran where; Unarchive restores and opens that session")
    func rowUnarchive() throws {
      let screen = screen()
      defer { screen.close() }
      #expect(try screen.shows("My session"))
      #expect(try screen.shows("Codex \u{00B7} repo"))
      #expect(try screen.shows("Today"))
      // Select all, this row's check, then this row's Unarchive.
      try click(2, screen)
      #expect(log.entries == ["unarchive [\"mine\"]", "open mine"])
    }

    @Test("only your own session has a delete, and it asks first")
    func rowDelete() throws {
      let screen = screen()
      defer { screen.close() }
      // Select all; check, Unarchive, trash; check, Unarchive.
      #expect(screen.archiveButtonFrames.count == 6)
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try click(3, screen)
      #expect(SystemSideEffects.record.alertMessages == ["Delete 1 session?"])
      #expect(log.entries.isEmpty)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try click(3, screen)
      #expect(log.entries == ["delete [\"mine\"]"])
    }

    @Test("without the actions, rows offer neither")
    func rowsWithoutActions() throws {
      let screen = screen(actions: ServerSettingsActions())
      defer { screen.close() }
      // Select all and each row's check.
      #expect(screen.archiveButtonFrames.count == 3)
    }

    @Test("selecting all counts them; Unarchive sends them and clears the selection")
    func selectAll() throws {
      let screen = screen()
      defer { screen.close() }
      #expect(try screen.shows("Select all"))
      try click(0, screen)
      #expect(try screen.shows("2 selected"))
      // Selected: Unarchive and Delete join the bar after the check.
      try click(1, screen)
      #expect(log.entries == ["unarchive [\"mine\", \"theirs\"]"])
      #expect(try screen.shows("Select all"))
    }

    @Test("clicking select all again clears it; a row's check counts by itself")
    func selectOne() throws {
      let screen = screen()
      defer { screen.close() }
      try click(0, screen)
      try click(0, screen)
      #expect(try screen.shows("Select all"))
      // Select all, then the first row's check.
      try click(1, screen)
      #expect(try screen.shows("1 selected"))
    }

    @Test("bulk delete only sends what you may delete, after asking")
    func bulkDelete() throws {
      let screen = screen()
      defer { screen.close() }
      try click(0, screen)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      // The check, Unarchive, Delete.
      try click(2, screen)
      #expect(SystemSideEffects.record.alertMessages == ["Delete 1 session?"])
      #expect(log.entries == ["delete [\"mine\"]"])
      #expect(try screen.shows("1 selected"), "the one you can't delete stays selected")
    }

    @Test("a retention marks old sessions, and Delete Expired takes only yours")
    func retention() throws {
      let screen = screen()
      defer { screen.close() }
      #expect(try !screen.shows("past the"))
      try screen.choose("After 30 days", inPopUp: try #require(screen.popUps.first))
      #expect(store.string(forKey: ArchivedRetention.key) == "30")
      #expect(try screen.shows("1 session past the 30-day retention"))
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      try click(0, screen)
      #expect(SystemSideEffects.record.alertMessages == ["Delete 1 session?"])
      #expect(log.entries == ["delete [\"mine\"]"])
      try screen.choose("Never", inPopUp: try #require(screen.popUps.first))
      #expect(store.string(forKey: ArchivedRetention.key) == nil)
      #expect(try !screen.shows("past the"))
    }

    @Test("a retention's count admits it has only seen the loaded pages")
    func retentionWithMorePages() throws {
      store.set("30", forKey: ArchivedRetention.key)
      let screen = screen(hasMore: true)
      defer { screen.close() }
      #expect(try screen.shows("1 session on loaded pages past the 30-day retention"))
      let load = try #require(screen.archiveButtonFrames.last)
      try screen.click(CGPoint(x: load.midX, y: load.midY))
      #expect(log.entries == ["more"])
    }

    @Test("a retention still inside its days marks nothing")
    func retentionNotReached() throws {
      store.set("60", forKey: ArchivedRetention.key)
      let screen = screen()
      defer { screen.close() }
      #expect(try !screen.shows("past the"))
    }

    @Test("the project filter narrows the list, and All brings it back")
    func projectFilter() throws {
      let projects = [
        SettingChoice(id: "p1", title: "One"), SettingChoice(id: "p2", title: "Two"),
      ]
      let screen = screen(projects: projects)
      defer { screen.close() }
      let picker = try #require(screen.popUps.last)
      #expect(try screen.titles(inPopUp: picker) == ["All projects", "One", "Two"])
      try screen.choose("Two", inPopUp: picker)
      #expect(try screen.shows("Their session"))
      #expect(try !screen.shows("My session"))
      try screen.choose("All projects", inPopUp: try #require(screen.popUps.last))
      #expect(try screen.shows("My session"))
    }

    @Test("An archived-only project can be selected before any of its rows are displayed")
    func requestsServerFilter() throws {
      var actions = self.actions
      actions.selectArchiveProject = { [log] choice in log.record(choice?.title ?? "All") }
      let screen = screen(
        actions: actions, projects: [SettingChoice(id: "late", title: "Older project")])
      defer { screen.close() }
      let picker = try #require(screen.popUps.last)
      try screen.choose("Older project", inPopUp: picker)
      #expect(log.entries == ["Older project"])
    }

    @Test("selected rows a filter hides aren't acted on")
    func filterHidesSelection() throws {
      let projects = [SettingChoice(id: "p2", title: "Two")]
      let screen = screen(projects: projects)
      defer { screen.close() }
      try click(0, screen)
      try screen.choose("Two", inPopUp: try #require(screen.popUps.last))
      #expect(try screen.shows("1 selected"))
      try click(1, screen)
      #expect(log.entries == ["unarchive [\"theirs\"]"])
    }

    @Test("a right click on a row offers the same actions")
    func contextMenu() throws {
      let screen = screen()
      defer { screen.close() }
      // The row's title, just past its check.
      let check = screen.archiveButtonFrames[1]
      let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
      func swipeTitles(_ row: Int, _ edge: NSTableView.RowActionEdge) throws -> [String] {
        try #require(table.delegate?.tableView?(table, rowActionsForRow: row, edge: edge)).map(
          \.title)
      }
      #expect(try swipeTitles(1, .trailing) == ["Delete…", "Unarchive"])
      #expect(try swipeTitles(2, .trailing) == ["Unarchive"])
      #expect(try swipeTitles(1, .leading).isEmpty)
      let menu = try #require(
        try screen.contextMenu(at: CGPoint(x: check.maxX + 20, y: check.midY)))
      #expect(menu.items.map(\.title) == ["Delete\u{2026}", "Unarchive"])
      try screen.choose("Unarchive", in: menu)
      #expect(log.entries == ["unarchive [\"mine\"]", "open mine"])
      SystemSideEffects.answer(alert: .alertFirstButtonReturn)
      try screen.choose("Delete\u{2026}", in: menu)
      #expect(SystemSideEffects.record.alertMessages.count == 1, "asks before deleting")
      #expect(log.entries.count == 2, "declined")
    }
  }
  extension SettingsArchivedPaneTests {
    @Test("Long archive titles follow the available width as the Settings window resizes")
    func wrapOnResize() throws {
      let title = Array(repeating: "a longer archived session title", count: 6).joined(
        separator: " ")
      var state = ServerSettingsViewState(
        servers: [ServerChoice(id: "one", name: "One", url: "https://example.test")],
        panes: [.archived])
      state.archived = [
        SessionSummary(id: "long", title: title, updatedAt: now),
        SessionSummary(id: "short", title: "Short", updatedAt: now),
      ]
      let screen = OffscreenWindow(
        ArchiveSettingsScene(model: ArchiveSettingsModel(state), actions: actions, store: store),
        width: 940, height: 620)
      defer { screen.close() }
      let table = try #require(
        screen.allViews.compactMap { $0 as? NSTableView }.first {
          $0.accessibilityLabel() == "Archived sessions"
        })
      let original = table.rect(ofRow: 1).height
      screen.window.setContentSize(NSSize(width: 570, height: 620))
      screen.settle()
      #expect(table.rect(ofRow: 1).height > original)
      #expect(table.rect(ofRow: 2).height == 44)
      screen.window.setContentSize(NSSize(width: 940, height: 620))
      screen.settle()
      #expect(table.rect(ofRow: 1).height == original)
    }

    @Test("The server archive reuses rows and keeps the same session in view after a refresh")
    func deepArchive() throws {
      let sessions = (0..<800).map {
        SessionSummary(id: "id-\($0)", title: "Session \($0)", updatedAt: now)
      }
      var state = ServerSettingsViewState(
        servers: [ServerChoice(id: "one", name: "One", url: "https://example.test")],
        panes: [.archived])
      state.archived = sessions
      let model = ArchiveSettingsModel(state)
      let screen = OffscreenWindow(
        ArchiveSettingsScene(model: model, actions: actions, store: store),
        width: 900, height: 560)
      defer { screen.close() }
      let table = try #require(
        screen.allViews.compactMap { $0 as? NSTableView }.first {
          $0.accessibilityLabel() == "Archived sessions"
        })
      #expect(table.numberOfRows == 801)
      let last = table.rect(ofRow: 800)
      let first = table.rect(ofRow: 1)
      #expect(abs(last.minY - first.minY - 799 * first.height) < 1)
      table.scrollRowToVisible(700)
      screen.settle()
      let top = table.rows(in: table.visibleRect).location
      let offset = table.rect(ofRow: top).minY - table.visibleRect.minY
      #expect(top > 600)
      let focused = try #require(
        table.view(atColumn: 0, row: top + 1, makeIfNecessary: false)?.subviews
          .compactMap { $0 as? NSButton }.first { $0.title == "Unarchive" })
      #expect(screen.window.makeFirstResponder(focused))
      model.state.archived.insert(
        SessionSummary(id: "new", title: "New session", updatedAt: now), at: 0)
      screen.settle()
      #expect(screen.window.firstResponder === focused)
      #expect(abs(table.rect(ofRow: top + 1).minY - table.visibleRect.minY - offset) < 1)
      #expect(screen.allViews.compactMap { $0 as? MacArchiveSessionCell }.count < 40)
      let restore = try #require(
        (table.view(atColumn: 0, row: top + 2, makeIfNecessary: false) as? MacArchiveSessionCell)?
          .subviews.compactMap { $0 as? NSButton }.first { $0.title == "Unarchive" })
      try screen.click(restore)
      #expect(log.entries == ["unarchive [\"id-\(top)\"]", "open id-\(top)"])
    }

  }
#endif
