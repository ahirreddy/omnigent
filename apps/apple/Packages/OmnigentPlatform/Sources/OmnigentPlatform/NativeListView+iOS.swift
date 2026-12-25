#if os(iOS)
  public import UIKit

  @MainActor
  private func measureHosted(_ content: NativeView, width: CGFloat?) -> CGSize {
    let validWidth = width.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    return (content as? any NativeMeasuring)?.preferredSize(in: .init(width: validWidth))
      ?? content.contentSizeThatFits(width: validWidth)
  }

  /// UIKit cell host wrapping a ``NativeView`` with direct measurement forwarding.
  @MainActor
  public final class NativeListHostCell: UITableViewCell {
    /// Hosted content view filling `contentView`.
    public let content: NativeView
    /// Creates a reusable cell hosting `content`.
    public init(content: NativeView, reuseIdentifier: String?) {
      self.content = content
      super.init(style: .default, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      contentView.addSubview(content)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    public override func layoutSubviews() {
      super.layoutSubviews()
      content.place(in: contentView.bounds)
    }
    public override func sizeThatFits(_ size: CGSize) -> CGSize {
      measureHosted(content, width: size.width)
    }
    public override func systemLayoutSizeFitting(
      _ targetSize: CGSize,
      withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
      verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
      let width = targetSize.width > 0 && targetSize.width.isFinite ? targetSize.width : nil
      let measured = measureHosted(content, width: width)
      return CGSize(width: width ?? measured.width, height: ceil(measured.height))
    }
  }

  @MainActor
  private final class NativeListHostHeaderView: UITableViewHeaderFooterView,
    UIContextMenuInteractionDelegate
  {
    let content: NativeView
    var menuProvider: (@MainActor () -> [NativeListAction])?
    init(content: NativeView, reuseIdentifier: String?) {
      self.content = content
      super.init(reuseIdentifier: reuseIdentifier)
      contentView.addSubview(content)
      addInteraction(UIContextMenuInteraction(delegate: self))
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      content.place(in: contentView.bounds)
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
      measureHosted(content, width: size.width)
    }
    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let actions = menuProvider?(), !actions.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        NativeMenu.makeUIMenu(actions.map(\.menuItem))
      }
    }
  }

  @MainActor
  protocol TouchListBridgeOwner: AnyObject {
    var sectionCount: Int { get }
    var activatesOnReturn: Bool { get }
    var activatesOnSpace: Bool { get }
    func rowCount(in section: Int) -> Int
    func headerTitle(in section: Int) -> String?
    func footerTitle(in section: Int) -> String?
    func headerView(in section: Int) -> UIView?
    func headerHeight(in section: Int) -> CGFloat
    func rowHeight(at path: IndexPath) -> CGFloat
    func cell(at path: IndexPath) -> UITableViewCell
    func willDisplay(at path: IndexPath)
    func willSelect(at path: IndexPath) -> IndexPath?
    func didSelect(at path: IndexPath)
    func didDeselect(at path: IndexPath)
    func contextMenu(at path: IndexPath) -> UIContextMenuConfiguration?
    func trailingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration?
    func leadingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration?
    func handleDoubleTap(_ recognizer: UITapGestureRecognizer)
    func handleKeyDown(_ key: NativeListKey) -> Bool
    func handleKeyboardActivation(command: Bool) -> Bool
  }

  extension NativeListView: TouchListBridgeOwner {
    var platformViewportHeight: CGFloat { tableView.bounds.height }
    var cellSelectionStyle: UITableViewCell.SelectionStyle {
      highlightStyle == .system && (selectionMode != .none || activationPolicy != .none)
        ? .default : .none
    }
    var sectionCount: Int { sections.count }
    func finishPlatformSetup() {
      (bridge.owner, listTable.owner) = (self, self)
      (tableView.dataSource, tableView.delegate) = (bridge, bridge)
      addSubview(tableView)
    }
    func syncMacTableFlags() {}
    func syncEnabledState() { applySelectionPolicy() }
    func syncActivationPolicy() {
      applySelectionPolicy()
      syncDoubleTapGesture()
    }
    /// Frame of `id` in table coordinates, or `nil` when absent.
    public func rowRect(for id: RowID) -> CGRect? {
      rowToIndexPath[id].map { tableView.rectForRow(at: $0) }
    }
    /// Currently mounted row view for `id`, if visible.
    public func visibleRowView(for id: RowID) -> NativeView? {
      guard let path = rowToIndexPath[id], let cell = tableView.cellForRow(at: path) else {
        return nil
      }
      return (cell as? NativeListHostCell)?.content ?? cell
    }
    /// Rebinds all currently visible row views in place.
    public func reconfigureVisible() {
      let width = tableView.bounds.width
      for cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), let id = rowID(at: path) else { continue }
        configureTouchCell(cell, id: id, width: width)
      }
    }
    /// Recalculates heights for all rows.
    public func invalidateRowHeights() { invalidateTouchRowHeights() }
    /// Recalculates heights for the specified row identifiers.
    public func invalidateRowHeights(_ ids: Set<RowID>) {
      if !ids.isEmpty { invalidateTouchRowHeights() }
    }
    /// Scrolls to reveal `id` at `position`, deferring until viewport height is positive.
    public func reveal(_ id: RowID, position: NativeListRevealPosition = .nearest) {
      guard let path = rowToIndexPath[id] else { return }
      guard tableView.bounds.height > 0 else {
        pendingReveal = (id, position)
        return
      }
      pendingReveal = nil
      let scrollPosition: UITableView.ScrollPosition =
        switch position {
        case .nearest: .none
        case .top: .top
        case .center: .middle
        case .bottom: .bottom
        }
      tableView.scrollToRow(at: path, at: scrollPosition, animated: false)
    }
    /// Scrolls immediately to the top of the list.
    public func scrollToTop() {
      tableView.setContentOffset(
        CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
    }
    /// Scrolls immediately to the bottom of the list.
    public func scrollToBottom() {
      let contentBottom =
        tableView.contentSize.height - tableView.bounds.height
        + tableView.adjustedContentInset.bottom
      tableView.setContentOffset(
        CGPoint(x: 0, y: max(-tableView.adjustedContentInset.top, contentBottom)), animated: false)
    }
    func arrangePlatform(in rect: CGRect) {
      tableView.place(in: rect)
      if rect.width > 0 && lastLayoutWidth != rect.width {
        lastLayoutWidth = rect.width
        notifyWidthChanged(rect.width)
      }
    }
    func reconfigureRows(_ ids: Set<RowID>) {
      let width = tableView.bounds.width
      for id in ids {
        guard let path = rowToIndexPath[id], let cell = tableView.cellForRow(at: path) else {
          continue
        }
        configureTouchCell(cell, id: id, width: width)
      }
    }
    func applySelectionPolicy() {
      tableView.allowsSelection = isEnabled && (selectionMode != .none || activationPolicy != .none)
      tableView.allowsMultipleSelection = selectionMode == .multiple
    }
    func applyRowHeightMode() {
      switch rowHeight {
      case .fixed(let height):
        (tableView.rowHeight, tableView.estimatedRowHeight) = (height, height)
      case .measured(let estimated, _), .automatic(let estimated):
        (tableView.rowHeight, tableView.estimatedRowHeight) = (
          UITableView.automaticDimension, estimated
        )
      }
    }
    func applyHighlightStyle() {
      for cell in tableView.visibleCells { cell.selectionStyle = cellSelectionStyle }
    }
    func applySeparators() { tableView.separatorStyle = showsSeparators ? .singleLine : .none }
    func applyContentInsets() {
      let rtl = isLayoutRightToLeft
      tableView.contentInset = UIEdgeInsets(
        top: contentInsets.top, left: rtl ? contentInsets.trailing : contentInsets.leading,
        bottom: contentInsets.bottom, right: rtl ? contentInsets.leading : contentInsets.trailing)
    }
    func measureTotalHeight(for width: CGFloat) -> CGFloat {
      let effectiveWidth = max(0, width - contentInsets.horizontal)
      if case .automatic = rowHeight, tableView.contentSize.height > 0 {
        return ceil(tableView.contentSize.height + contentInsets.vertical)
      }
      var total: CGFloat = 0
      for section in sections {
        if let header = section.header {
          switch header {
          case .title: total += headerHeight ?? 28
          case .custom(_, let height): total += height ?? headerHeight ?? 28
          }
        }
        for id in section.rows {
          switch rowHeight {
          case .fixed(let height): total += height
          case .measured(let estimated, let measure):
            total += effectiveWidth > 0 ? max(1, measure(id, effectiveWidth)) : estimated
          case .automatic(let estimated): total += estimated
          }
        }
      }
      return ceil(total + contentInsets.vertical)
    }
    func syncPlatformSelection() {
      isUpdatingSelection = true
      defer { isUpdatingSelection = false }
      guard selectionMode != .none else {
        for path in tableView.indexPathsForSelectedRows ?? [] {
          tableView.deselectRow(at: path, animated: false)
        }
        return
      }
      let targetPaths = Set(selection.compactMap { rowToIndexPath[$0] })
      let currentPaths = Set(tableView.indexPathsForSelectedRows ?? [])
      for path in currentPaths.subtracting(targetPaths) {
        tableView.deselectRow(at: path, animated: false)
      }
      for path in targetPaths.subtracting(currentPaths) {
        tableView.selectRow(at: path, animated: false, scrollPosition: .none)
      }
    }
    func rowCount(in section: Int) -> Int {
      sections.indices.contains(section) ? sections[section].rows.count : 0
    }
    func rowID(at path: IndexPath) -> RowID? {
      guard sections.indices.contains(path.section),
        sections[path.section].rows.indices.contains(path.row)
      else { return nil }
      return sections[path.section].rows[path.row]
    }
    private func configureTouchCell(_ cell: UITableViewCell, id: RowID, width: CGFloat) {
      let state = rowState(for: id, width: width)
      if let configureUIKitCell {
        configureUIKitCell(cell, id, state)
      } else if let host = cell as? NativeListHostCell {
        configureRow(host.content, id, state)
      }
    }
    private func invalidateTouchRowHeights() {
      UIView.performWithoutAnimation {
        tableView.beginUpdates()
        tableView.endUpdates()
      }
      if !scrolls || maximumHeight != nil { invalidateMeasurement() }
    }
    private func rebuildIndexPaths(_ sections: [NativeListSection<SectionID, RowID>])
      -> [RowID: IndexPath]
    {
      var map: [RowID: IndexPath] = [:]
      for (sectionIndex, section) in sections.enumerated() {
        for (rowIndex, id) in section.rows.enumerated() where map[id] == nil {
          map[id] = IndexPath(row: rowIndex, section: sectionIndex)
        }
      }
      return map
    }
    func applyPlatformSections(
      from previous: [NativeListSection<SectionID, RowID>],
      to next: [NativeListSection<SectionID, RowID>], forceReload: Bool
    ) {
      let nextMap = rebuildIndexPaths(next)
      let anchor =
        preserveScrollAnchor && !previous.isEmpty
        ? findTouchScrollAnchor(in: previous, nextMap: nextMap) : nil
      rowToIndexPath = nextMap
      let sameSectionShell =
        !forceReload && !previous.isEmpty && previous.count == next.count
        && zip(previous, next).allSatisfy {
          $0.id == $1.id && $0.header == $1.header && $0.footer == $1.footer
        }
      var didMutate = false
      if sameSectionShell {
        var deletes: [IndexPath] = []
        var inserts: [IndexPath] = []
        for index in next.indices {
          let diff = NativeTableRowDiff(from: previous[index].rows, to: next[index].rows)
          if diff.isEmpty { continue }
          deletes.append(contentsOf: diff.removed.map { IndexPath(row: $0, section: index) })
          inserts.append(contentsOf: diff.inserted.map { IndexPath(row: $0, section: index) })
        }
        if !deletes.isEmpty || !inserts.isEmpty {
          didMutate = true
          UIView.performWithoutAnimation {
            tableView.performBatchUpdates {
              if !deletes.isEmpty { tableView.deleteRows(at: deletes, with: .none) }
              if !inserts.isEmpty { tableView.insertRows(at: inserts, with: .none) }
            }
          }
        }
      } else {
        didMutate = true
        UIView.performWithoutAnimation { tableView.reloadData() }
      }
      if didMutate, let (path, offset) = anchor {
        UIView.performWithoutAnimation {
          tableView.scrollToRow(at: path, at: .top, animated: false)
          tableView.layoutIfNeeded()
          tableView.contentOffset.y = max(
            -tableView.adjustedContentInset.top, tableView.rectForRow(at: path).minY - offset)
        }
      }
    }
    private func findTouchScrollAnchor(
      in previous: [NativeListSection<SectionID, RowID>], nextMap: [RowID: IndexPath]
    ) -> (IndexPath, CGFloat)? {
      guard tableView.contentOffset.y > 0.5 else { return nil }
      for oldPath in (tableView.indexPathsForVisibleRows ?? []).sorted() {
        guard previous.indices.contains(oldPath.section),
          previous[oldPath.section].rows.indices.contains(oldPath.row)
        else { continue }
        let id = previous[oldPath.section].rows[oldPath.row]
        if isAnchorCandidate?(id) ?? true, let newPath = nextMap[id] {
          return (newPath, tableView.rectForRow(at: oldPath).minY - tableView.contentOffset.y)
        }
      }
      return nil
    }
    func notifyWidthChanged(_ width: CGFloat) {
      if let onWidthChanged {
        for cell in tableView.visibleCells {
          onWidthChanged((cell as? NativeListHostCell)?.content ?? cell, width)
        }
      }
      if case .measured = rowHeight { invalidateRowHeights() }
    }
    func syncDoubleTapGesture() {
      if activationPolicy == .doubleClick {
        guard doubleTapRecognizer == nil else { return }
        let tap = UITapGestureRecognizer(
          target: bridge, action: #selector(TouchTableBridge.handleDoubleTap(_:)))
        (tap.numberOfTapsRequired, tap.cancelsTouchesInView) = (2, false)
        tableView.addGestureRecognizer(tap)
        doubleTapRecognizer = tap
      } else if let tap = doubleTapRecognizer {
        tableView.removeGestureRecognizer(tap)
        doubleTapRecognizer = nil
      }
    }
    func headerTitle(in section: Int) -> String? {
      guard sections.indices.contains(section), case .title(let text) = sections[section].header
      else { return nil }
      return text
    }
    func footerTitle(in section: Int) -> String? {
      sections.indices.contains(section) ? sections[section].footer : nil
    }
    func headerView(in section: Int) -> UIView? {
      guard sections.indices.contains(section),
        case .custom(let customReuseID, _) = sections[section].header
      else { return nil }
      let key = "native-list-header-\(customReuseID)"
      let host =
        tableView.dequeueReusableHeaderFooterView(withIdentifier: key) as? NativeListHostHeaderView
        ?? NativeListHostHeaderView(
          content: makeHeader?(customReuseID) ?? NativeView(frame: .zero), reuseIdentifier: key)
      let sectionID = sections[section].id
      configureHeader?(host.content, sectionID)
      host.menuProvider = { [weak self] in
        guard let self, self.isEnabled else { return [] }
        return self.sectionContextMenu?(sectionID) ?? []
      }
      return host
    }
    func headerHeight(in section: Int) -> CGFloat {
      guard sections.indices.contains(section), let header = sections[section].header else {
        return style == .plain ? 0 : UITableView.automaticDimension
      }
      switch header {
      case .title: return headerHeight ?? UITableView.automaticDimension
      case .custom(_, let height): return height ?? headerHeight ?? UITableView.automaticDimension
      }
    }
    func rowHeight(at path: IndexPath) -> CGFloat {
      switch rowHeight {
      case .fixed(let height): height
      case .measured(let estimated, let measure):
        rowID(at: path).flatMap {
          tableView.bounds.width > 0 ? max(1, measure($0, tableView.bounds.width)) : nil
        } ?? estimated
      case .automatic: UITableView.automaticDimension
      }
    }
    func cell(at path: IndexPath) -> UITableViewCell {
      guard let id = rowID(at: path) else { return UITableViewCell() }
      let key = reuseID?(id) ?? "row"
      let cell: UITableViewCell =
        if configureUIKitCell != nil {
          tableView.dequeueReusableCell(withIdentifier: key)
            ?? makeUIKitCell?(tableView, key)
            ?? UITableViewCell(style: .default, reuseIdentifier: key)
        } else {
          tableView.dequeueReusableCell(withIdentifier: key) as? NativeListHostCell
            ?? NativeListHostCell(content: makeRow(key), reuseIdentifier: key)
        }
      cell.selectionStyle = cellSelectionStyle
      configureTouchCell(cell, id: id, width: tableView.bounds.width)
      return cell
    }
    func willDisplay(at path: IndexPath) { if let id = rowID(at: path) { onRowDisplayed?(id) } }
    func willSelect(at path: IndexPath) -> IndexPath? {
      guard isEnabled, let id = rowID(at: path),
        selectionMode != .none || activationPolicy != .none
      else { return nil }
      return (canSelect?(id) ?? true) ? path : nil
    }
    func didSelect(at path: IndexPath) {
      guard !isUpdatingSelection, let id = rowID(at: path) else { return }
      if selectionMode == .none {
        tableView.deselectRow(at: path, animated: true)
      } else {
        let previous = selection
        if selectionMode == .multiple { selection.insert(id) } else { selection = [id] }
        reconfigureRows(previous.symmetricDifference(selection))
        if previous != selection { onSelectionChanged?(selection) }
      }
      if activationPolicy == .singleClick {
        onActivate?(id, NativeListActivation(trigger: .click, commandModifier: false))
      }
    }
    func didDeselect(at path: IndexPath) {
      guard !isUpdatingSelection, selectionMode != .none, let id = rowID(at: path) else { return }
      if case .single(let allowsEmpty) = selectionMode, !allowsEmpty {
        isUpdatingSelection = true
        tableView.selectRow(at: path, animated: false, scrollPosition: .none)
        isUpdatingSelection = false
        return
      }
      let previous = selection
      selection.remove(id)
      reconfigureRows([id])
      if previous != selection { onSelectionChanged?(selection) }
    }
    func contextMenu(at path: IndexPath) -> UIContextMenuConfiguration? {
      guard isEnabled, let id = rowID(at: path), let actions = contextMenu?(id), !actions.isEmpty
      else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        NativeMenu.makeUIMenu(actions.map(\.menuItem))
      }
    }
    private func swipe(at path: IndexPath, provider: ((RowID) -> [NativeListAction])?)
      -> UISwipeActionsConfiguration?
    {
      guard isEnabled, let id = rowID(at: path), let actions = provider?(id) else { return nil }
      let items = actions.filter(\.isEnabled).map { action in
        let contextual = UIContextualAction(
          style: action.isDestructive ? .destructive : .normal, title: action.title
        ) { _, _, completion in
          action.perform()
          completion(true)
        }
        contextual.image = NativeImage.plainSymbol(action.symbol)
        return contextual
      }
      return items.isEmpty ? nil : UISwipeActionsConfiguration(actions: items)
    }
    func trailingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration? {
      swipe(at: path, provider: trailingSwipeActions)
    }
    func leadingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration? {
      swipe(at: path, provider: leadingSwipeActions)
    }
    func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      guard isEnabled, activationPolicy == .doubleClick,
        let path = tableView.indexPathForRow(at: recognizer.location(in: tableView)),
        let id = rowID(at: path)
      else { return }
      onActivate?(id, NativeListActivation(trigger: .doubleClick, commandModifier: false))
    }
    func handleKeyDown(_ key: NativeListKey) -> Bool {
      isEnabled ? (onKeyDown?(key) ?? false) : false
    }
    func handleKeyboardActivation(command: Bool) -> Bool {
      guard isEnabled,
        let target = sections.flatMap(\.rows).first(where: { selection.contains($0) })
      else { return false }
      onActivate?(target, NativeListActivation(trigger: .keyboard, commandModifier: command))
      return true
    }
  }

  @MainActor
  final class NativeListUITableView: UITableView {
    weak var owner: (any TouchListBridgeOwner)?
    var canAcceptFirstResponder = true
    override var canBecomeFirstResponder: Bool { canAcceptFirstResponder }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key {
        let disallowed: UIKeyModifierFlags = [.command, .control, .alternate]
        if key.modifierFlags.intersection(disallowed).isEmpty,
          let mapped = Self.mapKey(key), owner?.handleKeyDown(mapped) == true
        {
          return
        }
        if key.keyCode == .keyboardReturnOrEnter, owner?.activatesOnReturn == true,
          key.modifierFlags.isSubset(of: [.command]),
          owner?.handleKeyboardActivation(command: key.modifierFlags.contains(.command)) == true
        {
          return
        }
        if key.keyCode == .keyboardSpacebar, owner?.activatesOnSpace == true,
          key.modifierFlags.isEmpty, owner?.handleKeyboardActivation(command: false) == true
        {
          return
        }
      }
      super.pressesBegan(presses, with: event)
    }
    private static func mapKey(_ key: UIKey) -> NativeListKey? {
      switch key.keyCode {
      case .keyboardUpArrow: .up
      case .keyboardDownArrow: .down
      case .keyboardLeftArrow: .left
      case .keyboardRightArrow: .right
      case .keyboardReturnOrEnter: .activate
      case .keyboardEscape: .escape
      default:
        key.characters.unicodeScalars.first.flatMap {
          $0.value >= 0x20 && $0.value != 0x7F ? .character(key.characters) : nil
        }
      }
    }
  }

  @MainActor
  final class TouchTableBridge: NSObject, UITableViewDataSource, UITableViewDelegate {
    weak var owner: (any TouchListBridgeOwner)?
    func numberOfSections(in tableView: UITableView) -> Int { owner?.sectionCount ?? 0 }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      owner?.rowCount(in: section) ?? 0
    }
    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
      owner?.headerTitle(in: section)
    }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
      owner?.footerTitle(in: section)
    }
    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
      owner?.headerView(in: section)
    }
    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
      owner?.headerHeight(in: section) ?? UITableView.automaticDimension
    }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
      owner?.rowHeight(at: indexPath) ?? UITableView.automaticDimension
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      owner?.cell(at: indexPath) ?? UITableViewCell()
    }
    func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) { owner?.willDisplay(at: indexPath) }
    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
      owner?.willSelect(at: indexPath)
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      owner?.didSelect(at: indexPath)
    }
    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
      owner?.didDeselect(at: indexPath)
    }
    func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? { owner?.contextMenu(at: indexPath) }
    func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? { owner?.trailingSwipe(at: indexPath) }
    func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? { owner?.leadingSwipe(at: indexPath) }
    @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      owner?.handleDoubleTap(recognizer)
    }
  }
#endif
