#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("Composer pull request previews", .serialized)
  struct MobileComposerPullRequestPreviewTests {
    private func request(_ number: Int) -> PullRequestSummary {
      PullRequestSummary(
        id: "request-\(number)", number: number, title: "Change \(number)", repo: "owner/repo",
        url: "https://example.test/p/\(number)", status: .running)
    }

    @Test(
      "Pressing the PR chip in Chat or CLI opens the Pull Requests tab", arguments: [false, true])
    func opensTab(cli: Bool) async throws {
      var tray = ComposerTray(pullRequest: "#12")
      tray.pullRequestPreview = [request(12)]
      let state = ComposerViewState(tray: tray)
      var opened: [String] = []
      var actions = ComposerActions(send: {})
      actions.extras.indicators.openPullRequests = { opened.append("tab") }
      actions.extras.indicators.openPullRequest = { opened.append($0) }
      let screen = try InProcessWindow(
        Group {
          if cli {
            CLIStatusLine(
              state: state, actions: actions, warnings: [], showsWarnings: .constant(false))
          } else {
            ComposerView(draft: .constant("Working draft"), state: state, actions: actions)
          }
        }, width: 940, height: 720, horizontalSizeClass: .regular)
      defer { screen.close() }
      try await screen.activate("composer-pull-requests")
      #expect(opened == ["tab"])
      #expect(screen.controller.presentedViewController == nil)
    }

    @Test("The preview reuses its visible rows and opens the latest URL for a changed review")
    func liveRows() async throws {
      var requests = (0..<200).map(request)
      var opened: [String] = []
      var prefix = "first"
      var enabled = true
      func preview() -> some View {
        let action: @MainActor (String) -> Void = { [prefix] in opened.append(prefix + $0) }
        return ComposerPullRequestPreview(pullRequests: requests, open: enabled ? action : nil)
      }

      let host = UIHostingController(rootView: preview())
      let screen = try InProcessWindow(controller: host, width: 420, height: 550)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(MobileComposerPullRequestTable.self).first)
      #expect(table.numberOfRows(inSection: 0) == 200 && table.visibleCells.count < 20)
      #expect(table.bounds.height <= 320 && table.bounds.height > 200)
      let path = IndexPath(row: 100, section: 0)
      table.scrollToRow(at: path, at: .top, animated: false)
      await screen.settle()
      let first = try #require(table.cellForRow(at: path) as? MobileComposerPullRequestCell)
      #expect(first.accessibilityActivate())
      #expect(opened == ["first" + requests[100].url])

      requests[100].url += "/updated"
      requests[100].status = .merged
      requests[100].title = "Updated title"
      prefix = "second"
      host.rootView = preview()
      await screen.settle()
      #expect(table.cellForRow(at: path) === first)
      #expect(first.accessibilityLabel == "owner/repo #100, Merged, Updated title")
      table.tableView(table, performPrimaryActionForRowAt: path)
      #expect(opened.last == "second" + requests[100].url)

      let offset = table.rectForRow(at: path).minY - table.contentOffset.y
      requests.insert(request(220), at: 0)
      enabled = false
      host.rootView = preview()
      await screen.settle()
      let moved = IndexPath(row: 101, section: 0)
      let cell = try #require(table.cellForRow(at: moved) as? MobileComposerPullRequestCell)
      #expect(abs(table.rectForRow(at: moved).minY - table.contentOffset.y - offset) < 1)
      #expect(cell.accessibilityIdentifier == "composer-pr-request-100")
      #expect(cell.accessibilityTraits.contains(.notEnabled) && !cell.accessibilityActivate())
      #expect(!table.tableView(table, canPerformPrimaryActionForRowAt: moved))
      table.tableView(table, performPrimaryActionForRowAt: moved)
      #expect(opened.count == 2)
    }

    @Test("Small previews fit their contents and mirror repository and status at larger text sizes")
    func sizing() async throws {
      var request = request(12)
      request.numberPrefix = "!"
      func preview(_ size: DynamicTypeSize, rtl: Bool) -> some View {
        ComposerPullRequestPreview(pullRequests: [request])
          .environment(\.dynamicTypeSize, size)
          .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
          .fixedSize(horizontal: false, vertical: true)
      }
      let host = UIHostingController(rootView: preview(.medium, rtl: false))
      let screen = try InProcessWindow(controller: host, width: 375, height: 500)
      defer { screen.close() }
      await screen.settle()
      let table = try #require(screen.views(MobileComposerPullRequestTable.self).first)
      let small = table.bounds.height
      #expect(small >= 44 && small < 120)
      host.rootView = preview(.accessibility3, rtl: true)
      await screen.settle()
      #expect(table.bounds.height > small && table.bounds.height <= 320)
      let cell = try #require(table.visibleCells.first as? MobileComposerPullRequestCell)
      let labels = cell.face.subviews.compactMap { $0 as? UILabel }
      let repository = try #require(labels.first { $0.text == "owner/repo !12" })
      let status = try #require(labels.first { $0.text == request.status.title })
      #expect(repository.frame.minX >= status.frame.maxX)
      #expect(cell.accessibilityLabel?.contains("owner/repo !12") == true)
    }
  }
#endif
