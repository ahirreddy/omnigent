import OmnigentPlatform

#if os(iOS)
  import UIKit

  final class MobileInboxReplyCell: UITableViewCell, UITextViewDelegate {
    private let input = MobileInboxReplyInput(frame: .zero, textContainer: nil)
    private let send = TouchPrimaryActionButton(configuration: .filled())
    private let full = TouchPrimaryActionButton(type: .system)
    private let status = UILabel()
    private lazy var editor = UIStackView(arrangedSubviews: [input, send])
    private let commands = MobileInboxDetailActions(frame: .zero)
    private var row: InboxRow?
    private var commandReturnSends = false
    var resize: (() -> Void)?
    var presentFullReply: ((UIButton, String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      backgroundColor = .clear
      editor.alignment = .bottom
      editor.spacing = Theme.Spacing.small
      let stack = UIStackView(arrangedSubviews: [full, editor, status, commands])
      stack.axis = .vertical
      stack.spacing = Theme.Spacing.small
      stack.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        stack.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
      ])
      full.contentHorizontalAlignment = .leading
      full.setTitle(String(localized: "Show full reply"), for: .normal)
      status.numberOfLines = 0
      status.font = .preferredFont(forTextStyle: .callout)
      status.adjustsFontForContentSizeCategory = true
      for button in [full, send] {
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
          .isActive = true
      }
      send.configuration?.title = String(localized: "Send")
      send.setContentHuggingPriority(.required, for: .horizontal)
      send.setContentCompressionResistancePriority(.required, for: .horizontal)
      input.heightChanged = { [weak self] in self?.resize?() }
      input.delegate = self
      input.submit = { [weak self] in self?.submit() }
      send.addAction(UIAction { [weak self] _ in self?.submit() }, for: .primaryActionTriggered)
      full.addAction(
        UIAction { [weak self] _ in
          guard let self, let text = row?.item.fullText else { return }
          presentFullReply?(full, text)
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: InboxRow, commandReturnSends: Bool) {
      let item = next.item
      let previous = row
      row = next
      commands.show(item, actions: next.actions)
      self.commandReturnSends = commandReturnSends
      let differentItem = previous?.item.id != item.id
      if differentItem {
        accessibilityIdentifier = "inbox-detail-\(item.id)"
        input.accessibilityIdentifier = "inbox-reply-\(item.id)"
        send.accessibilityIdentifier = "inbox-send-\(item.id)"
        full.accessibilityIdentifier = "inbox-full-reply-\(item.id)"
      }
      if differentItem || previous?.item != item
        || (previous?.actions.reply == nil) != (next.actions.reply == nil)
        || (previous?.actions.open == nil) != (next.actions.open == nil)
        || (previous?.actions.markRead == nil) != (next.actions.markRead == nil)
      {
        input.setHint(String(localized: "Reply to \(item.sessionTitle)"))
        editor.isHidden = !next.showsReplyEditor
        updateEditing()
        full.isHidden = next.fullReplyText == nil
        send.configuration?.showsActivityIndicator = item.reply == .sending
        let notice = next.replyNotice
        status.text = notice?.text
        status.accessibilityIdentifier = notice?.identifier
        status.textColor = notice?.failed == true ? .systemRed : .secondaryLabel
        status.isHidden = notice == nil
      }
      if input.markedTextRange == nil, input.text != next.reply {
        input.text = next.reply
        input.textChanged()
      }
      updateSend()
      if next.requestedReply.wrappedValue == item.id || (item.reply == .sent && !next.reply.isEmpty)
      {
        Task { @MainActor [weak self] in self?.applyRequest(for: item.id) }
      }
    }

    private var allowsEditing: Bool {
      guard let row else { return false }
      return row.item.reply != .sending && !editor.isHidden
    }

    private func updateEditing() {
      guard input.isEditable != allowsEditing else { return }
      if input.isFirstResponder {
        // Changing a focused text view synchronously reenters the keyboard layout pass.
        Task { @MainActor [weak self] in
          guard let self, input.isEditable != allowsEditing else { return }
          input.isEditable = allowsEditing
        }
      } else {
        input.isEditable = allowsEditing
      }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if let id = row?.item.id, window != nil,
        row?.requestedReply.wrappedValue == id
      {
        Task { @MainActor [weak self] in self?.applyRequest(for: id) }
      }
    }

    private func applyRequest(for id: String) {
      guard let row, row.item.id == id else { return }
      if row.item.reply == .sent, !row.reply.isEmpty { row.reply = "" }
      if window != nil, row.requestedReply.wrappedValue == id, allowsEditing,
        input.becomeFirstResponder()
      {
        row.requestedReply.wrappedValue = nil
      }
    }

    var editingRange: NSRange? { input.isFirstResponder ? input.selectedRange : nil }

    func restoreEditing(at range: NSRange) {
      guard allowsEditing, window != nil, !input.isFirstResponder, input.becomeFirstResponder()
      else { return }
      if NSMaxRange(range) <= input.text.utf16.count { input.selectedRange = range }
    }

    func textViewDidChange(_ textView: UITextView) {
      guard let row, allowsEditing else { return }
      input.textChanged()
      row.editDraft(input.text)
      updateSend()
    }

    func textView(
      _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      guard allowsEditing else { return false }
      if text == "\n", !commandReturnSends, textView.markedTextRange == nil {
        submit()
        return false
      }
      return true
    }

    private func updateSend() {
      send.isEnabled = row?.canSend(input.text) == true
    }

    private func submit() {
      if send.isEnabled { row?.submitDraft(input.text) }
    }

    func endDisplay() {
      accessibilityIdentifier = nil
      commands.clear()
      for view in [input, send, full, status] { view.accessibilityIdentifier = nil }
      row = nil
      presentFullReply = nil
      resize = nil
      input.resignFirstResponder()
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      endDisplay()
    }
  }
#endif
