import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  @testable import OmnigentUITestSupport
#else
  import UIKit
#endif

@Suite("Native pull request commit history")
@MainActor
struct PullRequestCommitHistoryTests {
  private func commit(_ id: Int, title: String = "") -> PullRequestCommitRow {
    PullRequestCommitRow(
      sha: String(id, radix: 16) + "abcdef01", title: title, author: "Author \(id)", date: nil,
      headOf: nil)
  }

  @Test("A missing title uses the full SHA and Command-open falls back to the normal patch")
  func commandFallback() {
    let row = commit(15)
    var opened: [String] = []
    let history = PullRequestCommitHistory(rows: [row], open: { opened.append($0) }, openInTab: nil)
    #expect(row.historyLabel(now: .now) == "fabcdef01, fabcdef, Author 15")
    history.activate(row.sha, newTab: true)
    let disabled = PullRequestCommitHistory(
      rows: [row], open: nil, openInTab: { opened.append($0) })
    disabled.activate(row.sha, newTab: true)
    #expect(opened == [row.sha])
  }

  #if os(macOS)
    private func list(_ source: PullRequestCommitHistory, query: String = "")
      -> PullRequestCommitsList
    {
      var state = PullRequestCommitsState()
      state.commits = source.rows
      state.query = query
      var actions = PullRequestChangesActions()
      actions.openCommit = source.open
      actions.openCommitInTab = source.openInTab
      return PullRequestCommitsList(state: state, actions: actions)
    }

    @Test("The mounted table reuses visible cards and keeps the current patch and tab actions")
    func mountedHistory() throws {
      var rows = (0..<250).map { commit($0, title: "Commit \($0)") }
      var calls: [String] = []
      let history = PullRequestCommitHistory(
        rows: rows, open: { calls.append($0) }, openInTab: { calls.append("tab " + $0) })
      let host = list(history).makeView(in: .init())
      let screen = OffscreenWindow(
        host, width: 360, height: 360)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? MacCommitHistoryTable }.first)
      let first = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacCommitHistoryCell)
      let card = first.card
      #expect(table.numberOfRows == 250)
      #expect(screen.allViews.filter { $0 is MacCommitHistoryCell }.count < 30)
      #expect(first.accessibilityPerformPress())
      let menu = try #require(first.menu(for: NSEvent()))
      menu.performActionForItem(at: 0)
      #expect(calls == [rows[0].sha, "tab " + rows[0].sha])
      rows[0].title = "Updated"
      let next = PullRequestCommitHistory(
        rows: rows, open: { calls.append("new " + $0) }, openInTab: nil)
      list(next).update(host, in: .init())
      screen.settle()
      #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === first)
      #expect(first.card === card && first.accessibilityLabel()?.contains("Updated") == true)
      #expect(first.accessibilityCustomActions()?.isEmpty != false)
      table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
      let enter = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: 0, windowNumber: screen.window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
      table.keyDown(with: enter)
      #expect(calls.last == "new " + rows[1].sha)
      let filtered = PullRequestCommitHistory(rows: rows, open: nil, openInTab: nil)
      list(filtered, query: "Commit 249").update(host, in: .init())
      screen.settle()
      let remaining = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? MacCommitHistoryCell)
      #expect(
        table.numberOfRows == 1 && remaining.accessibilityLabel()?.contains("Commit 249") == true)
      #expect(!remaining.accessibilityPerformPress())
    }
  #else
    @Test("Reusable UIKit rows open the current commit and expose current context actions")
    func mobileHistory() throws {
      let controller = MobileCommitHistoryController(style: .plain)
      let row = commit(12, title: "Fix search")
      var calls: [String] = []
      let source = PullRequestCommitHistory(
        rows: [row], open: { calls.append($0) }, openInTab: { calls.append("tab " + $0) })
      controller.update(source, environment: NativeViewContext())
      var enlarged = NativeViewContext()
      enlarged.dynamicTypeSize = CatalogTextSize.accessibility3.native
      #expect(
        PullRequestCommitCard.Style(enlarged).rowHeight
          > PullRequestCommitCard.Style(.init()).rowHeight)
      let path = IndexPath(row: 0, section: 0)
      let table = try #require(controller.tableView)
      let cell = try #require(
        controller.tableView(table, cellForRowAt: path) as? MobileCommitHistoryCell)
      #expect(cell.accessibilityLabel == "Fix search, cabcdef, Author 12")
      #expect(cell.accessibilityCustomActions?.count == 1)
      controller.tableView(table, didSelectRowAt: path)
      #expect(cell.accessibilityActivate() && calls == [row.sha, row.sha])
      #expect(
        controller.tableView(table, contextMenuConfigurationForRowAt: path, point: .zero) != nil)
      let disabled = PullRequestCommitHistory(rows: [row], open: nil, openInTab: nil)
      controller.update(disabled, environment: NativeViewContext())
      cell.show(row, style: .init(.init()), history: disabled, now: .now)
      #expect(cell.accessibilityCustomActions == nil && !cell.accessibilityActivate())
      #expect(controller.tableView(table, willSelectRowAt: path) == nil)
    }
  #endif

  @Test("Status rows preserve retry and limit notes, and only choices submit a revision")
  func sinceStatusRows() {
    var state = PullRequestChangesSinceState()
    state.limitNote = "Showing the first 250 commits"
    state.error = "Unavailable"
    state.isLoading = true
    let options = PullRequestSinceOptions(state)
    #expect(options.count == 4)
    #expect(options[0].isCurrent(nil))
    #expect(options[1].label == state.limitNote)
    #expect(options[2].label == "Unavailable Open this list again to retry.")
    #expect(options[3] == .loading)
    var selected: [String?] = []
    for index in 0..<options.count { options[index].choose { selected.append($0) } }
    #expect(selected == [nil])
  }

  #if os(macOS)
    @Test("Opening Changes since loads the history and choosing a row dismisses the popover")
    func sincePopover() async throws {
      let row = commit(11, title: "Update")
      var state = PullRequestChangesSinceState()
      state.commits = [row]
      var loads = 0
      var revisions: [String?] = []
      var actions = PullRequestChangesActions()
      actions.openSince = { loads += 1 }
      actions.setSince = { revisions.append($0) }
      let screen = OffscreenWindow(
        PullRequestChangesSincePicker(state: state, actions: actions).makeView(in: .init()),
        width: 360, height: 120)
      defer { screen.close() }
      try screen.clickControl(at: 0)
      await screen.settleTasks()
      let table = try #require(
        screen.popoverViews.compactMap { $0 as? MacCommitHistoryTable }.first)
      #expect(loads == 1)
      let cell = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacPullRequestSinceCell)
      try screen.clickInPopover(cell)
      await screen.settleTasks()
      #expect(revisions == [row.sha])
      #expect(screen.popoverWindow == nil)
    }

    @Test("The Changes since popover recycles options and submits the current revision or base")
    func mountedSinceChoices() throws {
      var state = PullRequestChangesSinceState()
      state.commits = (0..<250).map { commit($0, title: "Change \($0)") }
      state.limitNote = "History limited to 250"
      state.commits[249].headOf = "Head of #18"
      let last = state.commits[249]
      state.selected = last.sha
      var revisions: [String?] = []
      let host = MacPullRequestSinceList(state: state, select: { revisions.append($0) }).makeView()
      let screen = OffscreenWindow(
        host, width: 360,
        height: 320)
      defer { screen.close() }
      let table = try #require(screen.allViews.compactMap { $0 as? MacCommitHistoryTable }.first)
      #expect(table.numberOfRows == 252)
      #expect(screen.allViews.filter { $0 is MacPullRequestSinceCell }.count < 30)
      let base = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacPullRequestSinceCell)
      let note = try #require(
        table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? MacPullRequestSinceCell)
      #expect(!note.accessibilityPerformPress())
      #expect(base.accessibilityPerformPress())
      table.scrollRowToVisible(251)
      screen.settle()
      let cell = try #require(
        table.view(atColumn: 0, row: 251, makeIfNecessary: false) as? MacPullRequestSinceCell)
      #expect(cell.isAccessibilitySelected())
      #expect(cell.accessibilityLabel() == "Head of #18, \(last.shortSha), Change 249")
      #expect(cell.accessibilityPerformPress())
      host.apply(
        MacPullRequestSinceList(
          state: state, select: { _ in revisions.append("updated") }), in: .init())
      screen.settle()
      table.activate?(251, false)
      #expect(revisions == [nil, last.sha, "updated"])
      state.commits.removeAll()
      host.apply(
        MacPullRequestSinceList(state: state, select: { revisions.append($0) }), in: .init())
      #expect(table.delegate?.tableView?(table, heightOfRow: 251) == table.rowHeight)
      #expect(table.delegate?.tableView?(table, shouldSelectRow: 251) == false)
      #expect(table.delegate?.tableView?(table, typeSelectStringFor: nil, row: 251) == nil)
      #expect(table.delegate?.tableView?(table, viewFor: nil, row: 251) == nil)
      table.activate?(251, false)
      #expect(revisions.count == 3)
    }
  #else
    @Test("The UIKit chooser keeps its current revision, label and primary action after reuse")
    func mobileSinceChoices() throws {
      let controller = MobilePullRequestSinceList.Controller(style: .plain)
      var state = PullRequestChangesSinceState()
      state.commits = [commit(10, title: "Revise")]
      state.selected = state.commits[0].sha
      var selected: [String?] = []
      let style = PullRequestSinceOptions.Style(.init())
      controller.update(state, style: style, select: { selected.append($0) })
      let table = try #require(controller.tableView)
      let path = IndexPath(row: 1, section: 0)
      let cell = controller.tableView(table, cellForRowAt: path)
      #expect(cell.accessibilityLabel == "aabcdef, Revise")
      #expect(cell.accessibilityTraits.contains(.selected))
      controller.tableView(table, performPrimaryActionForRowAt: path)
      state.error = "Refresh failed"
      state.selected = nil
      controller.update(state, style: style, select: { selected.append($0) })
      #expect(!controller.tableView(table, canPerformPrimaryActionForRowAt: path))
      controller.tableView(table, performPrimaryActionForRowAt: path)
      controller.tableView(table, performPrimaryActionForRowAt: IndexPath(row: 0, section: 0))
      #expect(selected == [state.commits[0].sha, nil])
    }
  #endif
}
