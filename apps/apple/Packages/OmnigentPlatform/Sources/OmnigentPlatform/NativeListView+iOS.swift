#if os(iOS)
  public import UIKit

  /// UIKit cell host wrapping a platform-agnostic ``NativeView`` with direct measurement forwarding.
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
      let width = size.width > 0 && size.width.isFinite ? size.width : nil
      if let measuring = content as? any NativeMeasuring {
        return measuring.preferredSize(in: .init(width: width))
      }
      return content.contentSizeThatFits(width: width)
    }

    public override func systemLayoutSizeFitting(
      _ targetSize: CGSize,
      withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
      verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
      let width = targetSize.width > 0 && targetSize.width.isFinite ? targetSize.width : nil
      let measured =
        (content as? any NativeMeasuring)?.preferredSize(in: .init(width: width))
        ?? content.contentSizeThatFits(width: width)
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
      let width = size.width > 0 && size.width.isFinite ? size.width : nil
      return (content as? any NativeMeasuring)?.preferredSize(in: .init(width: width))
        ?? content.contentSizeThatFits(width: width)
    }

    func contextMenuInteraction(
      _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let actions = menuProvider?(), !actions.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        buildUIMenu(from: actions)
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
    var cellSelectionStyle: UITableViewCell.SelectionStyle {
      highlightStyle == .system && (selectionMode != .none || activationPolicy != .none)
        ? .default : .none
    }

    var sectionCount: Int { sections.count }

    func rowCount(in section: Int) -> Int {
      sections.indices.contains(section) ? sections[section].rows.count : 0
    }

    func rowID(at path: IndexPath) -> RowID? {
      guard sections.indices.contains(path.section),
        sections[path.section].rows.indices.contains(path.row)
      else { return nil }
      return sections[path.section].rows[path.row]
    }

    private func rebuildIndexPaths(_ sections: [NativeListSection<SectionID, RowID>])
      -> [RowID: IndexPath]
    {
      var map: [RowID: IndexPath] = [:]
      for (sectionIndex, section) in sections.enumerated() {
        for (rowIndex, id) in section.rows.enumerated() {
          if map[id] == nil { map[id] = IndexPath(row: rowIndex, section: sectionIndex) }
        }
      }
      return map
    }

    func applyTouch(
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
          let targetY = max(
            -tableView.adjustedContentInset.top, tableView.rectForRow(at: path).minY - offset)
          tableView.contentOffset.y = targetY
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
          let target = (cell as? NativeListHostCell)?.content ?? cell
          onWidthChanged(target, width)
        }
      }
      if case .measured = rowHeight { invalidateRowHeights() }
    }

    func syncDoubleTapGesture() {
      if activationPolicy == .doubleClick {
        if doubleTapRecognizer == nil {
          let tap = UITapGestureRecognizer(
            target: bridge, action: #selector(TouchTableBridge.handleDoubleTap(_:)))
          tap.numberOfTapsRequired = 2
          tap.cancelsTouchesInView = false
          tableView.addGestureRecognizer(tap)
          doubleTapRecognizer = tap
        }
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
      case .fixed(let height): return height
      case .measured(let estimated, let measure):
        guard let id = rowID(at: path), tableView.bounds.width > 0 else { return estimated }
        return max(1, measure(id, tableView.bounds.width))
      case .automatic:
        return UITableView.automaticDimension
      }
    }

    func cell(at path: IndexPath) -> UITableViewCell {
      guard let id = rowID(at: path) else { return UITableViewCell() }
      let key = reuseID?(id) ?? "row"
      let state = rowState(for: id, width: tableView.bounds.width)
      if let configureUIKitCell {
        let cell =
          tableView.dequeueReusableCell(withIdentifier: key)
          ?? makeUIKitCell?(tableView, key)
          ?? UITableViewCell(style: .default, reuseIdentifier: key)
        cell.selectionStyle = cellSelectionStyle
        configureUIKitCell(cell, id, state)
        return cell
      }
      let host =
        tableView.dequeueReusableCell(withIdentifier: key) as? NativeListHostCell
        ?? NativeListHostCell(content: makeRow(key), reuseIdentifier: key)
      host.selectionStyle = cellSelectionStyle
      configureRow(host.content, id, state)
      return host
    }

    func willDisplay(at path: IndexPath) {
      guard let id = rowID(at: path) else { return }
      onRowDisplayed?(id)
    }

    func willSelect(at path: IndexPath) -> IndexPath? {
      guard isEnabled, let id = rowID(at: path) else { return nil }
      guard selectionMode != .none || activationPolicy != .none else { return nil }
      return (canSelect?(id) ?? true) ? path : nil
    }

    func didSelect(at path: IndexPath) {
      guard !isUpdatingSelection, let id = rowID(at: path) else { return }
      if selectionMode == .none {
        tableView.deselectRow(at: path, animated: true)
      } else {
        let previous = selection
        switch selectionMode {
        case .none: break
        case .single: selection = [id]
        case .multiple: selection.insert(id)
        }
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
        buildUIMenu(from: actions)
      }
    }

    func trailingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration? {
      guard isEnabled, let id = rowID(at: path), let actions = trailingSwipeActions?(id) else {
        return nil
      }
      return buildSwipeConfiguration(from: actions)
    }

    func leadingSwipe(at path: IndexPath) -> UISwipeActionsConfiguration? {
      guard isEnabled, let id = rowID(at: path), let actions = leadingSwipeActions?(id) else {
        return nil
      }
      return buildSwipeConfiguration(from: actions)
    }

    func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      guard isEnabled, activationPolicy == .doubleClick else { return }
      let point = recognizer.location(in: tableView)
      guard let path = tableView.indexPathForRow(at: point), let id = rowID(at: path) else {
        return
      }
      onActivate?(id, NativeListActivation(trigger: .doubleClick, commandModifier: false))
    }

    func handleKeyDown(_ key: NativeListKey) -> Bool {
      guard isEnabled, let onKeyDown else { return false }
      return onKeyDown(key)
    }

    func handleKeyboardActivation(command: Bool) -> Bool {
      guard isEnabled else { return false }
      let target = sections.flatMap(\.rows).first { selection.contains($0) }
      guard let target else { return false }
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
          key.modifierFlags.isSubset(of: [.command])
        {
          if owner?.handleKeyboardActivation(command: key.modifierFlags.contains(.command)) == true
          {
            return
          }
        } else if key.keyCode == .keyboardSpacebar, owner?.activatesOnSpace == true,
          key.modifierFlags.isEmpty
        {
          if owner?.handleKeyboardActivation(command: false) == true { return }
        }
      }
      super.pressesBegan(presses, with: event)
    }

    private static func mapKey(_ key: UIKey) -> NativeListKey? {
      switch key.keyCode {
      case .keyboardUpArrow: return .up
      case .keyboardDownArrow: return .down
      case .keyboardLeftArrow: return .left
      case .keyboardRightArrow: return .right
      case .keyboardReturnOrEnter: return .activate
      case .keyboardEscape: return .escape
      default:
        let chars = key.characters
        guard !chars.isEmpty,
          let first = chars.unicodeScalars.first?.value,
          first >= 0x20 && first != 0x7F
        else { return nil }
        return .character(chars)
      }
    }
  }

  @MainActor
  private func buildUIMenu(from actions: [NativeListAction]) -> UIMenu {
    var groups: [[NativeListAction]] = [[]]
    for action in actions {
      if action.separatorBefore && !groups[groups.count - 1].isEmpty { groups.append([]) }
      groups[groups.count - 1].append(action)
    }
    func uiActions(_ list: [NativeListAction]) -> [UIAction] {
      list.map { action in
        var attributes: UIMenuElement.Attributes = []
        if !action.isEnabled { attributes.insert(.disabled) }
        if action.isDestructive { attributes.insert(.destructive) }
        return UIAction(
          title: action.title, image: action.symbol.flatMap(UIImage.init(systemName:)),
          attributes: attributes
        ) { _ in action.perform() }
      }
    }
    if groups.count <= 1 { return UIMenu(children: uiActions(actions)) }
    return UIMenu(
      children: groups.map { UIMenu(options: .displayInline, children: uiActions($0)) })
  }

  @MainActor
  private func buildSwipeConfiguration(from actions: [NativeListAction])
    -> UISwipeActionsConfiguration?
  {
    let items = actions.filter(\.isEnabled).map { action in
      let contextual = UIContextualAction(
        style: action.isDestructive ? .destructive : .normal, title: action.title
      ) { _, _, completion in
        action.perform()
        completion(true)
      }
      contextual.image = action.symbol.flatMap(UIImage.init(systemName:))
      return contextual
    }
    return items.isEmpty ? nil : UISwipeActionsConfiguration(actions: items)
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
    ) {
      owner?.willDisplay(at: indexPath)
    }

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
    ) -> UIContextMenuConfiguration? {
      owner?.contextMenu(at: indexPath)
    }

    func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      owner?.trailingSwipe(at: indexPath)
    }

    func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
      owner?.leadingSwipe(at: indexPath)
    }

    @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      owner?.handleDoubleTap(recognizer)
    }
  }
#endif
