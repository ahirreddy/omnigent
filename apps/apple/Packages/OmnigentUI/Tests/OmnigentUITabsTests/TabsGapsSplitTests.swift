#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Tabs: the split divider and small gaps", .serialized)
  @MainActor
  struct TabsGapsSplitTests {
    private let split = TabSplitState(leadingID: "one", trailingID: "two", focused: .leading)

    private func view(_ actions: TabActions) -> OffscreenWindow<AnyView> {
      let content = TabSplitView(split: split, actions: actions) { _ in Color.clear }
        .frame(width: 900, height: 400)
      return OffscreenWindow(AnyView(content), width: 900, height: 400)
    }

    @Test("Resizing a mixed-axis workspace reuses its native grips and leaves pane clicks alone")
    func nativeGripLayout() throws {
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      let overlay = WorkspaceDividerOverlay(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
      let screen = OffscreenWindow(Color.clear, width: 1200, height: 600)
      defer { screen.close() }
      screen.host.addSubview(overlay)
      func hit(_ point: CGPoint) -> NSView? {
        overlay.hitTest(overlay.convert(point, to: screen.host))
      }
      var adjustments: [[Int]] = []
      var fractions: [Double] = []
      func update(_ layout: WorkspaceDividerLayout) {
        overlay.update(
          layout, color: .black, drag: { _, _ in },
          commit: { path, fraction in
            adjustments.append(path)
            fractions.append(fraction)
          })
      }

      update(.tiled(tree))
      let vertical = try #require(hit(CGPoint(x: 450, y: 50)) as? WorkspaceDividerGrip)
      let horizontal = try #require(
        hit(CGPoint(x: 700, y: 200)) as? WorkspaceDividerGrip)
      #expect(vertical !== horizontal)
      #expect(hit(CGPoint(x: 70, y: 50)) == nil)
      overlay.setFrameSize(NSSize(width: 1200, height: 600))
      #expect(hit(CGPoint(x: 600, y: 60)) === vertical)
      #expect(hit(CGPoint(x: 1000, y: 300)) === horizontal)
      update(.tiled(tree.resizing(at: [1], to: 0.75)))
      #expect(hit(CGPoint(x: 1000, y: 450)) === horizontal)
      #expect(horizontal.accessibilityPerformIncrement())
      #expect(adjustments == [[1]] && fractions == [0.75])

      update(.classic(0.5))
      #expect(overlay.subviews.count == 1)
      #expect(hit(CGPoint(x: 1000, y: 450)) == nil)
      #expect(vertical.accessibilityIdentifier() == "tab-split-divider")
      #expect(vertical.accessibilityPerformDecrement())
      #expect(adjustments == [[1], []] && fractions == [0.75, 0.45])
    }

    @Test("Dragging the divider sets the panes' shares on release")
    func dragsDivider() throws {
      let spy = TabSpy()
      let screen = view(spy.actions)
      defer { screen.close() }
      try screen.dragGesture(
        from: CGPoint(x: 450, y: 200), through: [CGPoint(x: 460, y: 200), CGPoint(x: 540, y: 200)],
        releases: false)
      #expect(spy.calls.isEmpty, "only the release commits")
      try screen.sendMouse(.leftMouseUp, CGPoint(x: 540, y: 200))
      #expect(spy.calls == ["fraction \(TabSplitLayout.fraction(at: 540, width: 900))"])
    }

    @Test("VoiceOver moves the divider a step either way")
    func adjustsFromVoiceOver() throws {
      let spy = TabSpy()
      let screen = view(spy.actions)
      defer { screen.close() }
      let middle = split.fraction
      try screen.withAccessibilityTree {
        let divider = try screen.accessibilityElement("tab-split-divider")
        #expect(divider.value(forKey: "accessibilityLabel") as? String == "Split divider")
        _ = unsafe divider.perform(NSSelectorFromString("accessibilityPerformIncrement"))
        _ = unsafe divider.perform(NSSelectorFromString("accessibilityPerformDecrement"))
      }
      screen.settle()
      #expect(
        spy.calls == [
          "fraction \(middle + TabSplitLayout.adjustStep)",
          "fraction \(middle - TabSplitLayout.adjustStep)",
        ])
    }

    @Test("Arrow keys resize the focused classic divider on its axis only")
    func keyboardDivider() throws {
      let spy = TabSpy()
      let screen = view(spy.actions)
      defer { screen.close() }
      try screen.click(CGPoint(x: 450, y: 200))
      let arrows: NSEvent.ModifierFlags = [.numericPad, .function]
      try screen.press(keyCode: 125, characters: "\u{F701}", modifiers: arrows)
      try screen.press(keyCode: 124, characters: "\u{F703}", modifiers: arrows.union(.shift))
      #expect(spy.calls.isEmpty)
      try screen.press(keyCode: 124, characters: "\u{F703}", modifiers: arrows)
      try screen.press(keyCode: 123, characters: "\u{F702}", modifiers: arrows)
      #expect(spy.calls == ["fraction 0.55", "fraction 0.45"])
    }

    @Test("A stacked terminal divider clamps at its limit and leaves a focused pane's arrows alone")
    func stackedDivider() throws {
      var commits: [Double] = []
      let layout = TerminalSplitLayout.split(
        axis: .rows, ratio: 0.75, first: .pane(.agent), second: .pane(.shell("two")))
      let state = try #require(TerminalSplitState(layout: layout, focused: .agent))
      let content = TerminalSplitView(
        state: state,
        resize: { path, ratio in
          #expect(path.isEmpty)
          commits.append(ratio)
        },
        pane: { _ in TextField("Terminal input", text: .constant("text")).frame(maxWidth: .infinity)
        })
      let screen = OffscreenWindow(content, width: 600, height: 400)
      defer { screen.close() }
      try screen.click(CGPoint(x: 300, y: 150))
      let editor = try #require(screen.activeWindow.firstResponder as? NSTextView)
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      try screen.press(keyCode: 123, characters: "\u{F702}")
      #expect(editor.selectedRange().location == 1)
      #expect(commits.isEmpty)
      try screen.click(CGPoint(x: 300, y: 300))
      try screen.press(keyCode: 124, characters: "\u{F703}")
      try screen.press(keyCode: 126, characters: "\u{F700}")
      try screen.press(keyCode: 125, characters: "\u{F701}")
      #expect(commits == [0.70, 0.75])
      try screen.click(CGPoint(x: 300, y: 150))
      try screen.press(keyCode: 126, characters: "\u{F700}")
      #expect(commits == [0.70, 0.75])
    }

    @Test("Tab reaches the next divider in a mixed-axis tab layout")
    func nestedTabDivider() throws {
      var paths: [[Int]] = []
      var fractions: [Double] = []
      var actions = TabActions()
      actions.resizePane = { path, fraction in
        paths.append(path)
        fractions.append(fraction)
      }
      let tabs = ["left", "top", "bottom"].map { TabFixture.tab($0) }
      let layout = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      let content = TabSplitView(tabs, shownID: "top", split: nil, layout: layout, actions: actions)
      { _ in Color.clear }
      let screen = OffscreenWindow(content, width: 900, height: 400)
      defer { screen.close() }
      try screen.click(CGPoint(x: 450, y: 100))
      try screen.press(keyCode: 124, characters: "\u{F703}")
      try screen.press(keyCode: 48, characters: "\t")
      try screen.press(keyCode: 126, characters: "\u{F700}")
      #expect(paths == [[], [1]])
      #expect(fractions == [0.55, 0.45])
    }

    @Test("A row dragged in the overview list moves the tab in the strip")
    func overviewMove() {
      let spy = TabSpy()
      let sheet = TabOverviewSheet(
        state: TabsState(
          tabs: [TabFixture.tab("one"), TabFixture.tab("two"), TabFixture.tab("three")],
          selectedID: "one"),
        actions: spy.actions, dismiss: {})
      sheet.move(from: IndexSet([2]), to: 0)
      #expect(spy.calls == ["move three 0"])
    }

    @Test("A row that doesn't move moves nothing")
    func overviewStays() {
      let spy = TabSpy()
      let sheet = TabOverviewSheet(state: TabFixture.pair, actions: spy.actions, dismiss: {})
      sheet.move(from: IndexSet(), to: 0)
      sheet.move(from: IndexSet([0]), to: 0)
      #expect(spy.calls.isEmpty)
    }

    @Test("A window's commands start with nothing to do, and no tabs to select")
    func commandDefaults() {
      let actions = TabCommandActions()
      actions.newTab()
      actions.selectTab(3)
      #expect(!actions.supportsSplit)
      #expect(actions.closeTab == nil)
    }

    @Test("The split items show only in a window that can split")
    func splitMenuGroup() {
      var actions = TabCommandActions()
      let cannot = OffscreenWindow(SplitMenuGroup(actions: actions).frame(width: 300, height: 200))
      defer { cannot.close() }
      #expect(cannot.controlFrames.isEmpty)
      actions.supportsSplit = true
      actions.toggleSplit = {}
      actions.focusPane = { _ in }
      let can = OffscreenWindow(
        VStack { SplitMenuGroup(actions: actions) }.frame(width: 300, height: 200))
      defer { can.close() }
      #expect(can.controlFrames.count == 3)
    }

    @Test("The selected tab is the one the state names, if it's there")
    func selectedTab() {
      #expect(TabFixture.pair.selected?.id == "one")
      #expect(TabsState(tabs: [TabFixture.tab("a")], selectedID: "gone").selected == nil)
    }
  }
#endif

#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import OmnigentUIComponents

  @Suite("Workspace touch dividers")
  @MainActor
  struct TabsGapsSplitTests {
    @Test("Touch grips pass pane hits through, keep their identity and cancel uncommitted tracking")
    func mobileGripTracking() throws {
      let overlay = MobileDividerOverlay(frame: CGRect(x: 0, y: 0, width: 900, height: 400))
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .columns)
        .splitting("top", with: "bottom", axis: .rows)
      var previews: [Double] = []
      var commits: [Double] = []
      var paths: [[Int]] = []
      var cancelled = 0
      func update(_ layout: WorkspaceDividerLayout, source: WorkspaceDividerLayout? = nil) {
        overlay.update(
          .init(
            layout: layout, source: source ?? layout,
            drag: { _, ratio in previews.append(ratio) },
            commit: { path, ratio in
              paths.append(path)
              commits.append(ratio)
            },
            cancel: { cancelled += 1 }), color: .black)
      }
      update(.tiled(tree))
      let start = CGPoint(x: 710, y: 200)
      let grip = try #require(overlay.hitTest(start, with: nil) as? MobileDividerGrip)
      #expect(overlay.hitTest(CGPoint(x: 650, y: 70), with: nil) == nil)
      #expect(grip.frame.height == 44 && grip.accessibilityIdentifier == "tab-tiles-divider")
      #expect(grip.begin(at: start))
      grip.move(to: CGPoint(x: 710, y: 240))
      update(.tiled(tree.resizing(at: [1], to: 0.6)), source: .tiled(tree))
      #expect(overlay.hitTest(CGPoint(x: 710, y: 240), with: nil) === grip)
      grip.cancelDrag()
      grip.end(at: start)
      #expect(previews == [0.6] && cancelled == 1 && commits.isEmpty)
      update(.tiled(tree))
      #expect(grip.begin(at: start))
      grip.move(to: CGPoint(x: 710, y: 240))
      grip.end(at: CGPoint(x: 710, y: 260))
      #expect(paths == [[1]] && commits == [0.65])
      grip.accessibilityDecrement()
      #expect(commits.last == 0.45)
      #expect(grip.begin(at: start))
      grip.move(to: CGPoint(x: 710, y: 230))
      update(.tiled(tree.resizing(at: [1], to: 0.7)))
      grip.end(at: start)
      #expect(commits.count == 2)
      overlay.frame.size = CGSize(width: 1000, height: 600)
      overlay.layoutIfNeeded()
      #expect(overlay.hitTest(CGPoint(x: 800, y: 420), with: nil) === grip)
    }

    @Test("A hinge locks the classic hairline and removes the adjustable accessibility element")
    func mobileLockedHinge() throws {
      let overlay = MobileDividerOverlay(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
      var committed = 0.0
      func update(_ hinge: CGRect?) {
        let layout = WorkspaceDividerLayout.classic(0.5, hinge: hinge)
        overlay.update(
          .init(
            layout: layout, source: layout, drag: { _, _ in },
            commit: { _, ratio in committed = ratio }, cancel: {}), color: .lightGray)
      }
      update(nil)
      let grip = try #require(
        overlay.hitTest(CGPoint(x: 500, y: 200), with: nil) as? MobileDividerGrip)
      #expect(
        grip.accessibilityIdentifier == "tab-split-divider"
          && grip.accessibilityTraits.contains(.adjustable))
      grip.accessibilityIncrement()
      #expect(committed == 0.55)
      update(CGRect(x: 435, y: 0, width: 14, height: 400))
      #expect(overlay.hitTest(CGPoint(x: 442, y: 200), with: nil) == nil)
      #expect(!grip.isAccessibilityElement && grip.frame.midX == 442)
      grip.accessibilityDecrement()
      #expect(committed == 0.55)
      update(nil)
      #expect(overlay.hitTest(CGPoint(x: 500, y: 200), with: nil) === grip)
    }
  }
#endif

#if os(macOS) || os(iOS)
  extension TabsGapsSplitTests {
    @Test("Workspace drags resolve in the enclosing split's coordinates and a hinge stays locked")
    func touchDividerGeometry() throws {
      let area = CGRect(x: 60, y: 50, width: 1000, height: 600)
      let tree = PaneLayout<String>.pane("left").splitting("left", with: "top", axis: .rows)
        .splitting("top", with: "bottom", axis: .columns)
      let nested = try #require(
        WorkspaceDividerLayout.tiled(tree).grips(in: area).first { $0.divider.path == [1] })
      #expect(nested.frame.minY == 350 && nested.frame.midX == 560)
      let start = CGPoint(x: 560, y: 380)
      var touch = WorkspaceDividerTouchDrag(start: start)
      #expect(touch.move(to: CGPoint(x: 560.2, y: 380), in: nested) == nil)
      #expect(touch.finish(at: start, in: nested) == nil)
      #expect(touch.move(to: CGPoint(x: 660, y: 380), in: nested) == 0.6)
      #expect(touch.move(to: CGPoint(x: 660, y: 380), in: nested) == nil)
      #expect(touch.finish(at: CGPoint(x: 760, y: 380), in: nested) == 0.7)
      let classic = try #require(WorkspaceDividerLayout.classic(0.5).grips(in: area).first)
      #expect(classic.ratio(at: CGPoint(x: 660, y: 380)) == 0.6)
      let hinge = CGRect(x: 430, y: 0, width: 20, height: 600)
      let locked = try #require(
        WorkspaceDividerLayout.classic(0.5, hinge: hinge).grips(in: area).first)
      #expect(locked.isLocked && locked.frame.midX == 500 && locked.frame.width == 1)
      #expect(
        touch.move(to: start, in: locked) == nil && touch.finish(at: start, in: locked) == nil)
    }
  }
#endif
