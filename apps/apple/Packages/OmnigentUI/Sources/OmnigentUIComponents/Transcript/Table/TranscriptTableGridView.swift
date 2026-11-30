#if os(macOS)
  import AppKit
  import SwiftUI

  /// A plain transcript table keeps its selectable grid when the measured row enters the window.
  final class TranscriptTableGridView: NSView, TranscriptTableBlockSurface {
    private let style: TranscriptTableTextStyle
    let grid = MacMarkdownTable.Scroll(measurement: nil)
    private let controls: TranscriptTableGridControls
    private var width: CGFloat = 0
    private(set) var piece = -1
    var markdownTable: MarkdownTable? { controls.table }
    var sizeChanged: (() -> Void)?

    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      controls = TranscriptTableGridControls(environment: style.environment)
      super.init(frame: .zero)
      addSubview(grid)
      addSubview(controls)
      grid.scrollerStyleChanged = { [weak self] in self?.sizeChanged?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ block: MarkdownBlock, piece: Int, width: CGFloat) {
      guard case .table(let table) = block, let textStyle = style.style else { return }
      self.piece = piece
      self.width = width
      grid.cells.show(table, style: textStyle)
      controls.table = table
    }

    var idealHeight: CGFloat {
      let gridHeight = grid.size(fitting: width).height
      let band = Theme.Control.target
      let gridFrame = NSRect(x: 0, y: 0, width: width, height: gridHeight)
      let footerFrame = NSRect(x: 0, y: gridHeight, width: width, height: band)
      if grid.frame != gridFrame { grid.frame = gridFrame }
      if controls.frame != footerFrame { controls.frame = footerFrame }
      return gridHeight + band
    }

  }
#endif
