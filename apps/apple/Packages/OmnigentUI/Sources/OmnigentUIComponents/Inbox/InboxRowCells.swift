import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

class InboxAutoSizedRow: NativeSlot {
  #if os(macOS)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    private var layoutWidth: CGFloat = 0

    override init(frame: CGRect) {
      super.init(frame: frame)
      measuredHeight.priority = .init(999)
      measuredHeight.isActive = true
    }

    func updateWidth(_ width: CGFloat) {
      guard width > 1 else { return }
      layoutWidth = width
      syncMacHeight()
    }

    func notifyHeightChanged() { syncMacHeight() }

    private func syncMacHeight() {
      let width = layoutWidth > 1 ? layoutWidth : bounds.width
      guard width > 1 else { return }
      let height = max(1, ceil(preferredSize(in: .init(width: width)).height))
      if measuredHeight.constant != height { measuredHeight.constant = height }
    }
  #else
    func updateWidth(_ width: CGFloat) {}
    func notifyHeightChanged() { onHeightChange?() }
  #endif
  var onHeightChange: (() -> Void)?
}

final class InboxSummaryButton: InteractiveRowButton {
  private let face = InboxSummaryFace(frame: .zero)
  private let tile = NativeView(frame: .zero)
  private let glyph = NativeIcon()
  private let initials = NativeLabel("", font: .systemFont(ofSize: 11, weight: .bold), lines: 1)
  private var contentHeight: CGFloat = 58
  private var rtl = false
  private var isRowSelected = false
  private var selectionColor: NativeColor = .clear
  private(set) var itemID: String?
  private var currentItem: InboxItem?
  private var currentActions = InboxActions()
  private var interactionEnabled = true
  var toggle: ((String) -> Void)?
  var perform: ((String, InboxItemAction) -> Bool)?

  #if os(macOS)
    override var acceptsFirstResponder: Bool { false }
    override var intrinsicContentSize: NSSize {
      NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }
    private func configurePlatformButton() { focusRingType = .none }
  #else
    private func configurePlatformButton() {}
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    tile.addSubview(glyph)
    tile.addSubview(initials)
    addSubview(tile)
    addSubview(face)
    initials.textColor = .white
    initials.align(.center)
    for child in [tile, glyph, initials, face] as [NativeView] {
      child.configureAccessibility(isElement: false)
    }
    tile.setInteractionEnabled(false)
    face.setInteractionEnabled(false)
    configurePlatformButton()
    onPress = { [weak self] in if let id = self?.itemID { self?.toggle?(id) } }
    attachContextMenu { [weak self] in self?.buildMenuItems() ?? [] }
  }

  func show(_ item: InboxItem, feed: InboxFeed, environment: NativeViewContext, width: CGFloat) {
    if itemID != item.id { cancelButtonTracking() }
    itemID = item.id
    currentItem = item
    currentActions = feed.actions
    interactionEnabled = environment.isEnabled
    isRowSelected = feed.selection == item.id
    rtl = environment.layoutDirection == .rightToLeft
    selectionColor = Theme.selection.resolve(in: environment)

    let summary = InboxSummary(item, now: feed.now ?? .now)
    face.update(summary, environment: environment)
    measure(width)

    let presentation = InboxKindTile(item: item)
    let author = item.comment?.author
    glyph.isHidden = author != nil
    initials.isHidden = author == nil
    if let author {
      initials.value = AuthorAvatar.initials(author)
      tile.setSurface(
        background: NativeColor(hex: AuthorAvatar.color(for: author)), cornerRadius: 16,
        continuous: false)
    } else {
      let tone = presentation.tone.resolve(in: environment)
      glyph.image = NativeImage.symbol(presentation.symbol, pointSize: 16, tint: tone)
      tile.setSurface(background: tone.withAlphaComponent(0.12), cornerRadius: Theme.Radius.small)
    }

    configureAccessibility(
      id: "inbox-toggle-\(item.id)",
      label: ([author].compactMap { $0 } + summary.lines).joined(separator: ", "),
      value: feed.expanded.contains(item.id)
        ? String(localized: "Expanded") : String(localized: "Collapsed"),
      role: .button, isElement: true, selected: isRowSelected)
    let id = item.id
    setCustomAccessibilityActions(
      InboxItemAction.options(for: item, actions: feed.actions).map { option in
        (
          option.title(for: item),
          { @MainActor [weak self] in
            guard let self, self.itemID == id else { return false }
            return self.perform?(id, option) == true
          }
        )
      })
    updateHighlight()
    requestLayout()
  }

  private func buildMenuItems() -> [NativeMenuItem] {
    guard let item = currentItem, let id = itemID else { return [] }
    return InboxItemAction.menuItems(
      for: item, actions: currentActions, enabled: interactionEnabled
    ) { [weak self] option in
      guard let self, self.itemID == id else { return }
      _ = self.perform?(id, option)
    }
  }

  func measure(_ width: CGFloat) {
    guard width > 0 else { return }
    let height = preferredSize(in: .init(width: width)).height
    if height != contentHeight {
      contentHeight = height
      invalidateIntrinsicContentSize()
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let inset = Theme.Spacing.medium
    let width = limit.width ?? 400
    let height = max(32, face.size(for: max(1, width - 32 - 3 * inset)).height) + 2 * inset
    return CGSize(width: width, height: ceil(max(Theme.Control.target, height)))
  }

  override func arrange(in rect: CGRect) {
    let inset = Theme.Spacing.medium
    tile.place(x: rtl ? rect.width - inset - 32 : inset, y: inset, width: 32, height: 32)
    glyph.place(in: tile.bounds.insetBy(dx: 6, dy: 6))
    let initHeight = initials.contentSizeThatFits(width: 32).height
    initials.place(x: 0, y: (32 - initHeight) / 2, width: 32, height: initHeight)
    face.place(
      x: rtl ? inset : 32 + 2 * inset, y: inset, width: max(1, rect.width - 32 - 3 * inset),
      height: max(32, rect.height - 2 * inset))
  }

  override func updateHighlight() {
    let fill: NativeColor? =
      isRowSelected
      ? selectionColor : (isHovered ? NativeColor.primaryLabel.withAlphaComponent(0.05) : nil)
    setSurface(background: fill, cornerRadius: Theme.Radius.small)
  }
}

final class InboxDetailCommands: NativeLayoutView {
  private let open = ContentAction("", in: .init()) {}
  private let read = ContentAction("", in: .init()) {}
  private let row = NativeStack(.horizontal, spacing: Theme.Spacing.small)
  private var current: InboxRow?
  private var wasEnabled = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    row.setViews([open, read])
    addSubview(row)
    open.invoke = { [weak self] in self?.perform(.open) }
    read.invoke = { [weak self] in self?.perform(.markRead) }
  }

  func show(_ next: InboxRow, enabled: Bool) {
    let previous = current
    current = next
    guard
      wasEnabled != enabled || previous?.item != next.item
        || (previous?.actions.open == nil) != (next.actions.open == nil)
        || (previous?.actions.markRead == nil) != (next.actions.markRead == nil)
    else { return }
    wasEnabled = enabled
    let options = InboxItemAction.options(for: next.item, actions: next.actions)
    for (option, button) in [(InboxItemAction.open, open), (.markRead, read)] {
      let visible = options.contains(option)
      button.isHidden = !visible
      guard visible else {
        button.identify(nil)
        continue
      }
      let title = option.title(for: next.item)
      button.setPresentation(title: title)
      #if os(macOS)
        button.contentTintColor = .secondaryLabel
      #endif
      button.isEnabled = option.isAvailable(for: next.item, enabled: enabled)
      let key = option == .open ? "open" : "mark-read"
      button.configureAccessibility(id: "inbox-\(key)-\(next.item.id)", label: title)
    }
    isHidden = open.isHidden && read.isHidden
    row.invalidateMeasurement()
    invalidateMeasurement()
  }

  private func perform(_ option: InboxItemAction) {
    guard let row = current,
      InboxItemAction.options(for: row.item, actions: row.actions).contains(option),
      option.isAvailable(for: row.item, enabled: true)
    else { return }
    option.perform(on: row.item, actions: row.actions)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    isHidden ? .zero : row.preferredSize(in: limit)
  }
}

final class InboxApprovalRowView: InboxAutoSizedRow {
  private let card = NativeStack(
    insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
  private let summary = DecisionApprovalSummaryView(frame: .zero)
  private let commands = InboxDetailCommands(frame: .zero)
  private let column = NativeStack(
    spacing: Theme.Spacing.small,
    insets: .init(
      top: 0, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
      trailing: Theme.Spacing.medium))
  private var row: InboxRow?

  static func inlineSummary(for item: InboxItem, environment: NativeViewContext) -> DecisionSummary?
  {
    guard let decision = item.decision, case .approval = decision.kind, !decision.isMirrored,
      !decision.needsBrowser, item.isUnresolved
    else { return nil }
    #if os(macOS)
      guard environment.dynamicTypeSize == .large, environment.layoutWidth != .compact else {
        return nil
      }
    #endif
    switch item.phase {
    case .pending, .failed:
      let summary = DecisionSummary(decision)
      return summary.answersInline ? summary : nil
    case .resolving, .answered: return nil
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    card.setViews([summary])
    #if os(macOS)
      card.configureAccessibility(role: .group, isElement: true)
      summary.configureAccessibility(role: .group, isElement: true)
    #endif
    column.setViews([card, commands])
    content = column
  }

  func show(
    _ next: InboxRow, content: DecisionSummary, environment: NativeViewContext, width: CGFloat,
    review: @escaping @MainActor () -> Void
  ) {
    let item = next.item
    guard let decision = item.decision else { return }
    row = next
    commands.show(next, enabled: environment.isEnabled)
    identify("inbox-detail-\(item.id)")
    card.configureAccessibility(
      id: "inbox-decision-\(decision.id)",
      label: "\(DecisionQuestionTitle.cardTitle(for: decision)). \(content.plain)")
    card.setSurface(
      background: ThemeColor.surface.resolve(in: environment),
      border: ThemeColor.border.resolve(in: environment),
      borderWidth: environment.colorSchemeContrast == .increased ? 1.5 : 0.5,
      cornerRadius: Theme.Radius.large)
    summary.identify("inbox-decision-row-\(decision.id)")

    var values = environment
    values.decisionIDPrefix = "inbox-"
    values.decisionShortcutCardID = next.isSelected && item.approvesDirectly ? decision.id : nil
    values.decisionShortcutIsLive = true
    let request = DecisionSummaryRow(
      card: decision, phase: item.phase,
      context: [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(
        separator: " \u{00B7} "),
      canRespond: item.canApprove && next.actions.respond != nil, showsActions: true,
      act: { [weak self] response in
        guard let row = self?.row, row.item.canApprove, let card = row.item.decision else { return }
        row.actions.respond?(card, response)
      }, open: review)
    summary.show(
      DecisionApprovalSummaryRow(row: request, summary: content, codeFont: MessageCodeFont()),
      environment: values)
    column.invalidateMeasurement()
    updateWidth(width)
    requestLayout()
  }
}

final class InboxReplyRowView: InboxAutoSizedRow {
  fileprivate let full = ContentAction(String(localized: "Show full reply"), in: .init()) {}
  fileprivate let input = InboxReplyTextInput(frame: .zero)
  fileprivate let send = NativeButton(String(localized: "Send"), role: .primary)
  private let glyph = NativeIcon(pointSize: 14)
  fileprivate let status = NativeLabel("", lines: 0)
  private let editor = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .end)
  private let notice = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
  private let commands = InboxDetailCommands(frame: .zero)
  private let column = NativeStack(
    spacing: Theme.Spacing.small,
    insets: .init(
      top: 0, leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
      trailing: Theme.Spacing.medium))
  private var row: InboxRow?
  fileprivate var environment = NativeViewContext()
  #if os(macOS)
    fileprivate var popover: NSPopover?
  #else
    fileprivate var fullSheet: NativeSheet?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    status.font = .preferredFont(forTextStyle: .callout)
    send.disableKeyEquivalent()
    configureReplyChrome()
    full.invoke = { [weak self] in self?.showFullReply() }
    send.onPress = { [weak self] in self?.submit() }
    input.onChange = { [weak self] text in
      self?.row?.editDraft(text)
      self?.updateSend()
      self?.notifyHeightChanged()
    }
    input.onSubmit = { [weak self] in self?.submit() }
    editor.append(input, share: 1)
    editor.append(send)
    notice.append(glyph)
    notice.append(status, share: 1)
    notice.isHidden = true
    full.isHidden = true
    column.setViews([full, editor, notice, commands])
    content = column
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { self.closePopover() }
      self.scheduleRequest()
    }
  }

  func show(
    _ next: InboxRow, environment: NativeViewContext, commandReturnSends: Bool, width: CGFloat
  ) {
    let previous = row
    row = next
    self.environment = environment
    input.commandReturnSends = commandReturnSends
    commands.show(next, enabled: environment.isEnabled)
    let item = next.item
    if previous?.item.id != item.id || previous?.fullReplyText != next.fullReplyText {
      closePopover()
    }
    input.setTextIfUnedited(next.reply)
    if previous?.item != item || previous?.showsReplyEditor != next.showsReplyEditor {
      identify("inbox-detail-\(item.id)")
      input.setPlaceholder(
        String(localized: "Reply to \(item.sessionTitle)"), id: "inbox-reply-\(item.id)")
      send.identify("inbox-send-\(item.id)")
      full.identify("inbox-full-reply-\(item.id)")
      full.isHidden = next.fullReplyText == nil
      send.isBusy = item.reply == .sending
      updateSendButtonTitle(sending: item.reply == .sending)
    }
    send.setAccentFill(Theme.accent.resolve(in: environment))
    full.isEnabled = environment.isEnabled
    if input.isEditing && !allowsEditing {
      Task { @MainActor [weak self] in
        guard let self, self.row?.item.id == item.id, !self.allowsEditing else { return }
        self.updateEditor()
      }
    } else {
      updateEditor()
    }
    updateSend()
    showStatus(next)
    scheduleRequest()
    column.invalidateMeasurement()
    updateWidth(width)
    requestLayout()
  }

  private var allowsEditing: Bool {
    environment.isEnabled && row?.showsReplyEditor == true && row?.item.reply != .sending
  }

  private func updateEditor() {
    input.setEditable(allowsEditing)
    let hidden = row?.showsReplyEditor != true
    if editor.isHidden != hidden {
      editor.isHidden = hidden
      notifyHeightChanged()
    }
  }

  private func showStatus(_ row: InboxRow) {
    guard let message = row.replyNotice else {
      if !notice.isHidden {
        notice.isHidden = true
        status.identify(nil)
        notifyHeightChanged()
      }
      return
    }
    let color: NativeColor =
      message.failed ? Theme.failure.resolve(in: environment) : .secondaryLabel
    status.value = message.text
    status.textColor = color
    status.identify(message.identifier)
    glyph.show(
      symbol: message.failed ? "exclamationmark.triangle" : "checkmark", pointSize: 14,
      tintColor: color)
    if notice.isHidden {
      notice.isHidden = false
      notifyHeightChanged()
    }
  }

  private func scheduleRequest() {
    guard let row, isAttachedToWindow else { return }
    let id = row.item.id
    guard row.requestedReply.wrappedValue == id || (row.item.reply == .sent && !row.reply.isEmpty)
    else { return }
    Task { @MainActor [weak self] in
      guard let self, let current = self.row, current.item.id == id, self.isAttachedToWindow
      else { return }
      if current.item.reply == .sent, !current.reply.isEmpty { current.reply = "" }
      if current.requestedReply.wrappedValue == id, self.allowsEditing, self.input.focus() {
        current.requestedReply.wrappedValue = nil
      }
    }
  }

  private func updateSend() {
    send.isEnabled = environment.isEnabled && row?.canSend(input.text) == true
  }

  private func submit() {
    if send.isEnabled { row?.submitDraft(input.text) }
  }

  private func showFullReply() {
    guard let row, let text = row.fullReplyText, isAttachedToWindow else { return }
    closePopover()
    presentFullReply(text, row: row)
  }
}

#if os(macOS)
  extension InboxReplyRowView {
    fileprivate func configureReplyChrome() { full.font = status.font }

    fileprivate func updateSendButtonTitle(sending: Bool) {
      send.title = sending ? "" : String(localized: "Send")
      send.configureAccessibility(label: String(localized: "Send"))
    }

    fileprivate func presentFullReply(_ text: String, row: InboxRow) {
      let controller = NSViewController()
      controller.view = FullInboxReply(text: text, itemID: row.item.id).makeView(in: environment)
      controller.view.frame.size = CGSize(width: 560, height: 480)
      let panel = NSPopover()
      panel.behavior = .transient
      panel.contentViewController = controller
      popover = panel
      panel.show(relativeTo: full.bounds, of: full, preferredEdge: .maxY)
    }

    fileprivate func closePopover() {
      popover?.close()
      popover = nil
    }
  }
#else
  extension InboxReplyRowView {
    fileprivate func configureReplyChrome() {}
    fileprivate func updateSendButtonTitle(sending: Bool) {
      send.setTitle(String(localized: "Send"))
    }

    fileprivate func presentFullReply(_ text: String, row: InboxRow) {
      var anchored = environment
      anchored.presentationAnchor = full
      fullSheet = anchored.presentSheet(
        row.item.sessionTitle, size: CGSize(width: 560, height: 480)
      ) { sheetContext in
        FullInboxReply(text: text, itemID: row.item.id).makeView(in: sheetContext)
      }
    }

    fileprivate func closePopover() {
      fullSheet?.dismiss()
      fullSheet = nil
    }

    var editingRange: NSRange? { input.editingRange }
    func restoreEditing(at range: NSRange) { input.restoreEditing(at: range) }
  }
#endif

private final class InboxReplyTextInput: NativeLayoutView {
  var commandReturnSends = false
  var onChange: ((String) -> Void)?
  var onSubmit: (() -> Void)?

  #if os(macOS)
    private let field = NSTextField()
    private let bridge = MacReplyBridge()

    override init(frame: CGRect) {
      super.init(frame: frame)
      let cell = ReplyFieldCell(textCell: "")
      cell.owner = self
      field.cell = cell
      field.isEditable = true
      field.isBezeled = true
      field.drawsBackground = true
      field.font = .preferredFont(forTextStyle: .body)
      field.bezelStyle = .roundedBezel
      field.cell?.wraps = true
      field.maximumNumberOfLines = 6
      field.lineBreakMode = .byWordWrapping
      bridge.owner = self
      field.delegate = bridge
      addSubview(field)
    }

    var text: String { field.currentEditor()?.string ?? field.stringValue }
    var isEditing: Bool { field.currentEditor() != nil }

    func setTextIfUnedited(_ value: String) {
      if field.currentEditor() == nil, field.stringValue != value {
        field.stringValue = value
        invalidateMeasurement()
      }
    }

    func setPlaceholder(_ text: String, id: String) {
      field.placeholderString = text
      field.configureAccessibility(id: id, label: text)
    }

    func setEditable(_ editable: Bool) {
      if field.isEnabled != editable { field.isEnabled = editable }
    }

    @discardableResult func focus() -> Bool {
      guard field.isEnabled, let targetWindow = unsafe self.window else { return false }
      return targetWindow.makeFirstResponder(field)
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = max(1, limit.width ?? 240)
      let lineHeight = (field.font ?? .preferredFont(forTextStyle: .body)).lineHeight
      let raw =
        field.cell?.cellSize(
          forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        ).height ?? 24
      return CGSize(width: width, height: ceil(min(lineHeight * 6 + 10, max(24, raw))))
    }

    private final class MacReplyBridge: NSObject, NSTextFieldDelegate {
      weak var owner: InboxReplyTextInput?

      func controlTextDidChange(_ notification: Notification) {
        guard let owner else { return }
        owner.invalidateMeasurement()
        owner.onChange?(owner.text)
      }

      func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector)
        -> Bool
      {
        guard let owner, selector == #selector(NSResponder.insertNewline(_:)),
          !textView.hasMarkedText()
        else { return false }
        if owner.commandReturnSends {
          textView.insertNewlineIgnoringFieldEditor(nil)
        } else {
          owner.onSubmit?()
        }
        return true
      }
    }

    private final class ReplyFieldCell: NSTextFieldCell {
      weak var owner: InboxReplyTextInput?
      private lazy var editor = ReplyEditor()

      override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.owner = owner
        return editor
      }
    }

    private final class ReplyEditor: NSTextView {
      weak var owner: InboxReplyTextInput?

      private func send(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76,
          event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
          let owner, unsafe window?.firstResponder === self, !hasMarkedText()
        else { return false }
        owner.onSubmit?()
        return true
      }

      override func keyDown(with event: NSEvent) {
        if !send(event) { super.keyDown(with: event) }
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        send(event) || super.performKeyEquivalent(with: event)
      }
    }
  #else
    private let textView = TouchReplyTextView(frame: .zero, textContainer: nil)
    private let hint = NativeLabel("", secondary: true, lines: 1)

    override init(frame: CGRect) {
      super.init(frame: frame)
      textView.font = .preferredFont(forTextStyle: .body)
      textView.adjustsFontForContentSizeCategory = true
      textView.backgroundColor = .secondarySystemBackground
      textView.layer.cornerRadius = Theme.Radius.small
      textView.textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
      textView.owner = self
      hint.font = textView.font
      hint.textColor = .placeholderText
      hint.configureAccessibility(isElement: false)
      addSubview(textView)
      textView.addSubview(hint)
    }

    var text: String { textView.text ?? "" }
    var isEditing: Bool { textView.isFirstResponder }
    var editingRange: NSRange? { textView.isFirstResponder ? textView.selectedRange : nil }

    func setTextIfUnedited(_ value: String) {
      if textView.markedTextRange == nil, textView.text != value {
        textView.text = value
        hint.isHidden = !value.isEmpty
        invalidateMeasurement()
      }
    }

    func setPlaceholder(_ text: String, id: String) {
      hint.value = text
      textView.configureAccessibility(id: id, label: text)
    }

    func setEditable(_ editable: Bool) {
      if textView.isEditable != editable { textView.isEditable = editable }
    }

    @discardableResult func focus() -> Bool {
      textView.isEditable && textView.becomeFirstResponder()
    }

    func restoreEditing(at range: NSRange) {
      guard textView.isEditable, isAttachedToWindow, !textView.isFirstResponder,
        textView.becomeFirstResponder()
      else { return }
      if NSMaxRange(range) <= text.utf16.count { textView.selectedRange = range }
    }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let width = max(1, limit.width ?? 240)
      let line = (textView.font ?? .preferredFont(forTextStyle: .body)).lineHeight
      let inset = textView.textContainerInset.top + textView.textContainerInset.bottom
      let content = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        .height
      return CGSize(width: width, height: ceil(min(line * 6 + inset, max(line + inset, content))))
    }

    override func arrange(in rect: CGRect) {
      textView.place(in: rect)
      let hintHeight = hint.contentSizeThatFits(width: max(1, rect.width - 20)).height
      hint.place(x: 10, y: 8, width: max(0, rect.width - 20), height: hintHeight)
    }

    fileprivate func textDidChange() {
      hint.isHidden = !text.isEmpty
      invalidateMeasurement()
      onChange?(text)
    }

    private final class TouchReplyTextView: UITextView, UITextViewDelegate {
      weak var owner: InboxReplyTextInput?

      override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        delegate = self
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { nil }

      func textViewDidChange(_ textView: UITextView) { owner?.textDidChange() }

      func textView(
        _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
      ) -> Bool {
        guard isEditable else { return false }
        if text == "\n", owner?.commandReturnSends != true, textView.markedTextRange == nil {
          owner?.onSubmit?()
          return false
        }
        return true
      }

      override var keyCommands: [UIKeyCommand] {
        let send = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendReply))
        send.discoverabilityTitle = String(localized: "Send reply")
        send.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [send]
      }

      @objc private func sendReply() {
        if isEditable, markedTextRange == nil { owner?.onSubmit?() }
      }
    }
  #endif
}
