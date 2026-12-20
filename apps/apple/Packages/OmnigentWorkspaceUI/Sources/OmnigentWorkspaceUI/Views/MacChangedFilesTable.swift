#if os(macOS)
  import AppKit

  struct MacChangedFilesTable {
    let files: [ChangedFile]
    let selection: String?
    let select: (String?) -> Void
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let table = WorkspacePathTableView()
      private let cellID = NSUserInterfaceItemIdentifier("changed-file")
      private var files: [ChangedFile] = []
      private var select: ((String?) -> Void)?
      private var download: ((String) -> Void)?
      private var updating = false

      lazy var scroll: NSScrollView = {
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: cellID)
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Changed files")
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
      }()

      func update(_ list: MacChangedFilesTable) {
        updating = true
        defer { updating = false }
        select = list.select
        download = list.actions.download
        table.pathMenu = { [weak self] row in
          guard let self, files.indices.contains(row) else { return nil }
          let file = files[row]
          return PathMenu(file: file, source: list.source, actions: list.actions).macMenu
        }

        if files != list.files {
          let previous = files
          files = list.files
          let common = min(previous.count, files.count)
          if previous.isEmpty
            || !zip(previous.prefix(common), files.prefix(common)).allSatisfy({ $0.path == $1.path }
            )
          {
            table.reloadData()
          } else if previous.count != files.count {
            table.noteNumberOfRowsChanged()
          }
        }
        let selected = table.selectedRow
        if (files.indices.contains(selected) ? files[selected].path : nil) != list.selection {
          if let path = list.selection, let row = files.firstIndex(where: { $0.path == path }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
          } else {
            table.deselectAll(nil)
          }
        }
        table.enumerateAvailableRowViews { rowView, index in
          guard self.files.indices.contains(index),
            let cell = rowView.view(atColumn: 0) as? MacChangedFileCell
          else { return }
          self.configure(cell, row: index)
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { files.count }

      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard files.indices.contains(row) else { return tableView.rowHeight }
        return files[row].path.contains("/") ? 34 : 26
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        guard files.indices.contains(row) else { return nil }
        let cell =
          tableView.makeView(withIdentifier: cellID, owner: self) as? MacChangedFileCell
          ?? MacChangedFileCell()
        cell.identifier = cellID
        configure(cell, row: row)
        return cell
      }

      private func configure(_ cell: MacChangedFileCell, row: Int) {
        cell.show(files[row], download: download)
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let row = table.selectedRow
        select?(files.indices.contains(row) ? files[row].path : nil)
      }
    }
  }

#endif
