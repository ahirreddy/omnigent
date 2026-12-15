#if os(iOS)
  import Testing
  import UIKit
  import OmnigentViewTesting
  @testable import OmnigentWorkspaceUI

  @MainActor @Suite("Mobile single-file diff", .serialized)
  struct MobileFileDiffTests {
    private func patch() -> FileDiff {
      let long = String(repeating: "source.界", count: 65)
      var hunks: [SampleDiffs.Hunk] = []
      for index in 0..<42 {
        let lines: [SampleDiffs.Line] = [
          .removed("old-\(index)"), .added("new-\(index)"), .context(long),
        ]
        hunks.append(.init(old: UInt64(index * 4 + 1), new: UInt64(index * 5 + 1), lines: lines))
      }
      return SampleDiffs.diff(path: "Sources/Example.swift", hunks: hunks)
    }

    @Test("The diff selects source, pans on both axes and keeps the same line when split")
    func resize() async throws {
      let screen = try InProcessWindow(
        view: DiffViewerView(diff: patch(), source: SampleWorkspaceDataSource()).makeView(),
        width: 393, height: 360)
      defer { screen.close() }
      await screen.settle()
      let view = try #require(screen.views(MobileFileDiffCollection.self).first)
      #expect(view.numberOfItems(inSection: 0) == 42 * 4)
      #expect(view.contentSize.width > view.bounds.width)
      let first = try #require(
        view.cellForItem(at: IndexPath(item: 1, section: 0)) as? MobileDiffCodeCell)
      let element = try #require(
        first.leading.accessibilityElements?.first as? UIAccessibilityElement)
      #expect(element.accessibilityLabel == "old-0" && element.accessibilityActivate())
      let editor = try #require(first.leading.editor)
      #expect(editor.isSelectable && !editor.isEditable)
      editor.selectedRange = NSRange(location: 0, length: 3)
      let selected = try #require(editor.selectedTextRange)
      #expect(editor.text(in: selected) == "old")
      let target = IndexPath(item: 12 * 4 + 1, section: 0)
      let before = try #require(view.layoutAttributesForItem(at: target))
      view.setContentOffset(CGPoint(x: 70, y: before.frame.minY + 3), animated: false)
      await screen.settle()
      #expect(view.contentOffset.x > 0)
      screen.window.frame.size.width = 930
      await screen.settle()
      #expect(view.numberOfItems(inSection: 0) == 42 * 3)
      #expect(view.contentOffset.x == 0)
      let paired = IndexPath(item: 12 * 3 + 1, section: 0)
      let after = try #require(view.layoutAttributesForItem(at: paired))
      #expect(abs(after.frame.minY + 3 - view.contentOffset.y) < 2)
      let cell = try #require(view.cellForItem(at: paired) as? MobileDiffCodeCell)
      #expect(cell.leading.editor == nil)
      #expect(screen.shows("old-12") && screen.shows("new-12"))
    }

    @Test(
      "Right-to-left unified code opens at its gutter and keeps the reader's horizontal position")
    func mirrored() async throws {
      let diff = DiffViewerView(diff: patch(), source: SampleWorkspaceDataSource())
      let root = diff.makeView()
      root.semanticContentAttribute = .forceRightToLeft
      diff.update(root)
      let screen = try InProcessWindow(view: root, width: 393, height: 360)
      defer { screen.close() }
      await screen.settle()
      let view = try #require(screen.views(MobileFileDiffCollection.self).first)
      let leading = view.contentSize.width - view.bounds.width
      #expect(leading > 100 && abs(view.contentOffset.x - leading) < 1)
      view.setContentOffset(CGPoint(x: leading - 100, y: 0), animated: false)
      try await screen.activate("Next change")
      await screen.settle(.milliseconds(300))
      #expect(abs(view.contentOffset.x - (leading - 100)) < 1)
    }

    @Test("Next and previous change reveal and identify the matching hunk")
    func navigate() async throws {
      let screen = try InProcessWindow(
        view: DiffViewerView(diff: patch(), source: SampleWorkspaceDataSource()).makeView(),
        width: 430, height: 380)
      defer { screen.close() }
      await screen.settle()
      let view = try #require(screen.views(MobileFileDiffCollection.self).first)
      try await screen.activate("Next change")
      try await screen.activate("Next change")
      await screen.settle(.milliseconds(300))
      let header = try #require(view.layoutAttributesForItem(at: IndexPath(item: 4, section: 0)))
      #expect(abs(view.contentOffset.y - header.frame.minY) < 1)
      #expect(screen.shows("Change 2 of 42"))
      try await screen.activate("Previous change")
      await screen.settle(.milliseconds(300))
      #expect(view.contentOffset.y == 0 && screen.shows("Change 1 of 42"))
    }
  }
#endif
