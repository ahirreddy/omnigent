import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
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
