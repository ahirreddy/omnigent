#if os(macOS)
  import AppKit
  import Darwin
  import OmnigentPlatform
  import os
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
      (table.headerView, table.autoresizingMask) = (nil, [.width])
      (table.style, table.backgroundColor, table.selectionHighlightStyle) = (.plain, .clear, .none)
      (table.intercellSpacing, table.usesAutomaticRowHeights) = (.zero, true)
      (table.rowHeight, table.allowsEmptySelection) = (Theme.Control.sidebarRow, true)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let col = NSTableColumn(identifier: .init("sidebar-content"))
      col.resizingMask = .autoresizingMask
      table.addTableColumn(col)
      let coord = context.coordinator
      (table.delegate, table.dataSource, table.target) = (coord, coord, coord)
      table.action = #selector(Coordinator.click(_:))
      table.doubleAction = #selector(Coordinator.doubleClick(_:))
      table.identify("sidebar")
      let scroll = NSScrollView()
      (scroll.drawsBackground, scroll.hasVerticalScroller) = (false, true)
      (scroll.autohidesScrollers, scroll.documentView) = (true, table)
      return scroll
    }
    func refresh(_ scroll: NSScrollView, context: Context) {
      guard let table = scroll.documentView as? MacSidebarListView else { return }
      (table.deleteSelection, table.cancelSelection) = (delete, cancel)
      context.coordinator.update(self, env: context.environment, table: table)
    }
    static func releaseControl(_ scroll: NSScrollView, coordinator: Coordinator) {
      coordinator.ageTimer?.invalidate()
    }
    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      private let sectionLayouts = SidebarSectionLayouts()
      private(set) var outline = MacSidebarOutline()
      var rows: LazyMapCollection<Range<Int>, Row> { outline.rows }
      private(set) var env = NativeViewContext()
      private(set) var navigationFonts = MacSidebarNavigationCell.Fonts()
      private var (committedRow, quickActions, applying) = (-1, true, false)
      private var select: (SidebarDestination?) -> Void = { _ in }
      private var rename: (Set<SidebarDestination>) -> Void = { _ in }
      private var sessionUpdates = MacSidebarSessionUpdates()
      var ageTimer: Timer?
      func update(_ list: MacSidebarTable, env: NativeViewContext, table: MacSidebarListView) {
        applying = true
        defer { applying = false }
        (self.env, quickActions) = (env, list.quickActions)
        (select, rename) = ({ list.selection = $0 }, list.rename)
        let (body, badge) = (env.font(.body).pointSize, env.font(.caption1).pointSize)
        navigationFonts = .init(body: body, badge: badge)
        let prev = outline.ids
        outline = list.makeOutline(sectionLayouts)
        let changed = prev != outline.ids
        let affected = sessionUpdates.affected(
          list.sessionInputs, env: env, quickActions: quickActions
        ).updatingMembership(changed)
        let prevRow = table.selectedRow
        if changed { table.updateRows(from: prev, to: outline.ids) }
        syncSelection(list.selection, in: table, shifted: table.selectedRow != prevRow)
        var resized = IndexSet()
        table.enumerateAvailableRowViews { rowView, idx in
          guard self.outline.ids.indices.contains(idx) else { return }
          let cell = rowView.view(atColumn: 0) as? NSTableCellView
          if self.configure(cell, at: idx, in: table, affected: affected) { resized.insert(idx) }
        }
        if !resized.isEmpty { table.noteHeightOfRows(withIndexesChanged: resized) }
      }
      @discardableResult private func configure(
        _ view: NSTableCellView?, at index: Int, in table: NSTableView,
        affected: MacSidebarSessionUpdates.Changes = .all
      ) -> Bool {
        let (body, badge) = (navigationFonts.body, navigationFonts.badge)
        switch (view, outline[index].kind) {
        case (let cell as MacSidebarHeadingCell, .heading(let src)):
          cell.show(src(), env: env, fontSize: badge)
        case (let cell as MacSidebarSessionCell, .session):
          configureSession(cell, at: index, in: table, affected: affected)
        case (let cell as MacSidebarProjectCell, .projectFolder(let closed, let src)):
          let rev = sessionUpdates.closedProjectRevision
          cell.bind(
            closed: closed, source: src, revision: rev, env: env, fontSize: body,
            openBoard: { [weak self] in self?.select(.project($0)) })
        case (let cell as MacSidebarNavigationCell, .navigation(let src)):
          cell.show(src, env: env, fonts: navigationFonts) { [weak table, weak cell] in
            guard let table, let cell else { return }
            let row = table.row(for: cell)
            if row >= 0 {
              table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            }
          }
        case (let cell as MacSidebarPlaceholderCell, .placeholder(let src)):
          return cell.show(src, env: env)
        case (let cell as MacSidebarNoticeCell, .notice(let notice)):
          cell.show(notice, env: env, fontSize: body)
        case (let cell as MacSidebarPagingCell, .paging(let paging)):
          cell.show(paging, env: env, fontSize: body)
        case (let cell as MacSidebarMoreCell, .more(let more)):
          cell.show(more, env: env, fontSize: body)
        default: break
        }
        return false
      }
      private func syncSelection(_ dest: SidebarDestination?, in table: NSTableView, shifted: Bool)
      {
        let selected = dest.flatMap {
          $0 == .newSession
            ? outline.destinations.lastIndex(of: $0) : outline.destinations.firstIndex(of: $0)
        }
        let row = selected ?? -1
        guard shifted || committedRow != row else { return }
        committedRow = row
        guard table.selectedRow != row else { return }
        let idx = selected.map { IndexSet(integer: $0) } ?? []
        table.selectRowIndexes(idx, byExtendingSelection: false)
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
          let dest = outline.destinations[committedRow]
        {
          select(dest)
        }
      }
      func tableView(
        _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
      ) -> String? { outline[row].title }
      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let list = tableView as? MacSidebarListView
        let cell: NSTableCellView =
          switch outline[row].kind {
          case .heading: tableView.reuseCell("sidebar-heading") as MacSidebarHeadingCell
          case .session:
            tableView.reuseCell("sidebar-session") { (item: MacSidebarSessionCell) in
              item.table = tableView
            }
          case .projectFolder:
            tableView.reuseCell("sidebar-project-folder") { (item: MacSidebarProjectCell) in
              if let list { item.observation = list.projectActivity }
            }
          case .paging: tableView.reuseCell("sidebar-paging") as MacSidebarPagingCell
          case .more:
            tableView.reuseCell("sidebar-project-more") { (item: MacSidebarMoreCell) in
              if let list { item.observation = list.projectActivity }
            }
          case .placeholder: tableView.reuseCell("sidebar-placeholder") as MacSidebarPlaceholderCell
          case .navigation: tableView.reuseCell("sidebar-navigation") as MacSidebarNavigationCell
          case .notice: tableView.reuseCell("sidebar-notice") as MacSidebarNoticeCell
          }
        configure(cell, at: row, in: tableView)
        return cell
      }
      func configureSession(
        _ cell: MacSidebarSessionCell, at index: Int, in table: NSTableView,
        affected: MacSidebarSessionUpdates.Changes = .all
      ) {
        if !affected.includes(index, in: outline, cell: cell), cell.canDeferBinding {
          guard cell.bindBeforeInteraction == nil else { return }
          cell.bindBeforeInteraction = { [weak self, weak table, weak cell] in
            guard let self, let table, let cell else { return }
            let cur = table.row(for: cell)
            if outline.ids.indices.contains(cur) { configureSession(cell, at: cur, in: table) }
          }
          return
        }
        let row = outline[index]
        guard case .session(let make) = row.kind else { return }
        cell.quickActions = quickActions
        cell.show(make(), id: row.id, env: env)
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
      func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (
        any NSPasteboardWriting
      )? {
        let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false)
        return (cell as? MacSidebarProjectCell)?.dragWriter()
          ?? (cell as? MacSidebarSessionCell)?.dragWriter()
      }
      @objc func click(_ table: NSTableView) {
        let idx = table.clickedRow
        guard outline.ids.indices.contains(idx), outline.destinations[idx] == nil,
          case .projectFolder = outline[idx].kind,
          let cell = table.view(atColumn: 0, row: idx, makeIfNecessary: false)
            as? MacSidebarProjectCell
        else { return }
        _ = cell.accessibilityPerformPress()
      }
      @objc func doubleClick(_ table: NSTableView) {
        let idx = table.clickedRow
        if outline.ids.indices.contains(idx), let dest = outline.destinations[idx] {
          rename([dest])
        }
      }
    }
    enum RowID: Hashable {
      case navigation(SidebarNavigationItem)
      case heading(String)
      case projectEntry(String, ProjectFolderEntry.ID)
      case grid(String)
      case session(String)
      case noProjects, gridsHeading, paging, empty
    }
    struct Row {
      enum Kind {
        case heading(@MainActor () -> SidebarHeadingSource)
        case navigation(SidebarNavigationSource)
        case projectFolder(closed: MacSidebarProjectCell.Closed?, () -> ProjectFolder)
        case placeholder(MacSidebarPlaceholderCell.Source)
        case notice(MacSidebarNoticeCell.Notice)
        case more(SidebarProjectMore)
        case paging(SidebarPagingCommands)
        case session(@MainActor () -> SidebarSessionSource)
      }
      let id: RowID
      var destination: SidebarDestination?
      var title: String?
      let kind: Kind
    }
  }
  final class MacSidebarListView: NSTableView {
    let projectActivity = MacSidebarProjectActivity()
    var (deleteSelection, cancelSelection): (() -> Void, () -> Void) = ({}, {})
    override func viewWillDraw() {
      super.viewWillDraw()
      if unsafe window?.isVisible == true { SidebarRowShownSignpost.rowsShown(numberOfRows) }
    }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is MacSessionFamilyButton || responder is MacSidebarHeadingButton
        || responder is MacSidebarTitleField
      {
        return true
      }
      if let btn = responder as? NSButton,
        unsafe btn.superview is MacSidebarSessionControls || btn.superview is SidebarMoreView
          || btn.superview is SidebarPagingView || btn.superview is MacSidebarPlaceholderCell
      {
        return true
      }
      return super.validateProposedFirstResponder(responder, for: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      let idx = row(at: convert(event.locationInWindow, from: nil))
      if idx >= 0,
        let cell = view(atColumn: 0, row: idx, makeIfNecessary: false) as? MacSidebarNavigationCell,
        let menu = cell.button.gridMenu() ?? cell.button.gadgetMenu()
      {
        return menu
      }
      return super.menu(for: event)
    }
    override func keyDown(with event: NSEvent) {
      guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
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
    private func step(_ dir: Int) {
      var row = selectedRow == -1 ? (dir > 0 ? 0 : numberOfRows - 1) : selectedRow + dir
      while row >= 0, row < numberOfRows {
        if delegate?.tableView?(self, shouldSelectRow: row) == true {
          selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          scrollRowToVisible(row)
          return
        }
        row += dir
      }
    }
    func updateRows(from old: [MacSidebarTable.RowID], to new: [MacSidebarTable.RowID]) {
      guard !old.isEmpty else {
        reloadData()
        return
      }
      let changes = NativeTableRowDiff(from: old, to: new)
      guard let anchor = scrollAnchor(in: old, changes: changes),
        let idx = new.firstIndex(of: anchor.id), let scrollView = enclosingScrollView
      else {
        changes.apply(to: self)
        return
      }
      let clip = scrollView.contentView
      func targetBounds() -> NSRect {
        var target = clip.bounds
        target.origin.y = rect(ofRow: idx).minY + anchor.offset
        return target
      }
      changes.apply(to: self) { clip.scroll(to: targetBounds().origin) }
      let origin = clip.constrainBoundsRect(targetBounds()).origin
      if origin != clip.bounds.origin { clip.scroll(to: origin) }
      scrollView.reflectScrolledClipView(clip)
    }
    private func scrollAnchor(
      in old: [MacSidebarTable.RowID], changes: NativeTableRowDiff
    ) -> (id: MacSidebarTable.RowID, offset: CGFloat)? {
      let visible = visibleRect
      guard visible.minY > bounds.minY, visible.height > 0 else { return nil }
      let shown = rows(in: visible)
      let first = shown.location
      guard old.indices.contains(first), shown.length > 0,
        (changes.removed.first ?? .max) <= first || (changes.inserted.first ?? .max) <= first
      else { return nil }
      let kept = (first..<min(old.count, NSMaxRange(shown))).first { !changes.removed.contains($0) }
      if let kept { return (old[kept], visible.minY - rect(ofRow: kept).minY) }
      guard let range = changes.removed.rangeView.first(where: { $0.contains(first) }) else {
        return nil
      }
      let neighbor = range.lowerBound > 0 ? range.lowerBound - 1 : range.upperBound
      return old.indices.contains(neighbor) ? (old[neighbor], 0) : nil
    }
  }
  struct MacSidebarOutline {
    typealias Row = MacSidebarTable.Row
    private(set) var ids: [MacSidebarTable.RowID] = []
    private(set) var destinations: [SidebarDestination?] = []
    private var sections: [(start: Int, row: @MainActor (Int) -> Row)] = []
    private var sectionAtRow: [Int] = []
    init(_ rows: [Row] = []) { append(rows) }
    @MainActor var rows: LazyMapCollection<Range<Int>, Row> { ids.indices.lazy.map { self[$0] } }
    @MainActor subscript(index: Int) -> Row {
      let sec = sections[sectionAtRow[index]]
      return sec.row(index - sec.start)
    }
    mutating func append(_ rows: [Row]) {
      append(rows, id: \.id, destination: \.destination, row: { $0 })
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
  struct MacSidebarSessionInputs: Equatable {
    var state: SidebarViewState
    var selection: SidebarDestination?
    struct Actions: Equatable {
      let (rowSource, canCollapseFamily, canCreateInProject): (ObjectIdentifier?, Bool, Bool)
      init(_ actions: SidebarActions) {
        rowSource = actions.live.map { ObjectIdentifier($0.rowSource) }
        canCollapseFamily = actions.setFamilyCollapsed != nil
        canCreateInProject = actions.newSessionInProject != nil
      }
    }
    let (actions, bulk, editingID, harness, search):
      (
        Actions, SidebarBulkSelection, String?, HarnessIconStyle, String
      )
  }
  struct MacSidebarSessionUpdates {
    enum Changes {
      case all, familyDisclosure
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
      let (theme, text, voiceOver, reduceMotion): (OmnigentTheme, SidebarTextEnv, Bool, Bool)
      let (appearsActive, windowIsActive, quickActions): (Bool, Bool, Bool)
    }
    private var inputs: MacSidebarSessionInputs?
    private var appearance: Appearance?
    private(set) var closedProjectRevision = 0
    mutating func affected(
      _ next: MacSidebarSessionInputs?, env: NativeViewContext, quickActions: Bool
    ) -> Changes {
      let style = Appearance(
        theme: env.omnigentTheme, text: SidebarTextEnv(env),
        voiceOver: env.accessibilityVoiceOverEnabled, reduceMotion: env.accessibilityReduceMotion,
        appearsActive: env.appearsActive, windowIsActive: env.windowIsActive,
        quickActions: quickActions)
      defer { (inputs, appearance) = (next, style) }
      guard let next, var prev = inputs, style == appearance else {
        closedProjectRevision &+= 1
        return .all
      }
      if prev.state.list != next.state.list || prev.state.projects != next.state.projects
        || prev.state.rowInfo != next.state.rowInfo
        || prev.actions.rowSource != next.actions.rowSource
        || prev.actions.canCreateInProject != next.actions.canCreateInProject
      {
        closedProjectRevision &+= 1
      }
      if prev.state.collapsedFamilies != next.state.collapsedFamilies {
        prev.state.collapsedFamilies = next.state.collapsedFamilies
        return prev == next ? .familyDisclosure : .all
      }
      let old = prev.selection
      (prev.selection, prev.state.inboxCount) = (next.selection, next.state.inboxCount)
      return prev == next ? .navigation(from: old, to: next.selection) : .all
    }
  }
  final class MacSidebarTitleField: NSTextField, NSTextFieldDelegate {
    let sessionID: String
    private var rename: InlineRename?
    init(sessionID: String, rename: InlineRename) {
      (self.sessionID, self.rename) = (sessionID, rename)
      super.init(frame: .zero)
      (isBordered, drawsBackground, focusRingType) = (false, false, .none)
      usesSingleLineMode = true
      (font, placeholderString) = (.preferredFont(forTextStyle: .callout), "Title")
      (stringValue, delegate) = (rename.text.value, self)
      configureAccessibility(id: "session-row-rename-field", label: "Title", isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func update(_ value: InlineRename) {
      guard rename != nil else { return }
      rename = value
      if currentEditor() == nil, stringValue != value.text.value { stringValue = value.text.value }
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard unsafe window != nil else { return }
      RunLoop.main.perform(inModes: [.default]) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.rename != nil, self.currentEditor() == nil,
            let win = unsafe self.window
          else { return }
          win.makeFirstResponder(self)
        }
      }
    }
    func retire() {
      (rename, delegate) = (nil, nil)
      removeFromSuperview()
    }
    func controlTextDidChange(_ notification: Notification) { rename?.text.value = stringValue }
    func controlTextDidEndEditing(_ notification: Notification) {
      finish(text: stringValue, cancel: false)
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      let cancel = selector == #selector(NSResponder.cancelOperation(_:))
      guard !textView.hasMarkedText(),
        cancel || selector == #selector(NSResponder.insertNewline(_:))
      else { return false }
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
        value.text.value = text
        value.commit()
      }
    }
  }
  @MainActor enum SidebarRowShownSignpost {
    private nonisolated static let logger = Logger(
      subsystem: "ai.omnigent.performance", category: "sidebar")
    private nonisolated static let signposter = OSSignposter(logger: logger)
    private static var markedRows = 0
    static func rowsShown(_ rows: Int) {
      guard rows >= max(1, markedRows * 2) else { return }
      markedRows = rows
      MainRunLoop.performAfterDisplay {
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1_000_000
        logger.notice(
          "Sidebar displayed rows=\(rows, privacy: .public) main_cpu_ms=\(cpu, privacy: .public)")
        signposter.emitEvent("sidebar rows shown", "rows=\(rows) cpu=\(cpu)")
      }
    }
  }
#endif
