public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A collapsible checklist that keeps the current step above the composer.
public struct PlanAccordion {
  private let section: EventSection

  /// Reads plan steps from a transcript event section.
  public init(section: EventSection) {
    self.section = section
  }

  /// Builds a checklist with the current step visible.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = PlanContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the checklist while preserving the expanded state.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PlanContent)?.show(SectionReading.todos(section), in: context)
  }
}

private final class PlanContent: NativeLayoutView {
  private let stack = NativeStack()
  private let card = NativeStack()
  private let divider = contentDivider()
  private let steps = NativeSlot(frame: .zero)
  private var todos: [SectionReading.Todo] = []
  private var context = NativeViewContext()
  private var expanded = false
  private lazy var toggle = PressableContent(
    NativeSlot(frame: .zero), label: "Plan", in: context
  ) { [weak self] in
    guard let self else { return }
    self.expanded.toggle()
    self.refresh()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("plan-accordion")
    toggle.button.identify("plan-accordion-toggle")
    card.append(toggle)
    card.append(divider)
    card.append(steps)
    stack.append(card)
    addSubview(stack)
  }

  func show(_ todos: [SectionReading.Todo], in context: NativeViewContext) {
    self.todos = todos
    self.context = context
    let margin: CGFloat = context.layoutWidth == .compact ? 10 : 16
    stack.insets = .init(top: Theme.Spacing.small, leading: margin, trailing: margin)
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    refresh()
  }

  private func refresh() {
    let done = todos.count { $0.state == .completed }
    let progress = "\(done) of \(todos.count) done"
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    let fraction = todos.isEmpty ? 0 : Double(done) / Double(todos.count)
    line.append(ProgressRing(fraction: fraction).makeView(in: context))
    let text = NativeStack(spacing: 1)
    text.append(contentLabel("Plan · \(progress)", font: context.font(.callout, weight: .semibold)))
    if !expanded, let step = todos.first(where: { $0.state == .inProgress }) {
      text.append(
        contentLabel(step.text, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    line.append(text, share: 1)
    line.append(contentIcon(expanded ? "chevron.down" : "chevron.up", size: 12))
    toggle.content = line
    toggle.button.isEnabled = context.isEnabled
    toggle.button.describeContent("Plan, \(progress)")
    let value = expanded ? "Expanded" : "Collapsed"
    let hint = expanded ? "Hides the plan steps" : "Shows the plan steps"
    #if os(macOS)
      toggle.button.setAccessibilityValue(value)
      toggle.button.setAccessibilityHelp(hint)
      toggle.button.toolTip = expanded ? "Hide the plan" : "Show the plan"
    #else
      toggle.button.accessibilityValue = value
      toggle.button.accessibilityHint = hint
    #endif
    divider.isHidden = !expanded
    steps.isHidden = !expanded
    if expanded { updateChecklist() }
    invalidateMeasurement()
  }

  private func updateChecklist() {
    let checklist = PlanChecklist(
      todos: todos, maxHeight: 240,
      horizontalInset: Theme.Spacing.medium, verticalInset: Theme.Spacing.medium)
    if let control = steps.content as? BoundControl<PlanChecklist> {
      control.apply(checklist, in: context)
    } else {
      steps.content = checklist.makeView(in: context)
    }
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? Theme.transcriptWidth, Theme.transcriptWidth)
    return stack.preferredSize(in: .init(width: width))
  }

  override func arrange(in rect: CGRect) {
    let width = min(rect.width, Theme.transcriptWidth)
    let height = stack.preferredSize(in: .init(width: width)).height
    stack.place(in: CGRect(x: rect.midX - width / 2, y: 0, width: width, height: height))
  }
}

/// A neutral gauge. Only a nearly full budget uses the warning color.
struct ProgressRing {
  let fraction: Double
  var size: CGFloat = 18
  var warnsNearFull = false

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stroke: NativeColor
    if warnsNearFull && fraction > 0.85 {
      stroke = Theme.warning.resolve(in: context)
    } else {
      stroke = fraction >= 1 ? Theme.running.resolve(in: context) : .secondaryText
    }
    let view = NativeLayoutView(frame: .zero)
    #if os(macOS)
      view.wantsLayer = true
      let layer = view.layer
    #else
      let layer: CALayer? = view.layer
      view.isUserInteractionEnabled = false
    #endif
    let circle = CGMutablePath()
    circle.addArc(
      center: CGPoint(x: size / 2, y: size / 2), radius: max(0, size / 2 - 1.25),
      startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
    let track = CAShapeLayer()
    track.path = circle
    track.lineWidth = 2.5
    track.fillColor = nil
    track.strokeColor =
      NativeColor.secondaryText.resolved(in: context).withAlphaComponent(0.25).cgColor
    layer?.addSublayer(track)
    let progress = CAShapeLayer()
    progress.path = circle
    progress.strokeEnd = min(1, max(0, fraction))
    progress.lineWidth = track.lineWidth
    progress.lineCap = .round
    progress.fillColor = nil
    progress.strokeColor = stroke.resolved(in: context).cgColor
    layer?.addSublayer(progress)
    return SizedContent(view, width: size, height: size)
  }
}
