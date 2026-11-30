import SwiftUI

/// Each cell can be edited within the table; handles act on its row or column.
struct WorkspaceMarkdownTable: View {
  typealias Cell = MarkdownTableSource.Cell
  typealias Axis = MarkdownTableSource.Axis
  let document: MarkdownEditingDocument
  let block: MarkdownEditingBlock
  let editor: FileEditor
  let renderer: WorkspaceMarkdownRenderer
  var findQuery: String?
  let onSelection: (NSRange?) -> Void
  let onRemove: () -> Void
  @Environment(\.undoManager) private var undo
  @State private var table: MarkdownTableSource?
  @State private var editing: Cell?
  @State private var text = ""
  @State private var beforeTyping: String?
  @State private var dragID = UUID()
  @State private var widths: [CGFloat] = []
  @FocusState private var focusedCell: Cell?

  var body: some View {
    Group {
      if let table {
        if !table.rows.isEmpty {
          ScrollView(.horizontal) {
            LazyVStack(alignment: .leading, spacing: 0) {
              HStack(spacing: 0) {
                Color.clear.frame(width: 24)
                ForEach(0..<table.width, id: \.self) { column in
                  HStack {
                    handle(.column, index: column, count: table.width)
                    Spacer()
                    columnSizer(column)
                  }.frame(width: width(column))
                }
              }
              ForEach(table.rows.indices, id: \.self) { row in
                HStack(alignment: .top, spacing: 0) {
                  handle(.row, index: row, count: table.rows.count).frame(width: 24)
                  ForEach(0..<table.width, id: \.self) { column in
                    cell(.init(row: row, column: column), table: table)
                      .frame(width: width(column), alignment: alignment(table, column: column))
                      .border(.quaternary)
                  }
                }
              }
            }
            .fixedSize(horizontal: true, vertical: false)
          }
          .accessibilityIdentifier("workspace.editor.markdownTable")
        }
      } else {
        renderer.render(block.source)
      }
    }
    .onAppear {
      table = MarkdownTableSource(block.source)
      widths = Array(repeating: 155, count: table?.width ?? 0)
    }
    .onChange(of: focusedCell) { _, focused in if focused == nil { finishCell() } }
    .onDisappear { finishCell() }
  }

  private func width(_ column: Int) -> CGFloat {
    widths.indices.contains(column) ? widths[column] : 155
  }

  private func alignment(_ table: MarkdownTableSource, column: Int) -> Alignment {
    switch table.alignment(of: column) {
    case .center: .center
    case .right: .trailing
    default: .leading
    }
  }

  @ViewBuilder private func cell(_ cell: Cell, table: MarkdownTableSource) -> some View {
    let name = "Row \(cell.row + 1), column \(cell.column + 1)"
    if editing == cell {
      let value = Binding(
        get: { text },
        set: { newText in
          guard var updated = self.table else { return }
          text = newText
          updated.set(newText, at: cell)
          apply(updated)
          select(cell, in: updated)
        })
      Group {
        #if os(macOS)
          MarkdownTableCellField(
            text: value, finish: { if editing == cell { finishCell() } },
            navigate: { navigate(from: cell, backwards: $0) })
        #else
          TextField(name, text: value)
            .textFieldStyle(.plain).focused($focusedCell, equals: cell)
            .onSubmit { finishCell() }
            .onKeyPress(keys: [.tab], phases: .down) { key in
              guard key.modifiers.isSubset(of: [.shift]) else { return .ignored }
              return navigate(from: cell, backwards: key.modifiers.contains(.shift))
                ? .handled : .ignored
            }
        #endif
      }
      .padding(6).frame(maxWidth: .infinity, minHeight: 31, alignment: .leading)
      .accessibilityLabel(name)
    } else {
      let raw = table.text(at: cell)
      Button {
        begin(cell, in: table)
      } label: {
        let inline = try? AttributedString(
          markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let text = inline ?? AttributedString(raw)
        Text(findQuery.map { WorkspaceMarkdownFind.highlighting(text, query: $0) } ?? text)
          .fontWeight(cell.row == 0 ? .semibold : .regular)
          .padding(6)
          .frame(
            maxWidth: .infinity, minHeight: 31, alignment: alignment(table, column: cell.column)
          )
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(name + (raw.isEmpty ? "" : ", " + raw))
      .accessibilityIdentifier("workspace.editor.table.\(cell.row).\(cell.column)")
    }
  }

  private func begin(_ cell: Cell, in table: MarkdownTableSource) {
    finishCell()
    beforeTyping = document.source
    text = table.text(at: cell)
    editing = cell
    select(cell, in: table)
    #if !os(macOS)
      focusedCell = cell
    #endif
  }

  private func navigate(from cell: Cell, backwards: Bool) -> Bool {
    guard let table, table.width > 0 else { return false }
    let next = cell.row * table.width + cell.column + (backwards ? -1 : 1)
    guard next >= 0 else { return false }
    if next == table.rows.count * table.width { change { $0.insert(.row, at: $0.rows.count) } }
    guard let updated = self.table else { return false }
    begin(Cell(row: next / updated.width, column: next % updated.width), in: updated)
    return true
  }

  private func select(_ cell: Cell, in table: MarkdownTableSource) {
    onSelection(document.rangeInDocument(table.range(of: cell), block: block))
  }

  private func finishCell() {
    guard document.blocks.contains(where: { $0 === block }), let cell = editing, var table else {
      return
    }
    if table.text(at: cell) != text {
      table.set(text, at: cell)
      apply(table)
    }
    if let beforeTyping {
      document.rememberTableChange(from: beforeTyping, editor: editor, undo: undo)
    }
    self.beforeTyping = nil
    editing = nil
  }

  private func apply(_ updated: MarkdownTableSource) {
    table = updated
    block.source = updated.source
    editor.textEdited { document.source }
  }

  private func change(_ action: (inout MarkdownTableSource) -> Void) {
    finishCell()
    guard var table else { return }
    let before = document.source
    action(&table)
    apply(table)
    onSelection(nil)
    document.rememberTableChange(from: before, editor: editor, undo: undo)
    if table.rows.isEmpty { onRemove() }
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
    guard let count, (0..<count).contains(start), (0..<count).contains(end) else { return }
    if axis == .column { widths.insert(widths.remove(at: start), at: end) }
    change { $0.move(axis, from: start, to: end) }
  }

  private func handle(_ axis: Axis, index: Int, count: Int) -> some View {
    let row = axis == .row
    let prefix = "\(dragID.uuidString)/\(axis.rawValue)/"
    return Menu {
      Button(row ? "Insert Row Above" : "Insert Column Before") {
        insert(axis, at: index)
      }
      Button(row ? "Insert Row Below" : "Insert Column After") {
        insert(axis, at: index + 1)
      }
      Divider()
      Button(row ? "Move Row Up" : "Move Column Left") {
        move(axis, from: index, to: index - 1)
      }.disabled(index == 0)
      Button(row ? "Move Row Down" : "Move Column Right") {
        move(axis, from: index, to: index + 1)
      }.disabled(index + 1 >= count)
      Divider()
      if !row {
        alignmentPicker(column: index)
        Divider()
      }
      Button(row ? "Delete Row" : "Delete Column", role: .destructive) {
        remove(axis, at: index)
      }
      Button("Delete Table", role: .destructive) { change { $0.rows.removeAll() } }
    } label: {
      Image(systemName: row ? "ellipsis.vertical" : "ellipsis")
        .frame(minWidth: 18, minHeight: 24).contentShape(.rect)
    }
    .buttonStyle(.borderless).menuIndicator(.hidden)
    .accessibilityLabel("\(row ? "Row" : "Column") \(index + 1) actions")
    .draggable(prefix + String(index))
    .dropDestination(for: String.self) { items, _ in
      guard let item = items.first, item.hasPrefix(prefix),
        let from = Int(item.dropFirst(prefix.count))
      else { return false }
      move(axis, from: from, to: index)
      return true
    }
  }

  private func alignmentPicker(column: Int) -> some View {
    Picker(
      "Column Alignment",
      selection: Binding(
        get: { table?.alignment(of: column) },
        set: { alignment in
          change { $0.align(column: column, to: alignment) }
        })
    ) {
      Text("Default").tag(MarkdownTableSource.ColumnAlignment?.none)
      ForEach(MarkdownTableSource.ColumnAlignment.allCases, id: \.self) { alignment in
        Text(alignment.rawValue.capitalized).tag(Optional(alignment))
      }
    }
  }

  private func columnSizer(_ column: Int) -> some View {
    ColumnWidthHandle(width: width(column)) { widths[column] = $0 }
  }
}

private struct ColumnWidthHandle: View {
  let width: CGFloat
  let resize: (CGFloat) -> Void
  @State private var start: CGFloat?
  var body: some View {
    Rectangle().fill(.tertiary).frame(width: 2, height: 14).padding(.horizontal, 4)
      .contentShape(.rect)
      .gesture(
        DragGesture(minimumDistance: 1).onChanged { drag in
          let baseline = start ?? width
          start = baseline
          resize(min(600, max(72, baseline + drag.translation.width)))
        }.onEnded { _ in start = nil }
      )
      .accessibilityLabel("Column width")
      .accessibilityAdjustableAction { direction in
        resize(min(600, max(72, width + (direction == .increment ? 16 : -16))))
      }
  }
}
