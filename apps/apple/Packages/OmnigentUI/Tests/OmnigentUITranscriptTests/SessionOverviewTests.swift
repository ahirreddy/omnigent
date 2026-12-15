import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import AppKit

  @testable import OmnigentUITestSupport
#endif

/// Exercise the shell's actual breakpoint, while keeping the sidebar out of the measured width.
@MainActor
func overviewWindow(
  _ content: NativeView, defaults: UserDefaults, inspector: Bool = false, offered: Bool = true
) -> NativeView {
  let chrome = SessionChrome(
    state: PreviewData.conversation, extras: ConversationExtras(),
    actions: ConversationActions(), mode: .constant(.chat),
    showsInspector: .constant(inspector), inspectorTab: .constant(.files), fork: .constant(nil))
  var context = NativeViewContext()
  context.offersSessionOverview = offered
  context.settingsDefaults = defaults
  let sidebar = WindowSidebarVisibility(defaults: defaults)
  sidebar.restore(isHidden: true)
  context.windowSidebarVisibility = sidebar
  return AppShell(
    sidebar: SidebarViewState(list: SessionListViewState(sessions: [])),
    selection: .constant(.session(chrome.state.header.id)), searchText: .constant(""),
    actions: SidebarActions(sessions: SessionListActions())
  ) { _, context in
    let view = SessionChromeView(content: content)
    view.update(chrome, in: context)
    return view
  }.makeView(in: context)
}

/// The session overview (the web's `session_overview`): the cost chip, the overview's rows read
/// from the core's usage section, and the agents' cost tags.
@Suite("Session overview", .serialized)
@MainActor
struct SessionOverviewTests {
  private func usage(
    cost: String? = "$0.05", models: String? = "dear\t$0.05\nfree\t", tokens: String? = "12400"
  )
    -> EventSection
  {
    var details: [DetailSection] = []
    if let cost {
      details.append(DetailSection(id: "overview_cost", title: "Session cost", text: cost))
    }
    if let models {
      details.append(DetailSection(id: "overview_models", title: "Cost by model", text: models))
    }
    if let tokens {
      details.append(DetailSection(id: "overview_tokens", title: "Tokens", text: tokens))
    }
    return EventSection(id: "usage", title: "Usage", summary: "", details: details)
  }

  @Test("the overview reads the session's cost, each model's and the tokens")
  func reading() {
    let overview = SessionOverviewReading(usage())
    #expect(overview.cost == "$0.05")
    #expect(overview.models.map(\.model) == ["dear", "free"])
    #expect(overview.models.map(\.cost) == ["$0.05", ""], "an unpriced model shows no cost")
    #expect(overview.tokens == 12_400)
    #expect(SessionOverviewReading.tokens(842) == "842")
    #expect(SessionOverviewReading.tokens(12_400) == "12.4K")
    let empty = SessionOverviewReading(nil)
    #expect(empty.cost == nil && empty.models.isEmpty && empty.tokens == nil)
  }

  @Test("Overview rows carry workspace counts and the current agents' accessible costs")
  func overviewRows() {
    let changes = ChangesList(
      files: [ChangedFile(path: "notes", status: .modified, linesAdded: 2)],
      totals: ChangeTotals(modified: 1, linesAdded: 2, linesRemoved: 0))
    let child = EventSection(id: "child-row", title: "Reviewer", summary: "", sessionId: "child")
    let rows = SessionOverviewRow.rows(
      usage: SessionOverviewReading(usage()), changes: changes, children: [child],
      tags: ["child": "~$0.02"], failure: "Offline")
    #expect(
      rows.map(\.id) == [
        .cost, .model("dear"), .model("free"), .tokens, .files, .lines, .agents,
        .agent("child-row"), .failure,
      ])
    #expect(rows.first { $0.id == .lines }?.removed == "\u{2212}0")
    #expect(rows.first { $0.id == .agent("child-row") }?.spokenValue == "Estimated cost ~$0.02")
    let empty = SessionOverviewRow.rows(
      usage: SessionOverviewReading(nil), changes: nil, children: [], tags: [:], failure: "Offline")
    #expect(empty.count == 1)
    #expect(empty.first?.value == "Unavailable")
  }

  #if os(macOS)

    @Test("The overview keeps a visible agent and its cost cell through live updates")
    func nativeOverviewUpdates() throws {
      let native = MacSessionOverviewTable.Coordinator()
      let screen = OffscreenWindow(
        NSView(), width: 300, height: 240)
      defer { screen.close() }
      native.scroll.frame = screen.host.bounds
      screen.host.addSubview(native.scroll)
      var rows = (0..<90).map {
        SessionOverviewRow(id: .agent("child-\($0)"), title: "Agent \($0)", value: "$0.01")
      }
      native.show(rows, environment: NativeViewContext())
      screen.settle()
      let table = native.table
      let clip = native.scroll.contentView
      clip.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: 40).minY + 5))
      native.scroll.reflectScrolledClipView(clip)
      screen.settle()
      let cell = try #require(table.view(atColumn: 0, row: 40, makeIfNecessary: true))
      rows[40].value = "~$0.05"
      native.show(rows, environment: NativeViewContext())
      #expect(table.view(atColumn: 0, row: 40, makeIfNecessary: false) === cell)
      #expect(cell.accessibilityValue() as? String == "Estimated cost ~$0.05")
      rows.insert(SessionOverviewRow(id: .tokens, title: "Tokens", value: "42"), at: 0)
      native.show(rows, environment: NativeViewContext())
      screen.settle()
      #expect(abs(clip.bounds.minY - table.rect(ofRow: 41).minY - 5) < 1)
      #expect(table.numberOfRows == 91)
    }

    private func chip(_ offers: Bool, sections: [EventSection]) -> OffscreenWindow<NSView> {
      var state = PreviewData.conversation
      state.sections = sections
      return transcriptScreen(
        { context in
          var context = context
          context.offersSessionOverview = offers
          return SessionCostChip(state: state, costs: nil).makeView(in: context)
        },
        width: 200, height: 60)
    }

    @Test("The cost chip opens a fitted overview with accessible native rows")
    func overviewPopover() async throws {
      let session = chip(true, sections: [usage()])
      defer { session.close() }
      try session.clickControl(at: 0)
      await session.settleTasks()
      let table = try #require(
        session.popoverViews.compactMap { $0 as? NSTableView }.first {
          $0.accessibilityIdentifier() == "session-overview-table"
        })
      #expect(table.numberOfRows == 4)
      let scroll = try #require(table.enclosingScrollView)
      #expect(scroll.contentView.bounds.height >= table.rect(ofRow: 3).maxY)
      #expect(scroll.contentView.bounds.height < 260)
      let cost = try #require(table.view(atColumn: 0, row: 0, makeIfNecessary: false))
      #expect(cost.accessibilityIdentifier() == "session-overview-cost")
      #expect(cost.accessibilityValue() as? String == "$0.05")
    }

    @Test("A wide session docks its overview and gives the workspace precedence")
    func wideOverview() async throws {
      let suite = "overview-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      func showsDock(
        width: CGFloat, workspace: Bool = false, offered: Bool = true, resize: Bool = false
      ) async throws -> Bool {
        let conversation = NSView()
        let screen = OffscreenWindow(
          overviewWindow(conversation, defaults: defaults, inspector: workspace, offered: offered),
          width: width, height: 540)
        defer { screen.close() }
        await screen.settleTasks()
        let shown = try screen.shows("Session overview")
        if !workspace { #expect(conversation.frame.width == width - (shown ? 256 : 0)) }
        if resize {
          for newWidth: CGFloat in [1_279, 1_280] {
            screen.window.setContentSize(CGSize(width: newWidth, height: 540))
            await screen.settleTasks()
            let docked = try screen.shows("Session overview")
            #expect(docked == (newWidth >= 1_280))
            #expect(conversation.frame.width == newWidth - (docked ? 256 : 0))
          }
        }
        return shown
      }
      #expect(try await showsDock(width: 1_280, resize: true))
      #expect(try await !showsDock(width: 1_279))
      #expect(try await !showsDock(width: 1_280, workspace: true))
      #expect(try await !showsDock(width: 1_280, offered: false))
      defaults.set("closed", forKey: "omnigent:session-overview-docked")
      #expect(try await !showsDock(width: 1_280))
    }

    @Test("Workspace counts are accessible in the native overview when the host reports them")
    func changeRows() throws {
      func displayed(_ changes: ChangesList) throws -> [String: String] {
        let rows = SessionOverviewRow.rows(
          usage: SessionOverviewReading(nil), changes: changes,
          children: [], tags: [:], failure: nil)
        let screen = transcriptScreen(
          SessionOverviewTable(rows: rows).makeView(), width: 320, height: 180)
        defer { screen.close() }
        let table = try #require(screen.allViews.compactMap { $0 as? NSTableView }.first)
        var values: [String: String] = [:]
        for index in 0..<table.numberOfRows {
          let cell = try #require(table.view(atColumn: 0, row: index, makeIfNecessary: false))
          let label = try #require(cell.accessibilityLabel())
          values[label] = cell.accessibilityValue() as? String
        }
        return values
      }
      let counted = ChangesList(
        files: [
          ChangedFile(path: "a.swift", status: .modified, linesAdded: 10, linesRemoved: 4),
          ChangedFile(path: "b.swift", status: .created),
        ],
        totals: ChangeTotals(created: 1, modified: 1, linesAdded: 10, linesRemoved: 4))
      #expect(
        try displayed(counted) == [
          "Session cost": "Unavailable", "Files changed": "2", "Lines": "+10, \u{2212}4",
        ])
      let uncounted = ChangesList(
        files: [ChangedFile(path: "a.swift", status: .modified)], totals: ChangeTotals(modified: 1))
      #expect(try displayed(uncounted) == ["Session cost": "Unavailable", "Files changed": "1"])
      #expect(
        try displayed(ChangesList(files: [], totals: ChangeTotals())) == [
          "Session cost": "Unavailable"
        ])
    }

    @Test("the chip shows the session's cost only where the server offers the overview")
    func chipShows() throws {
      let offered = chip(true, sections: [usage()])
      defer { offered.close() }
      #expect(try offered.shows("$0.05"))
      let unknown = chip(true, sections: [])
      defer { unknown.close() }
      #expect(try unknown.shows("\u{2014}"))
      let off = chip(false, sections: [usage()])
      defer { off.close() }
      #expect(try !off.shows("$0.05"))
    }
  #endif
}
