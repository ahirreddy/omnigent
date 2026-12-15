#if os(macOS)
  import AppKit

  final class TerminalTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    weak var owner: TerminalListView?
    private let table = Inventory(frame: .zero)
    private let rowIdentifier = NSUserInterfaceItemIdentifier("terminal")

    override init(frame: CGRect) {
      super.init(frame: frame)
      table.list = self
      table.headerView = nil
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.style = .inset
      table.rowHeight = 48
      table.addTableColumn(NSTableColumn(identifier: rowIdentifier))
      table.delegate = self
      table.dataSource = self
      table.allowsMultipleSelection = false
      table.allowsEmptySelection = false
      hasVerticalScroller = true
      autohidesScrollers = true
      drawsBackground = false
      documentView = table
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func reload() { table.reloadData() }

    func select(_ index: Int?) {
      if let index {
        guard table.selectedRow != index else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
      } else if table.selectedRow >= 0 {
        table.deselectAll(nil)
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { owner?.items.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let owner, owner.items.indices.contains(row) else { return nil }
      let existing = tableView.makeView(withIdentifier: rowIdentifier, owner: self)
      let cell = existing as? TerminalListRow ?? TerminalListRow(frame: .zero)
      cell.identifier = rowIdentifier
      cell.show(owner.items[row])
      return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      owner?.select(table.selectedRow)
    }

    func tableView(
      _ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge
    )
      -> [NSTableViewRowAction]
    {
      guard edge == .trailing, let item = owner?.closable(row) else { return [] }
      return [
        NSTableViewRowAction(style: .destructive, title: "Close") { [weak self] _, _ in
          self?.owner?.confirmClose(item)
        }
      ]
    }

    private final class Inventory: NSTableView {
      weak var list: TerminalTable?

      override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard let item = list?.owner?.closable(index) else { return nil }
        let menu = NSMenu()
        let action = menu.addItem(
          withTitle: "Close Terminal", action: #selector(closeTerminal(_:)),
          keyEquivalent: "")
        action.target = self
        action.representedObject = item
        action.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        return menu
      }

      @objc private func closeTerminal(_ sender: NSMenuItem) {
        guard let item = sender.representedObject as? TerminalListItem else { return }
        list?.owner?.confirmClose(item)
      }
    }
  }
#else
  import UIKit

  final class TerminalTable: UITableView, UITableViewDataSource, UITableViewDelegate {
    weak var owner: TerminalListView?
    private let identifier = "terminal"

    convenience init(frame: CGRect) {
      self.init(frame: frame, style: .plain)
      register(Cell.self, forCellReuseIdentifier: identifier)
      estimatedRowHeight = 52
      rowHeight = UITableView.automaticDimension
      dataSource = self
      delegate = self
    }

    func reload() { reloadData() }

    func select(_ index: Int?) {
      let path = index.map { IndexPath(row: $0, section: 0) }
      if path != indexPathForSelectedRow {
        selectRow(at: path, animated: false, scrollPosition: .none)
      }
    }

    func frameForItem(_ item: TerminalListItem) -> CGRect {
      guard let index = owner?.items.firstIndex(where: { $0.id == item.id }) else { return bounds }
      return rectForRow(at: IndexPath(row: index, section: 0))
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      owner?.items.count ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = dequeueReusableCell(withIdentifier: identifier, for: indexPath)
      if let owner, owner.items.indices.contains(indexPath.row) {
        (cell as? Cell)?.row.show(owner.items[indexPath.row])
      }
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      owner?.select(indexPath.row)
    }

    func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let item = owner?.closable(indexPath.row) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        let action = UIAction(
          title: "Close Terminal", image: UIImage(systemName: "xmark.circle"),
          attributes: .destructive
        ) { [weak self] _ in self?.owner?.confirmClose(item) }
        return UIMenu(children: [action])
      }
    }

    func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    )
      -> UISwipeActionsConfiguration?
    {
      guard let item = owner?.closable(indexPath.row) else { return nil }
      let close = UIContextualAction(
        style: .destructive, title: "Close"
      ) { [weak self] _, _, finish in
        self?.owner?.confirmClose(item)
        finish(true)
      }
      close.image = UIImage(systemName: "xmark")
      return UISwipeActionsConfiguration(actions: [close])
    }

    private final class Cell: UITableViewCell {
      let row = TerminalListRow(frame: .zero)
      override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
          row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
          row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
          row.topAnchor.constraint(equalTo: contentView.topAnchor),
          row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }
    }
  }
#endif
