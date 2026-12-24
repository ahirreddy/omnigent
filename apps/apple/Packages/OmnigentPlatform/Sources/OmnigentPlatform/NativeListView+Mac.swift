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
    var currentColumnWidth: CGFloat {
      column.width > 0 ? column.width : bounds.width
    }

    var activeMacBridge: MacTableBridge {
      if case .automatic = rowHeight { return automaticBridge }
      return explicitHeightBridge
    }

    var rowCount: Int { entries.count }

    func noteMacRowHeightsChanged(_ indexes: IndexSet) {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        tableView.noteHeightOfRows(withIndexesChanged: indexes)
      }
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

    func applyMac(
      from previous: [NativeListSection<SectionID, RowID>],
      to next: [NativeListSection<SectionID, RowID>], forceReload: Bool
    ) {
      let oldEntries = entries
      let oldKeys = entryKeys
      let (nextEntries, nextKeys, nextMap) = flatten(next)

      if forceReload || oldKeys.isEmpty {
        entries = nextEntries
        entryKeys = nextKeys
        rowToFlatIndex = nextMap
        tableView.reloadData()
        return
      }

      guard oldKeys != nextKeys else {
        entries = nextEntries
        rowToFlatIndex = nextMap
        return
      }

      let diff = NativeTableRowDiff(from: oldKeys, to: nextKeys)
      let anchor =
        preserveScrollAnchor
        ? findMacScrollAnchor(in: oldEntries, diff: diff, nextMap: nextMap) : nil

      entries = nextEntries
      entryKeys = nextKeys
      rowToFlatIndex = nextMap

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
      case .header(_, .title):
        return headerHeight ?? 24
      case .header(_, .custom(_, let height)):
        return height ?? headerHeight ?? 24
      case .footer:
        return 22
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
      guard entries.indices.contains(row), case .header = entries[row] else { return false }
      return true
    }

    func heightOfRow(at row: Int) -> CGFloat {
      heightForEntry(at: row, width: currentColumnWidth)
    }

    func shouldSelectRow(at row: Int) -> Bool {
      guard isEnabled, selectionMode != .none, entries.indices.contains(row),
        case .row(_, let id) = entries[row]
      else { return false }
      return canSelect?(id) ?? true
    }

    func viewForRow(at row: Int) -> NSView? {
      guard entries.indices.contains(row) else { return nil }
      switch entries[row] {
      case .header(_, .title(let title)):
        let id = NSUserInterfaceItemIdentifier("native-list-title-header")
        let label =
          tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField
          ?? {
            let field = NSTextField(labelWithString: "")
            field.font = .preferredFont(forTextStyle: .caption1)
            field.textColor = .secondaryLabelColor
            field.setAccessibilityRole(.init(rawValue: "AXHeading"))
            field.identifier = id
            return field
          }()
        label.stringValue = title
        return label
      case .header(let sectionID, .custom(let customReuseID, _)):
        let id = NSUserInterfaceItemIdentifier("native-list-header-\(customReuseID)")
        let view =
          tableView.makeView(withIdentifier: id, owner: nil)
          ?? {
            let created = makeHeader?(customReuseID) ?? NativeView(frame: .zero)
            created.identifier = id
            return created
          }()
        configureHeader?(view, sectionID)
        return view
      case .footer(_, let text):
        let id = NSUserInterfaceItemIdentifier("native-list-footer")
        let label =
          tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField
          ?? {
            let field = NSTextField(wrappingLabelWithString: "")
            field.font = .preferredFont(forTextStyle: .caption1)
            field.textColor = .secondaryLabelColor
            field.identifier = id
            return field
          }()
        label.stringValue = text
        return label
      case .row(_, let rowID):
        let key = reuseID?(rowID) ?? "row"
        let id = NSUserInterfaceItemIdentifier(key)
        let view =
          tableView.makeView(withIdentifier: id, owner: nil)
          ?? {
            let created = makeRow(key)
            created.identifier = id
            return created
          }()
        configureRow(view, rowID, rowState(for: rowID, width: currentColumnWidth))
        return view
      }
    }

    func didAddRow(at row: Int) {
      guard let onRowDisplayed, entries.indices.contains(row),
        case .row(_, let id) = entries[row]
      else { return }
      onRowDisplayed(id)
    }

    func typeSelect(at row: Int) -> String? {
      guard let typeSelectString, entries.indices.contains(row),
        case .row(_, let id) = entries[row]
      else { return nil }
      return typeSelectString(id)
    }

    func selectionDidChange() {
      guard !isUpdatingSelection else { return }
      var next = Set<RowID>()
      for index in tableView.selectedRowIndexes {
        if entries.indices.contains(index), case .row(_, let id) = entries[index] {
          next.insert(id)
        }
      }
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
          guard entries.indices.contains(index), case .row = entries[index],
            let view = rowView.view(atColumn: 0) as? NSView
          else { return }
          onWidthChanged(view, width)
        }
      }
      if case .measured = rowHeight { invalidateRowHeights() }
    }

    func handleSingleClick() {
      guard isEnabled, activationPolicy == .singleClick else { return }
      let clicked = tableView.clickedRow
      guard entries.indices.contains(clicked), case .row(_, let id) = entries[clicked] else {
        return
      }
      let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
      onActivate?(id, NativeListActivation(trigger: .click, commandModifier: command))
    }

    func handleDoubleClick() {
      guard isEnabled, activationPolicy == .doubleClick else { return }
      let clicked = tableView.clickedRow
      guard entries.indices.contains(clicked), case .row(_, let id) = entries[clicked] else {
        return
      }
      let command = NSApp.currentEvent?.modifierFlags.contains(.command) == true
      onActivate?(id, NativeListActivation(trigger: .doubleClick, commandModifier: command))
    }

    func handleKeyDown(_ key: NativeListKey) -> Bool {
      guard isEnabled, let onKeyDown else { return false }
      return onKeyDown(key)
    }

    func handleKeyboardActivation(
      trigger: NativeListActivationTrigger, command: Bool
    ) -> Bool {
      guard isEnabled else { return false }
      let target: RowID?
      let selected = tableView.selectedRow
      if entries.indices.contains(selected), case .row(_, let id) = entries[selected] {
        target = id
      } else {
        target = sections.flatMap(\.rows).first { selection.contains($0) }
      }
      guard let target else { return false }
      onActivate?(target, NativeListActivation(trigger: trigger, commandModifier: command))
      return true
    }

    func rowActions(
      at row: Int, edge: NSTableView.RowActionEdge
    ) -> [NSTableViewRowAction] {
      guard isEnabled, entries.indices.contains(row), case .row(_, let id) = entries[row] else {
        return []
      }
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
      guard !actions.isEmpty else { return nil }
      let menu = NSMenu()
      menu.autoenablesItems = false
      for action in actions {
        if action.separatorBefore && !menu.items.isEmpty { menu.addItem(.separator()) }
        let item = NSMenuItem.action(
          title: action.title, symbol: action.symbol, identifier: action.identifier,
          perform: action.perform)
        item.isEnabled = action.isEnabled
        menu.addItem(item)
      }
      return menu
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
    {
      owner?.viewForRow(at: row)
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
      owner?.didAddRow(at: row)
    }

    func tableView(
      _ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int
    ) -> String? {
      owner?.typeSelect(at: row)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      owner?.selectionDidChange()
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      owner?.columnDidResize()
    }

    func tableView(
      _ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge
    ) -> [NSTableViewRowAction] {
      owner?.rowActions(at: row, edge: edge) ?? []
    }

    @objc func handleSingleClick() { owner?.handleSingleClick() }
    @objc func handleDoubleClick() { owner?.handleDoubleClick() }
  }

  /// AppKit disables automatic row heights whenever a delegate implements `heightOfRow`.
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
      // A floating group header can visually cover a row at the same document coordinate.
      let hitRow: Int
      if let hit = hitTest(point), row(for: hit) >= 0 {
        hitRow = row(for: hit)
      } else {
        hitRow = row(at: point)
      }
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
      let isReturn = event.keyCode == 36 || event.keyCode == 76
      if isReturn, owner?.activatesOnReturn == true, flags.isSubset(of: [.command]) {
        let activated =
          owner?.handleKeyboardActivation(trigger: .keyboard, command: flags.contains(.command))
          ?? false
        if activated { return }
      } else if event.keyCode == 49, owner?.activatesOnSpace == true, flags.isEmpty {
        if owner?.handleKeyboardActivation(trigger: .keyboard, command: false) == true { return }
      }
      super.keyDown(with: event)
    }

    private static func mapKey(_ event: NSEvent) -> NativeListKey? {
      switch event.keyCode {
      case 126: return .up
      case 125: return .down
      case 123: return .left
      case 124: return .right
      case 36, 76: return .activate
      case 53: return .escape
      default:
        guard let chars = event.characters, !chars.isEmpty,
          let first = chars.unicodeScalars.first?.value,
          first >= 0x20 && first != 0x7F && !(0xF700...0xF8FF).contains(first)
        else { return nil }
        return .character(chars)
      }
    }
  }
#endif
