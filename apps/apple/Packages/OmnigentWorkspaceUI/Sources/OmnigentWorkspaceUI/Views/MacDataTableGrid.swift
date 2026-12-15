#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// Native columns preserve user widths and selection while matches advance or rows reorder.
  final class DataTableGrid: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = DataGridTable()
    private var data: DataTableRows?
    private var context = NativeViewContext()
    var sort: ((Int) -> Void)?

    init() {
      super.init(frame: .zero)
      hasVerticalScroller = true
      hasHorizontalScroller = true
      table.usesAlternatingRowBackgroundColors = true
      table.allowsMultipleSelection = true
      table.allowsColumnReordering = true
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.style = .plain
      table.delegate = self
      table.dataSource = self
      documentView = table
      table.copyText = { [weak self] in
        guard let self, let data else { return nil }
        let selected = selectedIDs(data).sorted()
        return selected.isEmpty ? nil : selected.map(data.table.rowText).joined(separator: "\n")
      }
      table.commands = { [weak self] row, column in
        guard let self, let data, data.shown.indices.contains(row) else { return [] }
        let field = column.flatMap { Int($0.identifier.rawValue) }
        return data.copyCommands(row: data.shown[row], column: field)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ rows: DataTableRows, context: NativeViewContext) {
      let previous = data
      let changed = previous?.table != rows.table || previous?.shown != rows.shown
      let selected = changed ? previous.map(selectedIDs) ?? [] : []
      self.data = rows
      self.context = context
      table.isEnabled = context.isEnabled
      if previous?.table.columns != rows.table.columns { installColumns(rows) }
      updateIndicators(rows.sort)
      if changed {
        table.reloadData()
        if !selected.isEmpty {
          let positions = rows.shown.indices.filter { selected.contains(rows.shown[$0]) }
          table.selectRowIndexes(IndexSet(positions), byExtendingSelection: false)
        }
      } else {
        updateVisibleRows()
      }
      if let match = rows.find.currentMatch, changed || match != previous?.find.currentMatch,
        let index = rows.shown.firstIndex(of: match.row)
      {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let origin = table.rect(ofRow: index).midY - contentView.bounds.height / 2
        let rect = CGRect(
          origin: CGPoint(x: contentView.bounds.minX, y: origin), size: contentView.bounds.size)
        contentView.scroll(to: contentView.constrainBoundsRect(rect).origin)
        let column = table.column(withIdentifier: .init(String(match.column)))
        if column >= 0 { table.scrollColumnToVisible(column) }
      }
    }

    private func selectedIDs(_ rows: DataTableRows) -> Set<Int> {
      Set(
        table.selectedRowIndexes.compactMap {
          rows.shown.indices.contains($0) ? rows.shown[$0] : nil
        })
    }

    private func installColumns(_ rows: DataTableRows) {
      for old in table.tableColumns { table.removeTableColumn(old) }
      for column in rows.table.columns {
        let field = NSTableColumn(identifier: .init(String(column.id)))
        field.title = rows.header(column)
        field.minWidth = 92
        field.width = max(140, min(320, field.headerCell.cellSize.width + 34))
        field.resizingMask = [.autoresizingMask, .userResizingMask]
        field.headerToolTip = field.title
        table.addTableColumn(field)
      }
    }

    private func updateIndicators(_ order: DataTableQuery.Sort?) {
      for column in table.tableColumns {
        let sorted = order?.column == Int(column.identifier.rawValue)
        let symbol = order?.ascending == true ? "chevron.up" : "chevron.down"
        let image = sorted ? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) : nil
        table.setIndicatorImage(image, in: column)
        column.headerCell.setAccessibilitySortDirection(
          sorted ? (order?.ascending == true ? .ascending : .descending) : .unknown)
      }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
      guard context.isEnabled, let field = Int(tableColumn.identifier.rawValue) else { return }
      sort?(field)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { data?.shown.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard let tableColumn else { return nil }
      let id = NSUserInterfaceItemIdentifier("workspace.table.cell")
      let label =
        (tableView.makeView(withIdentifier: id, owner: self) as? WorkspaceLabel)
        ?? WorkspaceLabel(lines: 1)
      label.identifier = id
      configure(label, column: tableColumn, row: row)
      return label
    }

    private func updateVisibleRows() {
      table.enumerateAvailableRowViews { view, index in
        for column in self.table.tableColumns.indices {
          guard let label = view.view(atColumn: column) as? WorkspaceLabel else { continue }
          self.configure(label, column: self.table.tableColumns[column], row: index)
        }
      }
    }

    private func configure(_ label: WorkspaceLabel, column: NSTableColumn, row: Int) {
      guard let data, data.shown.indices.contains(row), let field = Int(column.identifier.rawValue),
        let metadata = data.table.columns.first(where: { $0.id == field })
      else { return }
      let source = data.shown[row]
      let mark = data.highlight(source, field)
      let number = metadata.type == .number
      label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      label.alignment = number != context.isRightToLeft ? .right : .left
      label.lineBreakMode = .byTruncatingTail
      label.value = data.table.cell(source, field)
      label.toolTip = label.value
      label.textColor = mark == .current ? .black : .labelColor
      label.wantsLayer = true
      label.layer?.cornerRadius = 3
      label.layer?.backgroundColor = mark.fill.cgColor
    }
  }

  final class DataGridTable: NSTableView {
    var copyText: (() -> String?)?
    var commands: ((Int, NSTableColumn?) -> [WorkspaceCommand])?

    @objc func copy(_ sender: Any?) {
      if let text = copyText?() { WorkspacePlatform.copy(text) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      let point = convert(event.locationInWindow, from: nil)
      let index = column(at: point)
      let column = tableColumns.indices.contains(index) ? tableColumns[index] : nil
      guard let commands = commands?(row(at: point), column), !commands.isEmpty else { return nil }
      let menu = NSMenu()
      for command in commands {
        menu.addItem(
          WorkspaceMenuItem(
            title: command.title, symbol: command.symbol, perform: command.perform))
      }
      return menu
    }
  }
#endif
