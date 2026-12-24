public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A terminal's badge in the list. Mirrors the core's `TerminalStatus`.
public enum TerminalListStatus: Hashable, Sendable {
  /// Output in the last moment.
  case active
  /// Running and quiet.
  case idle
  /// The process exited.
  case exited
  /// The runner did not say.
  case unknown
}

/// One row of the terminal list. The store builds it from the core's `TerminalInventory` rows.
public struct TerminalListItem: Identifiable, Hashable, Sendable {
  /// The terminal resource id, for example `terminal_zsh_u-1a2b3c`.
  public let id: String
  /// The display label, for example `zsh · u-1a2b3c`.
  public let title: String
  /// The badge.
  public let status: TerminalListStatus
  /// Whether this is the session's harness TUI rather than a user shell. It cannot be closed
  /// from the list.
  public let isAgentTerminal: Bool

  /// Creates a terminal list row item.
  public init(id: String, title: String, status: TerminalListStatus, isAgentTerminal: Bool) {
    self.id = id
    self.title = title
    self.status = status
    self.isAgentTerminal = isAgentTerminal
  }
}

/// The session's terminals with create, close and attach actions.
public final class TerminalListView: NativeLayoutView {
  private let table = TerminalTable(frame: .zero)
  private let message = NativeLabel(font: .preferredFont(forTextStyle: .callout))
  private let empty = NativeLabel("No terminals yet.", secondary: true)
  private let create = NewTerminalMenu(shellChoices: [], onCreate: { _ in })
  private let selection: NativeValue<TerminalListItem.ID?>
  private let selectionObserver = NativeObservation()
  private let onCreate: (String) -> Void
  private let onClose: (TerminalListItem.ID) -> Void
  private var canEdit = false
  private var shellChoices: [String] = []
  private var errorMessage: String?
  private(set) var items: [TerminalListItem] = []
  private var syncingSelection = false

  /// Creates the session terminal list view.
  public init(
    items: [TerminalListItem], shellChoices: [String], canEdit: Bool, errorMessage: String?,
    selection: NativeValue<TerminalListItem.ID?>, onCreate: @escaping (String) -> Void,
    onClose: @escaping (TerminalListItem.ID) -> Void
  ) {
    self.selection = selection
    self.onCreate = onCreate
    self.onClose = onClose
    super.init(frame: .zero)
    table.owner = self
    for view in [table, empty, message, create] as [NativeView] { addSubview(view) }
    message.textColor = .systemOrange
    update(items: items, shellChoices: shellChoices, canEdit: canEdit, errorMessage: errorMessage)
    selectionObserver.bind {
      selection.value
    } update: { [weak self] _ in
      self?.refreshSelection()
    }
  }

  /// Refreshes the inventory and edit access without replacing the list or scrolling to the top.
  public func update(
    items: [TerminalListItem], shellChoices: [String], canEdit: Bool,
    errorMessage: String?
  ) {
    let changed = self.items != items
    self.items = items
    self.canEdit = canEdit
    self.shellChoices = shellChoices
    self.errorMessage = errorMessage
    message.isHidden = errorMessage == nil
    message.value = errorMessage ?? ""
    empty.isHidden = !items.isEmpty
    table.isHidden = items.isEmpty
    create.isHidden = !canEdit || shellChoices.isEmpty
    create.update(shellChoices) { [weak self] name in
      guard let self, self.canEdit, self.shellChoices.contains(name) else { return }
      onCreate(name)
    }
    if changed {
      syncingSelection = true
      table.reload()
      syncingSelection = false
    }
    refreshSelection()
    requestLayout()
  }

  /// Synchronizes a selection from a nonobservable owner.
  public func refreshSelection() {
    let index = items.firstIndex { $0.id == selection.value }
    syncingSelection = true
    table.select(index)
    syncingSelection = false
  }

  func select(_ index: Int) {
    guard !syncingSelection, items.indices.contains(index) else { return }
    selection.value = items[index].id
  }

  func closable(_ index: Int) -> TerminalListItem? {
    guard canEdit, items.indices.contains(index), !items[index].isAgentTerminal else { return nil }
    return items[index]
  }

  func confirmClose(_ item: TerminalListItem) {
    guard mayClose(item) else { return }
    NativeViewContext(view: self).choose(
      "Close \(item.title)?",
      message: "Its program is stopped and its output is lost.",
      choices: [
        NativeChoice("Close Terminal", role: .destructive) { [weak self] in self?.close(item) },
        NativeChoice("Cancel", role: .cancel) {},
      ])
  }

  private func mayClose(_ item: TerminalListItem) -> Bool {
    canEdit && !item.isAgentTerminal && items.contains { $0.id == item.id && !$0.isAgentTerminal }
  }

  private func close(_ item: TerminalListItem) {
    if mayClose(item) { onClose(item.id) }
  }

  public override func arrange(in rect: CGRect) {
    let width = max(0, rect.width - 24)
    var top: CGFloat = 8
    if !create.isHidden {
      let size = create.contentSizeThatFits()
      let height = max(28, size.height)
      let leading = isLayoutRightToLeft ? 12 : max(12, rect.width - size.width - 12)
      create.place(x: leading, y: top, width: min(width, size.width), height: height)
      top += height + 8
    }
    if !message.isHidden {
      let maximum = max(24, (rect.height - top) / 3)
      let height = min(maximum, message.height(for: width))
      message.place(x: 12, y: top, width: width, height: height)
      top += height + 8
    }
    if !empty.isHidden {
      empty.place(x: 12, y: top, width: width, height: empty.height(for: width))
    }
    table.place(x: 0, y: top, width: rect.width, height: max(0, rect.height - top))
  }
}

final class NewTerminalMenu: NativeLayoutView {
  private let button = NativeMenuButton()

  init(shellChoices: [String], onCreate: @escaping (String) -> Void) {
    super.init(frame: .zero)
    button.show("New Terminal", symbol: "plus")
    addSubview(button)
    update(shellChoices, onCreate: onCreate)
  }

  func update(_ names: [String], onCreate: @escaping (String) -> Void) {
    button.items = {
      names.map { name in NativeMenuItem(title: name) { onCreate(name) } }
    }
    #if os(macOS)
      if let menu = button.menu { button.menuNeedsUpdate(menu) }
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    button.contentSizeThatFits(width: limit.width, height: limit.height)
  }

  override func arrange(in rect: CGRect) {
    button.place(in: rect)
  }
}

// MARK: - Table, row and status badge

/// Native terminal inventory table backed by ``NativeListView``.
private final class TerminalTable: NativeLayoutView {
  weak var owner: TerminalListView?
  private let list: NativeListView<Int, Int>

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .inset, rowHeight: .fixed(48))
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 52))
    #endif
    super.init(frame: frame)

    list.reuseID = { _ in "terminal" }
    list.makeRow = { _ in TerminalListRow(frame: .zero) }
    list.configureRow = { [weak self] view, index, _ in
      guard let self, let owner = self.owner, owner.items.indices.contains(index),
        let row = view as? TerminalListRow
      else { return }
      row.show(owner.items[index])
    }
    #if os(macOS)
      list.selectionMode = .single(allowsEmpty: false)
    #else
      list.selectionMode = .single(allowsEmpty: true)
      list.showsSeparators = true
    #endif
    list.onSelectionChanged = { [weak self] selection in
      if let index = selection.first { self?.owner?.select(index) }
    }
    list.contextMenu = { [weak self] index in
      guard let item = self?.owner?.closable(index) else { return [] }
      return [
        NativeListAction(
          title: "Close Terminal", symbol: "xmark.circle", isDestructive: true
        ) { [weak self] in
          self?.owner?.confirmClose(item)
        }
      ]
    }
    list.trailingSwipeActions = { [weak self] index in
      guard let item = self?.owner?.closable(index) else { return [] }
      return [
        NativeListAction(title: "Close", symbol: "xmark", isDestructive: true) { [weak self] in
          self?.owner?.confirmClose(item)
        }
      ]
    }
    addSubview(list)
  }

  func reload() {
    let count = owner?.items.count ?? 0
    list.apply(rows: Array(0..<count))
  }

  func select(_ index: Int?) {
    let next: Set<Int> = index.map { [$0] } ?? []
    let changed = list.selection != next
    list.setSelection(next)
    #if os(macOS)
      if changed, let index { list.reveal(index, position: .nearest) }
    #endif
  }
}

extension TerminalListStatus {
  fileprivate var title: String {
    switch self {
    case .active: "Active"
    case .idle: "Idle"
    case .exited: "Exited"
    case .unknown: "Unknown"
    }
  }

  fileprivate var color: NativeColor {
    switch self {
    case .active: .systemGreen
    case .idle: .systemBlue
    case .exited: .secondaryLabel
    case .unknown: .systemOrange
    }
  }
}

/// A colored status capsule with a text equivalent.
public final class TerminalStatusBadge: NativeLayoutView {
  private let dot = NativeView(frame: .zero)
  private let name = NativeLabel(lines: 1)
  private var status: TerminalListStatus

  /// Creates the badge for this status.
  public init(status: TerminalListStatus) {
    self.status = status
    super.init(frame: .zero)
    addSubview(dot)
    addSubview(name)
    configureAccessibility(role: .staticText, isElement: true)
    name.configureAccessibility(isElement: false)
    #if os(iOS)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (badge: Self, _) in
        badge.update(badge.status)
      }
    #endif
    update(status)
  }

  /// Updates the text and tint without replacing the row.
  public func update(_ value: TerminalListStatus) {
    status = value
    name.value = value.title
    name.font = .systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
    configureAccessibility(label: "Status: \(value.title)")
    applyTint()
    invalidateMeasurement()
  }

  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = name.contentSizeThatFits()
    return CGSize(width: ceil(size.width) + 25, height: ceil(size.height) + 6)
  }

  public override func arrange(in rect: CGRect) {
    setSurface(
      background: status.color.withAlphaComponent(0.12), cornerRadius: rect.midY, continuous: false)
    let mirrored = isLayoutRightToLeft
    dot.place(x: mirrored ? rect.width - 14 : 7, y: rect.midY - 3.5, width: 7, height: 7)
    name.place(
      x: mirrored ? 7 : 18, y: 3, width: max(0, rect.width - 25), height: max(0, rect.height - 6))
  }

  private func applyTint() {
    dot.setSurface(background: status.color, cornerRadius: 3.5, continuous: false)
    setSurface(
      background: status.color.withAlphaComponent(0.12), cornerRadius: bounds.midY,
      continuous: false)
  }

  #if os(macOS)
    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyTint()
    }
  #endif
}

/// Shared row content for reusable AppKit and UIKit cells.
private final class TerminalListRow: NativeLayoutView {
  private let name = NativeLabel(lines: 1)
  private let detail = NativeLabel(
    "Agent terminal", font: .preferredFont(forTextStyle: .caption1), secondary: true)
  private let symbol = NativeIcon()
  private let badge = TerminalStatusBadge(status: .unknown)

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      configureAccessibility(role: .staticText, isElement: true)
    #else
      configureAccessibility(role: .button, isElement: true)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (row: Self, _) in
        row.refreshFont()
      }
    #endif
    refreshFont()
    for child in [name, detail, symbol, badge] as [NativeView] { addSubview(child) }
  }

  private func refreshFont() {
    name.font = .monospaced(size: NativeFont.preferredFont(forTextStyle: .body).pointSize)
    invalidateMeasurement()
  }

  func show(_ item: TerminalListItem) {
    name.value = item.title
    detail.isHidden = !item.isAgentTerminal
    badge.update(item.status)
    symbol.show(symbol: item.isAgentTerminal ? "sparkles.rectangle.stack" : "terminal")
    let label = [item.title, item.isAgentTerminal ? "Agent terminal" : nil, item.status.title]
      .compactMap { $0 }.joined(separator: ", ")
    configureAccessibility(label: label)
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let height =
      ceil(name.intrinsicContentSize.height)
      + (detail.isHidden ? 0 : detail.intrinsicContentSize.height + 2)
    return CGSize(width: limit.width ?? NativeView.noIntrinsicMetric, height: max(44, height + 14))
  }

  override func arrange(in rect: CGRect) {
    let mirrored = isLayoutRightToLeft
    let size = badge.contentSizeThatFits()
    let width = min(size.width, max(0, rect.width * 0.42))
    let textWidth = max(0, rect.width - 60 - width)
    let left = mirrored ? 20 + width : 40
    let height = ceil(name.intrinsicContentSize.height)
    let detailHeight = detail.isHidden ? 0 : ceil(detail.intrinsicContentSize.height)
    let top = (rect.height - height - detailHeight) / 2
    symbol.place(x: mirrored ? rect.width - 30 : 10, y: rect.midY - 10, width: 20, height: 20)
    name.place(x: left, y: top, width: textWidth, height: height)
    detail.place(x: left, y: name.frame.maxY, width: textWidth, height: detailHeight)
    badge.place(
      x: mirrored ? 12 : rect.width - width - 12, y: rect.midY - size.height / 2, width: width,
      height: size.height)
  }
}
