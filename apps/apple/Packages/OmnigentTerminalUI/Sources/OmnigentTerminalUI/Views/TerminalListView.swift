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
