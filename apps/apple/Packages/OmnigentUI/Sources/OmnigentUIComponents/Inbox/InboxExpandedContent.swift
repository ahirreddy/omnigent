import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacInboxExpandedCell = InboxExpandedCell
#else
  import UIKit
#endif

final class InboxExpandedCell: InboxAutoSizedRow {
  private let detail = InboxExpandedContent(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = detail
  }

  func show(_ row: InboxRow, environment: NativeViewContext, width: CGFloat) {
    identify("inbox-detail-\(row.item.id)")
    detail.sizeDidChange = nil
    detail.show(row, in: environment.setting(\.presentationAnchor, self))
    updateWidth(width)
    detail.sizeDidChange = { [weak self] in self?.notifyHeightChanged() }
    requestLayout()
  }
}

final class InboxExpandedContent: NativeSlot {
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
    column.setViews([body, commands])
    #if os(macOS)
      column.insets = .init(
        leading: Theme.Spacing.medium, bottom: Theme.Spacing.small, trailing: Theme.Spacing.medium)
    #else
      column.insets = .init(horizontal: 16, vertical: Theme.Spacing.small)
    #endif
    content = column
    attachContextMenu { [weak self] in self?.menuItems() ?? [] }
  }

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

  private func showDecision(_ card: DecisionCard, row: InboxRow, in context: NativeViewContext) {
    let item = row.item
    let name = [item.agentName, item.sessionTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    let shortcut = row.isSelected && item.approvesDirectly
    let key = DecisionInputs(
      id: item.id, decision: card, phase: item.phase, readOnly: item.isReadOnly,
      reviewing: row.reviewingDecision, shortcut: shortcut, name: name, enabled: context.isEnabled,
      responds: row.actions.respond != nil, validates: row.actions.validateForm != nil,
      opensSessions: row.actions.openTaggedSession != nil, style: InboxSummaryStyle(context))
    guard rendered != key else { return }
    let respond: ((DecisionResponse) -> Void)? =
      if row.actions.respond != nil {
        { [weak self] response in
          guard let row = self?.current, row.item.decision == card else { return }
          row.actions.respond?(card, response)
        }
      } else {
        nil
      }
    let validate: (([String: ElicitationValue]) -> DecisionFormProblem?)? =
      if row.actions.validateForm != nil {
        { [weak self] values in self?.current?.actions.validateForm?(card, values) }
      } else {
        nil
      }
    let model = DecisionCardView(
      card: card, phase: item.phase, isReadOnly: item.isReadOnly, style: .compact, context: name,
      respond: respond, validate: validate, draft: nil, initiallyExpanded: row.reviewingDecision)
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
      var rows: [NativeView] = [
        contentLabel(
          "\(comment.author) commented on \(comment.path)", font: context.font(.callout),
          color: .secondaryText)
      ]
      if let anchor = comment.anchor {
        rows.append(
          contentLabel(
            anchor.trimmingCharacters(in: .whitespacesAndNewlines), font: Theme.codeFont,
            color: .secondaryText, lines: 1))
      }
      rows.append(contentLabel(comment.body, font: context.font(.body), selectable: true))
      return NativeStack(spacing: Theme.Spacing.extraSmall, views: rows)
        .named("inbox-comment-\(item.id)")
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

struct InboxSuggestionDetail {
  let item: InboxItem
  let suggestion: InboxSuggestion
  let actions: InboxActions

  func makeView(in context: NativeViewContext) -> NativeView {
    var rows: [NativeView] =
      [
        contentLabel(suggestion.title, font: context.font(.body, weight: .semibold)),
        MarkdownView(suggestion.body).makeView(in: context),
      ] + suggestion.charts.map { InboxChartView(chart: $0).makeView(in: context) }
    if !suggestion.links.isEmpty {
      rows.append(
        contentLabel(
          "Source", font: context.font(.caption1, weight: .medium), color: .secondaryText)
      )
      rows += suggestion.links.map { link in
        let button = ContentAction(link.title, in: context) { actions.openLink?(link) }
        button.isEnabled = context.isEnabled && actions.openLink != nil
        return button.named("inbox-suggestion-link-\(link.id)")
      }
    }
    if !suggestion.isAdvisor { rows.append(postedFrom(in: context)) }
    if let buttons = buttons(in: context) { rows.append(buttons) }
    return NativeStack(spacing: Theme.Spacing.medium, views: rows)
      .named("inbox-suggestion-\(item.id)")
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
        button.applyProminentChrome(primary: index == 0, in: context)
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
    var rows: [NativeView] = [
      contentLabel(failure.name, font: context.font(.body, weight: .semibold)),
      contentLabel(failure.reason, font: context.font(.callout), color: .secondaryText),
    ]
    var items: [NativeView] = []
    if let open = actions.openAutomation {
      let button = ContentAction("Open automation", symbol: "arrow.up.forward.app", in: context) {
        open(item)
      }
      button.applyProminentChrome(primary: true, in: context)
      items.append(button.named("inbox-open-automation-\(item.id)"))
    }
    if let markRead = actions.markRead {
      let button = ContentAction("Mark as read", symbol: "envelope.open", in: context) {
        markRead(item)
      }
      button.applyProminentChrome(primary: false, in: context)
      items.append(button.named("inbox-mark-read-\(item.id)"))
    }
    if !items.isEmpty { rows.append(NativeWrapRow(spacing: Theme.Spacing.small, views: items)) }
    return NativeStack(spacing: Theme.Spacing.small, views: rows)
      .named("inbox-automation-failure-\(item.id)")
  }
}
