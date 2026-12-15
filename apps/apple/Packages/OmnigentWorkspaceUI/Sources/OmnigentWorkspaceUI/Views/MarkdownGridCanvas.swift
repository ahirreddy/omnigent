import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Only visible rows and columns have controls. Keep the active cell mounted while scrolling.
final class MarkdownGridCanvas: WorkspaceSurface {
  typealias Cell = MarkdownTableSource.Cell
  typealias Axis = MarkdownTableSource.Axis
  private let strip = WorkspaceStrip(frame: .zero)
  private var cells: [Cell: MarkdownTableCell] = [:]
  private var rows: [Int: MarkdownTableHandle] = [:]
  private var columns: [Int: MarkdownTableHandle] = [:]
  private var sizes: [Int: ColumnWidthHandle] = [:]
  var widths: [CGFloat] = []
  private var heights: [CGFloat] = []
  private var horizontal: [CGFloat] = []
  private var vertical: [CGFloat] = []
  private var table: MarkdownTableSource?
  private var query: String?
  private var editing: Cell?
  private var viewport: CGRect?
  private var measuring = false
  private var needsRefresh = true
  var commands: ((Axis, Int) -> [WorkspaceCommand])?
  var begin: ((Cell) -> Void)?
  var move: ((Axis, Int, Int) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(strip)
    strip.scrolled = { [weak self] in self?.requestLayout() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ table: MarkdownTableSource, query: String?, context: NativeViewContext) {
    use(context)
    strip.use(context)
    self.table = table
    self.query = query
    if widths.count != table.width { widths = Array(repeating: 155, count: table.width) }
    if heights.count != table.rows.count {
      heights = Array(repeating: 31, count: table.rows.count)
    }
    needsRefresh = true
    updateEdges()
    requestLayout()
  }

  private func updateEdges() {
    horizontal = [0]
    for width in widths { horizontal.append((horizontal.last ?? 0) + width) }
    vertical = [28]
    for height in heights { vertical.append((vertical.last ?? 0) + height) }
    strip.documentWidth = horizontal.last ?? 0
  }

  func visible(in rect: CGRect) {
    guard viewport != rect else { return }
    viewport = rect
    requestLayout()
  }

  var input: WorkspaceInput? { editing.flatMap { cells[$0]?.field } }

  func edit(_ cell: Cell, text: String) -> WorkspaceInput {
    editing = cell
    let control = materialize(cell)
    let input = control.begin(value: text)
    let frame = frame(cell)
    control.place(in: frame)
    strip.reveal(frame)
    requestLayout()
    return input
  }

  func end() {
    guard let editing else { return }
    cells[editing]?.end()
    self.editing = nil
    needsRefresh = true
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      let extra: CGFloat =
        strip.scroll.scrollerStyle == .legacy
          && strip.documentWidth + 24 > (limit.width ?? bounds.width) ? 16 : 0
    #else
      let extra: CGFloat = 0
    #endif
    return CGSize(width: limit.width ?? bounds.width, height: (vertical.last ?? 0) + extra)
  }

  private func frame(_ cell: Cell) -> CGRect {
    let column = cell.column
    let leading = horizontal[column]
    let origin =
      rtl ? max(strip.documentWidth, strip.bounds.width) - leading - widths[column] : leading
    return CGRect(
      x: origin, y: vertical[cell.row], width: widths[column], height: heights[cell.row])
  }

  private func range(_ edges: [CGFloat], from: CGFloat, to: CGFloat) -> Range<Int> {
    func index(_ value: CGFloat) -> Int {
      var start = 0
      var end = edges.count - 1
      while start < end {
        let midpoint = (start + end) / 2
        if edges[midpoint + 1] <= value { start = midpoint + 1 } else { end = midpoint }
      }
      return start
    }
    let lower = max(0, index(from) - 1)
    let upper = min(edges.count - 1, index(to) + 2)
    return lower..<max(lower, upper)
  }

  override func placeContents() {
    guard let table, table.width > 0, !table.rows.isEmpty else { return }
    position(strip, leading: 24, top: 0, width: bounds.width - 24, height: bounds.height)
    let visible = viewport ?? bounds
    let origin = rtl ? max(0, strip.documentWidth - strip.viewport.maxX) : strip.viewport.minX
    let shown = range(vertical, from: visible.minY, to: visible.maxY)
    let fields = range(horizontal, from: origin, to: origin + bounds.width)
    recycle(shown: shown, fields: fields)
    placeHeaders(fields)
    for index in shown {
      let handle = rows[index] ?? makeHandle(.row, index)
      rows[index] = handle
      handle.menuButton.isEnabled = context.isEnabled
      position(handle, leading: 0, top: vertical[index], width: 24, height: min(32, heights[index]))
      var height: CGFloat = 31
      for column in fields {
        let cell = Cell(row: index, column: column)
        let control = materialize(cell)
        let size = control.preferredSize(in: .init(width: widths[column]))
        height = max(height, size.height)
        control.place(in: frame(cell))
      }
      if heights[index] < height || (fields.count == widths.count && heights[index] != height) {
        heights[index] = height
        scheduleMeasurement()
      }
    }
    needsRefresh = false
  }

  private func scheduleMeasurement() {
    guard !measuring else { return }
    measuring = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      measuring = false
      updateEdges()
      invalidateMeasurement()
    }
  }

  private func materialize(_ cell: Cell) -> MarkdownTableCell {
    let view = cells[cell] ?? MarkdownTableCell(frame: .zero)
    if needsRefresh || cells[cell] == nil, let table {
      view.show(cell, table: table, query: query, context: context)
    }
    if cells[cell] == nil {
      strip.document.addSubview(view)
      cells[cell] = view
      view.activate = { [weak self] in self?.begin?(cell) }
    }
    return view
  }

  private func recycle(shown: Range<Int>, fields: Range<Int>) {
    for (key, view) in cells
    where key != editing && (!shown.contains(key.row) || !fields.contains(key.column)) {
      view.removeFromSuperview()
      cells[key] = nil
    }
    for (key, handle) in rows where !shown.contains(key) {
      handle.removeFromSuperview()
      rows[key] = nil
    }
    for (key, handle) in columns where !fields.contains(key) {
      handle.removeFromSuperview()
      columns[key] = nil
      sizes[key]?.removeFromSuperview()
      sizes[key] = nil
    }
  }

  private func placeHeaders(_ fields: Range<Int>) {
    for index in fields {
      let handle = columns[index] ?? makeHandle(.column, index)
      columns[index] = handle
      handle.menuButton.isEnabled = context.isEnabled
      let sizer = sizes[index] ?? ColumnWidthHandle(frame: .zero)
      sizes[index] = sizer
      strip.document.display(sizer, when: true)
      let cell = frame(Cell(row: 0, column: index))
      handle.place(x: rtl ? cell.maxX - 30 : cell.minX, y: 0, width: 30, height: 28)
      sizer.show(width: widths[index], context: context) { [weak self] next in
        guard let self, widths.indices.contains(index) else { return }
        widths[index] = next
        updateEdges()
        requestLayout()
      }
      sizer.place(x: rtl ? cell.minX : cell.maxX - 16, y: 0, width: 16, height: 28)
    }
  }

  private func makeHandle(_ axis: Axis, _ index: Int) -> MarkdownTableHandle {
    let view = MarkdownTableHandle(axis: axis, index: index)
    if axis == .row { addSubview(view) } else { strip.document.addSubview(view) }
    view.menuButton.commands = { [weak self] in self?.commands?(axis, index) ?? [] }
    view.dropped = { [weak self] location in
      guard let self, context.isEnabled else { return }
      let row = axis == .row
      let position =
        row
        ? location.y : rtl ? max(strip.bounds.width, strip.documentWidth) - location.x : location.x
      let edges = row ? vertical : horizontal
      guard let destination = edges.lastIndex(where: { $0 <= position }),
        destination + 1 < edges.count
      else { return }
      move?(axis, index, destination)
    }
    return view
  }
}
