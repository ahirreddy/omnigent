import CoreGraphics
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct TaskHeaderPresentation: Equatable {
  enum Run: Equatable {
    case none
    case stop
    case stopping
    case resume
  }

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
    (planName, updatedAt, title, counts, paused) = (
      list.planName, list.updatedDate, list.summary, list.counts, list.paused
    )
    let controls = planName != nil || updatedAt != nil
    (showsGraph, showsSave, saveDisabledReason) = (
      controls && source.content.graph != nil, controls && source.content.saveAsWorkflow != nil,
      source.content.saveAsWorkflow?.disabledReason
    )
    run =
      !controls
      ? .none
      : (list.isStopping
        ? .stopping : (list.canStop ? .stop : (list.canContinue ? .resume : .none)))
  }

  func summary(in environment: NativeViewContext) -> NSAttributedString {
    let (regular, medium) = (
      environment.font(.callout), environment.font(.callout, weight: .medium)
    )
    func part(_ text: String, _ tint: ThemeColor, font: PlatformFont) -> NSAttributedString {
      NSAttributedString(
        string: text, attributes: [.font: font, .foregroundColor: tint.resolve(in: environment)])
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
    if action == .stop { content.stop() } else if action == .resume { content.continuePlan() }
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
      timer = makeMainTimer(interval: 30) { [weak self] in self?.refresh() }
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

final class TaskHistoryCard: NativeLayoutView {
  private let events = TaskHistoryDocument()
  private let dependencies = NativeLabel()
  private let empty = NativeLabel()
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
  private var formattedGoal: NativeLayoutView?
  var heightChanged: ((CGFloat) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    configureSemanticGroup()
    addSubviews([dependencies, empty, events])
  }

  func updateFormattedGoal(_ row: TaskRowState?, environment: NativeViewContext) {
    guard let row, let text = row.goal else {
      if formattedGoal != nil { display = nil }
      formattedGoal?.removeFromSuperview()
      formattedGoal = nil
      return
    }
    let description = StepDescription(text: text)
    if let formattedGoal, display?.task.id == row.id {
      description.update(formattedGoal, in: environment)
    } else {
      display = nil
      formattedGoal?.removeFromSuperview()
      let content = description.makeView(in: environment)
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
      context: values.font(.caption1), locale: values.locale, direction: values.layoutDirection,
      scale: values.displayScale, code: MessageCodeFont())
    guard display != next else { return false }
    (display, lastWidth, rtl) = (next, nil, values.layoutDirection == .rightToLeft)
    goal = formattedGoal == nil ? row.goal.flatMap { $0.isEmpty ? nil : $0 } : nil
    events.show(row.history, environment: values)
    (events.isHidden, empty.isHidden, dependencies.isHidden) = (
      row.history.isEmpty, !row.history.isEmpty, row.dependsOn.isEmpty
    )
    configureAccessibility(label: String(localized: "\(row.name) history"))
    setSurface(
      background: ThemeColor.primary.resolve(in: values).withAlphaComponent(0.055),
      cornerRadius: Theme.Radius.small)
    if !dependencies.isHidden {
      let names = TaskTimes.names(row.dependsOn)
      set(dependencies, text: String(localized: "After \(names)"), emphasized: names, in: values)
    }
    if !empty.isHidden {
      set(empty, text: String(localized: "Nothing recorded yet."), in: values)
    }
    if goal != nil {
      let style = MessageTextStyle(
        environment: StepDescription.compactContext(values), code: next.code)
      if palette?.style != style { palette = MessageTextPalette(style) }
    } else {
      prose.close()
    }
    return true
  }

  private func set(
    _ label: NativeLabel, text: String, emphasized: String? = nil, in values: NativeViewContext
  ) {
    let value = NSMutableAttributedString(
      string: text,
      attributes: [
        .font: values.font(.caption1), .foregroundColor: Theme.secondary.resolve(in: values),
      ])
    if let emphasized, let range = text.range(of: emphasized, options: .backwards) {
      value.addAttribute(
        .foregroundColor, value: ThemeColor.primary.resolve(in: values),
        range: NSRange(range, in: text))
    }
    if label.attributedText != value { label.attributedText = value }
    label.align(rtl ? .right : .left)
  }

  @discardableResult
  func place(width: CGFloat) -> CGFloat {
    let (inset, gap) = (Theme.Spacing.medium, Theme.Spacing.small)
    guard width != lastWidth else { return frame.height + gap }
    lastWidth = width
    let indent = min(30, max(0, width - 4 * inset - 40))
    let available = max(1, width - 4 * inset - indent)
    var top = inset
    func position(_ label: NativeLabel) {
      let height = label.height(for: available)
      label.place(x: inset, y: top, width: available, height: height)
      top += height
    }
    if !dependencies.isHidden {
      position(dependencies)
      top += gap
    }
    if let formattedGoal {
      let height = ceil(formattedGoal.preferredSize(in: .init(width: available)).height)
      formattedGoal.place(x: inset, y: top, width: available, height: height)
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
      let height = events.layoutLines(width: available).height
      events.place(x: inset, y: top, width: available, height: height)
      top += height
    }
    prose.textView?.identify("tasks-step-description")
    let candidates: [NativeView?] = [dependencies, formattedGoal ?? prose.textView, empty, events]
    setAccessibleElements(candidates.compactMap { $0 }.filter { !$0.isHidden })
    place(x: rtl ? inset : inset + indent, y: 0, width: available + 2 * inset, height: top + inset)
    return frame.height + gap
  }
}

// MARK: - TaskHistoryEventLayout

final class TaskHistoryEventLayout {
  struct Geometry {
    var frames: [CGRect]
    var height: CGFloat

    func firstVisible(at offset: CGFloat) -> Int {
      var (lower, upper) = (0, frames.count)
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
        string: entry.label, attributes: [.font: layout.font, .foregroundColor: layout.primary])
      label.append(
        NSAttributedString(
          string: entry.detailSuffix,
          attributes: [.font: layout.font, .foregroundColor: layout.secondary]))
      text = label
      time = NSAttributedString(
        string: entry.timeText,
        attributes: [.font: layout.timeFont, .foregroundColor: layout.secondary])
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
  var lineHeight: CGFloat { font.lineHeight }

  func columns(for line: Line, in frame: CGRect, rtl: Bool) -> Columns {
    let gap = Theme.Spacing.small
    let time = CGRect(
      x: stacked ? 6 + gap : frame.maxX - line.timeWidth,
      y: stacked ? frame.maxY - lineHeight : frame.minY, width: line.timeWidth, height: lineHeight)
    let label = CGRect(
      x: 6 + gap, y: frame.minY,
      width: max(0, frame.width - 6 - 2 * gap - (stacked ? 0 : time.width)),
      height: frame.height - (stacked ? lineHeight + gap : 0))
    let dot = CGRect(x: 0, y: frame.minY + ceil(font.ascender) - 6, width: 6, height: 6)
    return Columns(
      dot: directedFrame(dot, in: frame.width, rtl: rtl),
      label: directedFrame(label, in: frame.width, rtl: rtl),
      time: directedFrame(time, in: frame.width, rtl: rtl))
  }

  func update(_ next: [TaskHistoryLine], environment: NativeViewContext) -> Bool {
    let style = InspectorTaskAppearance(environment, expanded: true, flashed: false)
    let (ink, muted) = (
      ThemeColor.primary.resolve(in: environment), Theme.secondary.resolve(in: environment)
    )
    let restyle =
      style != previousStyle || weight != environment.legibilityWeight || primary != ink
      || secondary != muted || environment.locale != locale
    guard restyle || entries != next else { return false }
    if restyle {
      (previousStyle, primary, secondary, locale, weight) = (
        style, ink, muted, environment.locale, environment.legibilityWeight
      )
      (font, stacked) = (
        environment.font(.caption1), environment.dynamicTypeSize.isAccessibilitySize
      )
      timeFont = .monospacedDigit(
        size: font.pointSize, weight: environment.legibilityWeight == .bold ? .bold : .regular)
      restart = NSAttributedString(
        string: String(localized: "Restarted", locale: environment.locale),
        attributes: [.font: environment.font(.caption2), .foregroundColor: secondary])
    }
    let previous = lines
    lines = next.enumerated().map { index, entry in
      if !restyle, previous.indices.contains(index), previous[index].entry == entry {
        return previous[index]
      }
      return Line(entry, layout: self, environment: environment)
    }
    (entries, layouts) = (next, BoundedCache(limit: 4))
    return true
  }

  func geometry(width: CGFloat) -> Geometry {
    layouts.value(for: width) {
      var frames: [CGRect] = []
      var top: CGFloat = 0
      let (gap, separatorH, height) = (
        Theme.Spacing.small, ceil(restart.size().height), lineHeight
      )
      for line in lines {
        if line.entry.restarted { top += separatorH + gap }
        let labelW = max(1, width - 6 - 2 * gap - (stacked ? 0 : line.timeWidth))
        let rowH = max(height, line.messageHeight(width: labelW)) + (stacked ? height + gap : 0)
        frames.append(CGRect(x: 0, y: top, width: width, height: rowH))
        top += rowH + gap
      }
      return Geometry(frames: frames, height: max(0, top - gap))
    }
  }
}

// MARK: - TaskProgressStrip

struct TaskProgressSegment: Identifiable, Equatable {
  let id: String
  let number: Int
  let name: String
  let state: TaskState
  let stateLabel: String?
  let action: TaskMenuItem?

  init(_ task: TaskRowState) {
    (id, number, name, state, stateLabel, action) = (
      task.id, Int(task.number), task.name, task.state, task.stateLabel, nil
    )
  }

  init(_ step: WorkflowStepState) {
    (id, number, name, state, stateLabel, action) = (
      step.id, step.number, step.name, step.state ?? .waiting, nil, step.action
    )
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
    let strip = TaskProgressView(frame: .zero)
    strip.show(self, environment: context)
    return SizedContent(strip, height: 14)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    ((view as? SizedContent)?.content as? TaskProgressView)?.show(self, environment: context)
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
