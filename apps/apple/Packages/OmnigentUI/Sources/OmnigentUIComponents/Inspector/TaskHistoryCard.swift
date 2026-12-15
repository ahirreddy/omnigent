import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias HistoryDocument = MacTaskHistoryDocument
  private typealias HistoryLabel = NSTextField
#else
  import UIKit
  private typealias HistoryDocument = MobileTaskHistoryDocument
  private typealias HistoryLabel = UILabel
#endif

/// The two task tables share measurement, indentation and the selectable goal text.
final class TaskHistoryCard: LoopingPlatformView {
  private let events = HistoryDocument()
  private let dependencies = HistoryLabel()
  private let empty = HistoryLabel()
  private let environment = TranscriptTableEnvironment()
  private var palette: MessageTextPalette?
  private lazy var prose = TranscriptSecondaryProse(environment: environment) { [weak self] in
    self?.palette
  }
  private struct Display: Equatable {
    let task: TaskRowState
    let style: InspectorTaskAppearance
    let context: NativeFont
    let locale: Locale
    let direction: InterfaceDirection
    let scale: CGFloat
    let code: MessageCodeFont
  }

  private var display: Display?
  private var lastWidth: CGFloat?
  private var goal: String?
  private var rtl = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = Theme.Radius.small
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    #else
      layer.cornerRadius = Theme.Radius.small
      shouldGroupAccessibilityChildren = true
    #endif
    for label in [dependencies, empty] {
      #if os(macOS)
        label.isEditable = false
        label.isBordered = false
        label.drawsBackground = false
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
      #else
        label.numberOfLines = 0
      #endif
      label.lineBreakMode = .byWordWrapping
      addSubview(label)
    }
    addSubview(events)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  #if os(macOS)
    override var isFlipped: Bool { true }
  #endif
  private var formattedGoal: NativeLayoutView?
  var heightChanged: ((CGFloat) -> Void)?

  func updateFormattedGoal(_ row: TaskRowState?, environment: NativeViewContext) {
    guard let row, let text = row.goal else {
      if formattedGoal != nil { display = nil }
      formattedGoal?.removeFromSuperview()
      formattedGoal = nil
      return
    }
    let goal = StepDescription(text: text)
    if let formattedGoal, display?.task.id == row.id {
      goal.update(formattedGoal, in: environment)
    } else {
      display = nil
      formattedGoal?.removeFromSuperview()
      let content = goal.makeView(in: environment)
      content.sizeDidChange = { [weak self] in self?.goalResized() }
      formattedGoal = content
      addSubview(content)
    }
  }

  private func goalResized() {
    guard let width = lastWidth, formattedGoal != nil else { return }
    lastWidth = nil
    heightChanged?(width)
  }

  @discardableResult
  func show(_ row: TaskRowState, environment values: NativeViewContext) -> Bool {
    environment.values = values
    let next = Display(
      task: row, style: InspectorTaskAppearance(values, expanded: true, flashed: false),
      context: values.font(.caption1), locale: values.locale,
      direction: values.layoutDirection,
      scale: values.displayScale, code: MessageCodeFont())
    guard display != next else { return false }
    display = next
    lastWidth = nil
    rtl = values.layoutDirection == .rightToLeft
    goal = row.goal.flatMap { $0.isEmpty ? nil : $0 }
    events.show(row.history, environment: values)
    events.isHidden = row.history.isEmpty
    empty.isHidden = !events.isHidden
    dependencies.isHidden = row.dependsOn.isEmpty
    let label = String(localized: "\(row.name) history")
    let color = ThemeColor.primary.resolve(in: values).withAlphaComponent(0.055)
    if formattedGoal != nil { goal = nil }
    #if os(macOS)
      setAccessibilityLabel(label)
      layer?.backgroundColor = color.cgColor
    #else
      accessibilityLabel = label
      backgroundColor = color
    #endif
    if !dependencies.isHidden {
      let names = TaskTimes.names(row.dependsOn)
      set(dependencies, text: String(localized: "After \(names)"), emphasized: names, in: values)
    }
    if !empty.isHidden {
      set(empty, text: String(localized: "Nothing recorded yet."), in: values)
    }
    updateGoal(in: values, code: next.code)
    return true
  }

  private func updateGoal(in values: NativeViewContext, code: MessageCodeFont) {
    if goal != nil {
      var reading = values
      #if os(macOS)
        reading.typeRamp = TypeRamp(body: 11)
      #else
        let traits = UITraitCollection(
          preferredContentSizeCategory: values.dynamicTypeSize.category)
        let size = UIFontMetrics(forTextStyle: .body).scaledValue(for: 13, compatibleWith: traits)
        reading.typeRamp = TypeRamp(body: size, usesCompactLeading: values.hasDeviceHinge)
      #endif
      let style = MessageTextStyle(environment: reading, code: code)
      if palette?.style != style { palette = MessageTextPalette(style) }
    } else {
      prose.close()
    }
  }

  private func set(
    _ label: HistoryLabel, text: String, emphasized: String? = nil, in values: NativeViewContext
  ) {
    let font = values.font(.caption1)
    let value = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: font, .foregroundColor: Theme.secondary.resolve(in: values),
      ])
    if let emphasized, let range = text.range(of: emphasized, options: .backwards) {
      value.addAttribute(
        .foregroundColor, value: ThemeColor.primary.resolve(in: values),
        range: NSRange(range, in: text))
    }
    #if os(macOS)
      if label.attributedStringValue != value { label.attributedStringValue = value }
      label.alignment = rtl ? .right : .left
    #else
      if label.attributedText != value { label.attributedText = value }
      label.textAlignment = rtl ? .right : .left
    #endif
  }

  @discardableResult
  func place(width: CGFloat) -> CGFloat {
    let inset = Theme.Spacing.medium
    let gap = Theme.Spacing.small
    guard width != lastWidth else { return frame.height + gap }
    lastWidth = width
    let indent = min(30, max(0, width - 4 * inset - 40))
    let available = max(1, width - 4 * inset - indent)
    var top = inset
    func position(_ label: HistoryLabel) {
      let size = CGSize(width: available, height: .greatestFiniteMagnitude)
      #if os(macOS)
        let height = label.cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0
      #else
        let height = label.sizeThatFits(size).height
      #endif
      label.frame = CGRect(x: inset, y: top, width: available, height: ceil(height))
      top = label.frame.maxY
    }
    if !dependencies.isHidden {
      position(dependencies)
      top += gap
    }
    if let formattedGoal {
      let height = ceil(formattedGoal.preferredSize(in: .init(width: available)).height)
      formattedGoal.place(in: CGRect(x: inset, y: top, width: available, height: height))
      top += height + gap
    }
    if let goal,
      let height = prose.show(
        goal, streaming: false, in: self, at: CGPoint(x: inset, y: top), width: available)
    {
      top += height + gap
    }
    if events.isHidden {
      position(empty)
    } else {
      #if os(macOS)
        let height = events.layoutLines(width: available).height
      #else
        let height = events.content.geometry(width: available).height
      #endif
      events.frame = CGRect(x: inset, y: top, width: available, height: height)
      top = events.frame.maxY
    }
    updateAccessibility()
    frame = CGRect(
      x: rtl ? inset : inset + indent, y: 0, width: available + 2 * inset, height: top + inset)
    return frame.height + gap
  }

  private func updateAccessibility() {
    let elements: [LoopingPlatformView?] = [
      dependencies, formattedGoal ?? prose.textView, empty, events,
    ]
    let children = elements.compactMap { $0 }.filter { !$0.isHidden }
    #if os(macOS)
      prose.textView?.setAccessibilityIdentifier("tasks-step-description")
      setAccessibilityChildren(children)
    #else
      prose.textView?.accessibilityIdentifier = "tasks-step-description"
      accessibilityElements = children
    #endif
  }
}
