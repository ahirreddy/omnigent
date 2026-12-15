import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Query state is local to a file or sheet. Both platforms use the core's ranks and source row ids.
struct DataTableView: WorkspaceScreen {
  let table: DataTablePreview
  var query = DataTableQuery()
  var find = DataTableFind()

  func makeView() -> NativeView {
    let view = DataTablePane(frame: .zero)
    update(view)
    return view
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? DataTablePane else { return }
    pane.bind(context) { [weak pane] in pane?.show(self) }
  }
}

struct DataTableRows {
  let table: DataTablePreview
  let shown: [Int]
  let sort: DataTableQuery.Sort?
  let find: DataTableFind
  let compact: Bool

  func header(_ column: DataTableColumn) -> String {
    "\(column.name)  \(column.type.rawValue)"
  }

  func highlight(_ row: Int, _ column: Int) -> DataTableFindHighlight {
    DataTableFindHighlight(find, row: row, column: column)
  }

  func copyCommands(row: Int, column: Int?) -> [WorkspaceCommand] {
    var items: [WorkspaceCommand] = []
    if let column {
      let value = table.cell(row, column)
      items.append(
        WorkspaceCommand(title: "Copy Cell", symbol: "doc.on.doc") {
          WorkspacePlatform.copy(value)
        })
    }
    items.append(
      WorkspaceCommand(title: "Copy Row", symbol: "doc.on.doc") {
        WorkspacePlatform.copy(table.rowText(row))
      })
    return items
  }
}

final class DataTablePane: WorkspaceSurface {
  private let header = DataTableBar(frame: .zero)
  private let findBar = WorkspaceFindBar(
    "Find in Table", prefix: "workspace.table.find", showsIcon: true)
  private let note = WorkspaceLabel(style: .caption, secondary: true)
  private let grid = DataTableGrid()
  private var filters: [Int: DataTableFilterRow] = [:]
  private var table: DataTablePreview?
  private var query = DataTableQuery()
  private var find = DataTableFind()
  private var shown: [Int] = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.table")
    note.identify("workspace.table.note")
    addSubview(header)
    addSubview(grid)
    grid.sort = { [weak self] column in
      self?.query.cycleSort(column)
      self?.applyQuery()
    }
    header.add = { [weak self] column in
      guard let self else { return }
      query.addFilter(column)
      applyQuery()
      filters[column]?.field.focus()
    }
    header.sort = { [weak self] sort in
      self?.query.sort = sort
      self?.applyQuery()
    }
    findBar.field.changed = { [weak self] text in
      self?.find.text = text
      self?.search()
    }
    findBar.step = { [weak self] forward in self?.step(forward) }
    #if os(macOS)
      findBar.close = { [weak self] in
        guard let self else { return }
        unsafe self.window?.makeFirstResponder(self.grid.table)
        find.close()
        present()
      }
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  var findActions: DataTableFindActions {
    DataTableFindActions(
      show: { [weak self] in self?.openFind() },
      next: { [weak self] in self?.step(true) },
      previous: { [weak self] in self?.step(false) })
  }

  private var compact: Bool {
    #if os(macOS)
      false
    #else
      traitCollection.horizontalSizeClass == .compact
    #endif
  }

  func show(_ model: DataTableView) {
    if table?.columns.map(\.name) != model.table.columns.map(\.name) {
      query = model.query
      find = model.find
      #if os(iOS)
        find.isShown = true
      #endif
    }
    let changed = table != model.table
    table = model.table
    note.value = model.table.omissionNote ?? ""
    display(note, when: !note.value.isEmpty)
    applyQuery(recalculate: changed)
  }

  private func applyQuery(recalculate: Bool = true) {
    guard let table else { return }
    if recalculate { shown = query.rows(of: table) }
    header.show(table, query: query, count: shown.count, compact: compact, context: context)
    updateFilters(table)
    if recalculate && find.isShown {
      search()
    } else {
      present()
    }
  }

  private func updateFilters(_ table: DataTablePreview) {
    for (column, row) in filters where !query.filters.contains(where: { $0.column == column }) {
      row.removeFromSuperview()
      filters[column] = nil
    }
    for filter in query.filters {
      let column = filter.column
      let name = table.columns.first { $0.id == column }?.name ?? ""
      let row = filters[column] ?? DataTableFilterRow(column: column)
      row.show(name, text: filter.text, context: context)
      if filters[column] == nil {
        filters[column] = row
        addSubview(row)
        row.field.changed = { [weak self] text in
          guard let self, let index = query.filters.firstIndex(where: { $0.column == column })
          else { return }
          query.filters[index].text = text
          applyQuery()
        }
        row.remove = { [weak self] in
          self?.query.removeFilter(column)
          self?.applyQuery()
        }
      }
    }
  }

  private func present() {
    guard let table else { return }
    display(findBar, when: find.isShown)
    if find.isShown {
      findBar.field.value = find.text
      findBar.show(find.status, hasMatches: !find.matches.isEmpty, context: context)
    }
    grid.show(
      DataTableRows(table: table, shown: shown, sort: query.sort, find: find, compact: compact),
      context: context)
    requestLayout()
  }

  private func search() {
    guard let table else { return }
    find.search(table, rows: shown)
    present()
  }

  @objc private func openFind() {
    find.isShown = true
    search()
    findBar.field.focus()
  }

  private func step(_ forward: Bool) {
    if find.isShown { find.step(forward: forward) } else { openFind() }
    present()
  }

  #if os(iOS)
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand] {
      [
        UIKeyCommand(input: "f", modifierFlags: .command, action: #selector(openFind)),
        UIKeyCommand(input: "g", modifierFlags: .command, action: #selector(advance)),
        UIKeyCommand(input: "g", modifierFlags: [.command, .shift], action: #selector(goBack)),
      ]
    }

    @objc private func advance() { step(true) }
    @objc private func goBack() { step(false) }
  #endif

  override func placeContents() {
    let width = bounds.width
    var top: CGFloat = 0
    func placeRow(_ row: NativeLayoutView) {
      let height = row.preferredSize(in: .init(width: width)).height
      row.place(x: 0, y: top, width: width, height: height)
      top += height
    }
    placeRow(header)
    if find.isShown { placeRow(findBar) }
    if !note.value.isEmpty {
      let height = note.height(for: max(1, width - 20))
      note.place(x: 10, y: top, width: width - 20, height: height)
      top += height + 6
    }
    for filter in query.filters {
      if let row = filters[filter.column] { placeRow(row) }
    }
    grid.place(x: 0, y: top, width: width, height: bounds.height - top)
  }
}

extension DataColumnType {
  /// The symbol before a column's name.
  var symbol: String {
    switch self {
    case .number: "number"
    case .date: "calendar"
    case .text: "textformat"
    }
  }
}
