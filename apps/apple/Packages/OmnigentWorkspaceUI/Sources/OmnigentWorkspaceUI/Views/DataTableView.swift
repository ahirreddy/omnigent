import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  import UIKit
#endif
struct DataTableView: SurfaceScreen {
  let table: DataTablePreview
  var query = DataTableQuery(), find = DataTableFind()
  func render(in surface: DataTablePane) { surface.show(self) }
}
struct DataTableRows {
  let table: DataTablePreview, shown: [Int], sort: DataTableQuery.Sort?, find: DataTableFind, compact: Bool
  func header(_ column: DataTableColumn) -> String { "\(column.name)  \(column.type.rawValue)" }
  func isCurrentMatch(_ row: Int, _ column: Int) -> Bool { find.currentMatch == .init(row: row, column: column) }
  func highlightFill(_ row: Int, _ column: Int) -> NativeColor {
    isCurrentMatch(row, column) ? .findHighlight : find.isMatch(row: row, column: column) ? NativeColor.findHighlight.withAlphaComponent(0.3) : .clear
  }
  func copyCommands(row: Int, column: Int?) -> [WorkspaceCommand] {
    (column.map { col in
      let value = table.cell(row, col)
      return [WorkspaceCommand(title: "Copy Cell", symbol: "doc.on.doc") { Pasteboard.copy(value) }]
    } ?? []) + [WorkspaceCommand(title: "Copy Row", symbol: "doc.on.doc") { Pasteboard.copy(table.rowText(row)) }]
  }
}
final class DataTablePane: WorkspaceSurface {
  private let summary = WorkspaceLabel(style: .small, secondary: true), matching = WorkspaceLabel(style: .small)
  private let menus = WorkspaceControlRow(frame: .zero), filterMenu = WorkspaceMenuButton(), sortMenu = WorkspaceMenuButton()
  private let findBar = WorkspaceFindBar("Find in Table", prefix: "workspace.table.find", showsIcon: true)
  private let note = WorkspaceLabel(style: .caption, secondary: true), grid = DataTableGrid()
  private var filters: [Int: DataTableFilterRow] = [:], table: DataTablePreview?
  private var query = DataTableQuery(), find = DataTableFind(), shown: [Int] = []
  override var acceptsTouchFocus: Bool { true }
  override var workspaceKeyBindings: [WorkspaceKeyBinding] {
    [
      WorkspaceKeyBinding("f") { [weak self] in self?.openFind() },
      WorkspaceKeyBinding("g") { [weak self] in self?.step(true) },
      WorkspaceKeyBinding("g", shift: true) { [weak self] in self?.step(false) },
    ]
  }
  var findActions: DataTableFindActions {
    DataTableFindActions(show: { [weak self] in self?.openFind() }, next: { [weak self] in self?.step(true) }, previous: { [weak self] in self?.step(false) })
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("workspace.table")
    summary.identify("workspace.table.summary")
    matching.identify("workspace.table.matching")
    filterMenu.identify("workspace.table.add-filter")
    sortMenu.identify("workspace.table.sort")
    note.identify("workspace.table.note")
    filterMenu.commands = { [weak self] in self?.filterCommands() ?? [] }
    sortMenu.commands = { [weak self] in self?.sortCommands() ?? [] }
    sortMenu.show("Sort", symbol: "arrow.up.arrow.down", iconOnly: true)
    addSubviews([summary, menus, grid])
    grid.sort = { [weak self] column in
      self?.query.cycleSort(column)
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
    (table, note.value) = (model.table, model.table.omissionNote ?? "")
    display(note, when: !note.value.isEmpty)
    applyQuery(recalculate: changed)
  }
  private func applyQuery(recalculate: Bool = true) {
    guard let table else { return }
    if recalculate { shown = query.rows(of: table) }
    let compact = isCompactSizeClass
    (summary.value, matching.value, matching.textColor) = (table.summary, shown.count == table.rows.count ? "" : "\(shown.count.formatted()) matching", .controlAccent)
    display(matching, when: !matching.value.isEmpty)
    filterMenu.show("Filter", symbol: "line.3.horizontal.decrease.circle", iconOnly: compact, help: "Show only rows whose cell in a column contains some text")
    setEnabled([filterMenu, sortMenu])
    menus.use(context)
    menus.show(compact ? [sortMenu, filterMenu] : [filterMenu])
    updateFilters(table)
    if recalculate && find.isShown { search() } else { present() }
  }
  private func filterCommands() -> [WorkspaceCommand] {
    (table?.columns ?? []).map { column in
      let columnID = column.id
      return WorkspaceCommand(title: column.name.isEmpty ? "column \(columnID + 1)" : column.name, symbol: column.type.symbol,
        isEnabled: !query.filters.contains { $0.column == columnID }) { [weak self] in
        guard let self else { return }
        query.addFilter(columnID)
        applyQuery()
        filters[columnID]?.field.focus()
      }
    }
  }
  private func sortCommands() -> [WorkspaceCommand] {
    let current = query.sort
    var commands = [WorkspaceCommand(title: "File Order", isSelected: current == nil, group: "Sort By") { [weak self] in
      self?.query.sort = nil
      self?.applyQuery()
    }] + (table?.columns ?? []).map { column in
      let columnID = column.id
      return WorkspaceCommand(title: column.name, isSelected: current?.column == columnID, group: "Sort By") { [weak self] in
        self?.query.sort = .init(column: columnID, ascending: current?.ascending ?? true)
        self?.applyQuery()
      }
    }
    if let current {
      commands += [true, false].map { ascending in
        WorkspaceCommand(title: ascending ? "Ascending" : "Descending", symbol: ascending ? "arrow.up" : "arrow.down",
          isSelected: current.ascending == ascending, group: "Order") { [weak self] in
          self?.query.sort = .init(column: current.column, ascending: ascending)
          self?.applyQuery()
        }
      }
    }
    return commands
  }
  private func updateFilters(_ table: DataTablePreview) {
    for (column, row) in filters where !query.filters.contains(where: { $0.column == column }) {
      row.removeFromSuperview()
      filters[column] = nil
    }
    for filter in query.filters {
      let column = filter.column, name = table.columns.first { $0.id == column }?.name ?? "", row = filters[column] ?? DataTableFilterRow(column: column)
      row.show(name, text: filter.text, context: context)
      if filters[column] == nil {
        filters[column] = row
        addSubview(row)
        row.field.changed = { [weak self] text in
          guard let self, let index = query.filters.firstIndex(where: { $0.column == column }) else { return }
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
    grid.show(DataTableRows(table: table, shown: shown, sort: query.sort, find: find, compact: isCompactSizeClass), context: context)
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
    let width = bounds.width, remaining = max(1, width - 20)
    let menuWidth = min(remaining, menus.preferredWidth), menuHeight = menus.height(for: menuWidth)
    let textWidth = max(1, remaining - menuWidth - 8), first = min(textWidth, ceil(summary.intrinsicContentSize.width))
    let second = matching.value.isEmpty ? 0 : min(textWidth, ceil(matching.intrinsicContentSize.width))
    let wraps = second > 0 && first + second + 10 > textWidth, (firstHeight, secondHeight) = (summary.height(for: first), matching.height(for: second))
    let total = wraps ? firstHeight + secondHeight : max(firstHeight, secondHeight), barHeight = max(total, menuHeight), textTop = 6 + floor((barHeight - total) / 2)
    position(summary, leading: 10, top: textTop, width: first, height: firstHeight)
    position(matching, leading: wraps ? 10 : 20 + first, top: wraps ? textTop + firstHeight : textTop, width: second, height: secondHeight)
    position(menus, leading: width - 10 - menuWidth, top: 6 + floor((barHeight - menuHeight) / 2), width: menuWidth, height: menuHeight)
    var top = barHeight + 12
    if find.isShown { stackRow(findBar, top: &top, width: width) }
    if !note.value.isEmpty {
      let height = note.height(for: max(1, width - 20))
      note.place(x: 10, y: top, width: width - 20, height: height)
      top += height + 6
    }
    for filter in query.filters { if let row = filters[filter.column] { stackRow(row, top: &top, width: width) } }
    grid.place(x: 0, y: top, width: width, height: bounds.height - top)
  }
}
extension DataColumnType { var symbol: String { self == .number ? "number" : self == .date ? "calendar" : "textformat" } }
private final class DataTableFilterRow: WorkspaceSurface {
  let field: WorkspaceInput
  var remove: (() -> Void)?
  private let label = WorkspaceLabel(style: .small, lines: 1), contains = WorkspaceLabel("contains", style: .small, secondary: true, lines: 1)
  private let button = WorkspaceButton("Remove this filter", symbol: "minus.circle.fill", iconOnly: true)
  init(column: Int) {
    field = WorkspaceInput("Text", id: "workspace.table.filter-\(column)")
    super.init(frame: .zero)
    button.invoke = { [weak self] in self?.remove?() }
    addSubviews([label, contains, field, button])
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func show(_ name: String, text: String, context: NativeViewContext) {
    use(context)
    (label.value, field.value, field.isEnabled, button.isEnabled) = (name, text, context.isEnabled, context.isEnabled)
    button.rename("Remove the filter on \(name)")
    field.configureAccessibility(label: "Filter \(name)")
    button.setToolTip("Remove this filter")
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? bounds.width, height: max(24, field.intrinsicContentSize.height, button.intrinsicContentSize.height) + 6)
  }
  override func placeContents() {
    let (height, buttonWidth) = (bounds.height - 6, max(24, button.intrinsicContentSize.width))
    let (word, title) = (min(contains.intrinsicContentSize.width, bounds.width / 4), min(label.intrinsicContentSize.width, bounds.width / 4))
    let input = min(280, max(0, bounds.width - title - word - buttonWidth - 38))
    position(label, leading: 10, top: 0, width: title, height: height)
    position(contains, leading: 16 + title, top: 0, width: word, height: height)
    position(field, leading: 22 + title + word, top: 0, width: input, height: height)
    position(button, leading: 28 + title + word + input, top: 0, width: buttonWidth, height: height)
  }
}
/// Forward table commands only while its grid or a field within it owns keyboard focus.
@MainActor public struct DataTableFindActions {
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
      if let editor = responder as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSResponder { responder = owner }
      while let current = responder {
        if let pane = current as? DataTablePane { return pane.findActions }
        unsafe responder = current.nextResponder
      }
      return nil
    }
  #endif
}
final class WorkspaceFindBar: WorkspaceMeasuredSurface {
  let field: WorkspaceInput
  private let status = WorkspaceLabel(style: .caption, secondary: true, lines: 1), controls = WorkspaceControlRow(frame: .zero)
  private let previous: WorkspaceButton, following: WorkspaceButton, done: WorkspaceButton, showsIcon: Bool
  private let search = WorkspaceButton("Find in Table", symbol: "magnifyingglass", iconOnly: true)
  var close: (() -> Void)?, step: ((Bool) -> Void)?
  init(_ placeholder: String, prefix: String, showsIcon: Bool = false) {
    (self.showsIcon, field) = (showsIcon, WorkspaceInput(placeholder, id: "\(prefix)-field", acceptsShiftReturn: true))
    previous = WorkspaceButton("Previous Match", symbol: "chevron.up", id: "\(prefix)-previous", iconOnly: true)
    following = WorkspaceButton("Next Match", symbol: "chevron.down", id: "\(prefix)-next", iconOnly: true)
    done = WorkspaceButton("Done", id: "\(prefix)-done")
    super.init(frame: .zero)
    addSubviews(showsIcon ? [field, controls, search] : [field, controls])
    status.identify("\(prefix)-status")
    previous.invoke = { [weak self] in self?.step?(false) }
    following.invoke = { [weak self] in self?.step?(true) }
    done.invoke = { [weak self] in self?.close?() }
    search.invoke = { [weak self] in self?.field.focus() }
    (field.submitted, field.shiftSubmitted) = ({ [weak self] in self?.step?(true) }, { [weak self] in self?.step?(false) })
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func configureShortcuts() {
    previous.setMacKey("g", command: true, shift: true)
    following.setMacKey("g", command: true)
    done.setMacKey("\u{1B}")
  }
  func show(_ summary: String?, hasMatches: Bool, context: NativeViewContext) {
    use(context)
    (status.value, field.isEnabled, field.escaped) = (summary ?? "", context.isEnabled, close)
    setEnabled([done, search])
    setEnabled([previous, following], hasMatches && context.isEnabled)
    controls.use(context)
    controls.show((summary == nil ? [] : [status as NativeView]) + [previous, following] + (close == nil ? [] : [done]))
    invalidateMeasurement()
  }
  override func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let inner = max(0, width - 20), wraps = inner < controls.preferredWidth + 100
    let icon = showsIcon ? max(24, search.intrinsicContentSize.width) : 0, height = max(24, field.intrinsicContentSize.height)
    let layout = barPairLayout(available: inner, trailing: controls, stacked: wraps, leadingHeight: height, gap: 4, topPad: 0)
    if place {
      let available = wraps ? inner : inner - layout.trailingWidth - 6
      if showsIcon { position(search, leading: 10, top: layout.leadingTop, width: icon, height: height) }
      position(field, leading: 10 + icon, top: layout.leadingTop, width: available - icon, height: height)
      position(controls, leading: width - 10 - layout.trailingWidth, top: layout.trailingTop, width: layout.trailingWidth, height: layout.trailingHeight)
    }
    return CGSize(width: width, height: layout.total + 6)
  }
}
struct SpreadsheetView: SurfaceScreen {
  let preview: SpreadsheetPreview, download: (() -> Void)?
  func render(in surface: SpreadsheetPane) { surface.show(preview, download: download) }
}
final class SpreadsheetPane: WorkspaceSurface {
  private let segments = WorkspaceSegments(label: "Sheet", id: "workspace.spreadsheet.sheets")
  private let picker = WorkspaceMenuButton(), status = WorkspaceStatus(frame: .zero)
  private var grid: DataTablePane?, selection = 0, sheets: [SpreadsheetSheet] = [], download: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    picker.identify("workspace.spreadsheet.sheets")
    status.identify("workspace.spreadsheet.message")
    segments.choose = { [weak self] in self?.select($0) }
    picker.commands = { [weak self] in
      guard let self else { return [] }
      return sheets.enumerated().map { index, sheet in WorkspaceCommand(title: sheet.name, isSelected: index == selection) { [weak self] in self?.select(index) } }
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
      if sheets.isEmpty { unavailable("No Sheets", "This workbook has no sheets.", symbol: "tablecells") } else { select(min(selection, sheets.count - 1)) }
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
      setEnabled([picker, segments])
    }
    if let table = sheet.table {
      let pane = reuseChild(&grid) { DataTablePane(frame: .zero) }
      status.removeFromSuperview()
      DataTableView(table: table).update(pane, context: context)
    } else if let message = sheet.message { unavailable("Can\u{2019}t Preview Sheet", message) }
    else { unavailable("Empty Sheet", "This sheet is empty.", symbol: "tablecells") }
    requestLayout()
  }
  private func unavailable(_ title: String, _ detail: String, symbol: String = "tablecells.badge.ellipsis") {
    installChild(&grid, nil)
    display(status, when: true)
    status.use(context)
    status.show(title, symbol: symbol, detail: detail, button: "Download", buttonID: "workspace.spreadsheet.download", perform: download)
  }
  override func placeContents() {
    let available = max(0, bounds.width - 20), menu = isCompactSizeClass || sheets.count > 6 || segments.intrinsicContentSize.width > available
    display(segments, when: sheets.count > 1 && !menu)
    display(picker, when: sheets.count > 1 && menu)
    var top: CGFloat = 0
    if sheets.count > 1 {
      let selector: NativeView = menu ? picker : segments, size = selector.intrinsicContentSize, height = max(24, size.height)
      position(selector, leading: 10, top: 6, width: min(available, size.width), height: height)
      top = height + 12
    }
    (grid ?? status).place(x: 0, y: top, width: bounds.width, height: bounds.height - top)
  }
}
