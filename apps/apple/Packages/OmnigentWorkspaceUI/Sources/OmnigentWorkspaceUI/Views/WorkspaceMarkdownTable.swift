import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct WorkspaceMarkdownTable: SurfaceScreen {
  let document: MarkdownEditingDocument, block: MarkdownEditingBlock, editor: FileEditor, renderer: WorkspaceMarkdownRenderer
  var findQuery: String?
  let onSelection: (NSRange?) -> Void, onRemove: () -> Void
  func render(in surface: MarkdownGrid) { surface.show(self) }
}
final class MarkdownGrid: WorkspaceSurface {
  typealias Cell = MarkdownTableSource.Cell
  typealias Axis = MarkdownTableSource.Axis
  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal)
  private var fallback: NativeView?, model: WorkspaceMarkdownTable?, source: String?, table: MarkdownTableSource?
  private var editing: Cell?, beforeTyping: String?, viewport: CGRect?, stripWidth: CGFloat = 0
  private var cells: [Cell: MarkdownTableCell] = [:], rows: [Int: MarkdownTableHandle] = [:]
  private var columns: [Int: MarkdownTableHandle] = [:], sizes: [Int: ColumnWidthHandle] = [:]
  private var widths: [CGFloat] = [], heights: [CGFloat] = [], horizontal: [CGFloat] = [], vertical: [CGFloat] = []
  private var measuring = false, needsRefresh = true
  private var activeInput: WorkspaceInput? { editing.flatMap { cells[$0]?.field } }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.editor.markdownTable")
    addSubview(strip)
    strip.scrolled = { [weak self] _ in self?.requestLayout() }
  }
  func show(_ next: WorkspaceMarkdownTable) {
    let reset = model?.block !== next.block || source?.utf8.elementsEqual(next.block.source.utf8) != true
    model = next
    strip.use(context)
    if reset {
      endEditing()
      (beforeTyping, source, table) = (nil, next.block.source, MarkdownTableSource(next.block.source))
    }
    strip.isHidden = table == nil
    if let table {
      installChild(&fallback, nil)
      syncGrid(table)
    } else if reset || fallback == nil { installChild(&fallback, next.renderer.render(next.block.source, context)) }
    invalidateMeasurement()
  }
  private func syncGrid(_ table: MarkdownTableSource) {
    needsRefresh = true
    if widths.count != table.width { widths = Array(repeating: 155, count: table.width) }
    if heights.count != table.rows.count { heights = Array(repeating: 31, count: table.rows.count) }
    updateEdges()
    requestLayout()
  }
  private func updateEdges() {
    (horizontal, vertical) = (prefixSums(widths), prefixSums(starting: 28, heights))
    stripWidth = horizontal.last ?? 0
    strip.documentWidth = stripWidth
  }
  override func attached(_ visible: Bool) { if !visible { finishCell() } }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if let fallback { return fallback.contentSizeThatFits(width: limit.width) }
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: (vertical.last ?? 0) + strip.legacyHorizontalScrollerHeight(overflows: stripWidth + 24 > width))
  }
  func visible(in rect: CGRect) {
    guard viewport != rect else { return }
    viewport = rect
    requestLayout()
  }
  private func begin(_ cell: Cell) {
    finishCell()
    guard let model, let table, table.rows.indices.contains(cell.row), (0..<table.width).contains(cell.column), context.isEnabled else { return }
    (beforeTyping, editing) = (model.document.source, cell)
    select(cell, in: table)
    let control = materialize(cell), input = control.begin(value: table.text(at: cell)), rect = frame(cell)
    control.place(in: rect)
    strip.reveal(rect)
    requestLayout()
    (input.changed, input.submitted, input.navigateTab) = ({ [weak self] in self?.replace(cell, text: $0) }, { [weak self] in self?.finishCell() }, { [weak self] in self?.navigate(from: cell, backwards: $0) == true })
    input.ended = { [weak self, weak input] in DispatchQueue.main.async { [weak self, weak input] in if let self, let input, activeInput === input { finishCell() } } }
    input.focus()
  }
  private func endEditing() {
    guard let editing else { return }
    cells[editing]?.end()
    (self.editing, needsRefresh) = (nil, true)
    requestLayout()
  }
  private func replace(_ cell: Cell, text: String) {
    guard cell == editing, var updated = table else { return }
    updated.set(text, at: cell)
    apply(updated)
    select(cell, in: updated)
  }
  private func select(_ cell: Cell, in table: MarkdownTableSource) {
    if let model { model.onSelection(model.document.rangeInDocument(table.range(of: cell), block: model.block)) }
  }
  private func navigate(from cell: Cell, backwards: Bool) -> Bool {
    guard let table, table.width > 0 else { return false }
    let index = cell.row * table.width + cell.column + (backwards ? -1 : 1)
    guard index >= 0 else { return false }
    if index == table.rows.count * table.width { insert(.row, at: table.rows.count) }
    begin(Cell(row: index / table.width, column: index % table.width))
    return true
  }
  func finishCell() {
    guard let cell = editing, let model else { return }
    let mounted = model.document.blocks.contains { $0 === model.block }
    if mounted, let input = activeInput, input.value != table?.text(at: cell) { replace(cell, text: input.value) }
    if mounted, let beforeTyping { model.document.rememberTableChange(from: beforeTyping, editor: model.editor, undo: undoManager) }
    beforeTyping = nil
    endEditing()
    if let table { syncGrid(table) }
  }
  private func apply(_ updated: MarkdownTableSource) {
    guard let model else { return }
    let text = updated.source
    (table, source, model.block.source) = (updated, text, text)
    model.editor.textEdited { [document = model.document] in document.source }
  }
  private func change(_ operation: (inout MarkdownTableSource) -> Void) {
    finishCell()
    guard var table, let model else { return }
    let before = model.document.source
    operation(&table)
    apply(table)
    model.onSelection(nil)
    model.document.rememberTableChange(from: before, editor: model.editor, undo: undoManager)
    if table.rows.isEmpty { model.onRemove() } else {
      syncGrid(table)
      invalidateMeasurement()
    }
  }
  private func insert(_ axis: Axis, at index: Int) {
    if axis == .column { widths.insert(155, at: index) }
    change { $0.insert(axis, at: index) }
  }
  private func remove(_ axis: Axis, at index: Int) {
    if axis == .column { widths.remove(at: index) }
    change { $0.remove(axis, at: index) }
  }
  private func move(_ axis: Axis, from start: Int, to end: Int) {
    let count = axis == .row ? table?.rows.count : table?.width
    guard let count, (0..<count).contains(start), (0..<count).contains(end), start != end else { return }
    if axis == .column { widths.insert(widths.remove(at: start), at: end) }
    change { $0.move(axis, from: start, to: end) }
  }
  private func commands(_ axis: Axis, _ index: Int) -> [WorkspaceCommand] {
    guard let table else { return [] }
    let (row, count) = (axis == .row, axis == .row ? table.rows.count : table.width)
    guard (0..<count).contains(index) else { return [] }
    var items = [
      WorkspaceCommand(title: row ? "Insert Row Above" : "Insert Column Before") { [weak self] in self?.insert(axis, at: index) },
      WorkspaceCommand(title: row ? "Insert Row Below" : "Insert Column After") { [weak self] in self?.insert(axis, at: index + 1) },
      WorkspaceCommand(title: row ? "Move Row Up" : "Move Column Left", isEnabled: index > 0) { [weak self] in self?.move(axis, from: index, to: index - 1) },
      WorkspaceCommand(title: row ? "Move Row Down" : "Move Column Right", isEnabled: index + 1 < count) { [weak self] in self?.move(axis, from: index, to: index + 1) },
    ]
    if !row {
      for option in [nil, .left, .center, .right] as [MarkdownTableSource.ColumnAlignment?] {
        items.append(WorkspaceCommand(title: option?.rawValue.capitalized ?? "Default", isSelected: table.alignment(of: index) == option, group: "Column Alignment") { [weak self] in self?.change { $0.align(column: index, to: option) } })
      }
    }
    return items + [
      WorkspaceCommand(title: row ? "Delete Row" : "Delete Column") { [weak self] in self?.remove(axis, at: index) },
      WorkspaceCommand(title: "Delete Table") { [weak self] in self?.change { $0.rows.removeAll() } },
    ]
  }
  private func frame(_ cell: Cell) -> CGRect {
    let column = cell.column, origin = rtl ? max(stripWidth, strip.bounds.width) - horizontal[column] - widths[column] : horizontal[column]
    return CGRect(x: origin, y: vertical[cell.row], width: widths[column], height: heights[cell.row])
  }
  private func range(_ edges: [CGFloat], from: CGFloat, to: CGFloat) -> Range<Int> {
    let limit = max(0, edges.count - 1), lower = max(0, min(limit, edges.edgeIndex(for: from)) - 1)
    return lower..<max(lower, min(limit, min(limit, edges.edgeIndex(for: to)) + 2))
  }
  override func placeContents() {
    if let fallback {
      fallback.place(in: bounds)
      return
    }
    guard let table, table.width > 0, !table.rows.isEmpty else { return }
    position(strip, leading: 24, top: 0, width: bounds.width - 24, height: bounds.height)
    let visible = viewport ?? bounds, origin = rtl ? max(0, stripWidth - strip.viewport.maxX) : strip.viewport.minX
    let (shown, fields) = (range(vertical, from: visible.minY, to: visible.maxY), range(horizontal, from: origin, to: origin + bounds.width))
    recycle(shown: shown, fields: fields)
    placeHeaders(fields)
    for index in shown {
      let handle = rows[index] ?? makeHandle(.row, index)
      (rows[index], handle.menuButton.isEnabled) = (handle, context.isEnabled)
      position(handle, leading: 0, top: vertical[index], width: 24, height: min(32, heights[index]))
      var height: CGFloat = 31
      for column in fields {
        let cell = Cell(row: index, column: column), control = materialize(cell)
        height = max(height, control.measuredHeight(width: widths[column]))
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
    if needsRefresh || cells[cell] == nil, let table { view.show(cell, table: table, query: model?.findQuery, context: context) }
    if cells[cell] == nil {
      strip.content.addSubview(view)
      (cells[cell], view.activate) = (view, { [weak self] in self?.begin(cell) })
    }
    return view
  }
  private func recycle(shown: Range<Int>, fields: Range<Int>) {
    for (key, view) in cells where key != editing && (!shown.contains(key.row) || !fields.contains(key.column)) {
      view.removeFromSuperview()
      cells[key] = nil
    }
    for (key, handle) in rows where !shown.contains(key) {
      handle.removeFromSuperview()
      rows[key] = nil
    }
    for (key, handle) in columns where !fields.contains(key) {
      handle.removeFromSuperview()
      sizes[key]?.removeFromSuperview()
      (columns[key], sizes[key]) = (nil, nil)
    }
  }
  private func placeHeaders(_ fields: Range<Int>) {
    for index in fields {
      let handle = columns[index] ?? makeHandle(.column, index), sizer = sizes[index] ?? ColumnWidthHandle(frame: .zero)
      (columns[index], sizes[index], handle.menuButton.isEnabled) = (handle, sizer, context.isEnabled)
      strip.content.display(sizer, when: true)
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
    if axis == .row { addSubview(view) } else { strip.content.addSubview(view) }
    view.menuButton.commands = { [weak self] in self?.commands(axis, index) ?? [] }
    view.dropped = { [weak self] location in
      guard let self, context.isEnabled else { return }
      let row = axis == .row, edges = row ? vertical : horizontal
      let position = row ? location.y : rtl ? max(strip.bounds.width, stripWidth) - location.x : location.x
      guard let destination = edges.lastIndex(where: { $0 <= position }), destination + 1 < edges.count else { return }
      move(axis, from: index, to: destination)
    }
    return view
  }
}
private final class MarkdownTableCell: WorkspaceSurface {
  private let label = WorkspaceLabel(), button = WorkspaceButton("", iconOnly: true)
  private(set) var field: WorkspaceInput?
  private var displayed: String?, query: String?
  var activate: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    setSurface(border: .separator, borderWidth: 0.5)
    label.configureAccessibility(isElement: false)
    button.makeTransparent()
    addSubviews([label, button])
    button.invoke = { [weak self] in self?.activate?() }
  }
  func show(_ cell: MarkdownTableSource.Cell, table: MarkdownTableSource, query: String?, context: NativeViewContext) {
    use(context)
    let value = table.text(at: cell)
    button.identify("workspace.editor.table.\(cell.row).\(cell.column)", label: "Row \(cell.row + 1), column \(cell.column + 1)" + (value.isEmpty ? "" : ", " + value))
    button.isEnabled = context.isEnabled
    if displayed != value || self.query != query {
      (displayed, self.query) = (value, query)
      let inline = FilePreviewView.inlineMarkdown(value), text = query.map { WorkspaceMarkdownFind.highlighting(inline, query: $0) } ?? inline
      (label.font, label.attributedText) = (cell.row == 0 ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.body.font, NSAttributedString(text))
    }
    let align = table.alignment(of: cell.column)
    label.align(align == .center ? .center : (align == .right) != rtl ? .right : .left)
  }
  func begin(value: String) -> WorkspaceInput {
    let input = WorkspaceInput("", label: button.currentAccessibilityLabel())
    input.setBorderless()
    (input.value, label.isHidden, button.isHidden) = (value, true, true)
    let old = field
    field = input
    old?.removeFromSuperview()
    addSubview(input)
    requestLayout()
    return input
  }
  func end() {
    let old = field
    old?.ended = nil
    field = nil
    old?.removeFromSuperview()
    (label.isHidden, button.isHidden) = (false, false)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    return CGSize(width: width, height: max(31, (field?.intrinsicContentSize.height ?? label.height(for: max(1, width - 12))) + 12))
  }
  override func placeContents() {
    let rect = bounds.insetBy(dx: 6, dy: 6)
    button.place(in: bounds)
    label.place(in: rect)
    field?.place(in: rect)
  }
}
private final class MarkdownTableHandle: WorkspaceSurface {
  let menuButton = WorkspaceMenuButton(), row: Bool
  var dropped: ((CGPoint) -> Void)?
  init(axis: MarkdownTableSource.Axis, index: Int) {
    row = axis == .row
    super.init(frame: .zero)
    menuButton.show("\(row ? "Row" : "Column") \(index + 1) actions", symbol: row ? "ellipsis.vertical" : "ellipsis", iconOnly: true)
    addSubview(menuButton)
    let pan = NativePanGesture(target: self, action: #selector(dragged(_:)))
    configureSingleDrag(pan)
    addGestureRecognizer(pan)
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  @objc private func dragged(_ gesture: NativePanGesture) {
    guard let document = parentView else { return }
    let (location, translation) = (gesture.location(in: document), gesture.translation(in: document))
    switch gesture.state {
    case .began, .changed: menuButton.place(in: bounds.offsetBy(dx: row ? 0 : translation.x, dy: row ? translation.y : 0))
    case .ended:
      menuButton.place(in: bounds)
      dropped?(location)
    default: menuButton.place(in: bounds)
    }
  }
}
private final class ColumnWidthHandle: AdjustableSliderSurface {
  private let rule = NativeView(frame: .zero)
  private var start: CGFloat?, width: CGFloat = 0, resize: ((CGFloat) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify(nil, label: "Column width")
    rule.setSurface(background: .tertiaryLabel)
    configureSliderAccessibility()
    addSubview(rule)
    addGestureRecognizer(NativePanGesture(target: self, action: #selector(dragged(_:))))
  }
  func show(width: CGFloat, context: NativeViewContext, resize: @escaping (CGFloat) -> Void) {
    if self.width != width || rtl != context.isRightToLeft || self.context.isEnabled != context.isEnabled {
      use(context)
      self.width = width
      updateSliderAccessibilityValue(width)
    }
    self.resize = resize
  }
  override func adjustSlider(by delta: CGFloat) { change(width + delta) }
  private func change(_ value: CGFloat) { if context.isEnabled { resize?(min(600, max(72, value))) } }
  @objc private func dragged(_ gesture: NativePanGesture) {
    switch gesture.state {
    case .began, .changed, .ended:
      let baseline = start ?? width
      start = gesture.state == .ended ? nil : baseline
      change(baseline + gesture.translation(in: nil).x * (rtl ? -1 : 1))
    default: start = nil
    }
  }
  override func placeContents() { rule.place(x: floor(bounds.midX) - 1, y: floor(bounds.midY) - 7, width: 2, height: 14) }
}
final class MarkdownTablePicker: WorkspaceSurface {
  private let label = WorkspaceLabel("Insert Table", style: .caption), count = MarkdownTableSource.sizes.count
  private var buttons: [WorkspaceButton] = [], hovered: Int?
  var insert: ((Int, Int) -> Void)?
  private var step: CGFloat { platformValue(mac: 25, touch: 42) }
  var size: CGSize { CGSize(width: CGFloat(count) * step + 20, height: CGFloat(count) * step + 48) }
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(label)
    for rows in MarkdownTableSource.sizes {
      for columns in MarkdownTableSource.sizes {
        let index = buttons.count
        let button = WorkspaceButton("Insert \(rows) by \(columns) table", iconOnly: true) { [weak self] in self?.insert?(rows, columns) }
        button.setSurface(border: .secondaryLabel, borderWidth: 1, cornerRadius: 3)
        button.onHover { [weak self] inside in if inside, self?.hovered != index { self?.highlight(index) } }
        buttons.append(button)
        addSubview(button)
      }
    }
    onHover { [weak self] inside in if !inside { self?.highlight(nil) } }
    highlight(nil)
  }
  private func highlight(_ index: Int?) {
    hovered = index
    let (rows, columns) = (index.map { $0 / count + 1 } ?? 0, index.map { $0 % count + 1 } ?? 0)
    label.value = rows == 0 ? "Insert Table" : "\(rows) × \(columns) table"
    for (offset, button) in buttons.enumerated() {
      let active = offset / count < rows && offset % count < columns, color = active ? NativeColor.controlAccent : .secondaryLabel
      button.setSurface(background: color.withAlphaComponent(active ? 0.3 : 0.12), border: .secondaryLabel, borderWidth: 1, cornerRadius: 3)
    }
  }
  override func placeContents() {
    let leading = max(0, floor((bounds.width - CGFloat(count) * step) / 2))
    label.place(x: leading, y: 8, width: bounds.width - leading * 2, height: 26)
    for (index, button) in buttons.enumerated() {
      position(button, leading: leading + CGFloat(index % count) * step, top: 38 + CGFloat(index / count) * step, width: step - 2, height: step - 2)
    }
  }
}
