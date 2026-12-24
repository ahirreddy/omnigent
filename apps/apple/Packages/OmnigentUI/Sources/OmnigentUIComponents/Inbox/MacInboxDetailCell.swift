#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  class MacInboxDetailCell: NSTableCellView {
    private let open = MacPressButton()
    private let read = MacPressButton()
    private lazy var commands = NSStackView(views: [open, read])
    private lazy var commandHeight = commands.heightAnchor.constraint(lessThanOrEqualToConstant: 0)
    private(set) var row: InboxRow?
    private var wasEnabled = false

    func installContent(_ views: [NSView], stretching fullWidthView: NSView) {
      for button in [open, read] {
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.target = self
        button.action = #selector(performCommand(_:))
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
      }
      let stack = NSStackView(views: views + [commands])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = Theme.Spacing.small
      stack.setHuggingPriority(.defaultHigh, for: .vertical)
      stack.detachesHiddenViews = false
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.medium),
        fullWidthView.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])
    }

    func showDetail(_ next: InboxRow, enabled: Bool) {
      let previous = row
      row = next
      if wasEnabled != enabled || previous?.item != next.item
        || (previous?.actions.open == nil) != (next.actions.open == nil)
        || (previous?.actions.markRead == nil) != (next.actions.markRead == nil)
      {
        showCommands(next, enabled: enabled)
      }
      wasEnabled = enabled
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      row = nil
      menu = nil
    }

    private func showCommands(_ row: InboxRow, enabled: Bool) {
      let options = InboxItemAction.options(for: row.item, actions: row.actions)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (option, button) in [(InboxItemAction.open, open), (.markRead, read)] {
        button.isHidden = !options.contains(option)
        guard !button.isHidden else {
          button.setAccessibilityIdentifier(nil)
          continue
        }
        button.title = option.title(for: row.item)
        button.setAccessibilityLabel(button.title)
        button.isEnabled = enabled && (option != .open || row.item.reply != .sending)
        let key = option == .open ? "open" : "mark-read"
        button.setAccessibilityIdentifier("inbox-\(key)-\(row.item.id)")
        let entry = NSMenuItem(
          title: button.title, action: #selector(menuPressed(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = option
        entry.isEnabled = button.isEnabled
        menu.addItem(entry)
      }
      // A flexible action strip otherwise keeps the row tall when its content shrinks.
      commandHeight.constant = max(
        open.intrinsicContentSize.height, read.intrinsicContentSize.height)
      commandHeight.isActive = !menu.items.isEmpty
      commands.isHidden = menu.items.isEmpty
      self.menu = commands.isHidden ? nil : menu
    }

    @objc private func menuPressed(_ sender: NSMenuItem) {
      guard menu?.items.contains(sender) == true,
        let option = sender.representedObject as? InboxItemAction
      else { return }
      performCommand(option == .open ? open : read)
    }

    @objc private func performCommand(_ sender: NSButton) {
      guard let row, !sender.isHidden, sender.isEnabled else { return }
      let option: InboxItemAction = sender === open ? .open : .markRead
      option.perform(on: row.item, actions: row.actions)
    }
  }

  final class MacInboxApprovalCell: MacInboxDetailCell {
    private let card = NSView()
    private let summary = MacApprovalSummaryView()
    private lazy var height = summary.heightAnchor.constraint(equalToConstant: 0)

    static func inlineSummary(for item: InboxItem, environment: NativeViewContext)
      -> DecisionSummary?
    {
      guard let decision = item.decision, case .approval = decision.kind,
        !decision.isMirrored, !decision.needsBrowser, item.isUnresolved,
        environment.dynamicTypeSize == .large, environment.layoutWidth != .compact
      else { return nil }
      switch item.phase {
      case .pending, .failed:
        let summary = DecisionSummary(decision)
        return summary.answersInline ? summary : nil
      case .resolving, .answered: return nil
      }
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      installContent([card], stretching: card)
      card.wantsLayer = true
      card.layer?.cornerRadius = Theme.Radius.large
      card.layer?.cornerCurve = .continuous
      for group in [card, summary] {
        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
      }
      summary.translatesAutoresizingMaskIntoConstraints = false
      card.addSubview(summary)
      NSLayoutConstraint.activate([
        summary.topAnchor.constraint(equalTo: card.topAnchor, constant: Theme.Spacing.small),
        summary.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -Theme.Spacing.small),
        summary.leadingAnchor.constraint(
          equalTo: card.leadingAnchor, constant: Theme.Spacing.medium),
        summary.trailingAnchor.constraint(
          equalTo: card.trailingAnchor, constant: -Theme.Spacing.medium),
        height,
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: InboxRow, content: DecisionSummary, environment: NativeViewContext, width: CGFloat,
      review: @escaping @MainActor () -> Void
    ) {
      let item = next.item
      guard let decision = item.decision else { return }
      showDetail(next, enabled: environment.isEnabled)
      userInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      setAccessibilityIdentifier("inbox-detail-\(item.id)")
      card.setAccessibilityIdentifier("inbox-decision-\(decision.id)")
      card.setAccessibilityLabel(
        "\(DecisionQuestionTitle.cardTitle(for: decision)). \(content.plain)")
      card.layer?.backgroundColor = ThemeColor.surface.resolve(in: environment).cgColor
      card.layer?.borderColor = ThemeColor.border.resolve(in: environment).cgColor
      card.layer?.borderWidth = environment.colorSchemeContrast == .increased ? 1.5 : 0.5
      summary.setAccessibilityIdentifier("inbox-decision-row-\(decision.id)")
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
          guard let row = self?.row, row.item.canApprove, let card = row.item.decision else {
            return
          }
          row.actions.respond?(card, response)
        }, open: review)
      summary.show(
        MacApprovalSummaryRow(row: request, summary: content, codeFont: MessageCodeFont()),
        environment: values)
      measure(width)
    }

    func measure(_ width: CGFloat) {
      let size = summary.size(for: max(0, width - 4 * Theme.Spacing.medium))
      if height.constant != size.height { height.constant = size.height }
    }
  }

  /// A file comment or a request that has not received its decision details yet.
  final class MacInboxTextCell: MacInboxDetailCell {
    private final class Content: NSView {
      override var isFlipped: Bool { true }
    }

    private struct TextStyle: Equatable {
      let label: NSFont
      let callout: NSFont
      let code: NSFont
      let locale: Locale
      let alignment: NSTextAlignment

      init(_ environment: NativeViewContext) {
        let context = environment
        label = Theme.Typography.label
        callout = context.font(.callout)
        code = Theme.Typography.code
        locale = environment.locale
        alignment = environment.layoutDirection == .rightToLeft ? .right : .left
      }
    }

    private let content = Content()
    private let heading = NSTextField(wrappingLabelWithString: "")
    private let anchor = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private lazy var height = content.heightAnchor.constraint(equalToConstant: 1)
    private var style: TextStyle?
    private var measuredWidth: CGFloat?

    override init(frame: NSRect) {
      super.init(frame: frame)
      installContent([content], stretching: content)
      content.setAccessibilityElement(true)
      content.setAccessibilityRole(.group)
      for field in [heading, anchor, message] {
        field.isSelectable = false
        content.addSubview(field)
      }
      anchor.textColor = .secondaryLabelColor
      anchor.maximumNumberOfLines = 1
      anchor.lineBreakMode = .byTruncatingTail
      height.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: InboxRow, environment: NativeViewContext, width: CGFloat) {
      let previous = row?.item
      let item = next.item
      showDetail(next, enabled: environment.isEnabled)
      let appearance = TextStyle(environment)
      if previous?.id != item.id || previous?.comment != item.comment
        || previous?.isUnresolved != item.isUnresolved || style != appearance
      {
        if previous?.id != item.id || previous?.comment?.body != item.comment?.body {
          message.abortEditing()
        }
        style = appearance
        measuredWidth = nil
        setAccessibilityIdentifier("inbox-detail-\(item.id)")
        userInterfaceLayoutDirection =
          environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        display(item, style: appearance)
      }
      measure(width)
    }

    private func display(_ item: InboxItem, style: TextStyle) {
      let comment = item.isUnresolved ? nil : item.comment
      content.setAccessibilityIdentifier(comment == nil ? nil : "inbox-comment-\(item.id)")
      heading.isHidden = comment == nil
      anchor.isHidden = comment?.anchor == nil
      for field in [heading, anchor, message] { field.alignment = style.alignment }
      if let comment {
        heading.attributedStringValue = title(comment, style: style)
        anchor.font = style.code
        anchor.stringValue = comment.anchor?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        message.font = style.label
        message.textColor = .labelColor
        message.isSelectable = true
        if message.stringValue != comment.body { message.stringValue = comment.body }
      } else {
        message.isSelectable = false
        message.font = style.callout
        message.textColor = .secondaryLabelColor
        message.stringValue = String(
          localized: "Open the session to review this request. Details are not available yet.",
          locale: style.locale)
      }
    }

    private func title(_ comment: InboxComment, style: TextStyle) -> NSAttributedString {
      var options = AttributedString.LocalizationOptions()
      options.applyReplacementIndexAttribute = true
      let text = AttributedString(
        localized: "\(comment.author) commented on \(comment.path)",
        options: options, locale: style.locale)
      let result = NSMutableAttributedString()
      for run in text.runs {
        let color = run.replacementIndex == 1 ? NSColor.labelColor : .secondaryLabelColor
        let font = run.replacementIndex == 2 ? style.code : style.callout
        result.append(
          NSAttributedString(
            string: String(text[run.range].characters),
            attributes: [.font: font, .foregroundColor: color]))
      }
      return result
    }

    func measure(_ width: CGFloat) {
      guard width > 1, width != measuredWidth else { return }
      measuredWidth = width
      let inner = max(1, width - 2 * Theme.Spacing.medium)
      let area = NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude)
      var top: CGFloat = 0
      for field in [heading, anchor, message] where !field.isHidden {
        if top > 0 { top += Theme.Spacing.extraSmall }
        let size = field.cell?.cellSize(forBounds: area) ?? field.intrinsicContentSize
        field.frame = NSRect(x: 0, y: top, width: inner, height: ceil(size.height))
        top += field.frame.height
      }
      if height.constant != top { height.constant = top }
    }
  }

  final class MacInboxReplyCell: MacInboxDetailCell, NSTextFieldDelegate {
    private let full = MacPressButton()
    private let input = NSTextField()
    private let send = MacPressButton()
    private let spinner = NSProgressIndicator()
    private let glyph = NSImageView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private lazy var editor = NSStackView(views: [input, send])
    private lazy var notice = NSStackView(views: [glyph, status])
    private var environment = NativeViewContext()
    private var commandReturnSends = false
    private var popover: NSPopover?

    override init(frame: NSRect) {
      super.init(frame: frame)
      configureEditor()
      status.font = .preferredFont(forTextStyle: .callout)
      glyph.setAccessibilityElement(false)
      full.title = String(localized: "Show full reply")
      full.font = status.font
      full.target = self
      full.action = #selector(showFullReply)
      full.isBordered = false
      installContent([full, editor, notice], stretching: editor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configureEditor() {
      editor.alignment = .bottom
      editor.spacing = Theme.Spacing.small
      let fieldCell = ReplyFieldCell(textCell: "")
      fieldCell.owner = self
      input.cell = fieldCell
      input.isEditable = true
      input.isBezeled = true
      input.drawsBackground = true
      input.font = .preferredFont(forTextStyle: .body)
      input.bezelStyle = .roundedBezel
      input.cell?.wraps = true
      input.maximumNumberOfLines = 6
      input.lineBreakMode = .byWordWrapping
      input.setContentHuggingPriority(.defaultLow, for: .horizontal)
      input.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      input.delegate = self
      send.title = String(localized: "Send")
      send.setAccessibilityLabel(send.title)
      send.target = self
      send.action = #selector(submit)
      send.bezelStyle = .rounded
      send.setContentCompressionResistancePriority(.required, for: .horizontal)
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      spinner.setAccessibilityElement(false)
      spinner.translatesAutoresizingMaskIntoConstraints = false
      send.addSubview(spinner)
      NSLayoutConstraint.activate([
        send.widthAnchor.constraint(greaterThanOrEqualToConstant: send.intrinsicContentSize.width),
        spinner.centerXAnchor.constraint(equalTo: send.centerXAnchor),
        spinner.centerYAnchor.constraint(equalTo: send.centerYAnchor),
      ])
    }

    func show(_ next: InboxRow, environment: NativeViewContext, commandReturnSends: Bool) {
      let previous = row
      showDetail(next, enabled: environment.isEnabled)
      self.environment = environment
      self.commandReturnSends = commandReturnSends
      let item = next.item
      if previous?.item.id != item.id || previous?.fullReplyText != next.fullReplyText {
        closePopover()
      }
      if input.currentEditor() == nil, input.stringValue != next.reply {
        input.stringValue = next.reply
      }
      if previous?.item != item || previous?.showsReplyEditor != next.showsReplyEditor {
        setAccessibilityIdentifier("inbox-detail-\(item.id)")
        input.placeholderString = String(localized: "Reply to \(item.sessionTitle)")
        input.setAccessibilityLabel(input.placeholderString)
        input.setAccessibilityIdentifier("inbox-reply-\(item.id)")
        send.setAccessibilityIdentifier("inbox-send-\(item.id)")
        full.setAccessibilityIdentifier("inbox-full-reply-\(item.id)")
        full.isHidden = next.fullReplyText == nil
        send.title = item.reply == .sending ? "" : String(localized: "Send")
      }
      userInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      send.bezelColor = Theme.accent.resolve(in: environment)
      full.isEnabled = environment.isEnabled
      if input.currentEditor() != nil, !allowsEditing {
        // Ending an edit synchronously reenters the current focus update.
        Task { @MainActor [weak self] in
          guard let self, row?.item.id == item.id, !allowsEditing else { return }
          updateEditor()
        }
      } else {
        updateEditor()
      }
      updateSend()
      showStatus(next)
      scheduleRequest()
    }

    private func updateEditor() {
      if input.isEnabled != allowsEditing { input.isEnabled = allowsEditing }
      let hidden = row?.showsReplyEditor != true
      if editor.isHidden != hidden { editor.isHidden = hidden }
      updateSpinner()
    }

    private func showStatus(_ row: InboxRow) {
      guard let message = row.replyNotice else {
        guard !notice.isHidden else { return }
        notice.isHidden = true
        status.setAccessibilityIdentifier(nil)
        return
      }
      status.stringValue = message.text
      status.setAccessibilityIdentifier(message.identifier)
      status.textColor =
        message.failed ? Theme.failure.resolve(in: environment) : .secondaryLabelColor
      glyph.image = NSImage(
        systemSymbolName: message.failed ? "exclamationmark.triangle" : "checkmark",
        accessibilityDescription: nil)
      glyph.contentTintColor = status.textColor
      notice.isHidden = false
    }

    private func updateSpinner() {
      if unsafe window != nil && !editor.isHidden && row?.item.reply == .sending {
        spinner.startAnimation(nil)
      } else {
        spinner.stopAnimation(nil)
      }
    }

    private func scheduleRequest() {
      guard let row, unsafe window != nil else { return }
      let id = row.item.id
      guard row.requestedReply.wrappedValue == id || (row.item.reply == .sent && !row.reply.isEmpty)
      else { return }
      Task { @MainActor [weak self] in
        guard let self, let row = self.row, row.item.id == id, let window = unsafe self.window
        else { return }
        if row.item.reply == .sent, !row.reply.isEmpty { row.reply = "" }
        if row.requestedReply.wrappedValue == id, input.isEnabled, window.makeFirstResponder(input)
        {
          row.requestedReply.wrappedValue = nil
        }
      }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { closePopover() }
      updateSpinner()
      scheduleRequest()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      closePopover()
      updateSpinner()
    }

    func controlTextDidChange(_ notification: Notification) {
      row?.editDraft(input.stringValue)
      input.invalidateIntrinsicContentSize()
      updateSend()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool
    {
      guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else {
        return false
      }
      if commandReturnSends {
        textView.insertNewlineIgnoringFieldEditor(nil)
      } else {
        submit()
      }
      return true
    }

    private var allowsEditing: Bool {
      environment.isEnabled && row?.showsReplyEditor == true && row?.item.reply != .sending
    }

    private func updateSend() {
      send.isEnabled = environment.isEnabled && row?.canSend(input.stringValue) == true
    }

    @objc private func submit() {
      if send.isEnabled { row?.submitDraft(input.stringValue) }
    }
  }

  extension MacInboxReplyCell {
    private final class ReplyFieldCell: NSTextFieldCell {
      weak var owner: MacInboxReplyCell?
      private lazy var editor = ReplyEditor()

      override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.isFieldEditor = true
        editor.owner = owner
        return editor
      }
    }

    /// The standard field editor maps Command-Return to a no-op.
    private final class ReplyEditor: NSTextView {
      weak var owner: MacInboxReplyCell?

      private func send(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76,
          event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
          let owner, unsafe window?.firstResponder === self, !hasMarkedText()
        else { return false }
        owner.submit()
        return true
      }

      override func keyDown(with event: NSEvent) {
        if !send(event) { super.keyDown(with: event) }
      }

      override func performKeyEquivalent(with event: NSEvent) -> Bool {
        send(event) || super.performKeyEquivalent(with: event)
      }
    }

    @objc private func showFullReply() {
      guard let row, let text = row.fullReplyText, unsafe window != nil else { return }
      closePopover()
      let controller = NSViewController()
      controller.view = FullInboxReply(text: text, itemID: row.item.id).makeView(in: environment)
      controller.view.frame.size = CGSize(width: 560, height: 480)
      let panel = NSPopover()
      panel.behavior = .transient
      panel.contentViewController = controller
      popover = panel
      panel.show(relativeTo: full.bounds, of: full, preferredEdge: .maxY)
    }

    private func closePopover() {
      popover?.close()
      popover = nil
    }
  }
#endif
