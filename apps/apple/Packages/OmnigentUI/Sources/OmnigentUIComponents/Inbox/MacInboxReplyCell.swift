import OmnigentPlatform

#if os(macOS)
  import AppKit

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
