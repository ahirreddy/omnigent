#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacArchivedSessionsTable: NSViewRepresentable {
    let groups: [ArchivedGroup]
    let selection: Set<String>
    let allowsUnarchive: Bool
    let allowsDelete: Bool
    let protectedIDs: Set<String>
    let select: (String) -> Void
    let restore: (SessionSummary) -> Void
    let remove: (String) -> Void
    func makeCoordinator() -> MacArchiveTableCoordinator { MacArchiveTableCoordinator() }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
      context.coordinator.apply(self, enabled: context.environment.isEnabled)
    }

  }

  @MainActor
  final class MacArchiveTableCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scroll = NSScrollView()
    private let table = ArchiveTable()
    private let column = NSTableColumn(identifier: .init("archive"))
    private var model: MacArchivedSessionsTable?
    private enum Row {
      case date(String)
      case session(SessionSummary)
    }
    private var rows: [Row] = []
    private var rowKeys: [RowKey] = []
    private var enabled = true
    private var measuredWidth: CGFloat = 0
    private enum RowKey: Hashable {
      case date(String)
      case session(String)
    }
    private enum Action {
      case delete(String)
      case unarchive(String)
      var title: String {
        switch self {
        case .delete: "Delete…"
        case .unarchive: "Unarchive"
        }
      }

      var style: NSTableViewRowAction.Style {
        switch self {
        case .delete: .destructive
        case .unarchive: .regular
        }
      }
    }

    override init() {
      super.init()
      table.style = .plain
      table.rowSizeStyle = .custom
      table.rowHeight = 44
      column.minWidth = 0
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      column.resizingMask = .autoresizingMask
      table.headerView = nil
      table.selectionHighlightStyle = .none
      table.intercellSpacing = .zero
      table.delegate = self
      table.dataSource = self
      table.setAccessibilityLabel("Archived sessions")
      table.archiveMenu = { [weak self] row in self?.menu(for: row) }
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
    }

    func apply(_ next: MacArchivedSessionsTable, enabled: Bool) {
      self.enabled = enabled
      let previous = model
      model = next
      table.isEnabled = enabled
      if previous?.groups != next.groups {
        let newRows = next.groups.flatMap { [Row.date($0.label)] + $0.sessions.map(Row.session) }
        let keys: [RowKey] = newRows.map {
          switch $0 {
          case .date(let label): .date(label)
          case .session(let session): .session(session.id)
          }
        }
        let anchor = visibleSession(in: keys)
        rows = newRows
        if keys != rowKeys {
          let previousKeys = rowKeys
          rowKeys = keys
          if previousKeys.isEmpty {
            table.reloadData()
            resolveRowPositions()
          } else {
            MacTableRowChanges(from: previousKeys, to: keys).apply(to: table)
            invalidateHeights()
          }
        } else {
          invalidateHeights()
        }
        if let (row, offset) = anchor {
          scroll.contentView.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: row).minY + offset))
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      } else if previous?.allowsDelete != next.allowsDelete
        || previous?.allowsUnarchive != next.allowsUnarchive
        || previous?.protectedIDs != next.protectedIDs
      {
        invalidateHeights()
      }
      table.enumerateAvailableRowViews { [self] _, index in
        if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
          as? MacArchiveSessionCell
        {
          bind(cell, at: index)
        }
      }
    }

    private func visibleSession(in next: [RowKey]) -> (Int, CGFloat)? {
      let viewport = table.visibleRect
      guard viewport.minY > 0 else { return nil }
      let range = table.rows(in: viewport)
      guard range.length > 0, range.location < rowKeys.count else { return nil }
      for index in range.location..<min(NSMaxRange(range), rowKeys.count) {
        if case .session = rowKeys[index], let row = next.firstIndex(of: rowKeys[index]) {
          return (row, viewport.minY - table.rect(ofRow: index).minY)
        }
      }
      return nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      switch rows[row] {
      case .date: return 30
      case .session(let session):
        guard measuredWidth > 0, let model else { return table.rowHeight }
        return MacArchiveSessionCell.height(
          for: session, width: measuredWidth, restore: model.allowsUnarchive,
          delete: model.allowsDelete && !model.protectedIDs.contains(session.id))
      }
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if case .date = rows[row] { return true }
      return false
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      let width = column.width
      guard width > 0, measuredWidth != width else { return }
      measuredWidth = width
      invalidateHeights()
    }

    private func invalidateHeights() {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        table.noteHeightOfRows(withIndexesChanged: IndexSet(rows.indices))
      }
      resolveRowPositions()
    }

    // AppKit estimates locations for unvisited rows until their geometry is queried.
    private func resolveRowPositions() {
      for row in rows.indices { _ = table.rect(ofRow: row) }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      switch rows[row] {
      case .date(let label):
        let id = NSUserInterfaceItemIdentifier("archive-date")
        let field =
          table.makeView(withIdentifier: id, owner: nil) as? NSTextField
          ?? NSTextField(labelWithString: "")
        field.identifier = id
        field.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .secondaryLabelColor
        field.stringValue = label
        return field
      case .session:
        let id = NSUserInterfaceItemIdentifier("archive-session")
        let cell =
          table.makeView(withIdentifier: id, owner: nil) as? MacArchiveSessionCell
          ?? MacArchiveSessionCell()
        cell.identifier = id
        bind(cell, at: row)
        return cell
      }
    }

    private func bind(_ cell: MacArchiveSessionCell, at row: Int) {
      guard let model, rows.indices.contains(row), case .session(let session) = rows[row] else {
        return
      }
      cell.apply(
        session, selected: model.selection.contains(session.id), restore: model.allowsUnarchive,
        delete: model.allowsDelete && !model.protectedIDs.contains(session.id),
        enabled: enabled)
      cell.didSelect = { [weak self] in self?.model?.select(session.id) }
      cell.didRestore = { [weak self] in self?.model?.restore(session) }
      cell.didDelete = { [weak self] in self?.model?.remove(session.id) }
    }

    private func actions(for row: Int) -> [Action] {
      guard let model, enabled, rows.indices.contains(row),
        case .session(let session) = rows[row]
      else { return [] }
      var actions: [Action] = []
      if model.allowsDelete && !model.protectedIDs.contains(session.id) {
        actions.append(.delete(session.id))
      }
      if model.allowsUnarchive { actions.append(.unarchive(session.id)) }
      return actions
    }

    private func menu(for row: Int) -> NSMenu? {
      let menu = NSMenu()
      for action in actions(for: row) {
        let item = menu.addItem(
          withTitle: action.title, action: #selector(activateMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action
      }
      return menu.items.isEmpty ? nil : menu
    }

    func tableView(
      _ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge
    ) -> [NSTableViewRowAction] {
      guard edge == .trailing else { return [] }
      return actions(for: row).map { action in
        NSTableViewRowAction(style: action.style, title: action.title) { [weak self] _, _ in
          self?.perform(action)
        }
      }
    }

    @objc private func activateMenuItem(_ item: NSMenuItem) {
      if let action = item.representedObject as? Action { perform(action) }
    }

    private func perform(_ action: Action) {
      guard let model, enabled else { return }
      switch action {
      case .delete(let id):
        guard model.allowsDelete, !model.protectedIDs.contains(id), rowKeys.contains(.session(id))
        else { return }
        model.remove(id)
      case .unarchive(let id):
        guard model.allowsUnarchive, let row = rowKeys.firstIndex(of: .session(id)),
          case .session(let session) = rows[row]
        else { return }
        model.restore(session)
      }
    }
  }

  private final class ArchiveTable: NSTableView {
    var archiveMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
      archiveMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
  }
#endif
