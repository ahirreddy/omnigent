#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacChangedFilesTable: NSViewRepresentable {
    let files: [ChangedFile]
    @Binding var selection: String?
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }

    func updateNSView(_ view: NSScrollView, context: Context) {
      context.coordinator.update(self, environment: context.environment)
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let table = ChangedFilesTableView()
      private let cellID = NSUserInterfaceItemIdentifier("changed-file")
      private var files: [ChangedFile] = []
      private var selection: Binding<String?>?
      private var download: ((String) -> Void)?
      private var updating = false

      lazy var scroll: NSScrollView = {
        table.headerView = nil
        table.style = .plain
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
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
      }()

      func update(_ list: MacChangedFilesTable, environment: EnvironmentValues) {
        updating = true
        defer { updating = false }
        selection = list.$selection
        download = list.actions.download
        table.pathMenu = { [weak self] row in
          guard let self, files.indices.contains(row) else { return nil }
          let file = files[row]
          return NSHostingMenu(
            rootView: PathMenu(
              path: file.path, source: list.source, actions: list.actions,
              isFile: file.status != .deleted
            ).environment(\.self, environment))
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
        files[row].path.contains("/") ? 34 : 26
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
        selection?.wrappedValue = files.indices.contains(row) ? files[row].path : nil
      }
    }
  }

  final class ChangedFilesTableView: NSTableView {
    var pathMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
      let index = row(at: convert(event.locationInWindow, from: nil))
      return pathMenu?(index)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let button = responder as? NSButton, button.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }
#endif
