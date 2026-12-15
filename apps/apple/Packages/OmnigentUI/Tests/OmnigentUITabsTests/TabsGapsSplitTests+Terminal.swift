import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit

  extension TabsGapsSplitTests {
    @Test("A grip ignores subpoint motion and abandons a drag when the terminal tree changes")
    func terminalDragInvalidation() throws {
      let first = TerminalSplitLayout.split(
        axis: .columns, ratio: 0.5, first: .pane(.agent), second: .pane(.shell("first")))
      let other = first.replacing(.shell("first"), with: .shell("replacement"))
      let overlay = WorkspaceDividerOverlay(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
      let screen = OffscreenWindow(NSView(), width: 600, height: 400)
      defer { screen.close() }
      screen.host.addSubview(overlay)
      var previews: [Double] = []
      var commits: [Double] = []
      func show(_ tree: TerminalSplitLayout) {
        overlay.update(
          .terminal(tree), source: .terminal(tree), color: .black,
          drag: { _, ratio in previews.append(ratio) },
          commit: { _, ratio in commits.append(ratio) })
      }
      show(first)
      let start = CGPoint(x: 300, y: 160)
      try screen.dragGesture(from: start, through: [CGPoint(x: 300.2, y: 160)])
      #expect(previews.isEmpty && commits.isEmpty)
      try screen.dragGesture(from: start, through: [CGPoint(x: 330, y: 160)], releases: false)
      #expect(previews == [0.55])
      show(other)
      try screen.sendMouse(.leftMouseDragged, CGPoint(x: 360, y: 160))
      try screen.sendMouse(.leftMouseUp, CGPoint(x: 360, y: 160))
      #expect(previews == [0.55] && commits.isEmpty)
      try screen.dragGesture(from: start, through: [CGPoint(x: 360, y: 160)])
      #expect(commits == [0.6])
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
        pane: { _ in
          let field = NSTextField(string: "text")
          field.placeholderString = "Terminal input"
          let stack = NativeStack(.vertical)
          stack.appendSpace()
          stack.append(field)
          stack.appendSpace()
          return stack
        })
      let screen = OffscreenWindow(content.makeView(), width: 600, height: 400)
      defer { screen.close() }
      try screen.click(CGPoint(x: 300, y: 150))
      let editor = try #require(screen.activeWindow.firstResponder as? NSTextView)
      editor.setSelectedRange(NSRange(location: 2, length: 0))
      try screen.press(keyCode: 123, characters: "\u{F702}")
      #expect(editor.selectedRange().location == 1)
      #expect(commits.isEmpty)
      try screen.withAccessibilityTree {
        let grip = try screen.accessibilityElement("terminal-split-divider")
        #expect(grip is WorkspaceDividerGrip)
        #expect(grip.value(forKey: "accessibilityLabel") as? String == "Resize terminal panes")
      }
      try screen.click(CGPoint(x: 300, y: 300))
      try screen.press(keyCode: 124, characters: "\u{F703}")
      try screen.press(keyCode: 126, characters: "\u{F700}")
      try screen.press(keyCode: 125, characters: "\u{F701}")
      #expect(commits == [0.70, 0.75])
      try screen.click(CGPoint(x: 300, y: 150))
      try screen.press(keyCode: 126, characters: "\u{F700}")
      #expect(commits == [0.70, 0.75])
    }
  }
#elseif os(iOS)
  import UIKit
  extension TabsGapsSplitTests {
    @Test(
      "A nested terminal grip resizes its own shell and passes pane touches through",
      arguments: [393, 900])
    func nestedTerminalGrip(viewWidth: Int) async throws {
      let columns = TerminalSplitState.splitting(nil, with: "right", axis: .columns)
      let state = try #require(TerminalSplitState.splitting(columns, with: "bottom", axis: .rows))
      var paths: [[Int]] = []
      var ratios: [Double] = []
      let view = TerminalSplitView(state: state) { path, ratio in
        paths.append(path)
        ratios.append(ratio)
      } pane: { _ in
        UIView()
      }
      let screen = try InProcessWindow(
        view: view.makeView(), width: CGFloat(viewWidth), height: 400,
        horizontalSizeClass: viewWidth < 600 ? .compact : .regular)
      defer { screen.close() }
      await screen.settle()
      let overlay = try #require(screen.views(MobileDividerOverlay.self).first)
      let width = overlay.bounds.width
      let height = overlay.bounds.height
      let start = CGPoint(x: width * 0.8, y: height * 0.5)
      let grip = try #require(overlay.hitTest(start, with: nil) as? MobileDividerGrip)
      #expect(grip.accessibilityIdentifier == "terminal-split-divider")
      #expect(grip.accessibilityLabel == "Resize terminal panes")
      #expect(overlay.hitTest(CGPoint(x: width * 0.2, y: height * 0.2), with: nil) == nil)
      #expect(grip.begin(at: start))
      grip.move(to: CGPoint(x: start.x, y: height * 0.6))
      await screen.settle()
      #expect(paths.isEmpty)
      #expect(overlay.hitTest(CGPoint(x: start.x, y: height * 0.6), with: nil) === grip)
      grip.end(at: CGPoint(x: start.x, y: height * 0.7))
      await screen.settle()
      grip.accessibilityDecrement()
      #expect(paths == [[1], [1]])
      #expect(ratios.count == 2)
      #expect(abs((ratios.first ?? 0) - 0.7) < 0.0001 && ratios.last == 0.45)
    }
  }
#endif
