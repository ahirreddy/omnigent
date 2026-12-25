#if os(macOS)
  public import AppKit

  @MainActor
  protocol MacListBridgeOwner: AnyObject {
    var rowCount: Int { get }
    var activatesOnReturn: Bool { get }
    var activatesOnSpace: Bool { get }
    func isGroupRow(at row: Int) -> Bool
    func heightOfRow(at row: Int) -> CGFloat
    func shouldSelectRow(at row: Int) -> Bool
    func viewForRow(at row: Int) -> NSView?
    func didAddRow(at row: Int)
    func typeSelect(at row: Int) -> String?
    func selectionDidChange()
    func columnDidResize()
    func handleSingleClick()
    func handleDoubleClick()
    func handleKeyDown(_ key: NativeListKey) -> Bool
    func handleKeyboardActivation(trigger: NativeListActivationTrigger, command: Bool) -> Bool
    func rowActions(at row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction]
    func contextMenu(at row: Int) -> NSMenu?
  }

  extension NativeListView: MacListBridgeOwner {
    var currentColumnWidth: CGFloat { column.width > 0 ? column.width : bounds.width }
    var platformViewportHeight: CGFloat { scrollView?.contentSize.height ?? bounds.height }
    var activeMacBridge: MacTableBridge {
      if case .automatic = rowHeight { return automaticBridge }
      return explicitHeightBridge
    }
    var rowCount: Int { entries.count }
    func finishPlatformSetup() {
      (automaticBridge.owner, explicitHeightBridge.owner, listTable.owner) = (self, self, self)
      (tableView.dataSource, tableView.delegate, tableView.target) = (
        automaticBridge, activeMacBridge, automaticBridge
      )
      tableView.action = #selector(MacTableBridge.handleSingleClick)
      tableView.doubleAction = #selector(MacTableBridge.handleDoubleClick)
      addSubview(scrollView ?? tableView)
    }
    func syncMacTableFlags() {
      tableView.floatsGroupRows = floatsGroupRows
      listTable.allowsInnerControlFocus = allowsInnerControlFocus
      tableView.usesAlternatingRowBackgroundColors = usesAlternatingRowBackgrounds
      tableView.intercellSpacing = intercellSpacing
    }
    func syncActivationPolicy() {}
    func syncEnabledState() { tableView.isEnabled = isEnabled }
    /// Frame of `id` in table coordinates, or `nil` when absent.
    public func rowRect(for id: RowID) -> CGRect? {
      rowToFlatIndex[id].map { tableView.rect(ofRow: $0) }
    }
    /// Currently mounted row view for `id`, if visible.
    public func visibleRowView(for id: RowID) -> NativeView? {
      rowToFlatIndex[id].flatMap { tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) }
    }
    /// Rebinds all visible row and custom header views in place.
    public func reconfigureVisible() {
      let width = currentColumnWidth
      tableView.enumerateAvailableRowViews { [self] rowView, index in
        guard entries.indices.contains(index),
          let view = rowView.view(atColumn: 0) as? NSView
        else { return }
        switch entries[index] {
        case .row(_, let id): configureRow(view, id, rowState(for: id, width: width))
        case .header(let sectionID, .custom): configureHeader?(view, sectionID)
        case .header(_, .title(let text)), .footer(_, let text):
          (view as? NSTextField)?.stringValue = text
        }
      }
    }
    /// Recalculates heights for all rows.
    public func invalidateRowHeights() {
      noteMacRowHeightsChanged(IndexSet(integersIn: 0..<tableView.numberOfRows))
    }
    /// Recalculates heights for the specified row identifiers.
    public func invalidateRowHeights(_ ids: Set<RowID>) {
      noteMacRowHeightsChanged(IndexSet(ids.compactMap { rowToFlatIndex[$0] }))
    }
    /// Scrolls to reveal `id` at `position`, deferring until viewport height is positive.
    public func reveal(_ id: RowID, position: NativeListRevealPosition = .nearest) {
      guard let index = rowToFlatIndex[id] else { return }
      guard platformViewportHeight > 0, index < tableView.numberOfRows else {
        pendingReveal = (id, position)
        return
      }
      pendingReveal = nil
      if position == .nearest || scrollView == nil {
        tableView.scrollRowToVisible(index)
        return
      }
      guard let scrollView else { return }
      let (height, rowRect) = (scrollView.contentView.bounds.height, tableView.rect(ofRow: index))
      let targetY: CGFloat =
        switch position {
        case .nearest: scrollView.contentView.bounds.minY
        case .top: rowRect.minY
        case .center: rowRect.midY - height / 2
        case .bottom: rowRect.maxY - height
        }
      scrollMac(toY: targetY)
    }
    /// Scrolls immediately to the top of the list.
    public func scrollToTop() {
      if let scrollView { scrollMac(toY: -scrollView.contentInsets.top) }
    }
    /// Scrolls immediately to the bottom of the list.
    public func scrollToBottom() {
      guard let scrollView else { return }
      let maxY =
        tableView.bounds.height - scrollView.contentView.bounds.height
        + scrollView.contentInsets.bottom
      scrollMac(toY: max(0, maxY))
    }
    func arrangePlatform(in rect: CGRect) {
      if let scrollView {
        scrollView.place(in: rect)
      } else {
        let area = contentInsets.inset(rect, rtl: isLayoutRightToLeft)
        tableView.place(in: area)
        if area.width > 0 && column.width != area.width { column.width = area.width }
      }
    }
    func reconfigureRows(_ ids: Set<RowID>) {
      let width = currentColumnWidth
      for id in ids {
        guard let index = rowToFlatIndex[id],
          let view = tableView.view(atColumn: 0, row: index, makeIfNecessary: false)
        else { continue }
        configureRow(view, id, rowState(for: id, width: width))
      }
    }
    func applySelectionPolicy() {
      tableView.allowsMultipleSelection = selectionMode == .multiple
      if case .single(let allowsEmpty) = selectionMode {
        tableView.allowsEmptySelection = allowsEmpty
      } else {
        tableView.allowsEmptySelection = true
      }
    }
    func applyRowHeightMode() {
      switch rowHeight {
      case .fixed(let height):
        (tableView.usesAutomaticRowHeights, tableView.rowHeight) = (false, height)
      case .measured(let estimated, _):
        (tableView.usesAutomaticRowHeights, tableView.rowHeight) = (false, estimated)
      case .automatic(let estimated):
        (tableView.usesAutomaticRowHeights, tableView.rowHeight) = (true, estimated)
      }
      tableView.delegate = activeMacBridge
    }
    func applyHighlightStyle() {
      tableView.selectionHighlightStyle = highlightStyle == .system ? .regular : .none
    }
    func applySeparators() {
      tableView.gridStyleMask = showsSeparators ? .solidHorizontalGridLineMask : []
    }
    func applyContentInsets() {
      guard let scrollView else { return }
      let rtl = isLayoutRightToLeft
      scrollView.automaticallyAdjustsContentInsets = false
      scrollView.contentInsets = NSEdgeInsets(
        top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading,
        bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
    }
    func measureTotalHeight(for width: CGFloat) -> CGFloat {
      let effectiveWidth = max(0, width - contentInsets.horizontal)
      if case .automatic = rowHeight, tableView.numberOfRows == entries.count, !entries.isEmpty,
        tableView.bounds.width > 0
      {
        let last = tableView.rect(ofRow: entries.count - 1)
        if last.maxY > 0 { return ceil(last.maxY + contentInsets.vertical) }
      }
      let total = entries.indices.reduce(CGFloat(0)) {
        $0 + heightForEntry(at: $1, width: effectiveWidth) + intercellSpacing.height
      }
      return ceil(total + contentInsets.vertical)
    }
    func syncPlatformSelection() {
      isUpdatingSelection = true
      defer { isUpdatingSelection = false }
      guard selectionMode != .none else {
        if !tableView.selectedRowIndexes.isEmpty { tableView.deselectAll(nil) }
        return
      }
      let indexes = IndexSet(selection.compactMap { rowToFlatIndex[$0] })
      if tableView.selectedRowIndexes != indexes {
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
      }
    }
    private func scrollMac(toY y: CGFloat) {
      guard let scrollView else { return }
      let clip = scrollView.contentView
      var target = clip.bounds
      target.origin.y = y
      clip.scroll(to: clip.constrainBoundsRect(target).origin)
      scrollView.reflectScrolledClipView(clip)
    }
    private func macRowID(at row: Int) -> RowID? {
      guard entries.indices.contains(row), case .row(_, let id) = entries[row] else { return nil }
      return id
    }
    private func noteMacRowHeightsChanged(_ indexes: IndexSet) {
      guard !indexes.isEmpty else { return }
      NSAnimationContext.runAnimationGroup { context in
        (context.duration, context.allowsImplicitAnimation) = (0, false)
        tableView.noteHeightOfRows(withIndexesChanged: indexes)
      }
      if !scrolls || maximumHeight != nil { invalidateMeasurement() }
    }
    private func flatten(
      _ sections: [NativeListSection<SectionID, RowID>]
    ) -> ([FlatEntry], [FlatKey], [RowID: Int]) {
      var nextEntries: [FlatEntry] = []
      var nextKeys: [FlatKey] = []
      var nextMap: [RowID: Int] = [:]
      for section in sections {
        if let header = section.header {
          nextEntries.append(.header(section.id, header))
          switch header {
          case .title: nextKeys.append(.titleHeader(section.id))
          case .custom(let customReuseID, _):
            nextKeys.append(.customHeader(section.id, customReuseID))
          }
        }
        for rowID in section.rows {
          if nextMap[rowID] == nil { nextMap[rowID] = nextEntries.count }
          nextEntries.append(.row(section.id, rowID))
          nextKeys.append(.row(rowID))
        }
        if let footer = section.footer, !footer.isEmpty {
          nextEntries.append(.footer(section.id, footer))
          nextKeys.append(.footer(section.id))
        }
      }
      return (nextEntries, nextKeys, nextMap)
    }
    func applyPlatformSections(
      from previous: [NativeListSection<SectionID, RowID>],
      to next: [NativeListSection<SectionID, RowID>], forceReload: Bool
    ) {
      let (oldEntries, oldKeys) = (entries, entryKeys)
      let (nextEntries, nextKeys, nextMap) = flatten(next)
      if forceReload || oldKeys.isEmpty {
        (entries, entryKeys, rowToFlatIndex) = (nextEntries, nextKeys, nextMap)
        tableView.reloadData()
        return
      }
      guard oldKeys != nextKeys else {
        (entries, rowToFlatIndex) = (nextEntries, nextMap)
        return
      }
      let diff = NativeTableRowDiff(from: oldKeys, to: nextKeys)
      let anchor =
        preserveScrollAnchor
        ? findMacScrollAnchor(in: oldEntries, diff: diff, nextMap: nextMap) : nil
      (entries, entryKeys, rowToFlatIndex) = (nextEntries, nextKeys, nextMap)
      if let anchor, let targetIndex = nextMap[anchor.id], let scrollView {
        let clip = scrollView.contentView
        func targetBounds() -> NSRect {
          var rect = clip.bounds
          rect.origin.y = tableView.rect(ofRow: targetIndex).minY + anchor.offset
          return rect
        }
        diff.apply(to: tableView) { clip.scroll(to: targetBounds().origin) }
        let constrained = clip.constrainBoundsRect(targetBounds()).origin
        if constrained != clip.bounds.origin { clip.scroll(to: constrained) }
        scrollView.reflectScrolledClipView(clip)
      } else {
        diff.apply(to: tableView)
      }
    }
    private func findMacScrollAnchor(
      in oldEntries: [FlatEntry], diff: NativeTableRowDiff, nextMap: [RowID: Int]
    ) -> (id: RowID, offset: CGFloat)? {
      let visible = tableView.visibleRect
      guard visible.minY > tableView.bounds.minY + 0.5, visible.height > 0 else { return nil }
      let shown = tableView.rows(in: visible)
      guard shown.length > 0, oldEntries.indices.contains(shown.location) else { return nil }
      let first = shown.location
      guard (diff.removed.first ?? .max) <= first || (diff.inserted.first ?? .max) <= first else {
        return nil
      }
      let end = min(oldEntries.count, NSMaxRange(shown))
      for index in first..<end where !diff.removed.contains(index) {
        if case .row(_, let id) = oldEntries[index], nextMap[id] != nil,
          isAnchorCandidate?(id) ?? true
        {
          return (id, visible.minY - tableView.rect(ofRow: index).minY)
        }
      }
      guard let range = diff.removed.rangeView.first(where: { $0.contains(first) }) else {
        return nil
      }
      let neighbor = range.lowerBound > 0 ? range.lowerBound - 1 : range.upperBound
      if oldEntries.indices.contains(neighbor), case .row(_, let id) = oldEntries[neighbor],
        nextMap[id] != nil, isAnchorCandidate?(id) ?? true
      {
        return (id, 0)
      }
      return nil
    }
    func heightForEntry(at row: Int, width: CGFloat) -> CGFloat {
      guard entries.indices.contains(row) else { return tableView.rowHeight }
      switch entries[row] {
      case .header(_, .title): return headerHeight ?? 24
      case .header(_, .custom(_, let height)): return height ?? headerHeight ?? 24
      case .footer: return 22
      case .row(_, let id):
        switch rowHeight {
        case .fixed(let height): return height
        case .measured(let estimated, let measure):
          return width > 0 ? max(1, measure(id, width)) : estimated
        case .automatic(let estimated): return estimated
        }
      }
    }
    func isGroupRow(at row: Int) -> Bool {
      if entries.indices.contains(row), case .header = entries[row] { return true }
      return false
    }
    func heightOfRow(at row: Int) -> CGFloat { heightForEntry(at: row, width: currentColumnWidth) }
    func shouldSelectRow(at row: Int) -> Bool {
      guard isEnabled, selectionMode != .none, let id = macRowID(at: row) else { return false }
      return canSelect?(id) ?? true
    }
    func viewForRow(at row: Int) -> NSView? {
      guard entries.indices.contains(row) else { return nil }
      switch entries[row] {
      case .header(_, .title(let title)):
        return reusableCaption(id: "native-list-title-header", text: title, heading: true)
      case .header(let sectionID, .custom(let customReuseID, _)):
        let view = reusableView(id: "native-list-header-\(customReuseID)") {
          makeHeader?(customReuseID) ?? NativeView(frame: .zero)
        }
        configureHeader?(view, sectionID)
        return view
      case .footer(_, let text):
        return reusableCaption(id: "native-list-footer", text: text, heading: false)
      case .row(_, let rowID):
        let key = reuseID?(rowID) ?? "row"
        let view = reusableView(id: key) { makeRow(key) }
        configureRow(view, rowID, rowState(for: rowID, width: currentColumnWidth))
        return view
      }
    }
    private func reusableView(id raw: String, make: () -> NSView) -> NSView {
      let id = NSUserInterfaceItemIdentifier(raw)
      if let existing = tableView.makeView(withIdentifier: id, owner: nil) { return existing }
      let created = make()
      created.identifier = id
      return created
    }
    private func reusableCaption(id raw: String, text: String, heading: Bool) -> NSTextField {
      let id = NSUserInterfaceItemIdentifier(raw)
      let label =
        tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField
        ?? {
          let field =
            heading ? NSTextField(labelWithString: "") : NSTextField(wrappingLabelWithString: "")
          (field.font, field.textColor, field.identifier) = (
            .preferredFont(forTextStyle: .caption1), .secondaryLabelColor, id
          )
          if heading { field.setAccessibilityRole(.init(rawValue: "AXHeading")) }
          return field
        }()
      label.stringValue = text
      return label
    }
    func didAddRow(at row: Int) { if let id = macRowID(at: row) { onRowDisplayed?(id) } }
    func typeSelect(at row: Int) -> String? { macRowID(at: row).flatMap { typeSelectString?($0) } }
    func selectionDidChange() {
      guard !isUpdatingSelection else { return }
      let next = Set(tableView.selectedRowIndexes.compactMap(macRowID(at:)))
      let previous = selection
      selection = next
      reconfigureRows(previous.symmetricDifference(next))
      if previous != next { onSelectionChanged?(next) }
    }
    func columnDidResize() {
      let width = currentColumnWidth
      guard width > 0 else { return }
      if let onWidthChanged {
        tableView.enumerateAvailableRowViews { [self] rowView, index in
          guard macRowID(at: index) != nil, let view = rowView.view(atColumn: 0) as? NSView else {
            return
          }
          onWidthChanged(view, width)
        }
      }
      if case .measured = rowHeight { invalidateRowHeights() }
    }
    func handleSingleClick() { handleClick(policy: .singleClick, trigger: .click) }
    func handleDoubleClick() { handleClick(policy: .doubleClick, trigger: .doubleClick) }
    private func handleClick(
      policy: NativeListActivationPolicy, trigger: NativeListActivationTrigger
    ) {
      guard isEnabled, activationPolicy == policy, let id = macRowID(at: tableView.clickedRow)
      else { return }
      let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
      onActivate?(id, NativeListActivation(trigger: trigger, commandModifier: command))
    }
    func handleKeyDown(_ key: NativeListKey) -> Bool {
      isEnabled ? (onKeyDown?(key) ?? false) : false
    }
    func handleKeyboardActivation(trigger: NativeListActivationTrigger, command: Bool) -> Bool {
      guard isEnabled,
        let target = macRowID(at: tableView.selectedRow)
          ?? sections.flatMap(\.rows).first(where: { selection.contains($0) })
      else { return false }
      onActivate?(target, NativeListActivation(trigger: trigger, commandModifier: command))
      return true
    }
    func rowActions(at row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
      guard isEnabled, let id = macRowID(at: row) else { return [] }
      let actions: [NativeListAction] =
        switch edge {
        case .trailing: trailingSwipeActions?(id) ?? []
        case .leading: leadingSwipeActions?(id) ?? []
        @unknown default: []
        }
      return actions.filter(\.isEnabled).map { action in
        NSTableViewRowAction(
          style: action.isDestructive ? .destructive : .regular, title: action.title
        ) { _, _ in action.perform() }
      }
    }
    func contextMenu(at row: Int) -> NSMenu? {
      guard isEnabled, entries.indices.contains(row) else { return nil }
      let actions: [NativeListAction]
      switch entries[row] {
      case .row(_, let id): actions = contextMenu?(id) ?? []
      case .header(let sectionID, _): actions = sectionContextMenu?(sectionID) ?? []
      case .footer: return nil
      }
      return actions.isEmpty ? nil : NativeMenu.makeNSMenu(actions.map(\.menuItem))
    }
  }

  @MainActor
  class MacTableBridge: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    weak var owner: (any MacListBridgeOwner)?
    func numberOfRows(in tableView: NSTableView) -> Int { owner?.rowCount ?? 0 }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      owner?.isGroupRow(at: row) ?? false
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      owner?.shouldSelectRow(at: row) ?? false
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    { owner?.viewForRow(at: row) }
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
      owner?.didAddRow(at: row)
    }
    func tableView(
      _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
    ) -> String? { owner?.typeSelect(at: row) }
    func tableViewSelectionDidChange(_ notification: Notification) { owner?.selectionDidChange() }
    func tableViewColumnDidResize(_ notification: Notification) { owner?.columnDidResize() }
    func tableView(
      _ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge
    ) -> [NSTableViewRowAction] { owner?.rowActions(at: row, edge: edge) ?? [] }
    @objc func handleSingleClick() { owner?.handleSingleClick() }
    @objc func handleDoubleClick() { owner?.handleDoubleClick() }
  }

  @MainActor
  final class MacExplicitHeightTableBridge: MacTableBridge {
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      owner?.heightOfRow(at: row) ?? tableView.rowHeight
    }
  }

  @MainActor
  final class NativeListNSTableView: NSTableView {
    weak var owner: (any MacListBridgeOwner)?
    var canAcceptFirstResponder = true
    var allowsInnerControlFocus = false
    override var acceptsFirstResponder: Bool { canAcceptFirstResponder }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if allowsInnerControlFocus, let view = responder as? NSView, view.isDescendant(of: self),
        view is NSControl || view is NSTextView
      {
        return true
      }
      return super.validateProposedFirstResponder(responder, for: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
      let point = convert(event.locationInWindow, from: nil)
      let hitRow = hitTest(point).map(row(for:)).flatMap { $0 >= 0 ? $0 : nil } ?? row(at: point)
      if hitRow >= 0, let menu = owner?.contextMenu(at: hitRow) { return menu }
      return super.menu(for: event)
    }
    override func keyDown(with event: NSEvent) {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      if flags.intersection([.command, .control, .option]).isEmpty,
        let mapped = Self.mapKey(event), owner?.handleKeyDown(mapped) == true
      {
        return
      }
      if event.keyCode == 36 || event.keyCode == 76, owner?.activatesOnReturn == true,
        flags.isSubset(of: [.command])
      {
        let activated =
          owner?.handleKeyboardActivation(trigger: .keyboard, command: flags.contains(.command))
          ?? false
        if activated { return }
      }
      if event.keyCode == 49, owner?.activatesOnSpace == true, flags.isEmpty,
        owner?.handleKeyboardActivation(trigger: .keyboard, command: false) == true
      {
        return
      }
      super.keyDown(with: event)
    }
    private static func mapKey(_ event: NSEvent) -> NativeListKey? {
      switch event.keyCode {
      case 126: .up
      case 125: .down
      case 123: .left
      case 124: .right
      case 36, 76: .activate
      case 53: .escape
      default:
        event.characters.flatMap { chars in
          guard let first = chars.unicodeScalars.first?.value,
            first >= 0x20 && first != 0x7F && !(0xF700...0xF8FF).contains(first)
          else { return nil }
          return .character(chars)
        }
      }
    }
  }
#endif
