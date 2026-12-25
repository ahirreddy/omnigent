public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A terminal's badge in the list. Mirrors the core's `TerminalStatus`.
public enum TerminalListStatus: Hashable, Sendable {
  case active
  case idle
  case exited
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
  /// Whether this is the session's harness TUI rather than a user shell.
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
    items: [TerminalListItem], shellChoices: [String], canEdit: Bool, errorMessage: String?
  ) {
    let changed = self.items != items
    self.items = items
    self.canEdit = canEdit
    self.shellChoices = shellChoices
    message.isHidden = errorMessage == nil
    message.value = errorMessage ?? ""
    empty.isHidden = !items.isEmpty
    table.isHidden = items.isEmpty
    create.isHidden = !canEdit || shellChoices.isEmpty
    create.update(shellChoices) { [weak self] name in
      if let self, self.canEdit, self.shellChoices.contains(name) { self.onCreate(name) }
    }
    if changed { withoutSelectionSync { table.reload() } }
    refreshSelection()
    requestLayout()
  }
  /// Synchronizes a selection from a nonobservable owner.
  public func refreshSelection() {
    withoutSelectionSync { table.select(items.firstIndex { $0.id == selection.value }) }
  }
  private func withoutSelectionSync(_ body: () -> Void) {
    syncingSelection = true
    body()
    syncingSelection = false
  }
  func select(_ index: Int) {
    if !syncingSelection, items.indices.contains(index) { selection.value = items[index].id }
  }
  func closable(_ index: Int) -> TerminalListItem? {
    canEdit && items.indices.contains(index) && !items[index].isAgentTerminal ? items[index] : nil
  }
  func confirmClose(_ item: TerminalListItem) {
    guard mayClose(item) else { return }
    NativeViewContext(view: self).choose(
      "Close \(item.title)?", message: "Its program is stopped and its output is lost.",
      choices: [
        NativeChoice("Close Terminal", role: .destructive) { [weak self] in
          if self?.mayClose(item) == true { self?.onClose(item.id) }
        },
        NativeChoice("Cancel", role: .cancel) {},
      ])
  }
  private func mayClose(_ item: TerminalListItem) -> Bool {
    canEdit && !item.isAgentTerminal && items.contains { $0.id == item.id && !$0.isAgentTerminal }
  }
  /// Arranges the create menu, status/empty messages, and terminal table.
  public override func arrange(in rect: CGRect) {
    let width = max(0, rect.width - 24)
    var top: CGFloat = 8
    let size = create.contentSizeThatFits()
    if !create.isHidden {
      let height = max(28, size.height)
      let left = isLayoutRightToLeft ? 12 : max(12, rect.width - size.width - 12)
      create.place(x: left, y: top, width: min(width, size.width), height: height)
      top += height + 8
    }
    if !message.isHidden {
      let height = min(max(24, (rect.height - top) / 3), message.height(for: width))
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
    button.items = { names.map { name in NativeMenuItem(title: name) { onCreate(name) } } }
    button.refreshMenu()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    button.contentSizeThatFits(width: limit.width, height: limit.height)
  }
  override func arrange(in rect: CGRect) { button.place(in: rect) }
}

private final class TerminalTable: NativeLayoutView {
  weak var owner: TerminalListView?
  private let list: NativeListView<Int, Int>
  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .inset, rowHeight: .fixed(48))
      list.selectionMode = .single(allowsEmpty: false)
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 52))
      list.selectionMode = .single(allowsEmpty: true)
      list.showsSeparators = true
    #endif
    super.init(frame: frame)
    list.reuseID = { _ in "terminal" }
    list.makeRow = { _ in TerminalListRow(frame: .zero) }
    list.configureRow = { [weak self] view, index, _ in
      if let owner = self?.owner, owner.items.indices.contains(index),
        let row = view as? TerminalListRow
      {
        row.show(owner.items[index])
      }
    }
    list.onSelectionChanged = { [weak self] in if let idx = $0.first { self?.owner?.select(idx) } }
    list.contextMenu = { [weak self] in
      self?.closeActions(for: $0, title: "Close Terminal", symbol: "xmark.circle") ?? []
    }
    list.trailingSwipeActions = { [weak self] in
      self?.closeActions(for: $0, title: "Close", symbol: "xmark") ?? []
    }
    addSubview(list)
  }
  private func closeActions(for index: Int, title: String, symbol: String) -> [NativeListAction] {
    guard let item = owner?.closable(index) else { return [] }
    return [
      NativeListAction(title: title, symbol: symbol, isDestructive: true) { [weak self] in
        self?.owner?.confirmClose(item)
      }
    ]
  }
  func reload() { list.apply(rows: Array(0..<(owner?.items.count ?? 0))) }
  func select(_ index: Int?) {
    let next: Set<Int> = index.map { [$0] } ?? []
    #if os(macOS)
      let changed = list.selection != next
    #endif
    list.setSelection(next)
    #if os(macOS)
      if changed, let index { list.reveal(index, position: .nearest) }
    #endif
  }
}

extension TerminalListStatus {
  fileprivate var style: (title: String, color: NativeColor) {
    switch self {
    case .active: ("Active", .systemGreen)
    case .idle: ("Idle", .systemBlue)
    case .exited: ("Exited", .secondaryLabel)
    case .unknown: ("Unknown", .systemOrange)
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
    onAppearanceChange { [weak self] in if let self { self.update(self.status) } }
    update(status)
  }
  /// Updates the text and tint without replacing the row.
  public func update(_ value: TerminalListStatus) {
    status = value
    let style = value.style
    name.value = style.title
    name.font = .systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
    configureAccessibility(label: "Status: \(style.title)")
    dot.setSurface(background: style.color, cornerRadius: 3.5, continuous: false)
    applyCapsule(radius: bounds.midY)
    invalidateMeasurement()
  }
  /// Returns the intrinsic capsule size for the badge label.
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = name.contentSizeThatFits()
    return CGSize(width: ceil(size.width) + 25, height: ceil(size.height) + 6)
  }
  /// Lays out the dot and status text inside the capsule.
  public override func arrange(in rect: CGRect) {
    applyCapsule(radius: rect.midY)
    let mirrored = isLayoutRightToLeft
    dot.place(x: mirrored ? rect.width - 14 : 7, y: rect.midY - 3.5, width: 7, height: 7)
    name.place(
      x: mirrored ? 7 : 18, y: 3, width: max(0, rect.width - 25), height: max(0, rect.height - 6))
  }
  private func applyCapsule(radius: CGFloat) {
    setSurface(
      background: status.style.color.withAlphaComponent(0.12), cornerRadius: radius,
      continuous: false)
  }
}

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
    #endif
    onAppearanceChange { [weak self] in self?.refreshFont() }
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
    let parts = [
      item.title, item.isAgentTerminal ? "Agent terminal" : nil, item.status.style.title,
    ]
    configureAccessibility(label: parts.compactMap(\.self).joined(separator: ", "))
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let total =
      ceil(name.intrinsicContentSize.height)
      + (detail.isHidden ? 0 : detail.intrinsicContentSize.height + 2)
    return CGSize(width: limit.width ?? NativeView.noIntrinsicMetric, height: max(44, total + 14))
  }
  override func arrange(in rect: CGRect) {
    let rtl = isLayoutRightToLeft
    let size = badge.contentSizeThatFits()
    let width = min(size.width, max(0, rect.width * 0.42))
    let textW = max(0, rect.width - 60 - width)
    let left = rtl ? 20 + width : 40
    let height = ceil(name.intrinsicContentSize.height)
    let detailH = detail.isHidden ? 0 : ceil(detail.intrinsicContentSize.height)
    let top = (rect.height - height - detailH) / 2
    symbol.place(x: rtl ? rect.width - 30 : 10, y: rect.midY - 10, width: 20, height: 20)
    name.place(x: left, y: top, width: textW, height: height)
    detail.place(x: left, y: name.frame.maxY, width: textW, height: detailH)
    badge.place(
      x: rtl ? 12 : rect.width - width - 12, y: rect.midY - size.height / 2, width: width,
      height: size.height)
  }
}
