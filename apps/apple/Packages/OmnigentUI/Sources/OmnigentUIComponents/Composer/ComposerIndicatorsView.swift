import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ComposerIndicatorsView {
  let indicators: ComposerTaskIndicators
  let actions: ComposerIndicatorActions
  var wraps = false

  func makeView(in context: NativeViewContext) -> Body {
    let body = Body(wraps: wraps)
    body.apply(self, in: context)
    return body
  }

  final class Body: NativeSlot {
    private let tasks = Indicator("composer-background-tasks")
    private let agents = Indicator("composer-subagents")
    private let goal = NativeSlot(frame: .zero)
    private var source: ComposerIndicatorsView?
    private var context = NativeViewContext()

    init(wraps: Bool) {
      super.init(frame: .zero)
      let regions = [tasks, agents, goal]
      if wraps {
        content = FlowLayout(spacing: Theme.Spacing.small, views: regions)
      } else {
        content = NativeStack(
          .horizontal, spacing: Theme.Spacing.small, alignment: .center, views: regions)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func apply(_ next: ComposerIndicatorsView, in values: NativeViewContext) {
      let old = source
      let restyle =
        old == nil || context.dynamicTypeSize != values.dynamicTypeSize
        || context.isDark != values.isDark || context.isRightToLeft != values.isRightToLeft
        || context.isEnabled != values.isEnabled || context.locale != values.locale
      context = values
      source = next
      let previous = old?.indicators
      let current = next.indicators
      if restyle || previous?.backgroundTasks != current.backgroundTasks
        || previous?.agentWorking != current.agentWorking
        || previous?.backgroundTaskList != current.backgroundTaskList
        || previous?.backgroundTaskNote != current.backgroundTaskNote
      {
        updateBackground(current)
      }
      if restyle || previous?.subagents != current.subagents
        || (old?.actions.openSubagent == nil) != (next.actions.openSubagent == nil)
      {
        updateAgents(current)
      }
      if restyle || previous?.goal != current.goal
        || (old?.actions.openGoal == nil) != (next.actions.openGoal == nil)
      {
        goal.content = current.goal.map { goal in
          var open: (@MainActor () -> Void)?
          if next.actions.openGoal != nil {
            open = { [weak self] in self?.source?.actions.openGoal?() }
          }
          return ComposerGoalButton(goal: goal, open: open).makeView(in: values)
        }
        goal.isHidden = goal.content == nil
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
        ? LiveIndicator.makeView(in: context).named("composer-background-tasks-working")
        : contentIcon("apple.terminal", size: 13)
      tasks.apply(status, count: count, icon: icon, in: context) { [context] body in
        let rows = BackgroundTaskRows(indicators: items).makeView(in: context)
        body.content = NativeScrollPane(content: rows, maximumHeight: 380)
      }
    }

    private func updateAgents(_ items: ComposerTaskIndicators) {
      guard !items.subagents.isEmpty else {
        agents.clear()
        return
      }
      let tint: ThemeColor =
        switch items.subagentAlert {
        case .failed: Theme.failure
        case .needsYou: Theme.attention
        default: .secondary
        }
      let icon = contentIcon(SubagentRows.symbol, size: 13, color: tint.resolve(in: context))
      let label = items.subagentSummary
      let count = items.subagents.count
      agents.apply(label, count: count, icon: icon, in: context) { [weak self] body in
        guard let self else { return }
        var open: (@MainActor (String) -> Void)?
        if source?.actions.openSubagent != nil {
          open = { [weak self] id in
            self?.agents.dismiss()
            self?.source?.actions.openSubagent?(id)
          }
        }
        body.mount(AgentList(children: items.subagents, label: label, open: open), in: context)
      }
    }
  }
}

#if os(macOS)
  private typealias AgentList = MacComposerSubagentList
#else
  private typealias AgentList = MobileComposerSubagentList
#endif

/// The count can change while the menu is open. Retain both its anchor and the scrolled list.
private final class Indicator: NativeSlot {
  private let face = NativeSlot(frame: .zero)
  private let trigger: PressableContent
  private let popup = PullRequestPopover()
  private weak var body: NativeSlot?
  private var refresh: ((NativeSlot) -> Void)?
  private var context = NativeViewContext()

  init(_ identifier: String) {
    trigger = PressableContent(face, label: "", in: .init()) {}
    super.init(frame: .zero)
    content = trigger
    trigger.button.identify(identifier)
    trigger.button.invoke = { [weak self] in self?.toggle() }
    attachmentDidChange = { [weak self] in if !$0 { self?.dismiss() } }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func clear() {
    isHidden = true
    refresh = nil
    dismiss()
    face.content = nil
  }

  func dismiss() {
    if popup.isShown { popup.close() }
    body = nil
  }

  func apply(
    _ label: String, count: Int, icon: NativeView, in context: NativeViewContext,
    contents: @escaping (NativeSlot) -> Void
  ) {
    self.context = context
    isHidden = false
    face.content = NativeStack(
      .horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center,
      views: [
        icon, contentLabel(String(count), font: context.font(.caption1), color: .secondaryText),
      ])
    trigger.button.isEnabled = context.isEnabled
    trigger.button.describeContent(label)
    trigger.button.explain(label)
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
    let panel = NativeSlot(frame: .zero)
    refresh?(panel)
    body = panel
    popup.present(panel, size: preferredSize(panel), from: self, in: context)
  }
}

struct ComposerGoalButton {
  let goal: ComposerGoal
  let open: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.tiny, alignment: .center)
    line.append(contentIcon(goal.symbol, size: 13))
    line.append(
      contentLabel(
        goal.statusLabel, font: context.font(.caption1, weight: .medium),
        color: .secondaryText, lines: 1))
    let title = contentLabel(
      goal.objective, font: context.font(.caption1), color: .secondaryText, lines: 1)
    line.append(title, fixed: min(Theme.Control.serverNameWidth, title.contentSizeThatFits().width))
    let goalButton = PressableContent(
      line, label: "Goal, \(goal.statusLabel), \(goal.objective)",
      in: context
    ) { open?() }
    goalButton.button.explain(goal.detail)
    goalButton.button.identify("composer-goal")
    goalButton.button.isEnabled = open != nil
    return goalButton
  }
}

struct BackgroundTaskRows {
  let indicators: ComposerTaskIndicators

  func makeView(in context: NativeViewContext) -> NativeView {
    let rows = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    for task in indicators.backgroundTaskList {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
      row.append(contentIcon("apple.terminal", size: 15))
      let column = NativeStack(spacing: Theme.Spacing.tiny)
      column.append(contentLabel(task.title, font: context.font(.callout)))
      if let command = task.command { column.append(commandView(command, in: context)) }
      row.append(column, share: 1)
      let status = NativeStack(
        .horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center,
        views: [LiveIndicator.makeView(in: context), context.formDetail("Running")])
      row.append(status)
      rows.append(row)
    }
    if let note = indicators.backgroundTaskNote {
      if !indicators.backgroundTaskList.isEmpty { rows.append(contentDivider()) }
      rows.append(context.formDetail(note))
    }
    return rows
  }

  private func commandView(_ command: String, in context: NativeViewContext) -> NativeView {
    let expanded = NativeValue.local(false)
    let font = NativeFont.monospacedSystemFont(
      ofSize: context.font(.caption1).pointSize, weight: .regular)
    let text = contentLabel(command, font: font, color: .secondaryText, selectable: true)
    guard
      text.contentSizeThatFits(width: 210).height
        > (font.ascender - font.descender + font.leading + 1) * 2
    else { return text }
    return ObservedContent(
      reading: { expanded.value },
      render: { opened in
        let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .start)
        line.append(
          contentLabel(
            command, font: font, color: .secondaryText,
            lines: opened ? 0 : 2, selectable: true), share: 1)
        line.append(
          ContentAction(
            opened ? "Collapse command" : "Expand command",
            symbol: opened ? "chevron.down" : "chevron.right", iconOnly: true, in: context
          ) {
            expanded.value.toggle()
          }.named("background-task-command-toggle"))
        return line
      })
  }
}

struct SubagentRows {
  static let symbol = "person.2"
  let children: [SubagentChild]
  let open: (@MainActor (String) -> Void)?

  func makeView(in context: NativeViewContext, label: String = "Subagents") -> NativeView {
    AgentList(children: children, label: label, open: open).makeView(in: context)
  }
}
