public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  typealias TerminalText = NSTextField
  private typealias SymbolView = NSImageView
#else
  public import UIKit
  typealias TerminalText = UILabel
  private typealias SymbolView = UIImageView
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

  /// A row.
  public init(id: String, title: String, status: TerminalListStatus, isAgentTerminal: Bool) {
    self.id = id
    self.title = title
    self.status = status
    self.isAgentTerminal = isAgentTerminal
  }
}

/// The session's terminals with create, close and attach actions.
public final class TerminalListView: NativeView {
  private let table = TerminalTable(frame: .zero)
  private let message = TerminalText.terminalLabel()
  private let empty = TerminalText.terminalLabel()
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

  /// A list.
  ///
  /// - Parameters:
  ///   - items: The rows, in creation order.
  ///   - shellChoices: Terminal names the agent declares (for example `zsh`, `bash`). Empty
  ///     hides the New Terminal menu.
  ///   - canEdit: Whether the caller may create and close terminals (edit access).
  ///   - errorMessage: The last create, close or load error, shown above the list.
  ///   - selection: The attached terminal.
  ///   - onCreate: Launch a terminal with this name.
  ///   - onClose: Close (kill) this terminal, after the user confirmed.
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
    empty.setTerminalText("No terminals yet.")
    message.font = .preferredFont(forTextStyle: .callout)
    #if os(macOS)
      empty.textColor = .secondaryLabelColor
    #else
      empty.textColor = .secondaryLabel
    #endif
    update(items: items, shellChoices: shellChoices, canEdit: canEdit, errorMessage: errorMessage)
    selectionObserver.bind {
      selection.value
    } update: { [weak self] _ in
      self?.refreshSelection()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
    message.setTerminalText(errorMessage ?? "")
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
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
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
    let title = "Close \(item.title)?"
    let detail = "Its program is stopped and its output is lost."
    #if os(macOS)
      guard let window = unsafe window else { return }
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = detail
      alert.addButton(withTitle: "Close Terminal").hasDestructiveAction = true
      alert.addButton(withTitle: "Cancel")
      alert.beginSheetModal(for: window) { [weak self] answer in
        guard answer == .alertFirstButtonReturn else { return }
        self?.close(item)
      }
    #else
      guard let controller = containingController, controller.presentedViewController == nil else {
        return
      }
      let alert = UIAlertController(title: title, message: detail, preferredStyle: .actionSheet)
      alert.addAction(
        UIAlertAction(title: "Close Terminal", style: .destructive) { [weak self] _ in
          self?.close(item)
        })
      alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
      alert.popoverPresentationController?.sourceView = table
      alert.popoverPresentationController?.sourceRect = table.frameForItem(item)
      controller.present(alert, animated: true)
    #endif
  }

  private func mayClose(_ item: TerminalListItem) -> Bool {
    canEdit && !item.isAgentTerminal && items.contains { $0.id == item.id && !$0.isAgentTerminal }
  }

  private func close(_ item: TerminalListItem) {
    if mayClose(item) { onClose(item.id) }
  }

  #if os(macOS)
    public override var isFlipped: Bool { true }
    public override func layout() {
      super.layout()
      arrange()
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      arrange()
    }
  #endif

  private func arrange() {
    let width = max(0, bounds.width - 24)
    var top: CGFloat = 8
    if !create.isHidden {
      let size = create.intrinsicContentSize
      let height = max(28, size.height)
      let leading =
        NativeViewContext(view: self).isRightToLeft ? 12 : max(12, bounds.width - size.width - 12)
      create.frame = CGRect(x: leading, y: top, width: min(width, size.width), height: height)
      top += height + 8
    }
    if !message.isHidden {
      let maximum = max(24, (bounds.height - top) / 3)
      let height = min(maximum, message.height(for: width))
      message.frame = CGRect(x: 12, y: top, width: width, height: height)
      top += height + 8
    }
    if !empty.isHidden {
      empty.frame = CGRect(x: 12, y: top, width: width, height: empty.height(for: width))
    }
    table.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
  }
}

#if os(macOS)
  final class NewTerminalMenu: NSPopUpButton {
    private var create: ((String) -> Void)?

    init(shellChoices: [String], onCreate: @escaping (String) -> Void) {
      super.init(frame: .zero, pullsDown: true)
      setAccessibilityLabel("New Terminal")
      update(shellChoices, onCreate: onCreate)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(_ names: [String], onCreate: @escaping (String) -> Void) {
      create = onCreate
      let menu = NSMenu()
      let title = menu.addItem(withTitle: "New Terminal", action: nil, keyEquivalent: "")
      title.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
      for name in names {
        let item = menu.addItem(withTitle: name, action: #selector(choose(_:)), keyEquivalent: "")
        item.target = self
      }
      self.menu = menu
    }

    @objc private func choose(_ item: NSMenuItem) { create?(item.title) }
  }
#else
  final class NewTerminalMenu: UIButton {
    init(shellChoices: [String], onCreate: @escaping (String) -> Void) {
      super.init(frame: .zero)
      var style = UIButton.Configuration.bordered()
      style.title = "New Terminal"
      style.image = UIImage(systemName: "plus")
      style.imagePadding = 6
      configuration = style
      showsMenuAsPrimaryAction = true
      update(shellChoices, onCreate: onCreate)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(_ names: [String], onCreate: @escaping (String) -> Void) {
      menu = UIMenu(
        children: names.map { name in
          UIAction(title: name) { _ in onCreate(name) }
        })
    }
  }
#endif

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

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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

  #if os(iOS)
    func frameForItem(_ item: TerminalListItem) -> CGRect {
      guard let index = owner?.items.firstIndex(where: { $0.id == item.id }),
        let rect = list.rowRect(for: index)
      else { return bounds }
      return convert(rect, from: list.tableView)
    }
  #endif
}

extension TerminalText {
  static func terminalLabel(_ text: String = "") -> TerminalText {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: text)
    #else
      let label = UILabel()
      label.text = text
      label.numberOfLines = 0
      label.adjustsFontForContentSizeCategory = true
    #endif
    label.font = .preferredFont(forTextStyle: .body)
    return label
  }

  func setTerminalText(_ value: String) {
    #if os(macOS)
      if stringValue != value { stringValue = value }
    #else
      if text != value { text = value }
    #endif
  }

  func height(for width: CGFloat) -> CGFloat {
    let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    #if os(macOS)
      return ceil(cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
    #else
      return ceil(sizeThatFits(size).height)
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
    case .exited:
      #if os(macOS)
        .secondaryLabelColor
      #else
        .secondaryLabel
      #endif
    case .unknown: .systemOrange
    }
  }
}

/// A colored status capsule with a text equivalent.
public final class TerminalStatusBadge: NativeView {
  private let dot = NativeView(frame: .zero)
  private let name = TerminalText.terminalLabel()
  private var status: TerminalListStatus

  /// Creates the badge for this status.
  public init(status: TerminalListStatus) {
    self.status = status
    super.init(frame: .zero)
    addSubview(dot)
    addSubview(name)
    #if os(macOS)
      wantsLayer = true
      dot.wantsLayer = true
      dot.layer?.cornerRadius = 3.5
      setAccessibilityRole(.staticText)
      setAccessibilityElement(true)
      name.setAccessibilityElement(false)
    #else
      dot.layer.cornerRadius = 3.5
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (badge: Self, _) in
        badge.update(badge.status)
      }
    #endif
    update(status)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Updates the text and tint without replacing the row.
  public func update(_ value: TerminalListStatus) {
    status = value
    name.setTerminalText(value.title)
    name.font = .systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize,
      weight: .medium)
    let label = "Status: \(value.title)"
    #if os(macOS)
      setAccessibilityLabel(label)
      applyTint()
      needsLayout = true
    #else
      accessibilityLabel = label
      dot.backgroundColor = value.color
      backgroundColor = value.color.withAlphaComponent(0.12)
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  public override var intrinsicContentSize: CGSize {
    let size = name.intrinsicContentSize
    return CGSize(width: ceil(size.width) + 25, height: ceil(size.height) + 6)
  }

  #if os(macOS)
    private func applyTint() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        dot.layer?.backgroundColor = status.color.cgColor
        layer?.backgroundColor = status.color.withAlphaComponent(0.12).cgColor
      }
    }

    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyTint()
    }

    public override func layout() {
      super.layout()
      layer?.cornerRadius = bounds.midY
      arrange(userInterfaceLayoutDirection == .rightToLeft)
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      layer.cornerRadius = bounds.midY
      arrange(effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  #endif

  private func arrange(_ mirrored: Bool) {
    dot.frame = CGRect(
      x: mirrored ? bounds.width - 14 : 7, y: bounds.midY - 3.5, width: 7, height: 7)
    name.frame = CGRect(
      x: mirrored ? 7 : 18, y: 3, width: max(0, bounds.width - 25),
      height: max(0, bounds.height - 6))
  }
}

/// Shared row content for reusable AppKit and UIKit cells.
private final class TerminalListRow: NativeView {
  private let name = TerminalText.terminalLabel()
  private let detail = TerminalText.terminalLabel("Agent terminal")
  private let symbol = SymbolView()
  private let badge = TerminalStatusBadge(status: .unknown)

  override init(frame: CGRect) {
    super.init(frame: frame)
    detail.font = .preferredFont(forTextStyle: .caption1)
    name.lineBreakMode = .byTruncatingTail
    #if os(macOS)
      name.maximumNumberOfLines = 1
      detail.textColor = .secondaryLabelColor
      symbol.contentTintColor = .secondaryLabelColor
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    #else
      name.numberOfLines = 1
      detail.textColor = .secondaryLabel
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      isAccessibilityElement = true
      accessibilityTraits = .button
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (row: Self, _) in
        row.refreshFont()
      }
    #endif
    refreshFont()
    for child in [name, detail, symbol, badge] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshFont() {
    name.font = .monospacedSystemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .body).pointSize,
      weight: .regular)
    invalidateIntrinsicContentSize()
  }

  func show(_ item: TerminalListItem) {
    name.setTerminalText(item.title)
    detail.isHidden = !item.isAgentTerminal
    badge.update(item.status)
    let icon = item.isAgentTerminal ? "sparkles.rectangle.stack" : "terminal"
    let label = [item.title, item.isAgentTerminal ? "Agent terminal" : nil, item.status.title]
      .compactMap { $0 }.joined(separator: ", ")
    #if os(macOS)
      symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      setAccessibilityLabel(label)
      needsLayout = true
    #else
      symbol.image = UIImage(systemName: icon)
      accessibilityLabel = label
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: CGSize {
    let height =
      ceil(name.intrinsicContentSize.height)
      + (detail.isHidden ? 0 : detail.intrinsicContentSize.height + 2)
    return CGSize(width: NativeView.noIntrinsicMetric, height: max(44, height + 14))
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange(userInterfaceLayoutDirection == .rightToLeft)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  #endif

  private func arrange(_ mirrored: Bool) {
    let size = badge.intrinsicContentSize
    let width = min(size.width, max(0, bounds.width * 0.42))
    let textWidth = max(0, bounds.width - 60 - width)
    let left = mirrored ? 20 + width : 40
    let height = ceil(name.intrinsicContentSize.height)
    let detailHeight = detail.isHidden ? 0 : ceil(detail.intrinsicContentSize.height)
    let top = (bounds.height - height - detailHeight) / 2
    symbol.frame = CGRect(
      x: mirrored ? bounds.width - 30 : 10, y: bounds.midY - 10, width: 20, height: 20)
    name.frame = CGRect(x: left, y: top, width: textWidth, height: height)
    detail.frame = CGRect(x: left, y: name.frame.maxY, width: textWidth, height: detailHeight)
    badge.frame = CGRect(
      x: mirrored ? 12 : bounds.width - width - 12, y: bounds.midY - size.height / 2,
      width: width, height: size.height)
  }
}
