#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  struct PullRequestCheckOutlineTests {
    @Test func refreshingAnExpandedMatrixPreservesItsKeyboardDestination() async throws {
      let existing = (0..<200).map { index in
        PullRequestCheckGroup.Run(
          name: "Build \(index)", url: URL(string: "https://example.test/run/\(index)"))
      }
      var destination: URL?
      func section(_ runs: [PullRequestCheckGroup.Run]) -> PullRequestSummaryView {
        var state = PullRequestFixture.detail
        state.checks = [.init(bucket: .passed, count: runs.count, runs: runs)]
        return PullRequestSummaryView(state: state, extras: .init(), open: { destination = $0 })
      }
      let host = section(existing).makeView(in: .init())
      let screen = OffscreenWindow(host, width: 500, height: 300)
      defer { screen.close() }
      let outline = try #require(screen.allViews.compactMap { $0 as? PullRequestOutlineView }.first)
      #expect(screen.window.makeFirstResponder(outline))
      outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
      try screen.press(keyCode: 49, characters: " ")
      await screen.settleTasks()
      #expect(outline.numberOfRows == 201 && outline.isItemExpanded(outline.item(atRow: 0)))
      let target = existing[158]
      outline.selectRowIndexes(IndexSet(integer: 159), byExtendingSelection: false)
      outline.scrollRowToVisible(159)
      await screen.settleTasks()
      let visibleCells = screen.allViews.compactMap { $0 as? CheckOutlineCell }
      #expect(visibleCells.count < 45)
      #expect(visibleCells.contains { $0.accessibilityLabel() == target.name })
      section([.init(name: "New job", url: nil)] + existing).update(host, in: .init())
      await screen.settleTasks()
      #expect(outline.selectedRow == 160)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(destination == target.url)
    }
    @Test func aFinishedRunKeepsFocusWhenItsBucketDisappears() async throws {
      let target = PullRequestCheckGroup.Run(
        name: "Build", url: URL(string: "https://example.test/run/1"))
      let sibling = PullRequestCheckGroup.Run(
        name: "Build", url: URL(string: "https://example.test/run/2"))
      var opened: URL?
      func section(_ groups: [PullRequestCheckGroup]) -> PullRequestSummaryView {
        var state = PullRequestFixture.detail
        state.checks = groups
        return PullRequestSummaryView(state: state, extras: .init(), open: { opened = $0 })
      }
      let host = section([
        .init(bucket: .pending, count: 1, runs: [target]),
        .init(bucket: .passed, count: 1, runs: [sibling]),
      ]).makeView(in: .init())
      let screen = OffscreenWindow(host, width: 350, height: 220)
      defer { screen.close() }
      let outline = try #require(screen.allViews.compactMap { $0 as? PullRequestOutlineView }.first)
      #expect(screen.window.makeFirstResponder(outline))
      for row in [0, 2] {
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        try screen.press(keyCode: 49, characters: " ")
        await screen.settleTasks()
      }
      outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
      section([.init(bucket: .passed, count: 2, runs: [sibling, target])]).update(host, in: .init())
      await screen.settleTasks()
      #expect(outline.selectedRow == 2)
      try screen.press(keyCode: 36, characters: "\r")
      #expect(opened == target.url)
    }

  }
#endif
