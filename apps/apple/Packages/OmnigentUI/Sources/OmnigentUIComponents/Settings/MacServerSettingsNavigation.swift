#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacServerSettingsNavigation: NativeControlConfiguration {
    let panes: [ServerSettingsPane]
    let selectedPane: ServerSettingsPane?
    let selectPane: (ServerSettingsPane) -> Void
    let servers: [ServerChoice]
    @NativeValue var selectedServer: String?

    typealias Coordinator = Void
    typealias Control = ServerNavigationColumn
    func makeControl(context: Context) -> ServerNavigationColumn { ServerNavigationColumn() }

    func refresh(_ view: ServerNavigationColumn, context: Context) {
      view.apply(self, environment: context.environment)
    }
  }

  final class ServerNavigationColumn: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row: Equatable {
      case heading(String)
      case pane(ServerSettingsPane)
      case gap
    }

    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var navigation: MacServerSettingsNavigation?
    private var style: MacSettingsNavigationStyle?
    private var locale: Locale?
    private var rows: [Row] = []
    private var applying = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      picker.setAccessibilityIdentifier("server-settings-picker")
      picker.cell?.setAccessibilityIdentifier("server-settings-picker")
      picker.target = self
      picker.action = #selector(changeServer)
      let column = NSTableColumn(identifier: .init("pane"))
      column.minWidth = 0
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.headerView = nil
      table.style = .plain
      table.intercellSpacing = .zero
      table.backgroundColor = .clear
      table.selectionHighlightStyle = .none
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.floatsGroupRows = false
      table.setAccessibilityIdentifier("server-settings-panes")
      table.delegate = self
      table.dataSource = self
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      addSubview(picker)
      addSubview(scroll)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func apply(_ next: MacServerSettingsNavigation, environment: NativeViewContext) {
      let previous = navigation
      navigation = next
      applying = true
      defer { applying = false }
      let relabel = locale != environment.locale
      locale = environment.locale
      if relabel {
        let label = String(localized: "Server", locale: environment.locale)
        picker.setAccessibilityLabel(label)
        picker.cell?.setAccessibilityLabel(label)
        table.setAccessibilityLabel(
          String(localized: "Server settings panes", locale: environment.locale))
      }
      if previous?.servers != next.servers {
        picker.removeAllItems()
        for server in next.servers {
          let item = NSMenuItem(title: server.name, action: nil, keyEquivalent: "")
          item.representedObject = server.id
          picker.menu?.addItem(item)
        }
        needsLayout = true
      }
      if picker.selectedItem?.representedObject as? String != next.selectedServer {
        picker.select(
          picker.itemArray.first { $0.representedObject as? String == next.selectedServer })
      }
      picker.isEnabled = environment.isEnabled
      let nextStyle = MacSettingsNavigationStyle(environment)
      let restyle = style != nextStyle
      style = nextStyle
      if previous?.panes != next.panes || relabel {
        rebuildRows(next.panes, locale: environment.locale)
        table.reloadData()
      } else if restyle {
        let visible = table.rows(in: table.visibleRect)
        for row in visible.location..<NSMaxRange(visible) { updateSelection(row) }
      }
      let selected = next.selectedPane.flatMap { rows.firstIndex(of: .pane($0)) }
      if (selected ?? -1) != table.selectedRow {
        let old = table.selectedRow
        table.selectRowIndexes(
          selected.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
        updateSelection(old)
        if let selected {
          updateSelection(selected)
          table.scrollRowToVisible(selected)
        }
      }
    }

    private func rebuildRows(_ panes: [ServerSettingsPane], locale: Locale) {
      let groups = ServerPaneSections(panes)
      rows = groups.general.map(Row.pane)
      if !groups.customize.isEmpty {
        rows.append(.heading(String(localized: "Customize", locale: locale)))
        rows += groups.customize.map(Row.pane)
      }
      if !groups.admin.isEmpty {
        rows.append(.heading(String(localized: "Admin", locale: locale)))
        rows += groups.admin.map(Row.pane)
      }
      if groups.hasArchived {
        if !rows.isEmpty { rows.append(.gap) }
        rows.append(.pane(.archived))
      }
    }

    override func layout() {
      super.layout()
      let gap = Theme.Spacing.medium
      let size = picker.intrinsicContentSize
      let width = min(ceil(size.width), max(0, bounds.width - 2 * gap))
      picker.frame = NSRect(
        x: floor((bounds.width - width) / 2), y: gap, width: width, height: ceil(size.height))
      let top = picker.frame.maxY + gap
      scroll.frame = NSRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }

    @objc private func changeServer() {
      guard let id = picker.selectedItem?.representedObject as? String else { return }
      navigation?.selectedServer = id
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      rows[row] == .gap ? Theme.Spacing.medium : Theme.Control.sidebarRow
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      guard case .pane = rows[row] else { return false }
      return style?.enabled == true
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if case .heading = rows[row] { return true }
      return false
    }

    func tableView(
      _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
    ) -> String? {
      if case .pane(let pane) = rows[row] { return pane.title }
      return nil
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      switch rows[row] {
      case .gap: return nil
      case .heading(let name):
        let label = NSTextField(labelWithString: name)
        label.font = .preferredFont(forTextStyle: .caption1, options: [:])
        label.textColor = .secondaryLabelColor
        label.setAccessibilityRole(.init(rawValue: "AXHeading"))
        return label
      case .pane(let pane):
        let identifier = NSUserInterfaceItemIdentifier("server-settings-cell")
        let cell =
          table.makeView(withIdentifier: identifier, owner: self) as? MacSettingsNavigationCell
          ?? MacSettingsNavigationCell(frame: .zero)
        cell.identifier = identifier
        cell.activate = { [weak self] in
          guard let self, self.style?.enabled == true, self.navigation?.panes.contains(pane) == true
          else { return false }
          self.navigation?.selectPane(pane)
          return true
        }
        configure(cell, pane: pane)
        return cell
      }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !applying, let navigation, style?.enabled == true,
        rows.indices.contains(table.selectedRow), case .pane(let pane) = rows[table.selectedRow]
      else { return }
      if let old = navigation.selectedPane.flatMap({ rows.firstIndex(of: .pane($0)) }) {
        updateSelection(old)
      }
      updateSelection(table.selectedRow)
      navigation.selectPane(pane)
    }

    private func updateSelection(_ row: Int) {
      guard rows.indices.contains(row), case .pane(let pane) = rows[row],
        let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
          as? MacSettingsNavigationCell
      else { return }
      configure(cell, pane: pane)
    }

    private func configure(_ cell: MacSettingsNavigationCell, pane: ServerSettingsPane) {
      guard let style else { return }
      cell.show(
        .category(pane.title, symbol: pane.systemImage),
        selected: rows.indices.contains(table.selectedRow)
          && rows[table.selectedRow] == .pane(pane), style: style)
      cell.setAccessibilityIdentifier("server-settings-pane-\(pane.rawValue)")
    }
  }
#endif
