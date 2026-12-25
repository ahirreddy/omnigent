public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  typealias PlanChecklistScrollBase = InnerScrollView
#else
  public import UIKit
  typealias PlanChecklistScrollBase = UIScrollView
#endif

/// A collapsible checklist that keeps the current step above the composer.
public struct PlanAccordion {
  private let section: EventSection

  /// Reads plan steps from a transcript event section.
  public init(section: EventSection) { self.section = section }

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
    self?.expanded.toggle()
    self?.refresh()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("plan-accordion")
    toggle.button.identify("plan-accordion-toggle")
    card.setViews([toggle, divider, steps])
    stack.append(card)
    addSubview(stack)
  }

  func show(_ todos: [SectionReading.Todo], in context: NativeViewContext) {
    (self.todos, self.context) = (todos, context)
    let margin: CGFloat = context.layoutWidth == .compact ? 10 : 16
    stack.insets = .init(top: Theme.Spacing.small, leading: margin, trailing: margin)
    card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.large)
    refresh()
  }

  private func refresh() {
    let done = todos.count { $0.state == .completed }
    let progress = "\(done) of \(todos.count) done"
    let text = NativeStack(
      spacing: 1,
      views: [contentLabel("Plan · \(progress)", font: context.font(.callout, weight: .semibold))])
    if !expanded, let step = todos.first(where: { $0.state == .inProgress }) {
      text.append(
        contentLabel(step.text, font: context.font(.caption1), color: .secondaryText, lines: 1))
    }
    let line = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small),
      views: [
        ProgressRing(fraction: todos.isEmpty ? 0 : Double(done) / Double(todos.count))
          .makeView(in: context)
      ])
    line.append(text, share: 1)
    line.append(contentIcon(expanded ? "chevron.down" : "chevron.up", size: 12))
    (toggle.content, toggle.button.isEnabled) = (line, context.isEnabled)
    toggle.button.configureAccessibility(
      label: "Plan, \(progress)", value: expanded ? "Expanded" : "Collapsed",
      help: expanded ? "Hides the plan steps" : "Shows the plan steps")
    toggle.button.setToolTip(expanded ? "Hide the plan" : "Show the plan")
    (divider.isHidden, steps.isHidden) = (!expanded, !expanded)
    if expanded {
      steps.mount(
        PlanChecklist(
          todos: todos, maxHeight: 240, horizontalInset: Theme.Spacing.medium,
          verticalInset: Theme.Spacing.medium), in: context)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = min(limit.width ?? Theme.transcriptWidth, Theme.transcriptWidth)
    return stack.preferredSize(in: .init(width: width))
  }

  override func arrange(in rect: CGRect) {
    let width = min(rect.width, Theme.transcriptWidth)
    let height = stack.preferredSize(in: .init(width: width)).height
    stack.place(x: rect.midX - width / 2, y: 0, width: width, height: height)
  }
}

struct ProgressRing {
  let fraction: Double
  var size: CGFloat = 18
  var warnsNearFull = false

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let stroke: NativeColor =
      warnsNearFull && fraction > 0.85
      ? Theme.warning.resolve(in: context)
      : (fraction >= 1 ? Theme.running.resolve(in: context) : .secondaryText)
    let view = NativeLayoutView(frame: .zero)
    view.setInteractionEnabled(false)
    let circle = CGMutablePath()
    circle.addArc(
      center: CGPoint(x: size / 2, y: size / 2), radius: max(0, size / 2 - 1.25),
      startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
    func ring(_ end: CGFloat, _ color: CGColor, round: Bool) -> CAShapeLayer {
      let layer = CAShapeLayer()
      (layer.path, layer.lineWidth, layer.fillColor, layer.strokeColor, layer.strokeEnd) = (
        circle, 2.5, nil, color, end
      )
      if round { layer.lineCap = .round }
      return layer
    }
    let trackColor = NativeColor.secondaryText.resolved(in: context).withAlphaComponent(0.25)
    view.addOverlayLayer(ring(1, trackColor.cgColor, round: false))
    view.addOverlayLayer(
      ring(min(1, max(0, fraction)), stroke.resolved(in: context).cgColor, round: true))
    return SizedContent(view, width: size, height: size)
  }
}

// MARK: - PlanChecklist

struct PlanChecklist {
  let todos: [SectionReading.Todo]
  let maxHeight: CGFloat
  let horizontalInset: CGFloat
  let verticalInset: CGFloat
}

extension PlanChecklist: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = PlanChecklistScroll
  func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
  func refresh(_ view: PlanChecklistScroll, context: Context) {
    view.update(self, style: PlanChecklistStyle(context.environment))
  }
  func measure(_ proposal: ControlSizeLimit, control view: PlanChecklistScroll, context: Context)
    -> CGSize?
  { view.size(at: proposal.width) }
}

private final class PlanChecklistDocument: NativeLayoutView {
  override func arrange(in rect: CGRect) {}
}

final class PlanChecklistScroll: PlanChecklistScrollBase {
  private let document = PlanChecklistDocument(frame: .zero)
  private var checklist: PlanChecklist?
  private var style: PlanChecklistStyle?
  private var appearances: [SectionReading.TodoState: PlanStepAppearance] = [:]
  private(set) var rows: [PlanChecklistStep] = []
  private var fittedSize: CGSize?
  private var measurement: (width: CGFloat, height: CGFloat)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupScroller()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  #if os(macOS)
    private func setupScroller() {
      (drawsBackground, contentView.drawsBackground) = (false, false)
      (hasVerticalScroller, autohidesScrollers, horizontalScrollElasticity) = (true, true, .none)
      documentView = document
    }

    override func layout() {
      super.layout()
      fit(to: contentView.bounds.size)
    }

    private func applyDocumentSize(_ size: CGSize, viewport: CGSize) {
      if document.frame.size != size { document.setFrameSize(size) }
    }
  #else
    private func setupScroller() {
      (contentInsetAdjustmentBehavior, showsHorizontalScrollIndicator) = (.never, false)
      addSubview(document)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      fit(to: bounds.size)
    }

    private func applyDocumentSize(_ size: CGSize, viewport: CGSize) {
      (document.frame, contentSize, isScrollEnabled) = (
        CGRect(origin: .zero, size: size), size, size.height > viewport.height
      )
      let limit = max(0, size.height - viewport.height)
      if contentOffset.y > limit { contentOffset.y = limit }
    }
  #endif

  func update(_ checklist: PlanChecklist, style: PlanChecklistStyle) {
    let (old, styleChanged) = (self.checklist, self.style != style)
    (self.checklist, self.style) = (checklist, style)
    guard
      old?.todos != checklist.todos || styleChanged
        || old?.horizontalInset != checklist.horizontalInset
        || old?.verticalInset != checklist.verticalInset || old?.maxHeight != checklist.maxHeight
    else { return }
    var available = Dictionary(grouping: zip(old?.todos ?? [], rows).reversed(), by: { $0.0.id })
    if styleChanged { appearances.removeAll(keepingCapacity: true) }
    rows = checklist.todos.map { todo in
      let match = available[todo.id]?.popLast()
      let row = match?.1 ?? PlanChecklistStep(frame: .zero)
      if styleChanged || match?.0 != todo {
        let appearance = appearances[todo.state] ?? PlanStepAppearance(todo.state, style: style)
        appearances[todo.state] = appearance
        row.configure(todo, appearance: appearance)
      }
      if match == nil { document.addSubview(row) }
      return row
    }
    for group in available.values { for (_, row) in group { row.removeFromSuperview() } }
    (measurement, fittedSize) = (nil, nil)
    document.setAccessibleElements(rows)
    requestLayout()
  }

  func size(at proposedWidth: CGFloat?) -> CGSize {
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? rows.reduce(0) { max($0, $1.idealWidth) } + 2 * (checklist?.horizontalInset ?? 0)
    return CGSize(width: width, height: min(documentHeight(at: width), checklist?.maxHeight ?? 0))
  }

  private func documentHeight(at width: CGFloat) -> CGFloat {
    if let measurement, measurement.width == width { return measurement.height }
    guard let checklist else { return 0 }
    let rowWidth = max(0, width - 2 * checklist.horizontalInset)
    let gaps = CGFloat(max(0, rows.count - 1)) * Theme.Spacing.small
    let height = rows.reduce(2 * checklist.verticalInset + gaps) { $0 + $1.height(at: rowWidth) }
    measurement = (width, height)
    return height
  }

  private func fit(to viewport: CGSize) {
    guard let checklist, viewport.width > 0, fittedSize != viewport else { return }
    fittedSize = viewport
    let size = CGSize(width: viewport.width, height: documentHeight(at: viewport.width))
    let width = max(0, viewport.width - 2 * checklist.horizontalInset)
    var top = checklist.verticalInset
    for row in rows {
      let frame = CGRect(
        x: checklist.horizontalInset, y: top, width: width, height: row.height(at: width))
      row.place(in: frame)
      top = frame.maxY + Theme.Spacing.small
    }
    applyDocumentSize(size, viewport: viewport)
  }
}

// MARK: - PlanChecklistStep

extension SectionReading.TodoState {
  var accessibilityValue: String {
    switch self {
    case .completed: String(localized: "Done")
    case .inProgress: String(localized: "In progress")
    case .pending: String(localized: "Not started")
    }
  }

  var symbolName: String {
    switch self {
    case .completed: "checkmark.circle.fill"
    case .inProgress: "circle.dotted.circle"
    case .pending: "circle"
    }
  }
}

struct PlanChecklistStyle: Equatable {
  let font: PlatformFont
  let activeFont: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let tertiary: PlatformColor
  let completed: PlatformColor
  let rtl: Bool

  init(_ environment: NativeViewContext) {
    let (size, bold) = (
      environment.font(.callout).pointSize, environment.legibilityWeight == .bold
    )
    (font, activeFont) = (
      .systemFont(ofSize: size, weight: bold ? .semibold : .regular),
      .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    )
    (primary, secondary, tertiary, completed, rtl) = (
      NativeColor.primaryText.resolved(in: environment),
      NativeColor.secondaryText.resolved(in: environment),
      MessageTextPlatform.labelColors(isDark: environment.colorScheme == .dark).tertiary,
      Theme.running.resolve(in: environment), environment.isRightToLeft
    )
  }
}

struct PlanStepAppearance {
  let attributes: [NSAttributedString.Key: Any]
  let symbol: NativeImage?
  let symbolWidth: CGFloat
  let rtl: Bool
  let accessibilityValue: String

  init(_ state: SectionReading.TodoState, style: PlanChecklistStyle) {
    let completed = state == .completed
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = style.rtl ? .right : .left
    var attributes: [NSAttributedString.Key: Any] = [
      .font: state == .inProgress ? style.activeFont : style.font,
      .foregroundColor: completed ? style.secondary : style.primary,
      .paragraphStyle: paragraph,
    ]
    if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    (self.attributes, rtl, symbolWidth, accessibilityValue) = (
      attributes, style.rtl, ceil(style.font.pointSize), state.accessibilityValue
    )
    let tint = completed ? style.completed : (state == .pending ? style.tertiary : style.primary)
    symbol = NativeImage.symbol(state.symbolName, pointSize: style.font.pointSize, tint: tint)
  }
}

final class PlanChecklistStep: NativeLayoutView {
  private var title = NSAttributedString(string: "")
  private var stepAppearance: PlanStepAppearance?
  private var measuredWidth: CGFloat?
  private var measuredHeight: CGFloat = 0
  private var naturalSize: CGSize?

  @objc var drawnText: String { title.string }

  func configure(_ todo: SectionReading.Todo, appearance: PlanStepAppearance) {
    stepAppearance = appearance
    title = NSAttributedString(string: todo.text, attributes: appearance.attributes)
    (measuredWidth, naturalSize) = (nil, nil)
    makeTransparentDrawing(redraw: true)
    configureAccessibility(
      label: todo.text, value: appearance.accessibilityValue, role: .staticText, isElement: true)
    setNeedsRedraw()
  }

  private var symbolWidth: CGFloat { stepAppearance?.symbolWidth ?? 0 }
  private var textStart: CGFloat { symbolWidth + Theme.Spacing.small }

  var idealWidth: CGFloat {
    if naturalSize == nil { naturalSize = title.size() }
    return textStart + ceil(naturalSize?.width ?? 0)
  }

  func height(at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      let rect = title.boundingRect(
        with: CGSize(width: max(1, width - textStart), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      (measuredHeight, measuredWidth) = (max(symbolWidth + 1, ceil(rect.height)), width)
    }
    return measuredHeight
  }

  override func draw(_ rect: CGRect) {
    guard let appearance = stepAppearance else { return }
    let width = bounds.width
    appearance.symbol?.draw(
      in: CGRect(
        x: appearance.rtl ? width - symbolWidth : 0, y: 1, width: symbolWidth, height: symbolWidth))
    title.draw(
      with: CGRect(
        x: appearance.rtl ? 0 : textStart, y: 0, width: max(0, width - textStart),
        height: bounds.height),
      options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
