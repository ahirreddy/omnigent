#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  @testable import OmnigentWorkspaceUI
  import Testing

  /// Diff navigation, layout switching, and hunk stepping.
  @MainActor
  @Suite("Diff viewer", .serialized)
  struct DiffViewerTests {
    private func hosted(
      _ diff: FileDiff = WorkspaceSamples.libDiff, mode: DiffLayoutMode = .unified,
      width: CGFloat = 900
    ) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        DiffViewerView(
          diff: diff, mode: mode, source: SampleWorkspaceDataSource(), actions: .none
        ).makeView(),
        width: width, height: 420)
    }

    private func navigationButton(
      _ screen: OffscreenWindow<NSView>, next: Bool
    ) throws -> CGPoint {
      let group = try #require(screen.segmentedPickers.first)
      let frame = group.convert(group.bounds, to: screen.host)
      let half = frame.width / 4
      return CGPoint(x: next ? frame.maxX - half : frame.minX + half, y: frame.midY)
    }

    @Test("hunk navigation steps forward and backward via buttons and keys")
    func navigation() async throws {
      let screen = hosted()
      defer { screen.close() }
      let total = WorkspaceSamples.libDiff.hunks.count
      #expect(total >= 2)
      #expect(try screen.shows("\(total) changes"))
      try screen.click(try navigationButton(screen, next: true))
      await flush(screen)
      #expect(try screen.shows("Change 1 of \(total)"))
      try screen.click(try navigationButton(screen, next: true))
      await flush(screen)
      #expect(try screen.shows("Change 2 of \(total)"))
      try screen.click(try navigationButton(screen, next: false))
      await flush(screen)
      #expect(try screen.shows("Change 1 of \(total)"))

      try screen.click(CGPoint(x: 400, y: 200))
      await flush(screen)
      try screen.press(keyCode: 45, characters: "n")
      await flush(screen)
      #expect(try screen.shows("Change 2 of \(total)"))
      try screen.press(keyCode: 35, characters: "p")
      await flush(screen)
      #expect(try screen.shows("Change 1 of \(total)"))
    }

    @Test("automatic layout resolves by width; explicit modes stay fixed")
    func layouts() {
      #expect(DiffLayoutMode.automatic.resolved(width: 859) == .unified)
      #expect(DiffLayoutMode.automatic.resolved(width: 860) == .split)
      #expect(DiffLayoutMode.unified.resolved(width: 2_000) == .unified)
      #expect(DiffLayoutMode.split.resolved(width: 100) == .split)
    }

    @Test("the layout menu switches between unified and side-by-side rows")
    func layoutMenu() async throws {
      let screen = hosted(mode: .unified, width: 1_000)
      defer { screen.close() }
      let picker = try #require(screen.popUps.first { $0.numberOfItems == 3 })
      let scroll = try #require(screen.allViews.compactMap { $0 as? MacFileDiffScroll }.first)
      let table = try #require(scroll.documentView as? NSTableView)
      let unifiedRows = table.numberOfRows
      try screen.choose("Side by Side", in: try #require(picker.menu))
      await flush(screen)
      #expect(table.numberOfRows == WorkspaceSamples.libDiff.splitRows.count)
      #expect(table.numberOfRows != unifiedRows)
    }

    @Test("hunk navigator clamps at boundaries and formats counts")
    func navigator() {
      var navigator = HunkNavigator(total: 2)
      #expect(navigator.label == "2 changes")
      #expect(navigator.previous() == 0)
      #expect(navigator.next() == 1)
      #expect(navigator.next() == 1)
      #expect(navigator.label == "Change 2 of 2")
      var none = HunkNavigator(total: 0)
      #expect(none.label == "No changes" && none.next() == nil && none.previous() == nil)
    }
  }

  /// Stacked diff collapse/expand and file jump menu.
  @MainActor
  @Suite("Stacked diff", .serialized)
  struct StackedDiffTests {
    private let files = [
      WorkspaceSamples.mainDiff, WorkspaceSamples.addedDiff, WorkspaceSamples.tooLargeDiff,
    ]

    private func hosted(_ files: [FileDiff]) -> OffscreenWindow<NSView> {
      OffscreenWindow(StackedDiffView(files: files).makeView(), width: 620, height: 520)
    }

    private func collapseAll(_ screen: OffscreenWindow<NSView>) throws -> CGRect {
      let button = try #require(
        screen.appKitButtons.first {
          $0.accessibilityIdentifier() == "workspace.diff.collapseAll"
        })
      return button.convert(button.bounds, to: screen.host)
    }

    private func headers(_ screen: OffscreenWindow<NSView>) -> [CGRect] {
      screen.controlFrames.filter { $0.minY > 20 && $0.height < 60 && $0.width > 400 }
    }

    @Test("Collapse All toggles every file, and clicking one header collapses only that file")
    func collapseAndExpand() async throws {
      let screen = hosted(files)
      defer { screen.close() }
      let open = headers(screen)
      try #require(open.count >= 2)
      let button = try collapseAll(screen)
      try screen.click(CGPoint(x: button.midX, y: button.midY))
      await flush(screen)
      #expect(headers(screen)[1].minY < open[1].minY)
      try screen.click(CGPoint(x: button.midX, y: button.midY))
      await flush(screen)
      #expect(headers(screen)[1].minY == open[1].minY)

      try screen.click(CGPoint(x: open[0].midX, y: open[0].midY))
      await flush(screen)
      let oneShut = headers(screen)
      #expect(oneShut[1].minY < open[1].minY && oneShut[0].minY == open[0].minY)
    }

    @Test("jumping to a collapsed file from the file menu re-expands it")
    func jumpMenu() async throws {
      let screen = hosted(files)
      defer { screen.close() }
      let button = try collapseAll(screen)
      try screen.click(CGPoint(x: button.midX, y: button.midY))
      await flush(screen)
      let collapsed = headers(screen)
      let menu = try screen.menu(ofPopUp: 0)
      #expect(menu.items.dropFirst().map(\.title) == files.map(\.path))
      try screen.choose(WorkspaceSamples.mainDiff.path, in: menu)
      await flush(screen)
      #expect(headers(screen)[1].minY > collapsed[1].minY)
    }
  }
#endif
