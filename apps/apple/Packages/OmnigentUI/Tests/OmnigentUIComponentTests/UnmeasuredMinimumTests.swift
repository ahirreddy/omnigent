import CoreGraphics
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#endif

@Suite("The detail column answers size questions without measuring its content")
struct UnmeasuredMinimumTests {
  let minimum = UnmeasuredMinimum.column

  @Test("zero and unspecified size proposals read as the minimum")
  func smallProposals() {
    #expect(UnmeasuredMinimum.size(for: .init(.zero), minimum: minimum) == minimum)
    #expect(UnmeasuredMinimum.size(for: .init(), minimum: minimum) == minimum)
  }

  @Test("larger proposals are taken as they are, so the column resizes freely")
  func largerProposals() {
    let size = UnmeasuredMinimum.size(
      for: ControlSizeLimit(width: 900, height: 700), minimum: minimum)
    #expect(size == CGSize(width: 900, height: 700))
    let unbounded = UnmeasuredMinimum.size(
      for: .init(width: .infinity, height: .infinity), minimum: minimum)
    #expect(unbounded.width.isInfinite && unbounded.height.isInfinite)
  }
}

#if os(macOS)
  extension UnmeasuredMinimumTests {
    private struct Tab: Identifiable { let id = 1 }

    @MainActor
    @Test("Sizing a conversation viewport defers creating its field until placement")
    func tabViewportSizing() throws {
      var built = 0
      let view = KeptAliveTabs([Tab()], shownID: 1) { _, _ in
        built += 1
        return NSTextField(string: "Panel")
      }.makeView()
      for width: CGFloat in [640, 384, 700, 410] {
        #expect(
          view.contentSizeThatFits(width: width, height: 320) == CGSize(width: width, height: 320))
      }
      #expect(built == 0)
      let screen = OffscreenWindow(view, width: 410, height: 320)
      defer { screen.close() }
      let field = try #require(screen.allViews.compactMap { $0 as? NSTextField }.first)
      #expect(built == 1)
      #expect(field.frame.size == CGSize(width: 410, height: 320))
      try screen.click(field)
      #expect(field.currentEditor() != nil)
    }

    @MainActor
    @Test("A tab with an unspecified axis can still report its content’s ideal size")
    func tabViewportIntrinsicSize() {
      let field = MeasuredField(frame: .zero)
      let view = KeptAliveTabs([Tab()], shownID: 1) { _, _ in field }.makeView()
      let screen = OffscreenWindow(view, width: 500, height: 300)
      defer { screen.close() }
      let before = field.measures
      #expect(view.contentSizeThatFits(width: 500) == field.ideal)
      #expect(view.contentSizeThatFits(height: 300) == field.ideal)
      #expect(field.measures == before + 2)
    }

    @MainActor
    @Test("Probing column alignment leaves its field unmeasured until it actually appears")
    func alignmentSizing() throws {
      let field = MeasuredField(frame: .zero)
      let column = BelowTitlebar(content: field)
      for width: CGFloat in [640, 384, 700, 410] {
        let proposed = CGSize(width: width, height: 320)
        #expect(UnmeasuredMinimum.size(for: .init(proposed), minimum: minimum) == proposed)
        _ = column.alignmentRect(forFrame: CGRect(origin: .zero, size: proposed))
        _ = column.firstBaselineOffsetFromTop
      }
      #expect(field.measures == 0)
      let screen = OffscreenWindow(column, width: 410, height: 320)
      defer { screen.close() }
      #expect(column.subviews.contains(field))
      #expect(field.subviews.contains(field.editor))
      #expect(screen.allViews.contains(field.editor))
      #expect(!field.visibleRect.isEmpty)
      try screen.click(field.editor)
      #expect(field.editor.currentEditor() != nil)
    }
  }

  private final class MeasuredField: NativeLayoutView {
    let editor = NSTextField(string: "Panel")

    override init(frame: CGRect) {
      super.init(frame: frame)
      addSubview(editor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    let ideal = CGSize(width: 180, height: 48)
    private(set) var measures = 0

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      measures += 1
      return ideal
    }
  }
#endif
