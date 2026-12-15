import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// The table owns row identity and selection.
  struct MacSidebarTable: NativeControlConfiguration {
    typealias Control = NSScrollView
    var quickActions = true
    let makeOutline: @MainActor (SidebarSectionLayouts) -> MacSidebarOutline
    @NativeValue var selection: SidebarDestination?
    let rename: (Set<SidebarDestination>) -> Void
    let delete: () -> Void
    let cancel: () -> Void
    var sessionInputs: MacSidebarSessionInputs?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeControl(context: Context) -> NSScrollView {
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
      table.action = #selector(Coordinator.click(_:))
      table.doubleAction = #selector(Coordinator.doubleClick(_:))
      table.setAccessibilityIdentifier("sidebar")
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
      return scroll
    }

    func refresh(_ scroll: NSScrollView, context: Context) {
      guard let table = scroll.documentView as? MacSidebarListView else { return }
      table.deleteSelection = delete
      table.cancelSelection = cancel
      context.coordinator.update(self, environment: context.environment, table: table)
    }

    static func releaseControl(_ scroll: NSScrollView, coordinator: Coordinator) {
      coordinator.ageTimer?.invalidate()
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      private let sectionLayouts = SidebarSectionLayouts()
      private(set) var outline = MacSidebarOutline()
      var rows: LazyMapCollection<Range<Int>, Row> { outline.rows }
      private(set) var environment = NativeViewContext()
      private(set) var navigationFonts = MacSidebarNavigationCell.Fonts()
      private var committedRow = -1
      private var select: (SidebarDestination?) -> Void = { _ in }
      private var rename: (Set<SidebarDestination>) -> Void = { _ in }
      private(set) var quickActions = true
      private var applying = false
      private var sessionUpdates = MacSidebarSessionUpdates()
      var ageTimer: Timer?

      func update(
        _ list: MacSidebarTable, environment: NativeViewContext, table: MacSidebarListView
      ) {
        applying = true
        defer { applying = false }
        self.environment = environment
        quickActions = list.quickActions
        navigationFonts = .init(
          body: environment.font(.body).pointSize, badge: environment.font(.caption1).pointSize)
        select = { list.selection = $0 }
        rename = list.rename
        let previous = outline.ids
        outline = list.makeOutline(sectionLayouts)
        let next = outline.ids
        let changes = sessionUpdates.affected(
          list.sessionInputs, environment: environment, quickActions: quickActions)
        let membershipChanged = previous != next
        let affected = changes.updatingMembership(membershipChanged)
        let previousRow = table.selectedRow
        if membershipChanged {
          table.updateRows(from: previous, to: next)
        }
        syncSelection(list.selection, in: table, shifted: table.selectedRow != previousRow)
        var resized = IndexSet()
        table.enumerateAvailableRowViews { rowView, index in
          guard self.outline.ids.indices.contains(index) else { return }
          let view = rowView.view(atColumn: 0) as? NSTableCellView
          if let cell = view as? MacSidebarHeadingCell {
            self.configureHeading(cell, at: index)
          } else if let cell = view as? MacSidebarSessionCell {
            self.configureSession(cell, at: index, in: table, affected: affected)
          } else if let cell = view as? MacSidebarProjectCell {
            self.configureProject(cell, at: index)
          } else if let cell = view as? MacSidebarNavigationCell {
            self.configureNavigation(cell, at: index, in: table)
          } else {
            self.updateMessage(view, at: index, resized: &resized)
          }
        }
        if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
      }

      // AppKit selects inside mouse tracking, before notifying the binding. A redraw with
      // the same destination must leave that pending click alone.
      private func syncSelection(
        _ destination: SidebarDestination?, in table: NSTableView, shifted: Bool
      ) {
        let selected = destination.flatMap { value in
          // A folder's active new-session page follows the global New session command.
          if value == .newSession { return outline.destinations.lastIndex(of: value) }
          return outline.destinations.firstIndex(of: value)
        }
        let row = selected ?? -1
        guard shifted || committedRow != row else { return }
        committedRow = row
        guard table.selectedRow != row else { return }
        table.selectRowIndexes(
          selected.map { IndexSet(integer: $0) } ?? [], byExtendingSelection: false)
        if let selected { table.scrollRowToVisible(selected) }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { outline.ids.count }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        outline.destinations.indices.contains(row) && outline.destinations[row] != nil
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applying, let table = notification.object as? NSTableView else { return }
        committedRow = table.selectedRow
        if outline.destinations.indices.contains(committedRow),
          let destination = outline.destinations[committedRow]
        {
          select(destination)
        }
      }

      func tableView(
        _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
      ) -> String? {
        outline[row].title
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let item = outline[row]
        if item.heading != nil {
          let id = NSUserInterfaceItemIdentifier("sidebar-heading")
          let cell =
            tableView.makeView(withIdentifier: id, owner: nil) as? MacSidebarHeadingCell
            ?? MacSidebarHeadingCell()
          cell.identifier = id
          configureHeading(cell, at: row)
          return cell
        }
        if item.session != nil {
          let id = NSUserInterfaceItemIdentifier("sidebar-session")
          let cell =
            tableView.makeView(withIdentifier: id, owner: nil) as? MacSidebarSessionCell
            ?? MacSidebarSessionCell()
          cell.identifier = id
          cell.table = tableView
          configureSession(cell, at: row, in: tableView)
          return cell
        }
        if item.projectFolder != nil {
          let cell = MacSidebarProjectCell.reusing(in: tableView)
          configureProject(cell, at: row)
          return cell
        }
        if let cell = pagingCell(for: item, in: tableView) { return cell }
        if let cell = placeholderCell(for: item, in: tableView) { return cell }
        if item.navigation != nil {
          let id = NSUserInterfaceItemIdentifier("sidebar-navigation")
          let cell =
            tableView.makeView(withIdentifier: id, owner: nil) as? MacSidebarNavigationCell
            ?? MacSidebarNavigationCell()
          cell.identifier = id
          configureNavigation(cell, at: row, in: tableView)
          return cell
        }
        if let notice = item.notice {
          let cell = MacSidebarNoticeCell.reusing(in: tableView)
          cell.show(notice, environment: environment, fontSize: navigationFonts.body)
          return cell
        }
        return nil
      }

      private func configureHeading(_ cell: MacSidebarHeadingCell, at index: Int) {
        guard let source = outline[index].heading?() else { return }
        cell.show(source, environment: environment, fontSize: navigationFonts.badge)
      }

      private func configureProject(
        _ cell: MacSidebarProjectCell, at index: Int
      ) {
        guard let folder = outline[index].projectFolder else { return }
        cell.bind(
          folder, revision: sessionUpdates.closedProjectRevision,
          environment: environment, fontSize: navigationFonts.body
        ) { [weak self] id in self?.select(.project(id)) }
      }

      private func configureNavigation(
        _ cell: MacSidebarNavigationCell, at index: Int, in table: NSTableView
      ) {
        guard let source = outline[index].navigation else { return }
        let select: @MainActor () -> Void = { [weak table, weak cell] in
          guard let table, let cell else { return }
          let row = table.row(for: cell)
          guard row >= 0 else { return }
          table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        cell.show(source, environment: environment, fonts: navigationFonts, select: select)
      }

      func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (
        any NSPasteboardWriting
      )? {
        let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
        if let folder = cell as? MacSidebarProjectCell { return folder.dragWriter() }
        return (cell as? MacSidebarSessionCell)?.dragWriter()
      }

      @objc func click(_ table: NSTableView) {
        let index = table.clickedRow
        guard outline.ids.indices.contains(index), outline.destinations[index] == nil,
          outline[index].projectFolder != nil,
          let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
            as? MacSidebarProjectCell
        else { return }
        _ = cell.accessibilityPerformPress()
      }

      @objc func doubleClick(_ table: NSTableView) {
        guard outline.ids.indices.contains(table.clickedRow),
          let destination = outline.destinations[table.clickedRow]
        else { return }
        rename([destination])
      }
    }
  }

  extension MacSidebarTable.Coordinator {
    private func placeholderCell(for item: MacSidebarTable.Row, in table: NSTableView)
      -> MacSidebarPlaceholderCell?
    {
      guard let source = item.placeholder else { return nil }
      let cell = MacSidebarPlaceholderCell.reusing(in: table)
      cell.show(source, environment: environment)
      return cell
    }

    private func updateMessage(_ view: NSView?, at index: Int, resized: inout IndexSet) {
      if let cell = view as? MacSidebarPlaceholderCell, let source = outline[index].placeholder {
        if cell.show(source, environment: environment) { resized.insert(index) }
      } else if let cell = view as? MacSidebarNoticeCell, let notice = outline[index].notice {
        cell.show(notice, environment: environment, fontSize: navigationFonts.body)
      } else if let cell = view as? MacSidebarPagingCell, let paging = outline[index].paging {
        cell.show(paging, environment: environment, fontSize: navigationFonts.body)
      } else if let cell = view as? MacSidebarMoreCell, let more = outline[index].more {
        cell.show(more, environment: environment, fontSize: navigationFonts.body)
      }
    }
  }

  extension MacSidebarTable {
    enum RowID: Hashable {
      case navigation(SidebarNavigationItem)
      case heading(String)
      case noProjects
      case projectEntry(String, ProjectFolderEntry.ID)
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
      var heading: (@MainActor () -> MacSidebarHeadingSource)?
      var navigation: SidebarNavigationSource?
      var projectFolder: MacSidebarProjectRow?
      var placeholder: MacSidebarPlaceholder?
      var notice: MacSidebarNoticeCell.Notice?
      var more: SidebarProjectMore?
      var paging: SidebarPagingCommands?
      var session: (@MainActor () -> SidebarSessionSource)?
    }
  }

  final class MacSidebarListView: NSTableView {
    let projectActivity = MacSidebarProjectActivity()
    var deleteSelection: () -> Void = {}
    var cancelSelection: () -> Void = {}

    override func viewWillDraw() {
      super.viewWillDraw()
      if unsafe window?.isVisible == true {
        SidebarRowShownSignpost.rowsShown(numberOfRows)
      }
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is MacSessionFamilyButton || responder is MacSidebarHeadingButton
        || responder is MacSidebarTitleField
      {
        return true
      }
      if let button = responder as? NSButton,
        unsafe button.superview is MacSidebarSessionControls
          || button.superview is MacSidebarMoreCell || button.superview is MacSidebarPagingCell
          || button.superview is MacSidebarPlaceholderCell
      {
        return true
      }
      return super.validateProposedFirstResponder(responder, for: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      let index = row(at: convert(event.locationInWindow, from: nil))
      if index >= 0,
        let cell = view(atColumn: 0, row: index, makeIfNecessary: false)
          as? MacSidebarNavigationCell,
        let menu = cell.button.gridMenu() ?? cell.button.gadgetMenu()
      {
        return menu
      }
      return super.menu(for: event)
    }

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

#endif
