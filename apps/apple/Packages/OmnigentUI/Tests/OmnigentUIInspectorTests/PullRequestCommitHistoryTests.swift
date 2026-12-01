import SwiftUI
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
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
      let screen = OffscreenWindow(
        list(history), width: 360, height: 360)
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
      screen.host.rootView = list(next)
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
      screen.host.rootView = list(filtered, query: "Commit 249")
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
      controller.update(source, environment: EnvironmentValues())
      var enlarged = EnvironmentValues()
      enlarged.dynamicTypeSize = .accessibility3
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
      controller.update(disabled, environment: EnvironmentValues())
      cell.show(row, style: .init(.init()), history: disabled, now: .now)
      #expect(cell.accessibilityCustomActions == nil && !cell.accessibilityActivate())
      #expect(controller.tableView(table, willSelectRowAt: path) == nil)
    }
  #endif
}
