import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  import UIKit
#endif

struct DataTableView: SurfaceScreen {
  let table: DataTablePreview
  var query = DataTableQuery()
  var find = DataTableFind()
  func render(in surface: DataTablePane) { surface.show(self) }
}

struct DataTableRows {
  let table: DataTablePreview
  let shown: [Int]
  let sort: DataTableQuery.Sort?
  let find: DataTableFind
  let compact: Bool

  func header(_ column: DataTableColumn) -> String { "\(column.name)  \(column.type.rawValue)" }
  func highlight(_ row: Int, _ column: Int) -> DataTableFindHighlight {
    DataTableFindHighlight(find, row: row, column: column)
  }

  func copyCommands(row: Int, column: Int?) -> [WorkspaceCommand] {
    var items: [WorkspaceCommand] = []
    if let column {
      let value = table.cell(row, column)
      items.append(
        WorkspaceCommand(title: "Copy Cell", symbol: "doc.on.doc") { Pasteboard.copy(value) })
    }
    items.append(
      WorkspaceCommand(title: "Copy Row", symbol: "doc.on.doc") {
        Pasteboard.copy(table.rowText(row))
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

  override var acceptsTouchFocus: Bool { true }
  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    [
      WorkspaceKeyBinding("f") { [weak self] in self?.openFind() },
      WorkspaceKeyBinding("g") { [weak self] in self?.step(true) },
      WorkspaceKeyBinding("g", shift: true) { [weak self] in self?.step(false) },
    ]
  }
  var findActions: DataTableFindActions {
    DataTableFindActions(
      show: { [weak self] in self?.openFind() }, next: { [weak self] in self?.step(true) },
      previous: { [weak self] in self?.step(false) })
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.table")
    note.identify("workspace.table.note")
    addSubviews([header, grid])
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
    findBar.step = { [weak self] in self?.step($0) }
    if platformValue(mac: true, touch: false) {
      findBar.close = { [weak self] in
        guard let self else { return }
        grid.focusTable()
        find.close()
        present()
      }
    }
  }

  func show(_ model: DataTableView) {
    if table?.columns.map(\.name) != model.table.columns.map(\.name) {
      (query, find) = (model.query, model.find)
      if platformValue(mac: false, touch: true) { find.isShown = true }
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
    header.show(
      table, query: query, count: shown.count, compact: isCompactSizeClass, context: context)
    updateFilters(table)
    if recalculate && find.isShown { search() } else { present() }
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
      DataTableRows(
        table: table, shown: shown, sort: query.sort, find: find, compact: isCompactSizeClass),
      context: context)
    requestLayout()
  }

  private func search() {
    guard let table else { return }
    find.search(table, rows: shown)
    present()
  }

  private func openFind() {
    find.isShown = true
    search()
    findBar.field.focus()
  }

  private func step(_ forward: Bool) {
    if find.isShown { find.step(forward: forward) } else { openFind() }
    present()
  }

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
    for filter in query.filters { if let row = filters[filter.column] { placeRow(row) } }
    grid.place(x: 0, y: top, width: width, height: bounds.height - top)
  }
}

extension DataColumnType {
  var symbol: String {
    switch self {
    case .number: "number"
    case .date: "calendar"
    case .text: "textformat"
    }
  }
}

private final class DataTableBar: WorkspaceMeasuredSurface {
  private let summary = WorkspaceLabel(style: .small, secondary: true)
  private let matching = WorkspaceLabel(style: .small)
  private let menus = WorkspaceControlRow(frame: .zero)
  private let filter = WorkspaceMenuButton()
  private let sorting = WorkspaceMenuButton()
  private var columns: [DataTableColumn] = []
  private var query = DataTableQuery()
  var add: ((Int) -> Void)?
  var sort: ((DataTableQuery.Sort?) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    summary.identify("workspace.table.summary")
    matching.identify("workspace.table.matching")
    filter.identify("workspace.table.add-filter")
    sorting.identify("workspace.table.sort")
    filter.commands = { [weak self] in self?.filterCommands() ?? [] }
    sorting.commands = { [weak self] in self?.sortCommands() ?? [] }
    sorting.show("Sort", symbol: "arrow.up.arrow.down", iconOnly: true)
    addSubviews([summary, menus])
  }

  func show(
    _ table: DataTablePreview, query: DataTableQuery, count: Int, compact: Bool,
    context: NativeViewContext
  ) {
    use(context)
    (self.query, columns) = (query, table.columns)
    summary.value = table.summary
    matching.value = count == table.rows.count ? "" : "\(count.formatted()) matching"
    matching.textColor = .controlAccent
    display(matching, when: !matching.value.isEmpty)
    filter.show(
      "Filter", symbol: "line.3.horizontal.decrease.circle", iconOnly: compact,
      help: "Show only rows whose cell in a column contains some text")
    (filter.isEnabled, sorting.isEnabled) = (context.isEnabled, context.isEnabled)
    menus.use(context)
    menus.show(compact ? [sorting, filter] : [filter])
  }

  private func filterCommands() -> [WorkspaceCommand] {
    columns.map { column in
      let columnID = column.id
      return WorkspaceCommand(
        title: column.name.isEmpty ? "column \(columnID + 1)" : column.name,
        symbol: column.type.symbol, isEnabled: !query.filters.contains { $0.column == columnID }
      ) { [weak self] in self?.add?(columnID) }
    }
  }

  private func sortCommands() -> [WorkspaceCommand] {
    let current = query.sort
    var commands = [
      WorkspaceCommand(title: "File Order", isSelected: current == nil, group: "Sort By") {
        [weak self] in self?.sort?(nil)
      }
    ]
    for column in columns {
      let columnID = column.id
      commands.append(
        WorkspaceCommand(
          title: column.name, isSelected: current?.column == columnID, group: "Sort By"
        ) { [weak self] in
          self?.sort?(.init(column: columnID, ascending: current?.ascending ?? true))
        })
    }
    if let current {
      for ascending in [true, false] {
        commands.append(
          WorkspaceCommand(
            title: ascending ? "Ascending" : "Descending",
            symbol: ascending ? "arrow.up" : "arrow.down",
            isSelected: current.ascending == ascending, group: "Order"
          ) { [weak self] in self?.sort?(.init(column: current.column, ascending: ascending)) })
      }
    }
    return commands
  }

  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let remaining = max(1, width - 20)
    let menuWidth = min(remaining, menus.preferredWidth)
    let menuHeight = menus.height(for: menuWidth)
    let textWidth = max(1, remaining - menuWidth - 8)
    let first = min(textWidth, ceil(summary.intrinsicContentSize.width))
    let second =
      matching.value.isEmpty ? 0 : min(textWidth, ceil(matching.intrinsicContentSize.width))
    let wraps = second > 0 && first + second + 10 > textWidth
    let (firstHeight, secondHeight) = (summary.height(for: first), matching.height(for: second))
    let total = wraps ? firstHeight + secondHeight : max(firstHeight, secondHeight)
    let height = max(total, menuHeight)
    if place {
      let top = 6 + floor((height - total) / 2)
      position(summary, leading: 10, top: top, width: first, height: firstHeight)
      position(
        matching, leading: wraps ? 10 : 20 + first, top: wraps ? top + firstHeight : top,
        width: second, height: secondHeight)
      position(
        menus, leading: width - 10 - menuWidth, top: 6 + floor((height - menuHeight) / 2),
        width: menuWidth, height: menuHeight)
    }
    return CGSize(width: width, height: height + 12)
  }
}

private final class DataTableFilterRow: WorkspaceSurface {
  let field: WorkspaceInput
  var remove: (() -> Void)?
  private let label = WorkspaceLabel(style: .small, lines: 1)
  private let contains = WorkspaceLabel("contains", style: .small, secondary: true, lines: 1)
  private let button = WorkspaceButton(
    "Remove this filter", symbol: "minus.circle.fill", iconOnly: true)

  init(column: Int) {
    field = WorkspaceInput("Text", id: "workspace.table.filter-\(column)")
    super.init(frame: .zero)
    button.invoke = { [weak self] in self?.remove?() }
    addSubviews([label, contains, field, button])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func show(_ name: String, text: String, context: NativeViewContext) {
    use(context)
    (label.value, field.value) = (name, text)
    (field.isEnabled, button.isEnabled) = (context.isEnabled, context.isEnabled)
    button.rename("Remove the filter on \(name)")
    field.configureAccessibility(label: "Filter \(name)")
    button.setToolTip("Remove this filter")
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(
      width: limit.width ?? bounds.width,
      height: max(24, field.intrinsicContentSize.height, button.intrinsicContentSize.height) + 6)
  }

  override func placeContents() {
    let height = bounds.height - 6
    let buttonWidth = max(24, button.intrinsicContentSize.width)
    let word = min(contains.intrinsicContentSize.width, bounds.width / 4)
    let title = min(label.intrinsicContentSize.width, bounds.width / 4)
    let input = min(280, max(0, bounds.width - title - word - buttonWidth - 38))
    position(label, leading: 10, top: 0, width: title, height: height)
    position(contains, leading: 16 + title, top: 0, width: word, height: height)
    position(field, leading: 22 + title + word, top: 0, width: input, height: height)
    position(button, leading: 28 + title + word + input, top: 0, width: buttonWidth, height: height)
  }
}

/// Forward table commands only while its grid or a field within it owns keyboard focus.
@MainActor
public struct DataTableFindActions {
  /// Opens the Find field.
  public let show: () -> Void
  /// Selects the next matching cell.
  public let next: () -> Void
  /// Selects the previous matching cell.
  public let previous: () -> Void

  #if os(macOS)
    /// The Find actions of the table that owns the window's first responder.
    public static func active(in window: NSWindow?) -> Self? {
      var responder = window?.firstResponder
      if let editor = responder as? NSTextView, editor.isFieldEditor,
        let owner = editor.delegate as? NSResponder
      {
        responder = owner
      }
      while let current = responder {
        if let pane = current as? DataTablePane { return pane.findActions }
        unsafe responder = current.nextResponder
      }
      return nil
    }
  #endif
}

enum DataTableFindHighlight {
  case none
  case match
  case current

  init(_ find: DataTableFind, row: Int, column: Int) {
    if find.currentMatch == .init(row: row, column: column) {
      self = .current
    } else {
      self = find.isMatch(row: row, column: column) ? .match : .none
    }
  }

  var fill: NativeColor {
    switch self {
    case .none: .clear
    case .match: NativeColor.findHighlight.withAlphaComponent(0.3)
    case .current: .findHighlight
    }
  }
}

final class WorkspaceFindBar: WorkspaceMeasuredSurface {
  let field: WorkspaceInput
  private let status = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let controls = WorkspaceControlRow(frame: .zero)
  private let previous: WorkspaceButton
  private let following: WorkspaceButton
  private let done: WorkspaceButton
  private let search = WorkspaceButton("Find in Table", symbol: "magnifyingglass", iconOnly: true)
  private let showsIcon: Bool
  var close: (() -> Void)?
  var step: ((Bool) -> Void)?

  init(_ placeholder: String, prefix: String, showsIcon: Bool = false) {
    self.showsIcon = showsIcon
    field = WorkspaceInput(placeholder, id: "\(prefix)-field", acceptsShiftReturn: true)
    previous = WorkspaceButton(
      "Previous Match", symbol: "chevron.up", id: "\(prefix)-previous", iconOnly: true)
    following = WorkspaceButton(
      "Next Match", symbol: "chevron.down", id: "\(prefix)-next", iconOnly: true)
    done = WorkspaceButton("Done", id: "\(prefix)-done")
    super.init(frame: .zero)
    addSubviews(showsIcon ? [field, controls, search] : [field, controls])
    status.identify("\(prefix)-status")
    previous.invoke = { [weak self] in self?.step?(false) }
    following.invoke = { [weak self] in self?.step?(true) }
    done.invoke = { [weak self] in self?.close?() }
    search.invoke = { [weak self] in self?.field.focus() }
    field.submitted = { [weak self] in self?.step?(true) }
    field.shiftSubmitted = { [weak self] in self?.step?(false) }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }

  func configureShortcuts() {
    previous.setMacKey("g", command: true, shift: true)
    following.setMacKey("g", command: true)
    done.setMacKey("\u{1B}")
  }

  func show(_ summary: String?, hasMatches: Bool, context: NativeViewContext) {
    use(context)
    status.value = summary ?? ""
    (field.isEnabled, done.isEnabled, search.isEnabled) = (
      context.isEnabled, context.isEnabled, context.isEnabled
    )
    (previous.isEnabled, following.isEnabled) = (
      hasMatches && context.isEnabled, hasMatches && context.isEnabled
    )
    field.escaped = close
    controls.use(context)
    var items: [NativeView] = [previous, following]
    if summary != nil { items.insert(status, at: 0) }
    if close != nil { items.append(done) }
    controls.show(items)
    invalidateMeasurement()
  }

  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(0, width - 20)
    let wraps = inner < controls.preferredWidth + 100
    let trailing = min(inner, controls.preferredWidth)
    let rowHeight = controls.height(for: trailing)
    let icon = showsIcon ? max(24, search.intrinsicContentSize.width) : 0
    let height = max(24, field.intrinsicContentSize.height)
    let full = wraps ? height + 4 + rowHeight : max(height, rowHeight)
    if place {
      let top = wraps ? 0 : floor((full - height) / 2)
      let available = wraps ? inner : inner - trailing - 6
      if showsIcon { position(search, leading: 10, top: top, width: icon, height: height) }
      position(field, leading: 10 + icon, top: top, width: available - icon, height: height)
      position(
        controls, leading: width - 10 - trailing,
        top: wraps ? height + 4 : floor((full - rowHeight) / 2), width: trailing, height: rowHeight)
    }
    return CGSize(width: width, height: full + 6)
  }
}

struct SpreadsheetView: SurfaceScreen {
  let preview: SpreadsheetPreview
  let download: (() -> Void)?
  func render(in surface: SpreadsheetPane) { surface.show(preview, download: download) }
}

final class SpreadsheetPane: WorkspaceSurface {
  private let segments = WorkspaceSegments(label: "Sheet", id: "workspace.spreadsheet.sheets")
  private let picker = WorkspaceMenuButton()
  private let status = WorkspaceStatus(frame: .zero)
  private var grid: DataTablePane?
  private var selection = 0
  private var sheets: [SpreadsheetSheet] = []
  private var download: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    picker.identify("workspace.spreadsheet.sheets")
    status.identify("workspace.spreadsheet.message")
    segments.choose = { [weak self] in self?.select($0) }
    picker.commands = { [weak self] in
      guard let self else { return [] }
      return sheets.enumerated().map { index, sheet in
        WorkspaceCommand(title: sheet.name, isSelected: index == selection) { [weak self] in
          self?.select(index)
        }
      }
    }
  }

  func show(_ preview: SpreadsheetPreview, download: (() -> Void)?) {
    self.download = download
    switch preview {
    case .unreadable(let message):
      sheets = []
      unavailable("Can\u{2019}t Preview File", message)
    case .sheets(let sheets):
      self.sheets = sheets
      if sheets.isEmpty {
        unavailable("No Sheets", "This workbook has no sheets.", symbol: "tablecells")
      } else {
        select(min(selection, sheets.count - 1))
      }
    }
  }

  private func select(_ index: Int) {
    guard sheets.indices.contains(index) else { return }
    if index != selection { installChild(&grid, nil) }
    selection = index
    let sheet = sheets[index]
    if sheets.count > 1 {
      if sheets.count <= 6 { segments.show(sheets.map(\.name), selected: selection) }
      picker.show(sheet.name, symbol: "tablecells", help: "Sheet")
      (picker.isEnabled, segments.isEnabled) = (context.isEnabled, context.isEnabled)
    }
    if let table = sheet.table {
      let pane = grid ?? DataTablePane(frame: .zero)
      installChild(&grid, pane)
      status.removeFromSuperview()
      DataTableView(table: table).update(pane, context: context)
    } else if let message = sheet.message {
      unavailable("Can\u{2019}t Preview Sheet", message)
    } else {
      unavailable("Empty Sheet", "This sheet is empty.", symbol: "tablecells")
    }
    requestLayout()
  }

  private func unavailable(
    _ title: String, _ detail: String, symbol: String = "tablecells.badge.ellipsis"
  ) {
    installChild(&grid, nil)
    display(status, when: true)
    status.use(context)
    status.show(
      title, symbol: symbol, detail: detail, button: "Download",
      buttonID: "workspace.spreadsheet.download", perform: download)
  }

  override func placeContents() {
    let available = max(0, bounds.width - 20)
    let menu =
      isCompactSizeClass || sheets.count > 6 || segments.intrinsicContentSize.width > available
    display(segments, when: sheets.count > 1 && !menu)
    display(picker, when: sheets.count > 1 && menu)
    var top: CGFloat = 0
    if sheets.count > 1 {
      let selector: NativeView = menu ? picker : segments
      let size = selector.intrinsicContentSize
      let height = max(24, size.height)
      position(selector, leading: 10, top: 6, width: min(available, size.width), height: height)
      top = height + 12
    }
    (grid ?? status).place(x: 0, y: top, width: bounds.width, height: bounds.height - top)
  }
}
