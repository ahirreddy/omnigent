#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension TranscriptTableFoldCellTests {
    @Test(
      "The steps label and both directions of the chevron fit inside the button",
      arguments: [false, true])
    func foldDrawing(dark: Bool) throws {
      let button = TranscriptTableFoldButton()
      button.show(title: "12 steps", identifier: "steps", tooltip: nil, size: 14, hover: nil)
      let size = button.fittingSize
      let window = OffscreenWindow(
        button, width: size.width, height: size.height, appearance: dark ? .darkAqua : .aqua)
      defer { window.close() }
      window.host.wantsLayer = true
      window.host.layer?.backgroundColor = (dark ? NSColor.black : .white).cgColor

      func arrowWidth(expanded: Bool) throws -> CGFloat {
        button.isExpanded = expanded
        window.settle()
        let picture = try Snapshot(window)
        let runs = picture.inkRuns(from: 0, to: size.width, bands: [0...(size.height - 1)])
        let first = try #require(runs.first)
        let arrow = try #require(runs.last)
        #expect(first.lowerBound < size.width / 2)
        #expect(arrow.lowerBound > button.title.attributedStringValue.size().width)
        #expect(arrow.upperBound < size.width)
        return arrow.upperBound - arrow.lowerBound
      }

      let collapsed = try arrowWidth(expanded: false)
      let expanded = try arrowWidth(expanded: true)
      #expect(expanded > collapsed)
    }
  }
#endif
