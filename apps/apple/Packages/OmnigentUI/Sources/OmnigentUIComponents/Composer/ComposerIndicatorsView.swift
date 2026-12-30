import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
final class ComposerIndicatorsView: NativeSlot {
  private let tasks = Indicator("composer-background-tasks")
  private let agents = Indicator("composer-subagents")
  private let goal = NativeSlot()
  private var current: ComposerTaskIndicators?
  private var actions = ComposerIndicatorActions()
  private var ctx = NativeViewContext()
  init(wraps: Bool) {
    super.init(frame: .zero)
    let views: [NativeView] = [tasks, agents, goal]
    content = wraps ? FlowLayout(spacing: Gap.small, views: views) : hRow(views)
  }
  func apply(
    _ next: ComposerTaskIndicators, actions nextAct: ComposerIndicatorActions,
    in values: NativeViewContext
  ) {
    let (old, oldAct) = (current, actions)
    let restyle =
      old == nil || ctx.dynamicTypeSize != values.dynamicTypeSize || ctx.isDark != values.isDark
      || ctx.isRightToLeft != values.isRightToLeft || ctx.isEnabled != values.isEnabled
      || ctx.locale != values.locale
    (ctx, current, actions) = (values, next, nextAct)
    if restyle || old?.backgroundTasks != next.backgroundTasks
      || old?.agentWorking != next.agentWorking
      || old?.backgroundTaskList != next.backgroundTaskList
      || old?.backgroundTaskNote != next.backgroundTaskNote
    {
      updateBackground(next)
    }
    if restyle || old?.subagents != next.subagents
      || (oldAct.openSubagent == nil) != (nextAct.openSubagent == nil)
    {
      updateAgents(next)
    }
    if restyle || old?.goal != next.goal || (oldAct.openGoal == nil) != (nextAct.openGoal == nil) {
      let open: (@MainActor () -> Void)? =
        nextAct.openGoal == nil ? nil : { @MainActor [weak self] in self?.actions.openGoal?() }
      goal.display(next.goal.map { composerGoalButton($0, open: open, in: values) })
      invalidateMeasurement()
    }
  }
  private func updateBackground(_ items: ComposerTaskIndicators) {
    let count = items.backgroundTasks
    guard count > 0 else {
      tasks.clear()
      return
    }
    let label = "\(count) background task\(count == 1 ? "" : "s") still running"
    let status = items.agentWorking ? "Agent working — \(label)" : label
    let icon =
      items.agentWorking
      ? LiveIndicator.makeView(in: ctx).named("composer-background-tasks-working")
      : contentIcon("apple.terminal", size: 13)
    tasks.apply(status, count: count, icon: icon, in: ctx) { [ctx] body in
      body.content = NativeScrollPane(
        content: Self.backgroundTaskRows(items, in: ctx), maximumHeight: 380)
    }
  }
  private func updateAgents(_ items: ComposerTaskIndicators) {
    guard !items.subagents.isEmpty else {
      agents.clear()
      return
    }
    let tint: ThemeColor =
      items.subagentAlert == .failed
      ? Theme.failure : (items.subagentAlert == .needsYou ? Theme.attention : .secondary)
    let icon = contentIcon(ComposerSubagentListView.symbol, size: 13, color: ctx.tint(tint))
    let label = items.subagentSummary
    agents.apply(label, count: items.subagents.count, icon: icon, in: ctx) { [weak self] body in
      guard let self else { return }
      let open: (@MainActor (String) -> Void)? =
        actions.openSubagent == nil
        ? nil
        : { @MainActor [weak self] id in
          self?.agents.dismiss()
          self?.actions.openSubagent?(id)
        }
      body.reuse { ComposerSubagentListView() }.show(
        children: items.subagents, label: label, open: open, environment: ctx)
    }
  }
  static func backgroundTaskRows(
    _ indicators: ComposerTaskIndicators, in ctx: NativeViewContext
  ) -> NativeView {
    let rows = vCol(Gap.medium, insets: .init(Gap.medium))
    for task in indicators.backgroundTaskList {
      let col = vCol(
        Gap.tiny,
        [ctx.text(task.title, style: .callout), task.command.map { commandView($0, in: ctx) }])
      let badge = hRow(
        Gap.extraSmall, [LiveIndicator.makeView(in: ctx), ctx.formDetail("Running")])
      rows.append(
        NativeStack.iconRow(
          contentIcon("apple.terminal", size: 15), col, trailing: [badge], spacing: Gap.small))
    }
    if let note = indicators.backgroundTaskNote {
      if !indicators.backgroundTaskList.isEmpty { rows.append(contentDivider()) }
      rows.append(ctx.formDetail(note))
    }
    return rows
  }
  private static func commandView(_ cmd: String, in ctx: NativeViewContext) -> NativeView {
    let (expanded, font) = (NativeValue.local(false), monoFont(ctx.font(.caption1).pointSize))
    let text = contentLabel(cmd, font: font, color: .secondaryText, selectable: true)
    guard text.contentSizeThatFits(width: 210).height > (font.lineHeight + 1) * 2 else {
      return text
    }
    return observing(
      { expanded.value },
      { opened in
        let body = contentLabel(
          cmd, font: font, color: .secondaryText, lines: opened ? 0 : 2, selectable: true)
        let toggle = ctx.button(
          opened ? "Collapse command" : "Expand command",
          symbol: opened ? "chevron.down" : "chevron.right", iconOnly: true,
          id: "background-task-command-toggle"
        ) { expanded.value.toggle() }
        return NativeStack.spread(body, [toggle], spacing: Gap.extraSmall, alignment: .start)
      })
  }
}
private final class Indicator: NativeSlot {
  private let (face, popup) = (NativeSlot(), PullRequestPopover())
  private let trigger: PressableContent
  private weak var body: NativeSlot?
  private var (refresh, ctx): (((NativeSlot) -> Void)?, NativeViewContext) = (nil, .init())
  init(_ id: String) {
    trigger = PressableContent(face, label: "", in: .init()) {}
    super.init(frame: .zero)
    content = trigger
    trigger.button.identify(id)
    trigger.button.invoke = { [weak self] in self?.toggle() }
    attachmentDidChange = { [weak self] in if !$0 { self?.dismiss() } }
  }
  func clear() {
    (isHidden, refresh, face.content) = (true, nil, nil)
    dismiss()
  }
  func dismiss() {
    if popup.isShown { popup.close() }
    body = nil
  }
  func apply(
    _ label: String, count: Int, icon: NativeView, in ctx: NativeViewContext,
    contents: @escaping (NativeSlot) -> Void
  ) {
    (self.ctx, isHidden) = (ctx, false)
    face.content = hRow(Gap.extraSmall, [icon, ctx.muted(String(count), style: .caption1)])
    trigger.button.isEnabled = ctx.isEnabled
    trigger.button.composerMeta(label: label, help: label)
    refresh = { body in
      contents(body)
      body.describeContent(label)
    }
    if let body, popup.isShown {
      refresh?(body)
      popup.resize(preferredSize(body))
    }
  }
  private func preferredSize(_ body: NativeView) -> CGSize {
    CGSize(width: 360, height: min(380, body.contentSizeThatFits(width: 360).height))
  }
  private func toggle() {
    if popup.isShown {
      dismiss()
      return
    }
    let panel = NativeSlot()
    refresh?(panel)
    body = panel
    if !popup.present(panel, size: preferredSize(panel), from: self, in: ctx) { body = nil }
  }
}
@MainActor func composerGoalButton(
  _ goal: ComposerGoal, open: (@MainActor () -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let status = ctx.text(
    goal.statusLabel, style: .caption1, weight: .medium, color: .secondaryText, lines: 1)
  let pad: ContentInsets = ctx.composerLayoutStyle == .card ? .edges(7, 3) : .zero
  let line = hRow(Gap.tiny, insets: pad, [contentIcon(goal.symbol, size: 13), status])
  let btn = PressableContent(line, label: "Goal, \(goal.statusLabel), \(goal.objective)", in: ctx) {
    open?()
  }
  btn.button.composerMeta(id: "composer-goal", help: goal.detail)
  btn.button.isEnabled = open != nil
  if ctx.composerLayoutStyle == .card {
    return ComposerChipPill(btn, clickable: open != nil, in: ctx)
  }
  return btn
}
final class HeaderBackgroundTasksChip: NativeSlot {
  private let indicator = Indicator("header-background-tasks")
  private var current: ComposerTaskIndicators?
  private var ctx = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = indicator
  }
  func apply(_ next: ComposerTaskIndicators, in values: NativeViewContext) {
    let old = current
    let restyle =
      old == nil || ctx.dynamicTypeSize != values.dynamicTypeSize || ctx.isDark != values.isDark
      || ctx.isRightToLeft != values.isRightToLeft || ctx.isEnabled != values.isEnabled
      || ctx.locale != values.locale
    (ctx, current) = (values, next)
    guard restyle || old?.backgroundTasks != next.backgroundTasks
      || old?.agentWorking != next.agentWorking
      || old?.backgroundTaskList != next.backgroundTaskList
      || old?.backgroundTaskNote != next.backgroundTaskNote
    else { return }
    let count = next.backgroundTasks
    guard count > 0 else {
      indicator.clear()
      isHidden = true
      return
    }
    isHidden = false
    let label = "\(count) background task\(count == 1 ? "" : "s") still running"
    let status = next.agentWorking ? "Agent working — \(label)" : label
    let icon =
      next.agentWorking
      ? LiveIndicator.makeView(in: values).named("header-background-tasks-working")
      : contentIcon("apple.terminal", size: 13)
    indicator.apply(status, count: count, icon: icon, in: values) { [values] body in
      body.content = NativeScrollPane(
        content: ComposerIndicatorsView.backgroundTaskRows(next, in: values), maximumHeight: 380)
    }
  }
}
@MainActor func designRequestStrip(
  rows: [DesignRequestRow], actions: DesignRequestActions?, in ctx: NativeViewContext
) -> NativeView? {
  guard !rows.isEmpty else { return nil }
  let slowNote = "The server hasn\u{2019}t answered yet; it\u{2019}s still trying"
  let stack = vCol(Gap.extraSmall)
  for row in rows {
    let id = row.id.uuidString
    let label = ctx.text(row.label, style: .callout, lines: 2).named("design-request-label-\(id)")
    let statusView: NativeView =
      switch row.state {
      case .waiting: ctx.formDetail("Waiting for the agent")
      case .sending, .slow:
        hRow(
          Gap.extraSmall,
          [
            inspectorSpinner(compact: true),
            ctx.formDetail(row.state == .slow ? slowNote : "Sending\u{2026}"),
          ])
      case .failed(let msg, _): ctx.note(msg, "exclamationmark.circle.fill", color: .systemRed)
      }
    let summary = NativeStack.iconRow(
      contentIcon(row.tool.systemImage, size: 14), vCol(Gap.tiny, [label, statusView]),
      spacing: Gap.small)
    var buttons: [NativeView] = []
    if let actions, case .failed(_, true) = row.state {
      buttons.append(
        ctx.button(
          "Retry", symbol: "arrow.clockwise", help: "Send this request again",
          id: "design-request-retry"
        ) { actions.retry(row.id) })
    }
    if let actions, row.state != .sending, row.state != .slow {
      buttons.append(
        ctx.button(
          "Remove", symbol: "xmark", help: "Remove this request", id: "design-request-remove"
        ) { actions.remove(row.id) })
    }
    let body: NativeView =
      buttons.isEmpty
      ? summary
      : ContentPair(summary, FlowLayout(spacing: Gap.small, views: buttons), minimumLeading: 144)
    stack.append(composerCard(body, in: ctx).named("design-request-\(id)"))
  }
  return stack
}
/// A `/btw` side question and its answer (the web's "Claude Quick Answer" overlay).
nonisolated public struct ComposerQuickAnswer: Hashable, Sendable {
  /// The question.
  public var question: String
  /// The answer, as Markdown.
  public var answer: String
  /// The terminal cut the answer short.
  public var isTruncated: Bool
  /// Creates a quick answer payload.
  public init(question: String, answer: String, isTruncated: Bool = false) {
    (self.question, self.answer, self.isTruncated) = (question, answer, isTruncated)
  }
}
@MainActor func composerQuickAnswerView(
  _ answer: ComposerQuickAnswer, dismiss: (@MainActor () -> Void)?, in ctx: NativeViewContext
) -> NativeView {
  let close = dismiss.map {
    ctx.button("Close", symbol: "xmark", iconOnly: true, id: "quick-answer-close", action: $0)
  }
  let heading = ctx.text("Claude Quick Answer", style: .callout, weight: .semibold)
  let icon = contentIcon("bubble.left.and.text.bubble.right", size: 14, color: .primaryText)
  let header = NativeStack.iconRow(
    icon, heading, trailing: [close], spacing: Gap.small, alignment: .center)
  return vCol(
    Gap.small, insets: .init(Gap.medium),
    [
      header, ctx.formDetail("Question"),
      contentLabel(answer.question, font: ctx.font(.body), selectable: true),
      ctx.formDetail("Answer"), SideAnswerMarkdown(answer: answer.answer).makeView(in: ctx),
      answer.isTruncated ? ctx.formDetail("Answer was truncated") : nil,
      ctx.composerLayoutStyle != .touch ? ctx.formDetail("Press Esc to close") : nil,
    ]
  ).backdropCard(ctx).named("quick-answer")
}
