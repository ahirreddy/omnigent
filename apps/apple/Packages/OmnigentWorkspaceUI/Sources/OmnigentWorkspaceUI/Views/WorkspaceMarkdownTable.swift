import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The editable, horizontally scrolling grid of a rendered table block.
struct WorkspaceMarkdownTable: WorkspaceScreen {
  let document: MarkdownEditingDocument
  let block: MarkdownEditingBlock
  let editor: FileEditor
  let renderer: WorkspaceMarkdownRenderer
  var findQuery: String?
  let onSelection: (NSRange?) -> Void
  let onRemove: () -> Void

  func makeView() -> NativeView {
    let view = MarkdownGrid(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let grid = view as? MarkdownGrid else { return }
    grid.bind(context) { [weak grid] in grid?.show(self) }
  }
}

final class MarkdownGrid: WorkspaceSurface {
  typealias Cell = MarkdownTableSource.Cell
  typealias Axis = MarkdownTableSource.Axis
  private let canvas = MarkdownGridCanvas(frame: .zero)
  private var fallback: NativeView?
  private var model: WorkspaceMarkdownTable?
  private var source: String?
  private var table: MarkdownTableSource?
  private var editing: Cell?
  private var beforeTyping: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.editor.markdownTable")
    addSubview(canvas)
    canvas.begin = { [weak self] in self?.begin($0) }
    canvas.move = { [weak self] in self?.move($0, from: $1, to: $2) }
    canvas.commands = { [weak self] axis, index in self?.commands(axis, index) ?? [] }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ next: WorkspaceMarkdownTable) {
    let reset =
      model?.block !== next.block || source?.utf8.elementsEqual(next.block.source.utf8) != true
    model = next
    if reset {
      canvas.end()
      editing = nil
      beforeTyping = nil
      source = next.block.source
      table = MarkdownTableSource(next.block.source)
    }
    canvas.isHidden = table == nil
    if let table {
      fallback?.removeFromSuperview()
      fallback = nil
      canvas.show(table, query: next.findQuery, context: context)
    } else if reset || fallback == nil {
      fallback?.removeFromSuperview()
      let view = next.renderer.render(next.block.source, context)
      fallback = view
      addSubview(view)
    }
    invalidateMeasurement()
  }

  override func attached(_ visible: Bool) {
    if !visible { finishCell() }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    if let fallback { return fallback.contentSizeThatFits(width: limit.width) }
    return canvas.preferredSize(in: limit)
  }

  override func placeContents() { (fallback ?? canvas).place(in: bounds) }
  func visible(in rect: CGRect) { canvas.visible(in: rect) }

  private func begin(_ cell: Cell) {
    finishCell()
    guard let model, let table, table.rows.indices.contains(cell.row),
      (0..<table.width).contains(cell.column), context.isEnabled
    else { return }
    beforeTyping = model.document.source
    editing = cell
    select(cell, in: table)
    let input = canvas.edit(cell, text: table.text(at: cell))
    input.changed = { [weak self] text in self?.replace(cell, text: text) }
    input.submitted = { [weak self] in self?.finishCell() }
    input.ended = { [weak self, weak input] in
      DispatchQueue.main.async { [weak self, weak input] in
        guard let self, let input, canvas.input === input else { return }
        finishCell()
      }
    }
    input.navigate = { [weak self] in self?.navigate(from: cell, backwards: $0) == true }
    input.focus()
  }

  private func replace(_ cell: Cell, text: String) {
    guard cell == editing, var updated = table else { return }
    updated.set(text, at: cell)
    apply(updated)
    select(cell, in: updated)
  }

  private func select(_ cell: Cell, in table: MarkdownTableSource) {
    guard let model else { return }
    model.onSelection(model.document.rangeInDocument(table.range(of: cell), block: model.block))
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
    if mounted, let input = canvas.input, input.value != table?.text(at: cell) {
      replace(cell, text: input.value)
    }
    if mounted, let beforeTyping {
      model.document.rememberTableChange(
        from: beforeTyping, editor: model.editor, undo: undoManager)
    }
    self.beforeTyping = nil
    editing = nil
    canvas.end()
    if let table { canvas.show(table, query: model.findQuery, context: context) }
  }

  private func apply(_ updated: MarkdownTableSource) {
    guard let model else { return }
    table = updated
    let text = updated.source
    source = text
    model.block.source = text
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
    if table.rows.isEmpty {
      model.onRemove()
    } else {
      canvas.show(table, query: model.findQuery, context: context)
      invalidateMeasurement()
    }
  }

  private func insert(_ axis: Axis, at index: Int) {
    if axis == .column { canvas.widths.insert(155, at: index) }
    change { $0.insert(axis, at: index) }
  }

  private func remove(_ axis: Axis, at index: Int) {
    if axis == .column { canvas.widths.remove(at: index) }
    change { $0.remove(axis, at: index) }
  }

  private func move(_ axis: Axis, from start: Int, to end: Int) {
    let count = axis == .row ? table?.rows.count : table?.width
    guard let count, (0..<count).contains(start), (0..<count).contains(end), start != end else {
      return
    }
    if axis == .column { canvas.widths.insert(canvas.widths.remove(at: start), at: end) }
    change { $0.move(axis, from: start, to: end) }
  }

  private func commands(_ axis: Axis, _ index: Int) -> [WorkspaceCommand] {
    guard let table else { return [] }
    let row = axis == .row
    let count = row ? table.rows.count : table.width
    guard (0..<count).contains(index) else { return [] }
    var items = [
      WorkspaceCommand(title: row ? "Insert Row Above" : "Insert Column Before") { [weak self] in
        self?.insert(axis, at: index)
      },
      WorkspaceCommand(title: row ? "Insert Row Below" : "Insert Column After") { [weak self] in
        self?.insert(axis, at: index + 1)
      },
      WorkspaceCommand(
        title: row ? "Move Row Up" : "Move Column Left", enabled: index > 0
      ) { [weak self] in
        self?.move(axis, from: index, to: index - 1)
      },
      WorkspaceCommand(
        title: row ? "Move Row Down" : "Move Column Right", enabled: index + 1 < count
      ) { [weak self] in
        self?.move(axis, from: index, to: index + 1)
      },
    ]
    if !row {
      let options: [MarkdownTableSource.ColumnAlignment?] = [nil, .left, .center, .right]
      for option in options {
        items.append(
          WorkspaceCommand(
            title: option?.rawValue.capitalized ?? "Default",
            selected: table.alignment(of: index) == option, group: "Column Alignment"
          ) { [weak self] in self?.change { $0.align(column: index, to: option) } })
      }
    }
    items.append(
      WorkspaceCommand(title: row ? "Delete Row" : "Delete Column") { [weak self] in
        self?.remove(axis, at: index)
      })
    items.append(
      WorkspaceCommand(title: "Delete Table") { [weak self] in
        self?.change { $0.rows.removeAll() }
      })
    return items
  }
}

// MARK: - Grid Canvas

/// Only visible rows and columns have controls. Keep the active cell mounted while scrolling.
final class MarkdownGridCanvas: WorkspaceSurface {
  typealias Cell = MarkdownTableSource.Cell
  typealias Axis = MarkdownTableSource.Axis
  private let strip = NativeScrollPane(content: NativeLayoutView(frame: .zero), axis: .horizontal)
  private var stripWidth: CGFloat = 0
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
    strip.scrolled = { [weak self] _ in self?.requestLayout() }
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
    stripWidth = horizontal.last ?? 0
    strip.documentWidth = stripWidth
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
        strip.scrollView.scrollerStyle == .legacy
          && stripWidth + 24 > (limit.width ?? bounds.width) ? 16 : 0
    #else
      let extra: CGFloat = 0
    #endif
    return CGSize(width: limit.width ?? bounds.width, height: (vertical.last ?? 0) + extra)
  }

  private func frame(_ cell: Cell) -> CGRect {
    let column = cell.column
    let leading = horizontal[column]
    let origin =
      rtl ? max(stripWidth, strip.bounds.width) - leading - widths[column] : leading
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
    let origin = rtl ? max(0, stripWidth - strip.viewport.maxX) : strip.viewport.minX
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
      strip.content.addSubview(view)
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
    view.menuButton.commands = { [weak self] in self?.commands?(axis, index) ?? [] }
    view.dropped = { [weak self] location in
      guard let self, context.isEnabled else { return }
      let row = axis == .row
      let position =
        row
        ? location.y : rtl ? max(strip.bounds.width, stripWidth) - location.x : location.x
      let edges = row ? vertical : horizontal
      guard let destination = edges.lastIndex(where: { $0 <= position }),
        destination + 1 < edges.count
      else { return }
      move?(axis, index, destination)
    }
    return view
  }
}

// MARK: - Cell Field

/// A cell's Markdown stays styled until its native text field takes keyboard focus.
final class MarkdownTableCell: WorkspaceSurface {
  private let label = WorkspaceLabel()
  private let button = WorkspaceButton("", iconOnly: true)
  private(set) var field: WorkspaceInput?
  private var displayed: String?
  private var query: String?
  var activate: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.borderWidth = 0.5
      layer?.borderColor = NSColor.separatorColor.cgColor
      button.isTransparent = true
      label.setAccessibilityElement(false)
    #else
      layer.borderWidth = 0.5
      layer.borderColor = UIColor.separator.cgColor
      label.isAccessibilityElement = false
    #endif
    addSubview(label)
    addSubview(button)
    button.invoke = { [weak self] in self?.activate?() }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ cell: MarkdownTableSource.Cell, table: MarkdownTableSource,
    query: String?, context: NativeViewContext
  ) {
    use(context)
    let value = table.text(at: cell)
    let name = "Row \(cell.row + 1), column \(cell.column + 1)"
    button.identify(
      "workspace.editor.table.\(cell.row).\(cell.column)",
      label: name + (value.isEmpty ? "" : ", " + value))
    button.isEnabled = context.isEnabled
    if displayed != value || self.query != query {
      displayed = value
      self.query = query
      let inline = FilePreviewView.inlineMarkdown(value)
      let text = query.map { WorkspaceMarkdownFind.highlighting(inline, query: $0) } ?? inline
      #if os(macOS)
        label.font = cell.row == 0 ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.body.font
        label.attributedStringValue = NSAttributedString(text)
      #else
        label.font = cell.row == 0 ? WorkspaceTextStyle.heading.font : WorkspaceTextStyle.body.font
        label.attributedText = NSAttributedString(text)
      #endif
    }
    switch table.alignment(of: cell.column) {
    case .center: label.align(.center)
    case .right: label.align(rtl ? .left : .right)
    default: label.align(rtl ? .right : .left)
    }
  }

  func begin(value: String) -> WorkspaceInput {
    let input = WorkspaceInput("", label: buttonLabel)
    #if os(macOS)
      input.textField.isBordered = false
      input.textField.drawsBackground = false
      input.textField.focusRingType = .none
    #else
      input.textField.borderStyle = .none
    #endif
    input.value = value
    label.isHidden = true
    button.isHidden = true
    field = input
    addSubview(input)
    requestLayout()
    return input
  }

  private var buttonLabel: String {
    #if os(macOS)
      button.accessibilityLabel() ?? ""
    #else
      button.accessibilityLabel ?? ""
    #endif
  }

  func end() {
    field?.ended = nil
    field?.removeFromSuperview()
    field = nil
    label.isHidden = false
    button.isHidden = false
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? bounds.width
    let height = field?.intrinsicContentSize.height ?? label.height(for: max(1, width - 12))
    return CGSize(width: width, height: max(31, height + 12))
  }

  override func placeContents() {
    button.place(in: bounds)
    let rect = bounds.insetBy(dx: 6, dy: 6)
    label.place(in: rect)
    field?.place(in: rect)
  }
}

// MARK: - Drag & Width Handles

#if os(macOS)
  private typealias TablePan = NSPanGestureRecognizer
#else
  private typealias TablePan = UIPanGestureRecognizer
#endif

/// A click opens the actions. A drag reorders within this table and axis only.
final class MarkdownTableHandle: WorkspaceSurface {
  let menuButton = WorkspaceMenuButton()
  let row: Bool
  var dropped: ((CGPoint) -> Void)?

  init(axis: MarkdownTableSource.Axis, index: Int) {
    row = axis == .row
    super.init(frame: .zero)
    menuButton.show(
      "\(row ? "Row" : "Column") \(index + 1) actions",
      symbol: row ? "ellipsis.vertical" : "ellipsis", iconOnly: true)
    addSubview(menuButton)
    let pan = TablePan(target: self, action: #selector(dragged(_:)))
    #if os(macOS)
      pan.delaysPrimaryMouseButtonEvents = true
    #else
      pan.maximumNumberOfTouches = 1
    #endif
    addGestureRecognizer(pan)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  override func placeContents() { menuButton.place(in: bounds) }

  @objc private func dragged(_ gesture: TablePan) {
    #if os(macOS)
      guard let document = unsafe superview else { return }
    #else
      guard let document = superview else { return }
    #endif
    let location = gesture.location(in: document)
    let translation = gesture.translation(in: document)
    switch gesture.state {
    case .began, .changed:
      menuButton.place(
        in: bounds.offsetBy(
          dx: row ? 0 : translation.x, dy: row ? translation.y : 0))
    case .ended:
      menuButton.place(in: bounds)
      dropped?(location)
    default:
      menuButton.place(in: bounds)
    }
  }
}

final class ColumnWidthHandle: WorkspaceSurface {
  private let rule = NativeView(frame: .zero)
  private var start: CGFloat?
  private var width: CGFloat = 0
  private var resize: ((CGFloat) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify(nil, label: "Column width")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
      rule.wantsLayer = true
      rule.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
    #else
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
      rule.backgroundColor = .tertiaryLabel
    #endif
    addSubview(rule)
    addGestureRecognizer(TablePan(target: self, action: #selector(dragged(_:))))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(width: CGFloat, context: NativeViewContext, resize: @escaping (CGFloat) -> Void) {
    if self.width != width || rtl != context.isRightToLeft
      || self.context.isEnabled != context.isEnabled
    {
      use(context)
      self.width = width
      #if os(macOS)
        setAccessibilityValue(width)
      #else
        accessibilityValue = "\(Int(width))"
      #endif
    }
    self.resize = resize
  }

  private func change(_ value: CGFloat) {
    guard context.isEnabled else { return }
    resize?(min(600, max(72, value)))
  }

  @objc private func dragged(_ gesture: TablePan) {
    switch gesture.state {
    case .began, .changed, .ended:
      let baseline = start ?? width
      start = gesture.state == .ended ? nil : baseline
      change(baseline + gesture.translation(in: nil).x * (rtl ? -1 : 1))
    default: start = nil
    }
  }

  #if os(macOS)
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func accessibilityPerformIncrement() -> Bool {
      change(width + 16)
      return true
    }
    override func accessibilityPerformDecrement() -> Bool {
      change(width - 16)
      return true
    }
  #else
    override func accessibilityIncrement() { change(width + 16) }
    override func accessibilityDecrement() { change(width - 16) }
  #endif

  override func placeContents() {
    rule.place(x: floor(bounds.midX) - 1, y: floor(bounds.midY) - 7, width: 2, height: 14)
  }
}

// MARK: - Size Picker

/// Chooses one to six rows and columns. The highlighted rectangle previews the insertion.
final class MarkdownTablePicker: WorkspaceSurface {
  private let label = WorkspaceLabel("Insert Table", style: .caption)
  private var buttons: [WorkspaceButton] = []
  private let count = MarkdownTableSource.sizes.count
  private var hovered: Int?
  var insert: ((Int, Int) -> Void)?

  private var step: CGFloat {
    #if os(macOS)
      25
    #else
      42
    #endif
  }

  var size: CGSize {
    CGSize(width: CGFloat(count) * step + 20, height: CGFloat(count) * step + 48)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(label)
    for rows in MarkdownTableSource.sizes {
      for columns in MarkdownTableSource.sizes {
        let button = WorkspaceButton(
          "Insert \(rows) by \(columns) table", iconOnly: true
        ) { [weak self] in
          self?.insert?(rows, columns)
        }
        #if os(macOS)
          button.wantsLayer = true
          button.layer?.borderWidth = 1
          button.layer?.cornerRadius = 3
          button.layer?.borderColor = NSColor.secondaryLabelColor.cgColor
        #else
          button.layer.borderWidth = 1
          button.layer.cornerRadius = 3
          button.layer.borderColor = UIColor.secondaryLabel.cgColor
        #endif
        buttons.append(button)
        addSubview(button)
      }
    }
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero,
          options: [
            .activeInKeyWindow, .mouseMoved,
            .mouseEnteredAndExited, .inVisibleRect,
          ], owner: self))
    #else
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    #endif
    highlight(nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  #if os(macOS)
    override func mouseMoved(with event: NSEvent) {
      hoveredAt(convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
  #else
    @objc private func hover(_ sender: UIHoverGestureRecognizer) {
      if sender.state == .ended { highlight(nil) } else { hoveredAt(sender.location(in: self)) }
    }
  #endif

  private func hoveredAt(_ point: CGPoint) {
    let index = buttons.firstIndex { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }
    if index != hovered { highlight(index) }
  }

  private func highlight(_ index: Int?) {
    hovered = index
    let rows = index.map { $0 / count + 1 } ?? 0
    let columns = index.map { $0 % count + 1 } ?? 0
    label.value = rows == 0 ? "Insert Table" : "\(rows) × \(columns) table"
    for (offset, button) in buttons.enumerated() {
      let active = offset / count < rows && offset % count < columns
      #if os(macOS)
        let color = active ? NSColor.controlAccentColor : .secondaryLabelColor
        button.layer?.backgroundColor = color.withAlphaComponent(active ? 0.3 : 0.12).cgColor
      #else
        let color = active ? tintColor ?? .systemBlue : .secondaryLabel
        button.backgroundColor = color.withAlphaComponent(active ? 0.3 : 0.12)
      #endif
    }
  }

  override func placeContents() {
    let leading = max(0, floor((bounds.width - CGFloat(count) * step) / 2))
    label.place(x: leading, y: 8, width: bounds.width - leading * 2, height: 26)
    for (index, button) in buttons.enumerated() {
      position(
        button, leading: leading + CGFloat(index % count) * step,
        top: 38 + CGFloat(index / count) * step, width: step - 2, height: step - 2)
    }
  }
}
