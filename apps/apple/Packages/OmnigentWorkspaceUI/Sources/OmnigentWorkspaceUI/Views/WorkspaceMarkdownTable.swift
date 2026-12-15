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
