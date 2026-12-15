import CoreGraphics
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

@Suite("Native pane arrangement preview")
@MainActor
struct PaneArrangementPreviewTests {
  private struct Move: Equatable {
    let source: String
    let target: String
    let edge: TabPaneEdge?
  }

  @Test("Rearranging panes retains their controls and uses the current drop commands")
  func retainedTargets() throws {
    let tree = PaneLayout<String>.pane("a").splitting("a", with: "b", axis: .columns)
    let view = PanePreviewView(frame: CGRect(x: 0, y: 0, width: 400, height: 200))
    var selected: [String] = []
    var moves: [Move] = []
    func show(_ layout: PaneLayout<String>, focus: String, revision: String) {
      view.show(
        PaneArrangementPreview(
          layout: layout, focused: focus, title: { "\($0) \(revision)" },
          select: { selected.append("\($0) \(revision)") },
          move: { moves.append(Move(source: $0, target: $1, edge: $2)) }),
        in: NativeViewContext())
    }
    show(tree, focus: "a", revision: "old")
    let original = try #require(view.buttons["b"])
    show(tree.arranged(.rows), focus: "b", revision: "new")
    #expect(view.buttons["b"] === original)
    #if os(macOS)
      #expect(original.accessibilityPerformPress())
      original.isEnabled = false
      #expect(!original.accessibilityPerformPress())
      original.isEnabled = true
    #else
      view.activate("b")
    #endif
    #expect(selected == ["b new"])
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: false)
    #expect(moves.isEmpty)
    #expect(view.highlightedRegion == CGRect(x: 0, y: 100, width: 400, height: 100))
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: true)
    view.drag("a", to: CGPoint(x: 5, y: 150), commit: true)
    #expect(view.highlightedRegion == nil)
    #expect(
      moves == [
        Move(source: "a", target: "b", edge: nil), Move(source: "a", target: "b", edge: .left),
      ])
    show(.pane("b"), focus: "b", revision: "single")
    #expect(view.buttons.count == 1)
    #expect(view.buttons["b"] === original)
    view.activate("a")
    view.drag("a", to: CGPoint(x: 200, y: 150), commit: true)
    #expect(selected.count == 1 && moves.count == 2)
  }
}
