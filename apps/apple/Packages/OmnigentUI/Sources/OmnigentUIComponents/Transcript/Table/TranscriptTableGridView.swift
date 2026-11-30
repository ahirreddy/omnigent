#if os(macOS)
  import AppKit
  import SwiftUI

  /// A plain transcript table keeps its selectable grid when the measured row enters the window.
  final class TranscriptTableGridView: NSView, TranscriptTableBlockSurface {
    private let style: TranscriptTableTextStyle
    let grid = MacMarkdownTable.Scroll(measurement: nil)
    private let footer: TranscriptTablePieceView<Footer>
    private var width: CGFloat = 0
    private(set) var piece = -1
    var markdownTable: MarkdownTable? { footer.rootView.table }
    var sizeChanged: (() -> Void)? {
      didSet { footer.sizeChanged = sizeChanged }
    }

    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      footer = TranscriptTablePieceView(rootView: Footer(environment: style.environment))
      super.init(frame: .zero)
      footer.configure()
      addSubview(grid)
      addSubview(footer)
      grid.scrollerStyleChanged = { [weak self] in self?.sizeChanged?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ block: MarkdownBlock, piece: Int, width: CGFloat) {
      guard case .table(let table) = block, let textStyle = style.style else { return }
      self.piece = piece
      self.width = width
      grid.cells.show(table, style: textStyle)
      if footer.rootView.table != table {
        footer.present(Footer(environment: style.environment, table: table))
      }
    }

    var idealHeight: CGFloat {
      let gridHeight = grid.size(fitting: width).height
      let band = footer.idealHeight
      let gridFrame = NSRect(x: 0, y: 0, width: width, height: gridHeight)
      let footerFrame = NSRect(x: 0, y: gridHeight, width: width, height: band)
      if grid.frame != gridFrame { grid.frame = gridFrame }
      if footer.frame != footerFrame { footer.frame = footerFrame }
      return gridHeight + band
    }

    private struct Footer: View {
      let environment: TranscriptTableEnvironment
      var table: MarkdownTable?

      var body: some View {
        let values = environment.values
        if let table {
          MarkdownTableControlsRow(table: table)
            .readingProseStyle()
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transformEnvironment(\.self) { own in
              if let values { own = values }
            }
        }
      }
    }
  }
#endif
