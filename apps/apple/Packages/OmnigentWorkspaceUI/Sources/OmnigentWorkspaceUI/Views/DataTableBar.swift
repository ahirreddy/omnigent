import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class DataTableBar: WorkspaceSurface {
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
    addSubview(summary)
    addSubview(menus)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(
    _ table: DataTablePreview, query: DataTableQuery, count: Int, compact: Bool,
    context: NativeViewContext
  ) {
    use(context)
    self.query = query
    columns = table.columns
    summary.value = table.summary
    matching.value = count == table.rows.count ? "" : "\(count.formatted()) matching"
    #if os(macOS)
      matching.textColor = .controlAccentColor
    #else
      matching.textColor = tintColor
    #endif
    display(matching, when: !matching.value.isEmpty)
    filter.show(
      "Filter", symbol: "line.3.horizontal.decrease.circle", iconOnly: compact,
      help: "Show only rows whose cell in a column contains some text")
    filter.isEnabled = context.isEnabled
    sorting.isEnabled = context.isEnabled
    menus.use(context)
    menus.show(compact ? [sorting, filter] : [filter])
  }

  private func filterCommands() -> [WorkspaceCommand] {
    columns.map { column in
      let columnID = column.id
      return WorkspaceCommand(
        title: column.name.isEmpty ? "column \(columnID + 1)" : column.name,
        symbol: column.type.symbol, enabled: !query.filters.contains { $0.column == columnID }
      ) { [weak self] in self?.add?(columnID) }
    }
  }

  private func sortCommands() -> [WorkspaceCommand] {
    let current = query.sort
    var commands = [
      WorkspaceCommand(
        title: "File Order", selected: current == nil, group: "Sort By"
      ) { [weak self] in
        self?.sort?(nil)
      }
    ]
    for column in columns {
      let columnID = column.id
      commands.append(
        WorkspaceCommand(
          title: column.name, selected: current?.column == columnID, group: "Sort By"
        ) { [weak self] in
          self?.sort?(.init(column: columnID, ascending: current?.ascending ?? true))
        })
    }
    if let current {
      for ascending in [true, false] {
        commands.append(
          WorkspaceCommand(
            title: ascending ? "Ascending" : "Descending",
            symbol: ascending ? "arrow.up" : "arrow.down", selected: current.ascending == ascending,
            group: "Order"
          ) { [weak self] in self?.sort?(.init(column: current.column, ascending: ascending)) })
      }
    }
    return commands
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width ?? bounds.width, place: false)
  }

  override func placeContents() { _ = measure(bounds.width, place: true) }

  private func measure(_ width: CGFloat, place: Bool) -> CGSize {
    let remaining = max(1, width - 20)
    let menuWidth = min(remaining, menus.preferredWidth)
    let menuHeight = menus.height(for: menuWidth)
    let textWidth = max(1, remaining - menuWidth - 8)
    let first = min(textWidth, ceil(summary.intrinsicContentSize.width))
    let second =
      matching.value.isEmpty ? 0 : min(textWidth, ceil(matching.intrinsicContentSize.width))
    let wraps = second > 0 && first + second + 10 > textWidth
    let firstHeight = summary.height(for: first)
    let secondHeight = matching.height(for: second)
    let total = wraps ? firstHeight + secondHeight : max(firstHeight, secondHeight)
    let height = max(total, menuHeight)
    if place {
      let top = 6 + floor((height - total) / 2)
      position(summary, leading: 10, top: top, width: first, height: firstHeight)
      position(
        matching, leading: wraps ? 10 : 20 + first,
        top: wraps ? top + firstHeight : top, width: second, height: secondHeight)
      position(
        menus, leading: width - 10 - menuWidth, top: 6 + floor((height - menuHeight) / 2),
        width: menuWidth, height: menuHeight)
    }
    return CGSize(width: width, height: height + 12)
  }
}

final class DataTableFilterRow: WorkspaceSurface {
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
    for child in [label, contains, field, button] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ name: String, text: String, context: NativeViewContext) {
    use(context)
    label.value = name
    field.value = text
    field.isEnabled = context.isEnabled
    button.isEnabled = context.isEnabled
    button.rename("Remove the filter on \(name)")
    #if os(macOS)
      field.setAccessibilityLabel("Filter \(name)")
      button.toolTip = "Remove this filter"
    #else
      field.accessibilityLabel = "Filter \(name)"
    #endif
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
    let remaining = bounds.width - title - word - buttonWidth - 38
    let input = min(280, max(0, remaining))
    position(label, leading: 10, top: 0, width: title, height: height)
    position(contains, leading: 16 + title, top: 0, width: word, height: height)
    position(field, leading: 22 + title + word, top: 0, width: input, height: height)
    position(button, leading: 28 + title + word + input, top: 0, width: buttonWidth, height: height)
  }
}
