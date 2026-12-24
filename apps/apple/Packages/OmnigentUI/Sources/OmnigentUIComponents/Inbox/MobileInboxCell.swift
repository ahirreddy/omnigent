#if os(iOS)
  import OmnigentCoreFFI
  import OmnigentPlatform
  import UIKit

  final class MobileInboxCell: UITableViewCell {
    private let button = UIButton(type: .custom)
    private let glyph = UIImageView()
    private let initials = UILabel()
    private let face = InboxSummaryFace(frame: .zero)
    private lazy var faceHeight = face.heightAnchor.constraint(equalToConstant: 42)
    var toggle: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      selectionStyle = .none
      button.addAction(UIAction { [weak self] _ in self?.toggle?() }, for: .primaryActionTriggered)
      button.isAccessibilityElement = true
      contentView.addSubview(button)
      let tile = UIView()
      tile.addSubview(glyph)
      tile.addSubview(initials)
      button.addSubview(tile)
      button.addSubview(face)
      glyph.contentMode = .center
      initials.textAlignment = .center
      initials.font = .systemFont(ofSize: 11, weight: .bold)
      initials.textColor = .white
      tile.isUserInteractionEnabled = false
      face.isUserInteractionEnabled = false
      face.isOpaque = false
      for view in [tile, glyph, initials, face, button] {
        view.translatesAutoresizingMaskIntoConstraints = false
      }
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        button.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        button.topAnchor.constraint(equalTo: contentView.topAnchor),
        button.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target),
        tile.widthAnchor.constraint(equalToConstant: 32),
        tile.heightAnchor.constraint(equalTo: tile.widthAnchor),
        tile.leadingAnchor.constraint(equalTo: button.leadingAnchor),
        tile.topAnchor.constraint(equalTo: button.topAnchor, constant: Theme.Spacing.medium),
        tile.bottomAnchor.constraint(
          lessThanOrEqualTo: button.bottomAnchor, constant: -Theme.Spacing.medium),
        glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
        glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        initials.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
        initials.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
        face.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: Theme.Spacing.medium),
        face.trailingAnchor.constraint(equalTo: button.trailingAnchor),
        face.topAnchor.constraint(equalTo: tile.topAnchor), faceHeight,
        face.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -Theme.Spacing.medium),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ item: InboxItem, feed: InboxFeed, environment: NativeViewContext, width: CGFloat
    ) {
      let summary = InboxSummary(item, now: feed.now ?? .now)
      let selected = feed.selection == item.id
      let expanded = feed.expanded.contains(item.id)
      _ = face.update(summary, environment: environment)
      measure(width)
      let presentation = InboxKindTile(item: item)
      let color = presentation.tone.resolve(in: environment)
      let author = item.comment?.author
      glyph.isHidden = author != nil
      initials.isHidden = author == nil
      if let tile = glyph.superview {
        if let author {
          initials.text = AuthorAvatar.initials(author)
          tile.backgroundColor = NativeColor(hex: AuthorAvatar.color(for: author))
          tile.layer.cornerRadius = 16
        } else {
          glyph.image = UIImage(
            systemName: presentation.symbol,
            withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))
          glyph.tintColor = color
          tile.backgroundColor = color.withAlphaComponent(0.12)
          tile.layer.cornerRadius = Theme.Radius.small
        }
      }
      accessibilityIdentifier = "inbox-\(item.id)"
      button.accessibilityIdentifier = "inbox-toggle-\(item.id)"
      button.accessibilityLabel = ([author].compactMap { $0 } + summary.lines).joined(
        separator: ", ")
      button.accessibilityValue =
        expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
      button.accessibilityTraits = selected ? [.button, .selected] : [.button]
      backgroundColor = selected ? Theme.selection.resolve(in: environment) : .clear
    }

    func setActions(_ actions: [UIAccessibilityCustomAction]) {
      button.accessibilityCustomActions = actions
    }

    private func measure(_ width: CGFloat) {
      guard width > 0 else { return }
      let margins = contentView.layoutMargins
      let available = width - margins.left - margins.right - 32 - Theme.Spacing.medium
      let height = max(32, face.size(for: max(1, available)).height)
      if faceHeight.constant != height { faceHeight.constant = height }
    }

    override func layoutSubviews() {
      measure(bounds.width)
      super.layoutSubviews()
    }
  }

  final class MobileInboxApprovalCell: UITableViewCell {
    private let lead = TouchPrimaryActionButton(configuration: .plain())
    private let approve = TouchPrimaryActionButton(configuration: .filled())
    private let reject = TouchPrimaryActionButton(configuration: .bordered())
    private lazy var choices = UIStackView(arrangedSubviews: [reject, approve])
    private lazy var card = UIStackView(arrangedSubviews: [lead, choices])
    private lazy var column = UIStackView(arrangedSubviews: [card, commands])
    private let commands = MobileInboxDetailActions(frame: .zero)
    private var item: InboxItem?
    private var glyphColor: UIColor?
    private var respond: (@MainActor (DecisionCard, DecisionResponse) -> Void)?
    private var environment = NativeViewContext()
    var review: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectionStyle = .none
      lead.contentHorizontalAlignment = .leading
      lead.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      lead.titleLabel?.lineBreakMode = .byTruncatingMiddle
      choices.spacing = Theme.Spacing.small
      choices.setContentCompressionResistancePriority(.required, for: .horizontal)
      reject.configuration?.title = String(localized: "Reject")
      approve.configuration?.title = String(localized: "Approve")
      reject.tintColor = .label
      for button in [lead, reject, approve] {
        button.isPointerInteractionEnabled = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
          .isActive = true
      }
      card.isLayoutMarginsRelativeArrangement = true
      card.directionalLayoutMargins = .init(
        top: Theme.Spacing.small, leading: Theme.Spacing.medium,
        bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
      card.spacing = Theme.Spacing.small
      card.layer.cornerRadius = Theme.Radius.large
      card.backgroundColor = .secondarySystemGroupedBackground
      column.axis = .vertical
      column.spacing = Theme.Spacing.small
      column.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(column)
      NSLayoutConstraint.activate([
        column.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
        column.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
        column.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        column.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small),
      ])
      lead.addAction(UIAction { [weak self] _ in self?.review?() }, for: .primaryActionTriggered)
      approve.addAction(
        UIAction { [weak self] _ in self?.answer(.approve) }, for: .primaryActionTriggered)
      reject.addAction(
        UIAction { [weak self] _ in self?.answer(.decline) }, for: .primaryActionTriggered)
      registerForTraitChanges(
        [UITraitPreferredContentSizeCategory.self], action: #selector(updateLabel))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ next: InboxItem, actions: InboxActions, environment: NativeViewContext, width: CGFloat
    ) {
      guard let decision = next.decision else { return }
      let tint = DecisionStateGlyph(card: decision, phase: next.phase).tint.resolve(in: environment)
      let refresh = item != next || glyphColor != tint
      glyphColor = tint
      item = next
      respond = actions.respond
      self.environment = environment
      commands.show(next, actions: actions)
      let enabled = !next.isReadOnly && actions.respond != nil
      approve.isEnabled = enabled
      reject.isEnabled = enabled
      approve.tintColor = Theme.accent.resolve(in: environment)
      accessibilityIdentifier = "inbox-detail-\(next.id)"
      column.accessibilityIdentifier = "inbox-decision-\(decision.id)"
      card.accessibilityIdentifier = "inbox-decision-row-\(decision.id)"
      lead.accessibilityIdentifier = "inbox-decision-open-\(decision.id)"
      approve.accessibilityIdentifier = "inbox-approval-approve-\(decision.id)"
      reject.accessibilityIdentifier = "inbox-approval-decline-\(decision.id)"
      if refresh { updateLabel() }
      fit(width)
    }

    @objc private func updateLabel() {
      guard let item, let decision = item.decision else { return }
      let summary = DecisionSummary(decision)
      let context = [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(
        separator: " · ")
      let secondary = summary.subtitle(context: context, phase: item.phase)
      let glyph = DecisionStateGlyph(card: decision, phase: item.phase)
      var label = UIButton.Configuration.plain()
      label.image = UIImage(systemName: glyph.symbol)?.withTintColor(
        glyph.tint.resolve(in: environment), renderingMode: .alwaysOriginal)
      label.imagePadding = Theme.Spacing.small
      label.baseForegroundColor = .label
      label.contentInsets = .zero
      var title = AttributedString(summary.lead)
      title.uiKit.font = UIFont.preferredFont(forTextStyle: .subheadline)
      if let code = summary.code {
        var monospace = AttributedString(" " + code)
        monospace.uiKit.font = UIFont.monospacedSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        title.append(monospace)
      }
      label.attributedTitle = title
      label.titleLineBreakMode = .byTruncatingMiddle
      if let secondary {
        var subtitle = AttributedString(secondary)
        subtitle.uiKit.font = UIFont.preferredFont(forTextStyle: .caption1)
        subtitle.uiKit.foregroundColor =
          if case .failed = item.phase {
            Theme.failure.resolve(in: environment)
          } else { .secondaryLabel }
        label.attributedSubtitle = subtitle
      }
      lead.configuration = label
      lead.accessibilityLabel = [summary.plain, secondary].compactMap(\.self).joined(
        separator: ", ")
    }

    private func answer(_ response: DecisionResponse) {
      guard let item, let decision = item.decision, !item.isReadOnly, item.inlineApproval != nil
      else {
        return
      }
      respond?(decision, response)
    }

    override func layoutSubviews() {
      fit(bounds.width)
      super.layoutSubviews()
    }

    private func fit(_ width: CGFloat) {
      guard width > 0 else { return }
      let space =
        width - card.layoutMargins.left - card.layoutMargins.right
        - contentView.layoutMargins.left - contentView.layoutMargins.right
      let choiceWidth =
        approve.intrinsicContentSize.width + reject.intrinsicContentSize.width + choices.spacing
      let choiceAxis: NSLayoutConstraint.Axis = choiceWidth > space ? .vertical : .horizontal
      if choices.axis != choiceAxis { choices.axis = choiceAxis }
      let inline =
        choiceAxis == .horizontal
        && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        && lead.intrinsicContentSize.width + choiceWidth + card.spacing <= space
      let axis: NSLayoutConstraint.Axis = inline ? .horizontal : .vertical
      if card.axis != axis { card.axis = axis }
    }

    func endDisplay() {
      item = nil
      respond = nil
      review = nil
      commands.clear()
      approve.isEnabled = false
      reject.isEnabled = false
      for view in [self, column, card, lead, approve, reject] { view.accessibilityIdentifier = nil }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      endDisplay()
    }
  }

  final class MobileInboxDetailActions: UIStackView {
    private let open = TouchPrimaryActionButton(type: .system)
    private let read = TouchPrimaryActionButton(type: .system)
    private var item: InboxItem?
    private var actions = InboxActions()

    override init(frame: CGRect) {
      super.init(frame: frame)
      spacing = Theme.Spacing.small
      for (button, action) in [(open, InboxItemAction.open), (read, .markRead)] {
        addArrangedSubview(button)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
          .isActive = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.addAction(
          UIAction { [weak self] _ in self?.perform(action) }, for: .primaryActionTriggered)
      }
      read.setTitle(String(localized: "Mark as read"), for: .normal)
      addArrangedSubview(UIView())
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: InboxItem, actions: InboxActions) {
      let refresh =
        item?.id != next.id || item?.isUnread != next.isUnread
        || item?.reply != next.reply || (item?.comment == nil) != (next.comment == nil)
        || (self.actions.open == nil) != (actions.open == nil)
        || (self.actions.markRead == nil) != (actions.markRead == nil)
      item = next
      self.actions = actions
      guard refresh else { return }
      let offered = InboxItemAction.options(for: next, actions: actions)
      open.isHidden = !offered.contains(.open)
      read.isHidden = !offered.contains(.markRead)
      isHidden = open.isHidden && read.isHidden
      open.setTitle(InboxItemAction.open.title(for: next), for: .normal)
      open.isEnabled = next.reply != .sending
      open.accessibilityIdentifier = open.isHidden ? nil : "inbox-open-\(next.id)"
      read.accessibilityIdentifier = read.isHidden ? nil : "inbox-mark-read-\(next.id)"
    }

    func clear() {
      item = nil
      actions = InboxActions()
      open.accessibilityIdentifier = nil
      read.accessibilityIdentifier = nil
    }

    private func perform(_ option: InboxItemAction) {
      guard let item, InboxItemAction.options(for: item, actions: actions).contains(option),
        option != .open || item.reply != .sending
      else { return }
      option.perform(on: item, actions: actions)
    }
  }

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

  /// A growing reply field. TextKit keeps the insertion point visible beyond six lines.
  final class MobileInboxReplyInput: UITextView {
    private let hint = UILabel()
    private var measuredWidth: CGFloat = 0
    private var reportedHeight: CGFloat = 0
    var heightChanged: (() -> Void)?
    var submit: (() -> Void)?

    override init(frame: CGRect, textContainer: NSTextContainer?) {
      super.init(frame: frame, textContainer: textContainer)
      font = .preferredFont(forTextStyle: .body)
      adjustsFontForContentSizeCategory = true
      backgroundColor = .secondarySystemBackground
      layer.cornerRadius = Theme.Radius.small
      textContainerInset = UIEdgeInsets(top: 8, left: 5, bottom: 8, right: 5)
      hint.isAccessibilityElement = false
      hint.font = font
      hint.adjustsFontForContentSizeCategory = true
      hint.textColor = .placeholderText
      hint.translatesAutoresizingMaskIntoConstraints = false
      addSubview(hint)
      NSLayoutConstraint.activate([
        hint.leadingAnchor.constraint(equalTo: frameLayoutGuide.leadingAnchor, constant: 10),
        hint.trailingAnchor.constraint(
          lessThanOrEqualTo: frameLayoutGuide.trailingAnchor, constant: -10),
        hint.topAnchor.constraint(equalTo: frameLayoutGuide.topAnchor, constant: 8),
      ])
      setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func setHint(_ label: String) {
      hint.text = label
      accessibilityLabel = label
    }

    func textChanged() {
      hint.isHidden = !text.isEmpty
      updateHeight()
    }

    private func updateHeight() {
      let height = intrinsicContentSize.height
      guard height != reportedHeight else { return }
      let wasMeasured = reportedHeight > 0
      reportedHeight = height
      invalidateIntrinsicContentSize()
      if wasMeasured { heightChanged?() }
    }

    override var intrinsicContentSize: CGSize {
      let line = font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
      let inset = textContainerInset.top + textContainerInset.bottom
      let content =
        bounds.width > 0
        ? sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height
        : line + inset
      return CGSize(
        width: UIView.noIntrinsicMetric,
        height: ceil(min(line * 6 + inset, max(line + inset, content))))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds.width != measuredWidth {
        measuredWidth = bounds.width
        updateHeight()
      }
    }

    override var keyCommands: [UIKeyCommand] {
      let send = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(sendReply))
      send.discoverabilityTitle = String(localized: "Send reply")
      send.wantsPriorityOverSystemBehavior = true
      return (super.keyCommands ?? []) + [send]
    }

    @objc private func sendReply() {
      if isEditable, markedTextRange == nil { submit?() }
    }
  }
#endif
