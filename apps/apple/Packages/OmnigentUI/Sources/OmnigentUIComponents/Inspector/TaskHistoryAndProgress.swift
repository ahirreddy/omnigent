import CoreGraphics
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct TaskHeaderPresentation: Equatable {
  enum Run: Equatable { case none, stop, stopping, resume }

  let planName: String?
  let updatedAt: Date?
  let run: Run
  let showsGraph: Bool
  let showsSave: Bool
  let saveDisabledReason: String?
  private let title: String
  private let counts: [TaskCountLine]
  private let paused: String?

  init(_ source: InspectorTaskList) {
    let list = source.list
    planName = list.planName
    updatedAt = list.updatedDate
    title = list.summary
    counts = list.counts
    paused = list.paused
    let showsControls = planName != nil || updatedAt != nil
    showsGraph = showsControls && source.content.graph != nil
    showsSave = showsControls && source.content.saveAsWorkflow != nil
    saveDisabledReason = source.content.saveAsWorkflow?.disabledReason
    if !showsControls {
      run = .none
    } else if list.isStopping {
      run = .stopping
    } else if list.canStop {
      run = .stop
    } else if list.canContinue {
      run = .resume
    } else {
      run = .none
    }
  }

  func summary(in environment: NativeViewContext) -> NSAttributedString {
    let context = environment
    let regular = context.font(.callout)
    let medium = context.font(.callout, weight: .medium)
    func part(_ text: String, _ tint: ThemeColor, font: PlatformFont) -> NSAttributedString {
      NSAttributedString(
        string: text,
        attributes: [
          .font: font, .foregroundColor: tint.resolve(in: environment),
        ])
    }
    let result = NSMutableAttributedString(attributedString: part(title, .primary, font: medium))
    let separator = part(" · ", Theme.secondary, font: regular)
    for count in counts {
      result.append(separator)
      result.append(part(count.text, TaskStyle.tint(count.state), font: medium))
    }
    if let paused {
      result.append(separator)
      result.append(part(paused, Theme.secondary, font: regular))
    }
    return result
  }
}

extension InspectorTaskList {
  var header: TaskHeaderPresentation { TaskHeaderPresentation(self) }

  var progress: TaskProgressStrip {
    TaskProgressStrip(
      segments: list.rows.map(TaskProgressSegment.init), prefix: "tasks-segment", open: select)
  }

  func performRun(_ action: TaskHeaderPresentation.Run) {
    guard header.run == action else { return }
    switch action {
    case .stop: content.stop()
    case .resume: content.continuePlan()
    case .none, .stopping: break
    }
  }
}

final class TaskHeaderClock {
  var changed: (String?) -> Void = { _ in }
  private var timer: Timer?
  private var date: Date?
  private var label: String?

  isolated deinit { timer?.invalidate() }

  func update(_ updatedAt: Date?, visible: Bool) {
    let scheduled = visible && updatedAt != nil
    guard updatedAt != date || scheduled != (timer != nil) else { return }
    date = updatedAt
    refresh()
    if !scheduled {
      timer?.invalidate()
      timer = nil
    } else if timer == nil {
      let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.refresh() }
      }
      timer.tolerance = 3
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }

  private func refresh() {
    let next = date.map { String(localized: "Updated \(TaskTimes.ago($0, now: .now))") }
    guard label != next else { return }
    label = next
    changed(next)
  }
}

// MARK: - TaskHistoryCard

#if os(macOS)
  private typealias HistoryDocument = MacTaskHistoryDocument
  private typealias HistoryLabel = NSTextField
#else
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

// MARK: - TaskHistoryEventLayout

/// Measures a task's history for its parent scroll view. Reused text retains its width measurements.
final class TaskHistoryEventLayout {
  struct Geometry {
    var frames: [CGRect]
    var height: CGFloat

    func firstVisible(at offset: CGFloat) -> Int {
      var lower = 0
      var upper = frames.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if frames[middle].maxY <= offset { lower = middle + 1 } else { upper = middle }
      }
      return lower
    }
  }

  struct Columns {
    let dot: CGRect
    let label: CGRect
    let time: CGRect
  }

  func columns(for line: Line, in frame: CGRect, rtl: Bool) -> Columns {
    func directed(_ rect: CGRect) -> CGRect {
      rtl
        ? CGRect(x: frame.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
        : rect
    }
    let gap = Theme.Spacing.small
    let time = CGRect(
      x: stacked ? 6 + gap : frame.maxX - line.timeWidth,
      y: stacked ? frame.maxY - lineHeight : frame.minY,
      width: line.timeWidth, height: lineHeight)
    let label = CGRect(
      x: 6 + gap, y: frame.minY,
      width: max(0, frame.width - 6 - 2 * gap - (stacked ? 0 : time.width)),
      height: frame.height - (stacked ? lineHeight + gap : 0))
    let dot = CGRect(x: 0, y: frame.minY + ceil(font.ascender) - 6, width: 6, height: 6)
    return Columns(dot: directed(dot), label: directed(label), time: directed(time))
  }

  final class Line {
    let entry: TaskHistoryLine
    let text: NSAttributedString
    let time: NSAttributedString
    let timeWidth: CGFloat
    let tint: PlatformColor
    private var heights = BoundedCache<CGFloat, CGFloat>(limit: 3)

    init(_ entry: TaskHistoryLine, layout: TaskHistoryEventLayout, environment: NativeViewContext) {
      self.entry = entry
      let label = NSMutableAttributedString(
        string: entry.label,
        attributes: [
          .font: layout.font, .foregroundColor: layout.primary,
        ])
      label.append(
        NSAttributedString(
          string: entry.detailSuffix,
          attributes: [
            .font: layout.font, .foregroundColor: layout.secondary,
          ]))
      text = label
      time = NSAttributedString(
        string: entry.timeText,
        attributes: [
          .font: layout.timeFont, .foregroundColor: layout.secondary,
        ])
      timeWidth = ceil(time.size().width)
      tint = TaskStyle.segment(entry.state).resolve(in: environment)
    }

    func messageHeight(width: CGFloat) -> CGFloat {
      heights.value(for: width) {
        ceil(
          text.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil
          ).height)
      }
    }
  }

  private(set) var font = PlatformFont.preferredFont(forTextStyle: .caption1)
  private var timeFont = PlatformFont.preferredFont(forTextStyle: .caption1)
  private var primary = PlatformColor.clear
  private var secondary = PlatformColor.clear
  private(set) var lines: [Line] = []
  private(set) var restart = NSAttributedString()
  private(set) var stacked = false
  private var previousStyle: InspectorTaskAppearance?
  private var weight: InterfaceTextWeight?
  private var locale: Locale?
  private var layouts = BoundedCache<CGFloat, Geometry>(limit: 4)
  private var entries: [TaskHistoryLine] = []
  var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }

  func update(_ next: [TaskHistoryLine], environment: NativeViewContext) -> Bool {
    let style = InspectorTaskAppearance(environment, expanded: true, flashed: false)
    let ink = ThemeColor.primary.resolve(in: environment)
    let muted = Theme.secondary.resolve(in: environment)
    let restyle =
      style != previousStyle || weight != environment.legibilityWeight
      || primary != ink || secondary != muted || environment.locale != locale
    guard restyle || entries != next else { return false }
    if restyle {
      previousStyle = style
      primary = ink
      secondary = muted
      locale = environment.locale
      weight = environment.legibilityWeight
      updateFonts(environment)
    }
    let previous = lines
    lines = next.enumerated().map { index, entry in
      if !restyle, previous.indices.contains(index), previous[index].entry == entry {
        return previous[index]
      }
      return Line(entry, layout: self, environment: environment)
    }
    entries = next
    layouts = BoundedCache(limit: 4)
    return true
  }

  private func updateFonts(_ environment: NativeViewContext) {
    #if os(macOS)
      let context = environment
      font = context.font(.caption1)
      let separatorFont = context.font(.caption2)
      let timeWeight: NSFont.Weight = environment.legibilityWeight == .bold ? .bold : .regular
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let bold = environment.legibilityWeight == .bold
      font = bold ? .boldSystemFont(ofSize: caption.pointSize) : caption
      let timeWeight = bold ? UIFont.Weight.bold : .regular
      let separatorFont = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
    #endif
    stacked = environment.dynamicTypeSize.isAccessibilitySize
    timeFont = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: timeWeight)
    restart = NSAttributedString(
      string: String(localized: "Restarted", locale: environment.locale),
      attributes: [.font: separatorFont, .foregroundColor: secondary])
  }

  func geometry(width: CGFloat) -> Geometry {
    layouts.value(for: width) {
      var frames: [CGRect] = []
      var top: CGFloat = 0
      let gap = Theme.Spacing.small
      let separatorHeight = ceil(restart.size().height)
      let height = lineHeight
      for line in lines {
        if line.entry.restarted { top += separatorHeight + gap }
        let labelWidth = max(1, width - 6 - 2 * gap - (stacked ? 0 : line.timeWidth))
        let body = max(height, line.messageHeight(width: labelWidth))
        let rowHeight = body + (stacked ? height + gap : 0)
        frames.append(CGRect(x: 0, y: top, width: width, height: rowHeight))
        top += rowHeight + gap
      }
      return Geometry(frames: frames, height: max(0, top - gap))
    }
  }
}

// MARK: - TaskProgressStrip

#if os(macOS)
  private typealias TaskStrip = MacTaskProgressStrip
#else
  private typealias TaskStrip = MobileTaskProgressStrip
#endif

struct TaskProgressSegment: Identifiable, Equatable {
  let id: String
  let number: Int
  let name: String
  let state: TaskState
  let stateLabel: String?
  let action: TaskMenuItem?

  init(_ task: TaskRowState) {
    id = task.id
    number = Int(task.number)
    name = task.name
    state = task.state
    stateLabel = task.stateLabel
    action = nil
  }

  init(_ step: WorkflowStepState) {
    id = step.id
    number = step.number
    name = step.name
    state = step.state ?? .waiting
    stateLabel = nil
    action = step.action
  }

  var label: String { "Task \(number), \(name)" + (stateLabel.map { ": \($0)" } ?? "") }

  func help(count: Int) -> String {
    "Task \(number) of \(count): \(name)" + (stateLabel.map { " · \($0)" } ?? "")
  }
}

struct TaskProgressStrip {
  let segments: [TaskProgressSegment]
  let prefix: String
  let open: (String) -> Void
  var perform: ((String, TaskMenuAction) -> Void)?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let strip = TaskStrip(source: self).makeView(in: context)
    return SizedContent(strip, height: 14)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    let strip = (view as? SizedContent)?.content as? BoundControl<TaskStrip>
    strip?.apply(TaskStrip(source: self), in: context)
  }

  var gap: CGFloat { segments.count > 16 ? 1 : 3 }

  func frame(at index: Int, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
    let count = CGFloat(segments.count)
    guard count > 0 else { return .zero }
    let gap = min(gap, bounds.width / (2 * count))
    let width = (bounds.width - (count - 1) * gap) / count
    let offset = CGFloat(index) * (width + gap)
    return CGRect(
      x: rightToLeft ? bounds.maxX - offset - width : bounds.minX + offset, y: bounds.minY,
      width: width, height: bounds.height)
  }
}
