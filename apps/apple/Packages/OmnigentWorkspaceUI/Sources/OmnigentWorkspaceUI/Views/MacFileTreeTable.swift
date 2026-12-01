#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacFileTreeTable: NSViewRepresentable {
    let model: FileTreeModel
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions
    let openFile: ((WorkspaceEntry) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      let table = FileTreeTableView()
      private let entryID = NSUserInterfaceItemIdentifier("file-tree-entry")
      private let statusID = NSUserInterfaceItemIdentifier("file-tree-status")
      private var rows: [FileTreeModel.Row] = []
      private var tree: MacFileTreeTable?
      private var updating = false
      private var environment = EnvironmentValues()

      lazy var scroll: NSScrollView = {
        table.style = .plain
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = 22
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: entryID)
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clickedRow)
        table.setAccessibilityLabel("Files")
        table.setAccessibilityIdentifier("workspace.tree")
        table.onKey = { [weak self] code in self?.handleKey(code) ?? false }
        table.pathMenu = { [weak self] row in self?.menu(at: row) }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        scroll.documentView = table
        return scroll
      }()

      func update(_ tree: MacFileTreeTable, environment: EnvironmentValues) {
        updating = true
        defer { updating = false }
        self.tree = tree
        self.environment = environment
        let newRows = tree.model.rows
        let countChanged = rows.count != newRows.count
        rows = newRows
        if countChanged { table.noteNumberOfRowsChanged() }
        var replaced = IndexSet()
        table.enumerateAvailableRowViews { rowView, index in
          guard self.rows.indices.contains(index) else { return }
          let row = self.rows[index]
          let view = rowView.view(atColumn: 0)
          if let entry = row.entry, let cell = view as? MacFileTreeCell {
            self.configure(cell, entry: entry, row: row)
          } else if row.entry == nil, let cell = view as? FileTreeStatusCell {
            self.configure(cell, row: row)
          } else {
            replaced.insert(index)
          }
        }
        if !replaced.isEmpty {
          table.reloadData(forRowIndexes: replaced, columnIndexes: IndexSet(integer: 0))
        }
        let selected = table.selectedRow
        if (rows.indices.contains(selected) ? rows[selected].id : nil) != tree.model.selection {
          if let id = tree.model.selection, let index = rows.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
          } else {
            table.deselectAll(nil)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].entry != nil
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int)
        -> NSView?
      {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        if let entry = row.entry {
          let cell =
            tableView.makeView(withIdentifier: entryID, owner: self) as? MacFileTreeCell
            ?? MacFileTreeCell()
          cell.identifier = entryID
          configure(cell, entry: entry, row: row)
          return cell
        }
        let cell =
          tableView.makeView(withIdentifier: statusID, owner: self) as? FileTreeStatusCell
          ?? FileTreeStatusCell()
        cell.identifier = statusID
        configure(cell, row: row)
        return cell
      }

      private func configure(_ cell: MacFileTreeCell, entry: WorkspaceEntry, row: FileTreeModel.Row)
      {
        cell.open = { [weak self] entry in self?.activate(entry) }
        cell.toggle = { [weak self] path in
          guard let model = self?.tree?.model else { return }
          Task { await model.toggle(path) }
        }
        cell.show(entry, row: row, download: tree?.actions.download)
      }

      private func configure(_ cell: FileTreeStatusCell, row: FileTreeModel.Row) {
        if let model = tree?.model { cell.show(row, model: model) }
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let index = table.selectedRow
        tree?.model.selection = rows.indices.contains(index) ? rows[index].entry?.path : nil
      }

      @objc private func clickedRow() {
        let index = table.clickedRow
        if rows.indices.contains(index), let entry = rows[index].entry { activate(entry) }
      }

      private func activate(_ entry: WorkspaceEntry) {
        guard let tree else { return }
        tree.model.selection = entry.path
        Task { await tree.model.activate(entry, openFile: tree.openFile) }
      }

      private func handleKey(_ code: UInt16) -> Bool {
        guard let tree else { return false }
        switch code {
        case 125: tree.model.moveSelection(by: 1)
        case 126: tree.model.moveSelection(by: -1)
        case 124: Task { await tree.model.stepIn() }
        case 123: tree.model.stepOut()
        case 36, 76:
          if let entry = tree.model.selectedEntry { activate(entry) }
        default: return false
        }
        return true
      }

      private func menu(at index: Int) -> NSMenu? {
        guard let tree, rows.indices.contains(index), let entry = rows[index].entry else {
          return nil
        }
        return NSHostingMenu(
          rootView: FileTreeEntryMenu(
            entry: entry, model: tree.model, source: tree.source, actions: tree.actions
          ).environment(\.self, environment))
      }
    }
  }

  final class FileTreeTableView: WorkspacePathTableView {
    var onKey: ((UInt16) -> Bool)?
    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
        onKey?(event.keyCode) == true
      {
        return
      }
      super.keyDown(with: event)
    }
  }

  private final class FileTreeStatusCell: NSTableCellView {
    private var content: NSHostingView<FileTreeRow>?
    private var row: FileTreeModel.Row?
    private weak var model: FileTreeModel?

    func show(_ row: FileTreeModel.Row, model: FileTreeModel) {
      guard self.row != row || self.model !== model else { return }
      self.row = row
      self.model = model
      let face = FileTreeRow(
        row: row, isSelected: false,
        onToggle: { path in Task { await model.toggle(path) } },
        onLoadMore: { path in Task { await model.loadMore(path) } },
        onRetry: { path in Task { await model.retry(path) } })
      if let content {
        content.rootView = face
      } else {
        let host = NSHostingView(rootView: face)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = bounds
        addSubview(host)
        content = host
      }
    }
  }
#endif
