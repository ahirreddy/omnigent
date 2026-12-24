import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  final class MacInboxExpandedCell: NSTableCellView {
    private let detail = InboxExpandedContent(frame: .zero)
    private lazy var measuredHeight = heightAnchor.constraint(equalToConstant: 1)
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(detail)
      measuredHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      detail.sizeDidChange = nil
      detail.clear()
    }

    func show(_ row: InboxRow, environment: NativeViewContext, width: CGFloat) {
      setAccessibilityIdentifier("inbox-detail-\(row.item.id)")
      detail.sizeDidChange = nil
      detail.show(row, in: environment.setting(\.presentationAnchor, self))
      measure(width)
      detail.sizeDidChange = { [weak self] in
        guard let self else { return }
        self.measure(self.detail.frame.width)
      }
    }

    func measure(_ width: CGFloat) {
      guard width > 1 else { return }
      let height = ceil(detail.contentSizeThatFits(width: width).height)
      detail.place(in: CGRect(x: 0, y: 0, width: width, height: height))
      if measuredHeight.constant != height { measuredHeight.constant = height }
    }
  }
#else
  final class MobileInboxExpandedCell: UITableViewCell {
    private let detail = InboxExpandedContent(frame: .zero)
    var resize: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      selectionStyle = .none
      contentView.addSubview(detail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
      super.prepareForReuse()
      resize = nil
      detail.sizeDidChange = nil
      detail.clear()
    }

    func show(_ row: InboxRow, in context: NativeViewContext, width: CGFloat) {
      detail.sizeDidChange = nil
      detail.show(row, in: context.setting(\.presentationAnchor, self))
      detail.sizeDidChange = { [weak self] in self?.resize?() }
      if window != nil, detail.contentSizeThatFits(width: width).height != bounds.height {
        resize?()
      }
      setNeedsLayout()
    }

    override func systemLayoutSizeFitting(
      _ targetSize: CGSize,
      withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
      verticalFittingPriority: UILayoutPriority
    ) -> CGSize {
      detail.contentSizeThatFits(width: targetSize.width)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      detail.place(in: contentView.bounds)
    }
  }
#endif

/// The two tables share rich details and delegate the high-frequency reply and approval controls
/// to their platform cells.
final class InboxExpandedContent: NativeLayoutView {
  private let body = NativeSlot(frame: .zero)
  private let commands = NativeSlot(frame: .zero)
  private let column = NativeStack(spacing: Theme.Spacing.small)
  private var current: InboxRow?
  private var rendered: DecisionInputs?

  private struct DecisionInputs: Equatable {
    let id: String
    let decision: DecisionCard
    let phase: DecisionPhase
    let readOnly: Bool
    let reviewing: Bool
    let shortcut: Bool
    let name: String
    let enabled: Bool
    let responds: Bool
    let validates: Bool
    let opensSessions: Bool
    let style: InboxSummaryStyle
  }

  override init(frame frameRect: CGRect) {
    super.init(frame: frameRect)
    addSubview(column)
    column.append(body)
    column.append(commands)
    #if os(macOS)
      column.insets = .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
        trailing: Theme.Spacing.medium)
    #else
      column.insets = .init(horizontal: 16, vertical: Theme.Spacing.small)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: InboxRow, in context: NativeViewContext) {
    let item = row.item
    current = row
    if let decision = item.decision {
      showDecision(decision, row: row, in: context)
    } else {
      rendered = nil
      body.content = detail(item, actions: row.actions, in: context)
    }
    commands.content =
      item.suggestion == nil && item.automationFailure == nil
      ? buttons(row, in: context) : nil
    commands.isHidden = commands.content == nil
    #if os(macOS)
      menu = actionsMenu(row, in: context)
    #endif
    invalidateMeasurement()
  }

  func clear() {
    current = nil
    rendered = nil
    body.content = nil
    commands.content = nil
    #if os(macOS)
      menu = nil
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    column.preferredSize(in: limit)
  }

  /// A summary refresh must leave a focused form editor and its selection intact.
  private func showDecision(
    _ card: DecisionCard, row: InboxRow, in context: NativeViewContext
  ) {
    let item = row.item
    let name = [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    let shortcut = row.isSelected && item.approvesDirectly
    let key = DecisionInputs(
      id: item.id, decision: card, phase: item.phase, readOnly: item.isReadOnly,
      reviewing: row.reviewingDecision, shortcut: shortcut, name: name, enabled: context.isEnabled,
      responds: row.actions.respond != nil, validates: row.actions.validateForm != nil,
      opensSessions: row.actions.openTaggedSession != nil, style: InboxSummaryStyle(context))
    if rendered == key { return }
    let model = DecisionCardView(
      card: card, phase: item.phase, isReadOnly: item.isReadOnly, style: .compact, context: name,
      respond: row.actions.respond.map { _ in
        { [weak self] response in
          guard let row = self?.current, row.item.decision == card else { return }
          row.actions.respond?(card, response)
        }
      },
      validate: row.actions.validateForm.map { _ in
        { [weak self] values in self?.current?.actions.validateForm?(card, values) }
      }, draft: nil, initiallyExpanded: row.reviewingDecision)
    var values = context.decisionApproveShortcut(shortcut ? card.id : nil)
    values.decisionIDPrefix = "inbox-"
    var conversation = ConversationActions()
    if row.actions.openTaggedSession != nil {
      conversation.openSession = { [weak self] id in self?.current?.actions.openTaggedSession?(id) }
    }
    values.conversationActions = conversation
    if let existing = body.content, rendered?.id == item.id, rendered?.decision.id == card.id {
      model.update(existing, in: values)
    } else {
      body.content = model.makeView(in: values)
    }
    rendered = key
  }

  private func detail(_ item: InboxItem, actions: InboxActions, in context: NativeViewContext)
    -> NativeView?
  {
    if item.isUnresolved {
      return contentLabel(
        "Open the session to review this request. Details are not available yet.",
        font: context.font(.callout), color: .secondaryText)
    }
    if let comment = item.comment {
      let notes = NativeStack(spacing: Theme.Spacing.extraSmall)
      notes.append(
        contentLabel(
          "\(comment.author) commented on \(comment.path)",
          font: context.font(.callout), color: .secondaryText))
      if let anchor = comment.anchor {
        notes.append(
          contentLabel(
            anchor.trimmingCharacters(in: .whitespacesAndNewlines),
            font: Theme.codeFont, color: .secondaryText, lines: 1))
      }
      notes.append(contentLabel(comment.body, font: context.font(.body), selectable: true))
      return notes.named("inbox-comment-\(item.id)")
    }
    if let suggestion = item.suggestion {
      return InboxSuggestionDetail(item: item, suggestion: suggestion, actions: actions).makeView(
        in: context)
    }
    if let failure = item.automationFailure {
      return InboxAutomationFailureDetail(item: item, failure: failure, actions: actions).makeView(
        in: context)
    }
    return nil
  }

  private func buttons(_ row: InboxRow, in context: NativeViewContext) -> NativeView? {
    let options = InboxItemAction.options(for: row.item, actions: row.actions).filter {
      $0 != .approve
    }
    guard !options.isEmpty else { return nil }
    let actions = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    for option in options {
      let button = ContentAction(option.title(for: row.item), in: context) {
        option.perform(on: row.item, actions: row.actions)
      }
      let key = option == .open ? "open" : "mark-read"
      button.identify("inbox-\(key)-\(row.item.id)")
      button.isEnabled = context.isEnabled && (option != .open || row.item.reply != .sending)
      actions.append(button)
    }
    return actions
  }

  #if os(macOS)
    private func actionsMenu(_ row: InboxRow, in context: NativeViewContext) -> NSMenu? {
      let menu = NSMenu.sidebarMenu()
      for option in InboxItemAction.options(for: row.item, actions: row.actions)
      where option != .approve {
        let enabled = context.isEnabled && (option != .open || row.item.reply != .sending)
        menu.sidebarAction(option.title(for: row.item), enabled: enabled) { [weak self] in
          guard let latest = self?.current, latest.item.id == row.item.id else { return }
          option.perform(on: latest.item, actions: latest.actions)
        }
      }
      return menu.items.isEmpty ? nil : menu
    }
  #endif
}

/// Agent-authored follow-ups, links and actions share one native layout.
struct InboxSuggestionDetail {
  let item: InboxItem
  let suggestion: InboxSuggestion
  let actions: InboxActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = NativeStack(spacing: Theme.Spacing.medium)
    content.append(contentLabel(suggestion.title, font: context.font(.body, weight: .semibold)))
    content.append(MarkdownView(suggestion.body).makeView(in: context))
    for chart in suggestion.charts {
      content.append(InboxChartView(chart: chart).makeView(in: context))
    }
    if !suggestion.links.isEmpty {
      content.append(
        contentLabel(
          "Source", font: context.font(.caption1, weight: .medium),
          color: .secondaryText))
      for link in suggestion.links {
        let button = ContentAction(link.title, in: context) { actions.openLink?(link) }
        button.isEnabled = context.isEnabled && actions.openLink != nil
        button.identify("inbox-suggestion-link-\(link.id)")
        content.append(button)
      }
    }
    if !suggestion.isAdvisor { content.append(postedFrom(in: context)) }
    if let buttons = buttons(in: context) { content.append(buttons) }
    return content.named("inbox-suggestion-\(item.id)")
  }

  private func postedFrom(in context: NativeViewContext) -> NativeView {
    let title = suggestion.sourceTitle
    let link = ContentAction(title, in: context) { actions.openSource?(item) }
    link.isEnabled = context.isEnabled && actions.openSource != nil
    link.identify("inbox-suggestion-source-\(item.id)")
    let row = InboxButtonLine()
    row.append(contentLabel("Posted from", font: context.font(.callout), color: .secondaryText))
    row.append(link)
    if !item.agentName.isEmpty, item.agentName != title {
      row.append(
        contentLabel("· \(item.agentName)", font: context.font(.callout), color: .secondaryText))
    }
    return row
  }

  private func buttons(in context: NativeViewContext) -> NativeView? {
    let row = InboxButtonLine()
    if let dismiss = actions.dismissSuggestion {
      let menu = contentMenu("Dismiss", symbol: "chevron.down", iconOnly: false, in: context) {
        suggestion.dismissChoices.map { choice in
          .action(.init(title: choice.title) { dismiss(item, choice) })
        }
      }
      row.append(menu.named("inbox-suggestion-dismiss-\(item.id)"))
    }
    if let take = actions.takeSuggestionAction {
      for (index, label) in suggestion.actions.enumerated() {
        let button = ContentAction(label, in: context) { take(item, index) }
        button.styleInboxAction(primary: index == 0, in: context)
        row.append(button.named("inbox-suggestion-action-\(item.id)-\(index)"))
      }
    }
    return row.subviews.isEmpty ? nil : row
  }
}

struct InboxAutomationFailureDetail {
  let item: InboxItem
  let failure: InboxAutomationFailure
  let actions: InboxActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let content = NativeStack(spacing: Theme.Spacing.small)
    content.append(contentLabel(failure.name, font: context.font(.body, weight: .semibold)))
    content.append(
      contentLabel(failure.reason, font: context.font(.callout), color: .secondaryText))
    let row = InboxButtonLine()
    if let open = actions.openAutomation {
      let button = ContentAction("Open automation", symbol: "arrow.up.forward.app", in: context) {
        open(item)
      }
      button.styleInboxAction(primary: true, in: context)
      row.append(button.named("inbox-open-automation-\(item.id)"))
    }
    if let markRead = actions.markRead {
      let button = ContentAction("Mark as read", symbol: "envelope.open", in: context) {
        markRead(item)
      }
      button.styleInboxAction(primary: false, in: context)
      row.append(button.named("inbox-mark-read-\(item.id)"))
    }
    if !row.subviews.isEmpty { content.append(row) }
    return content.named("inbox-automation-failure-\(item.id)")
  }
}

extension ContentAction {
  fileprivate func styleInboxAction(primary: Bool, in context: NativeViewContext) {
    #if os(macOS)
      isBordered = true
      bezelStyle = .push
      if primary { bezelColor = context.controlAccent }
    #else
      var style = primary ? UIButton.Configuration.filled() : .bordered()
      style.title = configuration?.title
      style.image = configuration?.image
      style.imagePadding = 6
      configuration = style
    #endif
  }
}

/// Lines of agent-defined actions can exceed the phone's width.
private final class InboxButtonLine: NativeLayoutView {
  func append(_ child: NativeView) { addSubview(child) }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(width: limit.width ?? .greatestFiniteMagnitude, place: false)
  }

  override func arrange(in rect: CGRect) {
    _ = measure(width: rect.width, place: true)
  }

  private func measure(width: CGFloat, place: Bool) -> CGSize {
    var leading: CGFloat = 0
    var top: CGFloat = 0
    var bottom: CGFloat = 0
    var widest: CGFloat = 0
    let gap = Theme.Spacing.small
    for view in subviews {
      let size = view.contentSizeThatFits()
      let length = min(width, size.width)
      if leading > 0, leading + length > width {
        leading = 0
        top = bottom + gap
      }
      if place {
        let left = isLayoutRightToLeft ? width - leading - length : leading
        view.place(in: CGRect(x: left, y: top, width: length, height: size.height))
      }
      widest = max(widest, leading + length)
      leading += length + gap
      bottom = max(bottom, top + size.height)
    }
    return CGSize(width: widest, height: bottom)
  }
}
