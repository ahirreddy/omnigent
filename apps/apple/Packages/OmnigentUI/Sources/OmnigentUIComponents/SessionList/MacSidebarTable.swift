#if os(macOS)
  import AppKit
  import Darwin
  import OmnigentPlatform
  import os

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

  // MARK: - MacSidebarListView+Scroll

  extension MacSidebarListView {
    func updateRows(from old: [MacSidebarTable.RowID], to new: [MacSidebarTable.RowID]) {
      guard !old.isEmpty else {
        reloadData()
        return
      }
      let changes = MacTableRowChanges(from: old, to: new)
      let anchor = scrollAnchor(in: old, changes: changes)
      guard let anchor, let index = new.firstIndex(of: anchor.id),
        let scrollView = enclosingScrollView
      else {
        changes.apply(to: self)
        return
      }
      let clip = scrollView.contentView
      func targetBounds() -> NSRect {
        var target = clip.bounds
        target.origin.y = rect(ofRow: index).minY + anchor.offset
        return target
      }
      // AppKit prepares cells at the clip's current offset when it finishes the batch.
      changes.apply(to: self) { clip.scroll(to: targetBounds().origin) }
      let origin = clip.constrainBoundsRect(targetBounds()).origin
      if origin != clip.bounds.origin {
        clip.scroll(to: origin)
      }
      scrollView.reflectScrolledClipView(clip)
    }

    private struct Anchor {
      let id: MacSidebarTable.RowID
      let offset: CGFloat
    }

    private func scrollAnchor(in old: [MacSidebarTable.RowID], changes: MacTableRowChanges)
      -> Anchor?
    {
      let visible = visibleRect
      guard visible.minY > bounds.minY, visible.height > 0 else { return nil }
      let shown = rows(in: visible)
      let first = shown.location
      guard old.indices.contains(first), shown.length > 0,
        (changes.removed.first ?? .max) <= first || (changes.inserted.first ?? .max) <= first
      else { return nil }
      let end = min(old.count, NSMaxRange(shown))
      if let kept = (first..<end).first(where: { !changes.removed.contains($0) }) {
        return Anchor(id: old[kept], offset: visible.minY - rect(ofRow: kept).minY)
      }
      // The entire viewport folded away. Put its surviving family or section head at the top.
      guard let range = changes.removed.rangeView.first(where: { $0.contains(first) }) else {
        return nil
      }
      let neighbor = range.lowerBound > 0 ? range.lowerBound - 1 : range.upperBound
      return old.indices.contains(neighbor) ? Anchor(id: old[neighbor], offset: 0) : nil
    }
  }

  // MARK: - MacSidebarOutline

  /// AppKit can identify and select an offscreen session without constructing its two row faces.
  struct MacSidebarOutline {
    typealias Row = MacSidebarTable.Row
    private(set) var ids: [MacSidebarTable.RowID] = []
    private(set) var destinations: [SidebarDestination?] = []
    private var sections: [(start: Int, row: @MainActor (Int) -> Row)] = []
    private var sectionAtRow: [Int] = []

    init(_ rows: [Row] = []) { append(rows) }

    @MainActor var rows: LazyMapCollection<Range<Int>, Row> { ids.indices.lazy.map { self[$0] } }

    @MainActor subscript(index: Int) -> Row {
      let section = sections[sectionAtRow[index]]
      return section.row(index - section.start)
    }

    mutating func append(_ rows: [Row]) {
      append(rows, id: { $0.id }, destination: { $0.destination }, row: { $0 })
    }

    mutating func append<Element>(
      _ entries: [Element], id: (Element) -> MacSidebarTable.RowID,
      destination: (Element) -> SidebarDestination?, row: @escaping @MainActor (Element) -> Row
    ) {
      guard !entries.isEmpty else { return }
      sectionAtRow.append(contentsOf: repeatElement(sections.count, count: entries.count))
      sections.append((ids.count, { row(entries[$0]) }))
      for entry in entries {
        ids.append(id(entry))
        destinations.append(destination(entry))
      }
    }
  }

  // MARK: - MacSidebarSessionUpdates

  /// Inputs to a session row that can change when its enclosing sidebar updates.
  struct MacSidebarSessionInputs: Equatable {
    var state: SidebarViewState
    var selection: SidebarDestination?
    struct Actions: Equatable {
      let rowSource: ObjectIdentifier?
      let canCollapseFamily: Bool
      let canCreateInProject: Bool

      init(_ actions: SidebarActions) {
        rowSource = actions.live.map { ObjectIdentifier($0.rowSource) }
        canCollapseFamily = actions.setFamilyCollapsed != nil
        canCreateInProject = actions.newSessionInProject != nil
      }
    }

    let actions: Actions
    let bulk: SidebarBulkSelection
    let editingID: String?
    let harness: HarnessIconStyle
    let search: String
  }

  /// Identify the session bindings that need to change when the sidebar updates.
  struct MacSidebarSessionUpdates {
    enum Changes {
      case all
      case familyDisclosure
      case navigation(from: SidebarDestination?, to: SidebarDestination?)

      func updatingMembership(_ changed: Bool) -> Self {
        if changed, case .navigation = self { return .all }
        return self
      }

      @MainActor func includes(
        _ index: Int, in outline: MacSidebarOutline, cell: MacSidebarSessionCell
      ) -> Bool {
        switch self {
        case .all: true
        case .familyDisclosure: !cell.retainsStandaloneSession(outline.ids[index])
        case .navigation(let old, let new):
          old != new && (old == outline.destinations[index] || new == outline.destinations[index])
        }
      }
    }

    private struct Appearance: Equatable {
      let theme: OmnigentTheme
      let scheme: InterfaceScheme
      let contrast: InterfaceContrast
      let scale: CGFloat
      let locale: Locale
      let direction: InterfaceDirection
      let size: InterfaceTextSize
      let weight: InterfaceTextWeight?
      let voiceOver: Bool
      let reduceMotion: Bool
      let appearsActive: Bool
      let windowIsActive: Bool
      let enabled: Bool
      let quickActions: Bool
    }

    private var inputs: MacSidebarSessionInputs?
    private var appearance: Appearance?
    private(set) var closedProjectRevision = 0

    mutating func affected(
      _ next: MacSidebarSessionInputs?, environment: NativeViewContext, quickActions: Bool
    ) -> Changes {
      let style = Appearance(
        theme: environment.omnigentTheme, scheme: environment.colorScheme,
        contrast: environment.colorSchemeContrast, scale: environment.displayScale,
        locale: environment.locale, direction: environment.layoutDirection,
        size: environment.dynamicTypeSize, weight: environment.legibilityWeight,
        voiceOver: environment.accessibilityVoiceOverEnabled,
        reduceMotion: environment.accessibilityReduceMotion,
        appearsActive: environment.appearsActive, windowIsActive: environment.windowIsActive,
        enabled: environment.isEnabled, quickActions: quickActions)
      defer {
        inputs = next
        appearance = style
      }
      guard let next, var previous = inputs, style == appearance else {
        closedProjectRevision &+= 1
        return .all
      }
      // Closed folders display their project, member activity and create action.
      if previous.state.list != next.state.list || previous.state.projects != next.state.projects
        || previous.state.rowInfo != next.state.rowInfo
        || previous.actions.rowSource != next.actions.rowSource
        || previous.actions.canCreateInProject != next.actions.canCreateInProject
      {
        closedProjectRevision &+= 1
      }
      if previous.state.collapsedFamilies != next.state.collapsedFamilies {
        previous.state.collapsedFamilies = next.state.collapsedFamilies
        return previous == next ? .familyDisclosure : .all
      }
      let old = previous.selection
      // Environment updates may repeat the same snapshot. Idle rows can pick up new
      // action closures on interaction, just as they do on selection changes.
      previous.selection = next.selection
      previous.state.inboxCount = next.state.inboxCount
      guard previous == next else { return .all }
      return .navigation(from: old, to: next.selection)
    }
  }

  extension MacSidebarTable.Coordinator {
    func configureSession(
      _ cell: MacSidebarSessionCell, at index: Int, in table: NSTableView,
      affected: MacSidebarSessionUpdates.Changes = .all
    ) {
      if !affected.includes(index, in: outline, cell: cell), cell.canDeferBinding {
        guard cell.bindBeforeInteraction == nil else { return }
        cell.bindBeforeInteraction = { [weak self, weak table, weak cell] in
          guard let self, let table, let cell else { return }
          let current = table.row(for: cell)
          guard self.outline.ids.indices.contains(current) else { return }
          self.configureSession(cell, at: current, in: table)
        }
        return
      }
      let row = outline[index]
      guard let source = row.session?() else { return }
      cell.quickActions = quickActions
      cell.show(source, id: row.id, environment: environment)
      guard ageTimer == nil else { return }
      ageTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak table] _ in
        MainActor.assumeIsolated {
          guard let table, unsafe table.window?.occlusionState.contains(.visible) == true else {
            return
          }
          table.enumerateAvailableRowViews { view, _ in
            (view.view(atColumn: 0) as? MacSidebarSessionCell)?.tick()
          }
        }
      }
      ageTimer?.tolerance = 5
    }

  }

  // MARK: - MacSidebarTitleField

  final class MacSidebarTitleField: NSTextField, NSTextFieldDelegate {
    let sessionID: String
    private var rename: InlineRename?

    init(sessionID: String, rename: InlineRename) {
      self.sessionID = sessionID
      self.rename = rename
      super.init(frame: .zero)
      isBordered = false
      drawsBackground = false
      focusRingType = .none
      usesSingleLineMode = true
      font = .preferredFont(forTextStyle: .callout)
      placeholderString = "Title"
      stringValue = rename.text.wrappedValue
      setAccessibilityElement(true)
      setAccessibilityLabel("Title")
      setAccessibilityIdentifier("session-row-rename-field")
      delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ value: InlineRename) {
      guard rename != nil else { return }
      rename = value
      if currentEditor() == nil, stringValue != value.text.wrappedValue {
        stringValue = value.text.wrappedValue
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard unsafe window != nil else { return }
      // Finish the table's double-click tracking before transferring keyboard focus.
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated {
          // Refocusing an active field editor ends the rename before the user can save.
          guard let self, self.rename != nil, self.currentEditor() == nil,
            let window = unsafe self.window
          else { return }
          window.makeFirstResponder(self)
        }
      }
    }

    func retire() {
      rename = nil
      delegate = nil
      removeFromSuperview()
    }

    func controlTextDidChange(_ notification: Notification) {
      rename?.text.wrappedValue = stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      finish(text: stringValue, cancel: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      let cancel = selector == #selector(NSResponder.cancelOperation(_:))
      guard !textView.hasMarkedText(),
        cancel || selector == #selector(NSResponder.insertNewline(_:))
      else {
        return false
      }
      finish(text: textView.string, cancel: cancel)
      var parent = unsafe superview
      while let view = parent {
        if let table = view as? NSTableView {
          unsafe window?.makeFirstResponder(table)
          break
        }
        parent = unsafe view.superview
      }
      return true
    }

    private func finish(text: String, cancel: Bool) {
      guard let value = rename else { return }
      rename = nil
      if cancel {
        value.cancel()
      } else {
        value.text.wrappedValue = text
        value.commit()
      }
    }
  }

  // MARK: - SidebarRowShownSignpost

  /// Marks the frames that show the sidebar's rows: "sidebar rows shown" among the sidebar's
  /// load signposts (subsystem `ai.omnigent.performance`, category `sidebar`), with the list's
  /// row count and the main thread's CPU time, each time the count has doubled. The list adds
  /// its row views a pass after the sidebar builds its rows, so this is when rows are on screen.
  @MainActor
  enum SidebarRowShownSignpost {
    private nonisolated static let logger = Logger(
      subsystem: "ai.omnigent.performance", category: "sidebar")
    private nonisolated static let signposter = OSSignposter(logger: logger)
    private static var markedRows = 0

    /// A row's view is in a list of `rows` rows; marks the frame it draws in when that is twice
    /// the rows last marked.
    static func rowsShown(_ rows: Int) {
      guard rows >= max(1, markedRows * 2) else { return }
      markedRows = rows
      MainRunLoop.performAfterDisplay {
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1_000_000
        // Keep the startup milestone available when no Instruments session was attached.
        logger.notice(
          "Sidebar displayed rows=\(rows, privacy: .public) main_cpu_ms=\(cpu, privacy: .public)")
        signposter.emitEvent("sidebar rows shown", "rows=\(rows) cpu=\(cpu)")
      }
    }
  }
#endif
