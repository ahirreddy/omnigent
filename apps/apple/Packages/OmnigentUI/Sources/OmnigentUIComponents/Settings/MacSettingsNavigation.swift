#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Categories navigate as the selection moves. A search result opens only on activation.
  struct MacSettingsNavigation: NativeControlConfiguration {
    enum Row: Equatable {
      case category(String, symbol: String)
      case result(SettingsSearchEntry)

      var identifier: String {
        switch self {
        case .category(let title, _): "settings-category-\(title)"
        case .result(let entry): "settings-search-result-\(entry.id)"
        }
      }

      var title: String {
        switch self {
        case .category(let title, _): title
        case .result(let entry): entry.title
        }
      }
    }

    let rows: [Row]
    let query: String
    let shownCategory: String?
    let back: @MainActor () -> Void
    let search: MacSearchField?
    let activate: @MainActor (Row) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = MacSettingsSidebarView
    func makeControl(context: Context) -> MacSettingsSidebarView {
      MacSettingsSidebarView(scroll: context.coordinator.scroll)
    }

    func refresh(_ view: MacSettingsSidebarView, context: Context) {
      view.apply(self, environment: context.environment)
      context.coordinator.apply(self, environment: context.environment)
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let scroll = NSScrollView()
      private let table = SettingsNavigationTable()
      private var model: MacSettingsNavigation?
      private var style: MacSettingsNavigationStyle?
      private var applying = false
      private var selected = -1

      override init() {
        super.init()
        let column = NSTableColumn(identifier: .init("navigation"))
        column.minWidth = 0
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.rowSizeStyle = .custom
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.allowsEmptySelection = true
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clicked)
        table.activate = { [weak self] in self?.openSelection() }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
      }

      func apply(_ next: MacSettingsNavigation, environment: NativeViewContext) {
        let previous = model
        let previousRows = previous?.rows ?? []
        let selection =
          previousRows.indices.contains(table.selectedRow)
          ? previousRows[table.selectedRow].identifier : nil
        let nextStyle = MacSettingsNavigationStyle(environment)
        let rowsChanged = previousRows != next.rows
        let queryChanged = previous?.query != next.query
        let styleChanged = style != nextStyle
        model = next
        style = nextStyle
        applying = true
        defer { applying = false }

        if previous == nil || previous?.query.isEmpty != next.query.isEmpty {
          table.rowHeight = next.query.isEmpty ? Theme.Control.sidebarRow : 40
          let label =
            next.query.isEmpty
            ? String(localized: "Settings categories") : String(localized: "Search results")
          table.setAccessibilityLabel(label)
          table.setAccessibilityIdentifier(
            next.query.isEmpty ? "settings-categories" : "settings-search-results")
          table.reloadData()
        } else if rowsChanged {
          let old = previousRows.map(\.identifier)
          let new = next.rows.map(\.identifier)
          let anchor = queryChanged ? nil : table.visibleSettingsRow(from: old, to: new)
          MacTableRowChanges(from: old, to: new).apply(to: table)
          if let (index, offset) = anchor {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: table.rect(ofRow: index).minY + offset))
          }
        }
        if queryChanged { scroll.contentView.scroll(to: .zero) }
        let wanted =
          next.query.isEmpty
          ? next.shownCategory.map { "settings-category-\($0)" } : selection
        let index = wanted.flatMap { id in next.rows.firstIndex { $0.identifier == id } } ?? -1
        if table.selectedRow != index {
          table.selectRowIndexes(
            index < 0 ? [] : IndexSet(integer: index), byExtendingSelection: false)
        }
        if next.query.isEmpty, previous?.shownCategory != next.shownCategory, index >= 0 {
          table.scrollRowToVisible(index)
        }
        if rowsChanged || styleChanged { refreshVisible() } else { refreshSelection() }
        selected = table.selectedRow
      }

      func numberOfRows(in tableView: NSTableView) -> Int { model?.rows.count ?? 0 }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let identifier = NSUserInterfaceItemIdentifier("settings-navigation-cell")
        let cell: MacSettingsNavigationCell
        if let reused = table.makeView(withIdentifier: identifier, owner: self)
          as? MacSettingsNavigationCell
        {
          cell = reused
        } else {
          cell = MacSettingsNavigationCell(frame: .zero)
          cell.identifier = identifier
          cell.activate = { [weak self, weak cell] in self?.press(cell) == true }
        }
        configure(cell, at: row)
        return cell
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        style?.enabled == true
      }

      func tableView(
        _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
      ) -> String? {
        guard let rows = model?.rows, rows.indices.contains(row) else { return nil }
        return rows[row].title
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applying else { return }
        refreshSelection()
        selected = table.selectedRow
        if model?.query.isEmpty == true { openSelection() }
      }

      @objc private func clicked() {
        guard table.clickedRow >= 0 else { return }
        openSelection()
      }

      private func openSelection() {
        guard let model, style?.enabled == true, model.rows.indices.contains(table.selectedRow)
        else { return }
        model.activate(model.rows[table.selectedRow])
      }

      private func refreshVisible() {
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0 else { return }
        for index in range.location..<NSMaxRange(range) { refresh(index) }
      }

      private func refreshSelection() {
        guard selected != table.selectedRow else { return }
        refresh(selected)
        refresh(table.selectedRow)
      }

      private func refresh(_ index: Int) {
        guard let model, model.rows.indices.contains(index),
          let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
            as? MacSettingsNavigationCell
        else { return }
        configure(cell, at: index)
      }

      private func configure(_ cell: MacSettingsNavigationCell, at index: Int) {
        guard let model, let style, model.rows.indices.contains(index) else { return }
        cell.show(model.rows[index], selected: index == table.selectedRow, style: style)
      }

      private func press(_ cell: MacSettingsNavigationCell?) -> Bool {
        guard let cell, let model, style?.enabled == true else { return false }
        let index = table.row(for: cell)
        guard model.rows.indices.contains(index),
          model.rows[index].identifier == cell.accessibilityIdentifier()
        else { return false }
        model.activate(model.rows[index])
        return true
      }
    }
  }

  private final class SettingsNavigationTable: NSTableView {
    var activate: (() -> Void)?

    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
        [36, 49, 76].contains(event.keyCode), selectedRow >= 0
      {
        activate?()
      } else {
        super.keyDown(with: event)
      }
    }
  }
#endif
