#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentWorkspaceUI

  @MainActor @Suite("Changed file header", .serialized)
  struct DiffHeaderUpdateTests {
    @Test("The open diff updates its existing header when its hunks change")
    func liveChanges() async throws {
      let source = SampleWorkspaceDataSource()
      var diff = WorkspaceSamples.libDiff
      let view = DiffViewerView(diff: diff, source: source).makeView()
      let screen = OffscreenWindow(view, width: 360, height: 420)
      defer { screen.close() }
      let header = try #require(screen.allViews.compactMap { $0 as? MacDiffHeaderView }.first)
      let buttons = try #require(header.subviews.compactMap { $0 as? NSSegmentedControl }.first)
      let labels = header.subviews.compactMap { $0 as? NSTextField }
      let path = try #require(labels.first { $0.stringValue == diff.path })
      #expect(path.isSelectable)
      #expect(buttons.toolTip(forSegment: 1) == "Next change")
      let modes = try #require(
        header.subviews.compactMap { $0 as? NSPopUpButton }.first { !$0.pullsDown })
      #expect(modes.accessibilityLabel() == "Layout")
      for _ in 0..<2 {
        let frame = buttons.convert(buttons.bounds, to: screen.host)
        try screen.click(CGPoint(x: frame.maxX - frame.width / 4, y: frame.midY))
        await flush(screen)
      }
      #expect(labels.contains { $0.stringValue == "Change 2 of \(diff.hunks.count)" })
      diff.hunks = Array(diff.hunks.prefix(1))
      diff.added = 7
      DiffViewerView(diff: diff, source: source).update(view)
      #expect(await settle(screen) { labels.contains { $0.stringValue == "Change 1 of 1" } })
      #expect(screen.allViews.contains { $0 === header })
      #expect(labels.contains { $0.stringValue.hasPrefix("+7 ") })
      diff.hunks.removeAll()
      DiffViewerView(diff: diff, source: source).update(view)
      #expect(await settle(screen) { !buttons.isEnabled })
      #expect(labels.contains { $0.stringValue == "No changes" })
    }

    @Test(
      "The file menu follows the reading direction at compact and wide sizes",
      arguments: [340.0, 900.0])
    func headerDirection(width: CGFloat) throws {
      func positions(_ direction: NSUserInterfaceLayoutDirection) throws -> (
        menu: CGFloat, arrows: CGFloat
      ) {
        let diff = DiffViewerView(
          diff: WorkspaceSamples.libDiff, source: SampleWorkspaceDataSource())
        let view = diff.makeView()
        view.userInterfaceLayoutDirection = direction
        diff.update(view)
        let screen = OffscreenWindow(view, width: width, height: 420)
        defer { screen.close() }
        let header = try #require(screen.allViews.compactMap { $0 as? MacDiffHeaderView }.first)
        let menu = try #require(
          header.subviews.compactMap { $0 as? NSPopUpButton }.first { $0.pullsDown })
        let arrows = try #require(header.subviews.compactMap { $0 as? NSSegmentedControl }.first)
        #expect(header.bounds.contains(menu.frame))
        #expect(header.bounds.contains(arrows.frame))
        return (menu.frame.midX, arrows.frame.midX)
      }
      let left = try positions(.leftToRight)
      let right = try positions(.rightToLeft)
      #expect(left.menu > left.arrows)
      #expect(right.menu < right.arrows)
      #expect(abs(left.menu + right.menu - width) <= 1)
    }

    @Test("Switching changed-file documents replaces the path and its file actions")
    func switchDocument() async throws {
      let source = SampleWorkspaceDataSource()
      let browser = WorkspaceBrowserModel(source: source)
      var downloads: [String] = []
      var actions = WorkspaceActions.none
      actions.download = { downloads.append($0) }
      let screen = OffscreenWindow(
        WorkspaceDocumentView(model: browser, actions: actions).makeView(), width: 340, height: 450)
      defer { screen.close() }
      for diff in [WorkspaceSamples.libDiff, WorkspaceSamples.mainDiff, WorkspaceSamples.libDiff] {
        await browser.open(.diff(path: diff.path))
        #expect(
          await settle(screen) {
            screen.allViews.compactMap { $0 as? MacDiffHeaderView }.contains { header in
              header.subviews.compactMap { $0 as? NSTextField }.contains {
                $0.stringValue == diff.path
              }
            }
          })
        let header = try #require(screen.allViews.compactMap { $0 as? MacDiffHeaderView }.first)
        let options = try #require(
          header.subviews.compactMap { $0 as? NSPopUpButton }.first { $0.pullsDown })
        #expect(options.accessibilityLabel() == "File actions")
        let rect = options.convert(options.bounds, to: screen.host)
        let menu = try screen.openMenu(CGPoint(x: rect.midX, y: rect.midY))
        try screen.choose("Download…", in: menu)
        #expect(downloads.last == diff.path)
      }
      #expect(downloads.count == 3)
    }
  }
#endif
