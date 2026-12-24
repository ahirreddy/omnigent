import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  typealias MacInboxExpandedCell = InboxExpandedCell
#endif

/// Cross-platform expanded detail cell for decisions, comments, suggestions, and failures.
final class InboxExpandedCell: InboxAutoSizedRow {
  private let detail = InboxExpandedContent(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(detail)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: InboxRow, environment: NativeViewContext, width: CGFloat) {
    identify("inbox-detail-\(row.item.id)")
    detail.sizeDidChange = nil
    detail.show(row, in: environment.setting(\.presentationAnchor, self))
    updateWidth(width)
    detail.sizeDidChange = { [weak self] in self?.notifyHeightChanged() }
    requestLayout()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    detail.preferredSize(in: limit)
  }

  override func arrange(in rect: CGRect) { detail.place(in: rect) }
}

/// The two tables share rich details and delegate the high-frequency reply and approval controls
/// to their platform cells.
final class InboxExpandedContent: NativeLayoutView {
  private let body = NativeSlot(frame: .zero)
  private let commands = InboxDetailCommands(frame: .zero)
  private let column = NativeStack(spacing: Theme.Spacing.small)
  private var current: InboxRow?
  private var rendered: DecisionInputs?
  private var interactionEnabled = true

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
    attachContextMenu { [weak self] in self?.menuItems() ?? [] }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ row: InboxRow, in context: NativeViewContext) {
    let item = row.item
    current = row
    interactionEnabled = context.isEnabled
    if let decision = item.decision {
      showDecision(decision, row: row, in: context)
    } else {
      rendered = nil
      body.content = detail(item, actions: row.actions, in: context)
    }
    if item.suggestion == nil && item.automationFailure == nil {
      commands.show(row, enabled: context.isEnabled)
    } else {
      commands.isHidden = true
    }
    invalidateMeasurement()
  }

  func clear() {
    current = nil
    rendered = nil
    body.content = nil
    commands.isHidden = true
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

  private func menuItems() -> [NativeMenuItem] {
    guard let row = current else { return [] }
    return InboxItemAction.menuItems(
      for: row.item, actions: row.actions, enabled: interactionEnabled
    ) { [weak self] option in
      guard let latest = self?.current, latest.item.id == row.item.id else { return }
      option.perform(on: latest.item, actions: latest.actions)
    }
  }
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
    var items: [NativeView] = [
      contentLabel("Posted from", font: context.font(.callout), color: .secondaryText), link,
    ]
    if !item.agentName.isEmpty, item.agentName != title {
      items.append(
        contentLabel("· \(item.agentName)", font: context.font(.callout), color: .secondaryText))
    }
    return NativeWrapRow(spacing: Theme.Spacing.small, views: items)
  }

  private func buttons(in context: NativeViewContext) -> NativeView? {
    var items: [NativeView] = []
    if let dismiss = actions.dismissSuggestion {
      let menu = contentMenu("Dismiss", symbol: "chevron.down", iconOnly: false, in: context) {
        suggestion.dismissChoices.map { choice in
          .action(.init(title: choice.title) { dismiss(item, choice) })
        }
      }
      items.append(menu.named("inbox-suggestion-dismiss-\(item.id)"))
    }
    if let take = actions.takeSuggestionAction {
      for (index, label) in suggestion.actions.enumerated() {
        let button = ContentAction(label, in: context) { take(item, index) }
        button.styleInboxAction(primary: index == 0, in: context)
        items.append(button.named("inbox-suggestion-action-\(item.id)-\(index)"))
      }
    }
    return items.isEmpty ? nil : NativeWrapRow(spacing: Theme.Spacing.small, views: items)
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
    var items: [NativeView] = []
    if let open = actions.openAutomation {
      let button = ContentAction("Open automation", symbol: "arrow.up.forward.app", in: context) {
        open(item)
      }
      button.styleInboxAction(primary: true, in: context)
      items.append(button.named("inbox-open-automation-\(item.id)"))
    }
    if let markRead = actions.markRead {
      let button = ContentAction("Mark as read", symbol: "envelope.open", in: context) {
        markRead(item)
      }
      button.styleInboxAction(primary: false, in: context)
      items.append(button.named("inbox-mark-read-\(item.id)"))
    }
    if !items.isEmpty { content.append(NativeWrapRow(spacing: Theme.Spacing.small, views: items)) }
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
