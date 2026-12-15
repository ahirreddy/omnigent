import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A run opens its session. Pull requests and task controls have their own hit regions.
struct AutomationRunRowView {
  let run: AutomationRunRow
  let open: (@MainActor () -> Void)?
  var openPullRequest: (@MainActor (URL) -> Void)?
  var taskActions = WorkflowDetailActions()

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = AutomationRunContent(frame: .zero)
    view.show(self, in: context)
    return view
  }

  fileprivate var tasks: WorkflowRunRowState? { run.tasks.flatMap { $0.steps.isEmpty ? nil : $0 } }

  fileprivate func header(in context: NativeViewContext) -> NativeView {
    let compact = context.layoutWidth == .compact
    let bar = NativeStack(
      compact ? .vertical : .horizontal, spacing: compact ? 0 : Theme.Spacing.small,
      alignment: compact ? .fill : .start)
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.small),
      alignment: run.failureReason == nil ? .center : .start)
    row.append(SizedContent(indicator(in: context), width: 20, height: 20))
    row.append(summary(in: context), share: 1)
    if let open {
      let button = PressableContent(row, label: run.timestamp, in: context, action: open)
      button.button.identify("automation-run-\(run.id)")
      bar.append(button, share: compact ? 0 : 1)
    } else {
      bar.append(row.named("automation-run-\(run.id)"), share: compact ? 0 : 1)
    }
    let controls = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(
        top: compact ? 0 : Theme.Spacing.small, leading: compact ? 40 : 0,
        trailing: Theme.Spacing.small))
    let summary = run.pullRequestSummary.flatMap { run.pullRequests.isEmpty ? nil : $0 }
    if let summary { controls.append(pullRequests(summary, in: context)) }
    if let tasks {
      controls.append(WorkflowRunControls(run: tasks, actions: taskActions).makeView(in: context))
    }
    if summary != nil || tasks != nil { bar.append(controls) }
    return bar
  }

  private func summary(in context: NativeViewContext) -> NativeView {
    let font = context.font(.callout)
    var values: [NativeView] = [contentLabel(run.timestamp, font: font)]
    if let duration = run.duration {
      values.append(contentLabel(duration, font: font, color: .secondaryText))
    }
    if let cost = run.sessionCost {
      values.append(
        contentLabel(cost, font: font, color: .secondaryText).named("automation-run-cost-\(run.id)")
      )
    }
    if let label = run.statusLabel, !run.needsApproval {
      values.append(contentLabel(label, font: font, color: .secondaryText))
    }
    let line = FlowLayout(spacing: Theme.Spacing.small, views: values)
    let text = NativeStack(spacing: Theme.Spacing.tiny, views: [line])
    let warning = Theme.warning.resolve(in: context)
    if run.needsApproval {
      text.append(
        contentLabel("Session needs approval · Open to review", font: font, color: warning)
          .named("automation-run-approval-\(run.id)"))
    }
    if let status = run.statusText {
      let label = contentLabel(
        "\(status.label): \(status.text)", font: font,
        color: status.isFailure ? warning : .secondaryText, lines: 1)
      label.explain(status.text)
      text.append(label.named("automation-run-status-text-\(run.id)"))
    }
    if let reason = run.failureReason {
      let prefix = run.failureStage.map { "\($0) · " } ?? ""
      text.append(contentLabel(prefix + reason, font: font, color: .secondaryText))
    }
    return text
  }

  private func pullRequests(_ summary: String, in context: NativeViewContext) -> NativeView {
    let button = contentMenu(summary, symbol: "arrow.triangle.pull", iconOnly: false, in: context) {
      run.pullRequests.map { item in
        let subtitle = "\(item.status) · \(item.repository) · \(item.origin)"
        return .action(
          .init(title: "\(item.number) \(item.title) — \(subtitle)") { openPullRequest?(item.url) })
      }
    }
    button.describeContent("\(summary). Show pull requests")
    return button.named("automation-run-prs-\(run.id)")
  }

  private func indicator(in context: NativeViewContext) -> NativeView {
    let view: NativeView
    let label: String
    switch run.indicator {
    case .failed:
      view = contentIcon("exclamationmark.triangle.fill", color: .systemRed)
      label = "Failed"
    case .skipped:
      view = contentIcon("calendar.badge.minus")
      label = "Skipped"
    case .inFlight:
      view = inspectorSpinner(compact: true)
      label = "In progress"
    case .sessionRunning:
      view = inspectorSpinner(compact: true)
      label = "Session still running"
    case .unread:
      view = contentIcon("circle.fill", size: 8, color: Theme.unread.resolve(in: context))
      label = "Unread"
    case .completed, .queued:
      view = contentIcon(
        "circle.fill", size: 8, color: NativeColor.secondaryText.withAlphaComponent(0.4))
      label = run.indicator == .completed ? "Completed" : "Queued"
    }
    view.explain(label)
    view.describeContent(label)
    return view
  }
}

final class AutomationRunContent: NativeSlot {
  private let body = NativeStack()
  private let strip = NativeSlot()
  private let highlight = NativeSlot()
  private let hover = NativeSlot()
  private var highlighted = false
  private var opensSession = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    let background = NativeLayoutView(frame: .zero)
    background.addSubview(highlight)
    background.addSubview(hover)
    body.backdrop = background
    content = body
    hover.isHidden = true
    #if os(macOS)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
          owner: self))
    #endif
  }

  func show(_ model: AutomationRunRowView, in context: NativeViewContext) {
    let run = model.run
    opensSession = model.open != nil
    var views = [model.header(in: context)]
    if run.failureReason != nil, let detail = run.errorDetail {
      let text = reviewText(detail, font: context.font(.callout), color: .secondaryText)
      text.identify("automation-run-detail-\(run.id)")
      views.append(
        NativeStack(
          insets: .init(
            leading: 40, bottom: Theme.Spacing.small,
            trailing: Theme.Spacing.medium), views: [text]))
    }
    if let tasks = model.tasks {
      let config = WorkflowRunStrip(run: tasks, actions: model.taskActions)
      if let mounted = strip.content {
        config.update(mounted, in: context)
      } else {
        strip.content = config.makeView(in: context)
      }
      let padded = NativeStack(
        insets: .init(
          leading: 40, bottom: Theme.Spacing.small,
          trailing: Theme.Spacing.medium), views: [strip])
      views.append(padded)
    } else {
      strip.content = nil
    }
    body.setViews(views)
    hover.content = ThemeBackdrop(.card(tint: .hover), in: context, radius: Theme.Radius.medium)
    highlight.content = ThemeBackdrop(
      .card(tint: .warning.opacity(0.18)), in: context, radius: Theme.Radius.medium)
    setHighlighted(run.isHighlighted, animate: !context.accessibilityReduceMotion)
  }

  private func setHighlighted(_ active: Bool, animate: Bool) {
    let fade = highlighted && !active && animate
    highlighted = active
    #if os(macOS)
      if fade {
        NSAnimationContext.runAnimationGroup { animation in
          animation.duration = 1.2
          highlight.animator().alphaValue = 0
        }
      } else {
        highlight.alphaValue = active ? 1 : 0
      }
    #else
      UIView.animate(withDuration: fade ? 1.2 : 0) { self.highlight.alpha = active ? 1 : 0 }
    #endif
  }

  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { hover.isHidden = !opensSession }
    override func mouseExited(with event: NSEvent) { hover.isHidden = true }
  #endif
}
