#if os(macOS)
  import AppKit
  import SwiftUI

  extension EnvironmentValues {
    @Entry var isAppKitSidebarList = false
  }

  /// The table owns row identity and selection. Rich cells use the same content as the standard list.
  struct MacSidebarTable: NSViewRepresentable {
    enum RowID: Hashable {
      case navigation(SidebarNavigationItem)
      case heading(String)
      case gridsHeading
      case grid(String)
      case session(String)
      case paging
      case empty
    }

    struct Row {
      let id: RowID
      var destination: SidebarDestination?
      var title: String?
      let content: @MainActor () -> AnyView
    }

    let rows: [Row]
    @Binding var selection: SidebarDestination?
    let rename: (Set<SidebarDestination>) -> Void
    let delete: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
      let table = MacSidebarListView()
      table.headerView = nil
      table.autoresizingMask = [.width]
      table.style = .plain
      table.backgroundColor = .clear
      table.selectionHighlightStyle = .none
      table.intercellSpacing = .zero
      table.usesAutomaticRowHeights = true
      table.rowHeight = Theme.Control.sidebarRow
      table.allowsEmptySelection = true
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let column = NSTableColumn(identifier: .init("sidebar-content"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.delegate = context.coordinator
      table.dataSource = context.coordinator
      table.target = context.coordinator
      table.doubleAction = #selector(Coordinator.doubleClick(_:))
      table.setAccessibilityIdentifier("sidebar")
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
      guard let table = scroll.documentView as? MacSidebarListView else { return }
      table.deleteSelection = delete
      table.cancelSelection = cancel
      context.coordinator.update(self, environment: context.environment, table: table)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      private var rows: [Row] = []
      private var ids: [RowID] = []
      private var environment = EnvironmentValues()
      private var select: (SidebarDestination?) -> Void = { _ in }
      private var rename: (Set<SidebarDestination>) -> Void = { _ in }
      private var applying = false

      func update(_ list: MacSidebarTable, environment: EnvironmentValues, table: NSTableView) {
        applying = true
        defer { applying = false }
        self.environment = environment
        select = { list.selection = $0 }
        rename = list.rename
        let next = list.rows.map(\.id)
        rows = list.rows
        if ids.isEmpty {
          ids = next
          table.reloadData()
        } else if next != ids {
          // Keep the surviving cells (including their inline editors) and scroll position.
          let changes = next.difference(from: ids)
          ids = next
          table.beginUpdates()
          for change in changes {
            switch change {
            case .remove(let index, _, _):
              table.removeRows(at: IndexSet(integer: index), withAnimation: [])
            case .insert(let index, _, _):
              table.insertRows(at: IndexSet(integer: index), withAnimation: [])
            }
          }
          table.endUpdates()
        }
        let selected = list.selection.flatMap { value in rows.firstIndex { $0.destination == value }
        }
        if table.selectedRow != (selected ?? -1) {
          table.selectRowIndexes(
            selected.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
          if let selected { table.scrollRowToVisible(selected) }
        }
        table.enumerateAvailableRowViews { rowView, index in
          if self.rows.indices.contains(index),
            let cell = rowView.view(atColumn: 0) as? MacSidebarCell
          {
            self.configure(cell, at: index)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].destination != nil
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applying, let table = notification.object as? NSTableView,
          rows.indices.contains(table.selectedRow),
          let destination = rows[table.selectedRow].destination
        else { return }
        select(destination)
      }

      func tableView(
        _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
      ) -> String? {
        rows[row].title
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let identifier = NSUserInterfaceItemIdentifier("sidebar-row")
        let cell =
          tableView.makeView(withIdentifier: identifier, owner: nil) as? MacSidebarCell
          ?? MacSidebarCell()
        cell.identifier = identifier
        configure(cell, at: row)
        return cell
      }

      private func configure(_ cell: MacSidebarCell, at index: Int) {
        let row = rows[index]
        cell.host.rootView = AnyView(
          VStack(alignment: .leading, spacing: 0) { row.content() }
            .frame(maxWidth: .infinity, minHeight: Theme.Control.sidebarRow, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.medium)
            .id(row.id)
            .environment(\.isAppKitSidebarList, true)
            .environment(\.self, environment))
      }

      @objc func doubleClick(_ table: NSTableView) {
        guard rows.indices.contains(table.clickedRow),
          let destination = rows[table.clickedRow].destination
        else { return }
        rename([destination])
      }
    }
  }

  final class MacSidebarListView: NSTableView {
    var deleteSelection: () -> Void = {}
    var cancelSelection: () -> Void = {}

    override func keyDown(with event: NSEvent) {
      let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
      guard modifiers.isEmpty else {
        super.keyDown(with: event)
        return
      }
      switch event.keyCode {
      case 125: step(1)
      case 126: step(-1)
      case 51, 117: deleteSelection()
      case 53: cancelSelection()
      default: super.keyDown(with: event)
      }
    }

    private func step(_ direction: Int) {
      var row = selectedRow == -1 ? (direction > 0 ? 0 : numberOfRows - 1) : selectedRow + direction
      while row >= 0, row < numberOfRows {
        if delegate?.tableView?(self, shouldSelectRow: row) == true {
          selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          scrollRowToVisible(row)
          return
        }
        row += direction
      }
    }
  }

  private final class MacSidebarCell: NSTableCellView {
    let host = NSHostingView(rootView: AnyView(EmptyView()))

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      host.sizingOptions = [.intrinsicContentSize]
      host.translatesAutoresizingMaskIntoConstraints = false
      addSubview(host)
      NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: leadingAnchor),
        host.trailingAnchor.constraint(equalTo: trailingAnchor),
        host.topAnchor.constraint(equalTo: topAnchor),
        host.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }
  }
#endif
