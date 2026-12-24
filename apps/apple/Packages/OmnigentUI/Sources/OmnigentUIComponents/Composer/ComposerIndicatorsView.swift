import Foundation
import OmnigentCoreFFI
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
        body.mount(
          ComposerSubagentList(children: items.subagents, label: label, open: open), in: context)
      }
    }
  }
}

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
    ComposerSubagentList(children: children, label: label, open: open).makeView(in: context)
  }
}

struct DesignRequestStrip {
  let rows: [DesignRequestRow]
  let actions: DesignRequestActions?
  static let slowNote = "The server hasn\u{2019}t answered yet; it\u{2019}s still trying"

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(spacing: Theme.Spacing.extraSmall)
    for row in rows {
      let label = contentLabel(row.label, font: context.font(.callout), lines: 2)
        .named("design-request-label-\(row.id.uuidString)")
      let summary = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .start)
      summary.append(contentIcon(row.tool.systemImage, size: 14, color: .secondaryText))
      summary.append(
        NativeStack(spacing: Theme.Spacing.tiny, views: [label, status(row.state, in: context)]),
        share: 1)
      let controls = FlowLayout(spacing: Theme.Spacing.small, views: [])
      if let actions, case .failed(_, true) = row.state {
        let retry = ContentAction("Retry", symbol: "arrow.clockwise", in: context) {
          actions.retry(row.id)
        }
        retry.explain("Send this request again")
        controls.addSubview(retry.named("design-request-retry"))
      }
      if let actions, row.state != .sending, row.state != .slow {
        let remove = ContentAction("Remove", symbol: "xmark", in: context) {
          actions.remove(row.id)
        }
        remove.explain("Remove this request")
        controls.addSubview(remove.named("design-request-remove"))
      }
      let card = NativeStack(
        insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
      card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
      card.append(
        controls.subviews.isEmpty ? summary : ContentPair(summary, controls, minimumLeading: 144))
      stack.append(card.named("design-request-\(row.id.uuidString)"))
    }
    return stack
  }

  private func status(_ state: DesignRequestRow.State, in context: NativeViewContext) -> NativeView
  {
    switch state {
    case .waiting: return context.formDetail("Waiting for the agent")
    case .sending, .slow:
      let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      line.append(inspectorSpinner(compact: true))
      line.append(context.formDetail(state == .slow ? Self.slowNote : "Sending\u{2026}"), share: 1)
      return line
    case .failed(let message, _):
      return contentCaption(
        message, symbol: "exclamationmark.circle.fill", in: context, color: .systemRed)
    }
  }
}

/// A `/btw` side question and its answer (the web's "Claude Quick Answer" overlay).
nonisolated public struct ComposerQuickAnswer: Hashable, Sendable {
  /// The question.
  public var question: String
  /// The answer, as Markdown.
  public var answer: String
  /// The terminal cut the answer short.
  public var isTruncated: Bool

  /// Creates an answer.
  /// - Parameters:
  ///   - question: The question.
  ///   - answer: The answer.
  ///   - isTruncated: Cut short.
  public init(question: String, answer: String, isTruncated: Bool = false) {
    self.question = question
    self.answer = answer
    self.isTruncated = isTruncated
  }
}

/// The `/btw` answer over the composer, never in the transcript: the question, the answer, and
/// a close button (Esc on the Mac). Sending waits until it is closed, as on the web.
struct QuickAnswerView {
  let answer: ComposerQuickAnswer
  let dismiss: (@MainActor () -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    let card = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    header.append(contentIcon("bubble.left.and.text.bubble.right", size: 14, color: .primaryText))
    header.append(
      contentLabel("Claude Quick Answer", font: context.font(.callout, weight: .semibold)), share: 1
    )
    if let dismiss {
      header.append(
        ContentAction("Close", symbol: "xmark", iconOnly: true, in: context, action: dismiss)
          .named("quick-answer-close"))
    }
    card.append(header)
    card.append(context.formDetail("Question"))
    card.append(contentLabel(answer.question, font: context.font(.body), selectable: true))
    card.append(context.formDetail("Answer"))
    card.append(SideAnswerMarkdown(answer: answer.answer).makeView(in: context))
    if answer.isTruncated { card.append(context.formDetail("Answer was truncated")) }
    if context.composerLayoutStyle != .touch {
      card.append(context.formDetail("Press Esc to close"))
    }
    return card.named("quick-answer")
  }
}
