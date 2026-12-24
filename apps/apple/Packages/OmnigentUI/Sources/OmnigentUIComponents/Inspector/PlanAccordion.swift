public import OmnigentCoreFFI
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

// MARK: - PlanChecklist

#if os(macOS)
  typealias PlanChecklistScrollBase = InnerScrollView
#else
  typealias PlanChecklistScrollBase = UIScrollView
#endif

struct PlanChecklist {
  let todos: [SectionReading.Todo]
  let maxHeight: CGFloat
  let horizontalInset: CGFloat
  let verticalInset: CGFloat
}

#if os(macOS)
  extension PlanChecklist: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PlanChecklistScroll
    func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
    func refresh(_ view: PlanChecklistScroll, context: Context) {
      view.update(self, style: PlanChecklistStyle(context.environment))
    }
    func measure(
      _ proposal: ControlSizeLimit, control nsView: PlanChecklistScroll, context: Context
    )
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }
#else
  extension PlanChecklist: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = PlanChecklistScroll
    func makeControl(context: Context) -> PlanChecklistScroll { PlanChecklistScroll(frame: .zero) }
    func refresh(_ view: PlanChecklistScroll, context: Context) {
      view.update(self, style: PlanChecklistStyle(context.environment))
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiView: PlanChecklistScroll, context: Context
    )
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }
#endif

private final class PlanChecklistDocument: PlanChecklistViewBase {
  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif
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
    #if os(macOS)
      drawsBackground = false
      contentView.drawsBackground = false
      hasVerticalScroller = true
      autohidesScrollers = true
      horizontalScrollElasticity = .none
      documentView = document
    #else
      contentInsetAdjustmentBehavior = .never
      showsHorizontalScrollIndicator = false
      addSubview(document)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func update(_ checklist: PlanChecklist, style: PlanChecklistStyle) {
    let old = self.checklist
    let styleChanged = self.style != style
    self.checklist = checklist
    self.style = style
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
    for group in available.values {
      for (_, row) in group { row.removeFromSuperview() }
    }
    measurement = nil
    fittedSize = nil
    #if os(macOS)
      document.setAccessibilityChildren(rows)
      needsLayout = true
    #else
      document.accessibilityElements = rows
      setNeedsLayout()
    #endif
  }

  func size(at proposedWidth: CGFloat?) -> CGSize {
    let width =
      proposedWidth.flatMap { $0.isFinite ? max(0, $0) : nil }
      ?? rows.reduce(0) { max($0, $1.idealWidth) } + 2 * (checklist?.horizontalInset ?? 0)
    let total = documentHeight(at: width)
    return CGSize(width: width, height: min(total, checklist?.maxHeight ?? 0))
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

  #if os(macOS)
    override func layout() {
      super.layout()
      fit(to: contentView.bounds.size)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      fit(to: bounds.size)
    }
  #endif

  private func fit(to viewport: CGSize) {
    guard let checklist, viewport.width > 0, fittedSize != viewport else { return }
    fittedSize = viewport
    let height = documentHeight(at: viewport.width)
    let size = CGSize(width: viewport.width, height: height)
    let width = max(0, viewport.width - 2 * checklist.horizontalInset)
    var top = checklist.verticalInset
    for row in rows {
      let frame = CGRect(
        x: checklist.horizontalInset, y: top, width: width, height: row.height(at: width))
      if row.frame != frame { row.frame = frame }
      top = frame.maxY + Theme.Spacing.small
    }
    #if os(macOS)
      if document.frame.size != size { document.setFrameSize(size) }
    #else
      document.frame = CGRect(origin: .zero, size: size)
      contentSize = size
      isScrollEnabled = height > viewport.height
      let limit = max(0, height - viewport.height)
      if contentOffset.y > limit { contentOffset.y = limit }
    #endif
  }
}

// MARK: - PlanChecklistStep

#if os(macOS)
  typealias PlanChecklistViewBase = NSView
  typealias PlanSymbol = NSImage
#else
  typealias PlanChecklistViewBase = UIView
  typealias PlanSymbol = UIImage
#endif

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
    #if os(macOS)
      let size = NSFont.preferredFont(forTextStyle: .callout).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let size = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traits).pointSize
    #endif
    let bold = environment.legibilityWeight == .bold
    font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    activeFont = .systemFont(ofSize: size, weight: bold ? .bold : .medium)
    primary = NativeColor.primaryText.resolved(in: environment)
    secondary = NativeColor.secondaryText.resolved(in: environment)
    tertiary = MessageTextPlatform.labelColors(isDark: environment.colorScheme == .dark).tertiary
    completed = Theme.running.resolve(in: environment)
    rtl = environment.layoutDirection == .rightToLeft
  }
}

struct PlanStepAppearance {
  let attributes: [NSAttributedString.Key: Any]
  let symbol: PlanSymbol?
  let symbolWidth: CGFloat
  let rtl: Bool
  let accessibilityValue: String

  init(_ state: SectionReading.TodoState, style: PlanChecklistStyle) {
    let completed = state == .completed
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = style.rtl ? .right : .left
    var attributes: [NSAttributedString.Key: Any] = [
      .font: state == .inProgress ? style.activeFont : style.font,
      .foregroundColor: completed ? style.secondary : style.primary, .paragraphStyle: paragraph,
    ]
    if completed { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
    self.attributes = attributes
    rtl = style.rtl
    symbolWidth = ceil(style.font.pointSize)
    accessibilityValue = state.accessibilityValue
    let tint =
      completed ? style.completed : (state == .pending ? style.tertiary : style.primary)
    #if os(macOS)
      symbol = NSImage(systemSymbolName: state.symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint]))
    #else
      symbol = UIImage(systemName: state.symbolName)?.withTintColor(
        tint, renderingMode: .alwaysOriginal)
    #endif
  }
}

final class PlanChecklistStep: PlanChecklistViewBase {
  private var title = NSAttributedString(string: "")
  private var stepAppearance: PlanStepAppearance?
  private var measuredWidth: CGFloat?
  private var measuredHeight: CGFloat = 0
  private var naturalSize: CGSize?

  func configure(_ todo: SectionReading.Todo, appearance: PlanStepAppearance) {
    stepAppearance = appearance
    title = NSAttributedString(string: todo.text, attributes: appearance.attributes)
    measuredWidth = nil
    naturalSize = nil
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(todo.text)
      setAccessibilityValue(appearance.accessibilityValue)
      needsDisplay = true
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      accessibilityLabel = todo.text
      accessibilityValue = appearance.accessibilityValue
      setNeedsDisplay()
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    @objc var drawnText: String { title.string }
  #endif

  private var symbolWidth: CGFloat { stepAppearance?.symbolWidth ?? 0 }
  private var textStart: CGFloat { symbolWidth + Theme.Spacing.small }
  var idealWidth: CGFloat {
    if naturalSize == nil { naturalSize = title.size() }
    return textStart + ceil(naturalSize?.width ?? 0)
  }

  func height(at width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      let size = CGSize(width: max(1, width - textStart), height: .greatestFiniteMagnitude)
      let bounds = title.boundingRect(
        with: size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
      measuredHeight = max(symbolWidth + 1, ceil(bounds.height))
      measuredWidth = width
    }
    return measuredHeight
  }

  override func draw(_ rect: CGRect) {
    guard let appearance = stepAppearance else { return }
    let width = bounds.width
    let symbolFrame = CGRect(
      x: appearance.rtl ? width - symbolWidth : 0, y: 1, width: symbolWidth, height: symbolWidth)
    appearance.symbol?.draw(in: symbolFrame)
    let textFrame = CGRect(
      x: appearance.rtl ? 0 : textStart, y: 0, width: max(0, width - textStart),
      height: bounds.height)
    title.draw(with: textFrame, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
  }
}
