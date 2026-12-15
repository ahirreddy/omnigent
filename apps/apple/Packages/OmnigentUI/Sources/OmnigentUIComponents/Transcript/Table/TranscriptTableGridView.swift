import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// The scroll view redraws its own backing layer, so a plain view owns each panel.
  class TranscriptTablePanel: NSView {
    enum Surface { case card, grid }

    private let surface: Surface
    private var colors: MessageTableColors?

    init(_ surface: Surface) {
      self.surface = surface
      super.init(frame: .zero)
      wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ colors: MessageTableColors) {
      guard self.colors != colors else { return }
      self.colors = colors
      style(layer)
    }

    override func makeBackingLayer() -> CALayer {
      let backing = super.makeBackingLayer()
      style(backing)
      return backing
    }

    private func style(_ layer: CALayer?) {
      guard let colors, let layer else { return }
      layer.cornerRadius =
        surface == .card ? MessageTextMetrics.tableCardRadius : MessageTextMetrics.tableGridRadius
      layer.masksToBounds = true
      layer.borderWidth = 1
      layer.backgroundColor = (surface == .card ? colors.card : colors.grid).cgColor
      layer.borderColor = colors.border.cgColor
    }
  }

  /// A plain transcript table keeps its selectable grid when the measured row enters the window.
  final class TranscriptTableGridView: TranscriptTablePanel, TranscriptTableBlockSurface {
    private weak var style: TranscriptTableTextStyle?
    let gridContainer = TranscriptTablePanel(.grid)
    let grid = MacMarkdownTable.Scroll(measurement: nil)
    private let controls: MessageTableControlsView
    private var rowID: String?
    private var width: CGFloat = 0
    private(set) var piece = -1
    var markdownTable: MarkdownTable? { controls.table }
    var sizeChanged: (() -> Void)?

    override var isFlipped: Bool { true }

    init(style: TranscriptTableTextStyle) {
      self.style = style
      controls = MessageTableControlsView(
        environment: style.environment, stamp: style.rasterStyle?.tableChrome)
      super.init(.card)
      addSubview(gridContainer)
      gridContainer.addSubview(grid)
      addSubview(controls)
      grid.cells.openURL = { [weak environment = style.environment] url in
        guard let values = environment?.values else { return }
        TranscriptTableTextCell.openURL(in: values)(url)
      }
      grid.scrollerStyleChanged = { [weak self] in self?.sizeChanged?() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func take(style: TranscriptTableTextStyle) -> TranscriptTableGridView {
      guard let grid = style.spareGrid else { return TranscriptTableGridView(style: style) }
      style.spareGrid = nil
      return grid
    }

    /// Fit one small table before AppKit adds its selectable links to the window.
    static func prepare(
      _ message: TranscriptTableTextMessage, style: TranscriptTableTextStyle, width: CGFloat
    ) -> Bool {
      guard message.role == .answer, message.markdown.utf8.count <= 8 * 1024 else { return false }
      let cellLimit = 48
      for piece in message.split.pieces {
        guard case .block(.table(let table)) = piece.content else { continue }
        guard table.rows.count <= cellLimit,
          table.rows.reduce(table.header.count, { $0 + $1.count }) <= cellLimit,
          MacMarkdownTable.supports(table)
        else { return false }
        let grid = take(style: style)
        let textWidth = message.textWidth(
          style.metrics(width: width), layoutWidth: style.layoutWidth)
        grid.show(
          .table(table), rowID: message.row.id, piece: piece.id, width: textWidth, deferFields: true
        )
        _ = grid.idealHeight
        style.spareGrid = grid
        return true
      }
      return false
    }

    func recycle() {
      guard let style, style.spareGrid == nil, grid.cells.canRecycle else { return }
      style.spareGrid = self
    }

    func show(
      _ block: MarkdownBlock, rowID: String?, piece: Int, width: CGFloat, deferFields: Bool = false
    ) {
      guard case .table(let table) = block, let textStyle = style?.style else { return }
      if self.rowID != rowID || self.piece != piece {
        self.rowID = rowID
        if grid.contentView.bounds.minX != 0 {
          grid.contentView.scroll(to: .zero)
          grid.reflectScrolledClipView(grid.contentView)
        }
      }
      self.piece = piece
      self.width = width
      apply(textStyle.tableColors)
      gridContainer.apply(textStyle.tableColors)
      grid.cells.show(table, style: textStyle, deferFields: deferFields)
      controls.table = table
      controls.updateStamp(deferFields ? style?.rasterStyle?.tableChrome : nil)
    }

    func settle() {
      grid.cells.mountFields()
      controls.mountButtons()
    }

    var idealHeight: CGFloat {
      let inset = MessageTextMetrics.small
      let innerWidth = max(0, width - 2 * inset)
      let gridSize = grid.size(fitting: innerWidth)
      let target = Theme.Control.target
      let controlsWidth = min(
        innerWidth, MarkdownTableControl.expand.frame(in: .zero, rightToLeft: false).maxX)
      let rtl = style?.environment.values?.layoutDirection == .rightToLeft
      let controlsFrame = NSRect(
        x: rtl ? inset : width - inset - controlsWidth, y: inset, width: controlsWidth,
        height: target)
      let gridFrame = NSRect(
        origin: NSPoint(x: inset, y: controlsFrame.maxY + inset), size: gridSize)
      if gridContainer.frame != gridFrame { gridContainer.frame = gridFrame }
      if grid.frame != gridContainer.bounds { grid.frame = gridContainer.bounds }
      if controls.frame != controlsFrame { controls.frame = controlsFrame }
      return gridFrame.maxY + inset
    }

  }
#endif
