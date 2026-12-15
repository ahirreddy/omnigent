import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Native linked pull requests")
struct NativeLinkedRequestListTests {
  private func request(_ number: Int) -> PullRequestSummary {
    PullRequestSummary(
      id: "request-\(number)", number: number, title: "Change \(number)", repo: "owner/repo",
      url: "https://example.test/p/\(number)", status: .open, detail: "feature → main")
  }

  @Test("Badge text and spoken counts preserve partial and offline results")
  func badges() {
    var extras = PullRequestRowExtras()
    extras.checksUnavailable = true
    extras.pending = 2
    #expect(
      LinkedPullRequestBadge.badges(extras, now: .now).map(\.text) == ["Checks unavailable", "2"])
    extras.offline = .init(title: "Host offline", hint: "Last synced yesterday")
    extras.failing = 1
    let values = LinkedPullRequestBadge.badges(extras, now: .now)
    #expect(values.map(\.text) == ["Host offline", "1", "2"])
    #expect(values[0].help == "Last synced yesterday")
    #expect(values.compactMap(\.spoken) == ["1 failed", "2 pending"])
  }

  @Test("The panel recycles rows, updates live checks and dispatches the current row's menu")
  func mounted() async throws {
    var requests = (0..<100).map(request)
    var extras = PullRequestPanelExtras()
    var selected: [String] = []
    var opened: [URL] = []
    var unlinked: [String] = []
    extras.actions.select = { selected.append($0) }
    extras.actions.unlink = { unlinked.append($0) }
    var badges = PullRequestRowExtras()
    badges.failing = 1
    extras.rows[requests[0].url] = badges
    func panel() -> PullRequestsPanel {
      PullRequestsPanel(
        state: .loaded(requests, synced: true), extras: extras, open: { opened.append($0) },
        refresh: nil)
    }
    try await exercise(panel: panel) {
      badges.failing = 0
      badges.pending = 3
      extras.rows[requests[0].url] = badges
      requests[0].title = "Updated request"
    }
    #expect(selected == [requests[0].url, requests[80].url])
    #if os(macOS)
      #expect(opened.first?.absoluteString == requests[0].url && unlinked == [requests[0].url])
    #endif
  }

  #if os(macOS)
    private func exercise(panel: () -> PullRequestsPanel, update: () -> Void) async throws {
      let host = panel().makeView()
      let screen = OffscreenWindow(host, width: 520, height: 320)
      defer { screen.close() }
      await screen.settleTasks()
      let table = try #require(screen.allViews.compactMap { $0 as? LinkedRequestTable }.first)
      let first = try #require(
        table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? MacLinkedRequestCell)
      let primary = first.primary
      #expect(
        table.numberOfRows == 100
          && screen.allViews.filter { $0 is MacLinkedRequestCell }.count < 30)
      #expect(primary.accessibilityLabel()?.contains("1 failed") == true)
      primary.performClick(nil)
      let menu = try #require(first.menu(for: NSEvent()))
      #expect(
        menu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
          "Open in GitHub", "Copy PR Link", "Unlink PR",
        ])
      menu.performActionForItem(at: 0)
      menu.performActionForItem(at: menu.numberOfItems - 1)
      update()
      panel().update(host, in: .init())
      await screen.settleTasks()
      #expect(table.view(atColumn: 0, row: 0, makeIfNecessary: false) === first)
      #expect(
        primary.accessibilityLabel()?.contains("Updated request") == true
          && primary.accessibilityLabel()?.contains("3 pending") == true)
      table.scrollRowToVisible(80)
      await screen.settleTasks()
      let later = try #require(
        table.view(atColumn: 0, row: 80, makeIfNecessary: false) as? MacLinkedRequestCell)
      later.primary.performClick(nil)
    }
  #else
    private func exercise(panel: () -> PullRequestsPanel, update: () -> Void) async throws {
      var context = NativeViewContext()
      context.layoutWidth = .compact
      let host = panel().makeView(in: context)
      let screen = try InProcessWindow(
        view: host, width: 340, height: 420, horizontalSizeClass: .compact)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(
        screen.views(UITableView.self).first { $0.delegate is MobileLinkedRequestController })
      let path = IndexPath(row: 0, section: 0)
      let first = try #require(table.cellForRow(at: path) as? MobileLinkedRequestCell)
      let primary = first.primary
      #expect(table.numberOfRows(inSection: 0) == 100 && table.visibleCells.count < 30)
      #expect(primary.accessibilityLabel?.contains("1 failed") == true)
      primary.sendActions(for: .touchUpInside)
      #expect(
        first.more.menu?.children.map(\.title) == ["Open in GitHub", "Copy PR Link", "Unlink PR"])
      update()
      panel().update(host, in: context)
      await screen.settle()
      #expect(table.cellForRow(at: path) === first)
      #expect(
        primary.accessibilityLabel?.contains("Updated request") == true
          && primary.accessibilityLabel?.contains("3 pending") == true)
      table.scrollToRow(at: IndexPath(row: 80, section: 0), at: .middle, animated: false)
      await screen.settle()
      let later = try #require(
        table.cellForRow(at: IndexPath(row: 80, section: 0)) as? MobileLinkedRequestCell)
      later.primary.sendActions(for: .touchUpInside)
    }
  #endif
}
