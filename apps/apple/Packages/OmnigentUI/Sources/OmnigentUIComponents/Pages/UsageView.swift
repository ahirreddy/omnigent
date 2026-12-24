import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Total spend for a date range, daily cost, cost by harness and model, and session details.
public struct UsageView {
  let state: UsageViewState
  let actions: UsageActions

  /// Pairs the usage report with its date range and session actions.
  public init(state: UsageViewState, actions: UsageActions) {
    self.state = state
    self.actions = actions
  }

  /// Builds the cost summary and session breakdown.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = UsagePage(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes the displayed report for the latest usage data.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? UsagePage)?.show(self, in: context)
  }
}

/// Centres the page's column while letting long forms scroll at the available width.
final class PageColumn: NativeLayoutView {
  let fields: NativeStack
  private let maximum: CGFloat

  init(
    maximum: CGFloat = Theme.inboxWidth, spacing: CGFloat = Theme.Spacing.section,
    insets: ContentInsets = .init(Theme.Spacing.gutter)
  ) {
    self.maximum = maximum
    fields = NativeStack(spacing: spacing, insets: insets)
    super.init(frame: .zero)
    addSubview(fields)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    fields.contentSizeThatFits(width: min(limit.width ?? maximum, maximum))
  }

  override func arrange(in rect: CGRect) {
    let width = min(maximum, rect.width)
    fields.place(
      in: CGRect(x: floor(rect.midX - width / 2), y: rect.minY, width: width, height: rect.height))
  }
}

private final class UsagePage: NativeLayoutView {
  private let page = PageColumn()
  private let heading = NativeSlot()
  private let dates = NativeSlot()
  private let status = NativeSlot()
  private let summary = NativeSlot()
  private let breakdowns = NativeSlot()
  private let sessions = NativeSlot()
  private let range = NativeValue<UsageRange>.local(.month)
  private let start = NativeValue<Date>.local(
    Calendar.current.date(byAdding: .day, value: -29, to: .now) ?? .now)
  private let end = NativeValue<Date>.local(.now)
  private let order = NativeValue.local(UsageSessionSort.recent.order)
  private let sorting = NativeObservation()
  private var input: UsageView?
  private var context = NativeViewContext()
  private var compact = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(NativeScrollPane(content: page))
    let header = NativeStack(spacing: Theme.Spacing.medium, views: [heading, dates])
    page.fields.append(header)
    page.fields.append(status)
    page.fields.append(summary)
    page.fields.append(breakdowns)
    page.fields.append(sessions)
    sorting.bind { [order] in
      order.value
    } update: { [weak self] _ in
      self?.refreshSessions()
    }
    #if os(iOS)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.requestLayout()
      }
    #endif
  }

  override func arrange(in rect: CGRect) {
    #if os(iOS)
      let narrow = traitCollection.horizontalSizeClass == .compact || rect.width < 570
    #else
      let narrow = rect.width < 510
    #endif
    if compact != narrow {
      compact = narrow
      refreshDates()
      refreshBreakdowns()
      refreshSessions()
    }
    super.arrange(in: rect)
  }

  func show(_ input: UsageView, in context: NativeViewContext) {
    self.input = input
    self.context = context
    let state = input.state
    page.fields.backdrop = ThemeBackdrop(.canvas, in: context)
    heading.content = header()
    refreshDates()
    let ready = !state.isLoading && state.loadError == nil
    status.isHidden = ready
    summary.isHidden = !ready
    sessions.isHidden = !ready
    breakdowns.isHidden = !ready
    if let error = state.loadError {
      let column = NativeStack(
        spacing: Theme.Spacing.small,
        insets: .init(horizontal: 0, vertical: Theme.Spacing.section), alignment: .center)
      column.append(
        contentCaption(
          "Failed to load usage data", symbol: "exclamationmark.triangle",
          in: context, color: .primaryText))
      column.append(context.formDetail(error))
      if let retry = input.actions.retry {
        column.append(ContentAction("Retry", in: context, action: retry))
      }
      status.content = column.named("usage-load-error")
    } else if state.isLoading {
      status.content = NativeStack(
        insets: .init(Theme.Spacing.section), alignment: .center,
        views: [inspectorSpinner()])
    } else {
      status.content = nil
      let chart =
        state.daily.isEmpty
        ? empty("No spend recorded in this range")
        : UsageDailyChart(daily: state.daily, formatCost: input.actions.formatCost).makeView(
          in: context)
      summary.content = NativeStack(
        spacing: Theme.Spacing.section,
        views: [total(state), section("Daily cost", chart)])
      refreshBreakdowns()
      refreshSessions()
    }
  }

  private func header() -> NativeView {
    let title = contentLabel("Usage", font: context.font(.largeTitle, weight: .semibold))
    let ranges = UsageRange.allCases
    let selected = NativeValue(
      get: { [range] in ranges.firstIndex(of: range.value) ?? 1 },
      set: { [weak self] index in
        guard let self, ranges.indices.contains(index), self.range.value != ranges[index] else {
          return
        }
        self.range.value = ranges[index]
        self.refreshDates()
        self.report()
      })
    let picker = ContentSegments(
      "Range", labels: ranges.map(\.title), selection: selected, in: context)
    picker.content?.identify("usage-range")
    return ContentPair(title, picker)
  }

  private func refreshDates() {
    dates.isHidden = range.value != .custom
    guard !dates.isHidden else {
      dates.content = nil
      return
    }
    let row = NativeStack(
      compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium, alignment: .start)
    let from = NativeValue(
      get: { [start] in start.value },
      set: { [weak self, end] value in
        self?.start.value = min(value, end.value)
        self?.report()
      })
    let until = NativeValue(
      get: { [end] in end.value },
      set: { [weak self, start] value in
        self?.end.value = max(start.value, min(.now, value))
        self?.report()
      })
    row.append(
      PageDatePicker(
        "From", selection: from, bounds: { [end] in .distantPast...end.value },
        in: context))
    row.append(
      PageDatePicker(
        "to", selection: until, bounds: { [start] in start.value...Date.now },
        in: context))
    dates.content = row.named("usage-custom-range")
  }

  private func report() {
    input?.actions.setRange?(range.value, start.value, end.value)
  }

  private func total(_ state: UsageViewState) -> NativeView {
    let card = context.formSection()
    card.spacing = Theme.Spacing.extraSmall
    card.append(context.formDetail("Total cost"))
    let font = NativeFont.monospacedDigitSystemFont(
      ofSize: context.font(.title1).pointSize, weight: .semibold)
    card.append(contentLabel(state.totalText, font: font).named("usage-total"))
    card.append(
      context.formDetail(
        state.sessions.count == 1 ? "1 session" : "\(state.sessions.count) sessions"))
    return card
  }

  private func section(_ title: String, _ view: NativeView) -> NativeView {
    let heading = contentLabel(
      title, font: context.font(.callout, weight: .medium), color: .secondaryText)
    return NativeStack(spacing: Theme.Spacing.small, views: [heading, view])
  }

  private func empty(_ title: String) -> NativeView {
    let label = contentLabel(title, font: context.font(.callout), color: .secondaryText)
    return SizedContent(inspectorCentered(label), height: 80)
  }

  private func refreshBreakdowns() {
    guard let state = input?.state, !breakdowns.isHidden else { return }
    let stack = NativeStack(
      compact ? .vertical : .horizontal,
      spacing: compact ? Theme.Spacing.section : Theme.Spacing.large,
      alignment: compact ? .fill : .start)
    let share: CGFloat = compact ? 0 : 1
    stack.append(section("Cost by harness", breakdown(state.byHarness)), share: share)
    stack.append(section("Cost by model", breakdown(state.byModel)), share: share)
    breakdowns.content = stack
  }

  private func breakdown(_ amounts: [CostShare]) -> NativeView {
    guard let input, !amounts.isEmpty else { return empty("No data") }
    let maximum = amounts.map(\.costUsd).filter(\.isFinite).max() ?? 0
    let list = NativeStack(spacing: Theme.Spacing.small, insets: .init(horizontal: 0, vertical: 8))
    for amount in amounts {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      let label = contentLabel(amount.name, font: context.font(.caption1), lines: 1)
      label.explain(amount.name)
      row.append(label, share: 1)
      let ratio = maximum > 0 && amount.costUsd.isFinite ? amount.costUsd / maximum : 0
      row.append(UsageAmountBar(fraction: CGFloat(ratio), in: context), share: 2)
      row.append(context.formDetail(input.actions.formatCost(amount.costUsd)))
      list.append(row)
    }
    return list
  }

  private func refreshSessions() {
    guard let input, !sessions.isHidden else { return }
    guard !input.state.sessions.isEmpty else {
      sessions.content = section("Sessions", empty("No sessions in this range"))
      return
    }
    #if os(macOS)
      let rows = compact ? input.state.sessions.sorted(using: order.value) : input.state.sessions
    #else
      let rows = input.state.sessions.sorted(using: order.value)
    #endif
    let list = UsageSessionList(
      sessions: rows, sortOrder: order, openSession: input.actions.openSession,
      compact: compact)
    if let mounted = sessions.content?.subviews.last as? UsageSessionContent {
      mounted.show(list, in: context)
    } else {
      sessions.content = section("Sessions", list.makeView(in: context))
    }
  }
}

private final class UsageAmountBar: NativeLayoutView {
  private let fraction: CGFloat
  private let bar: ThemeBackdrop

  init(fraction: CGFloat, in context: NativeViewContext) {
    self.fraction = max(0, min(1, fraction))
    bar = ThemeBackdrop(.card(tint: .accent), in: context, radius: 2)
    super.init(frame: .zero)
    addSubview(bar)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 160, height: 20)
  }

  override func arrange(in rect: CGRect) {
    let width = rect.width * fraction
    bar.place(
      in: CGRect(
        x: isLayoutRightToLeft ? rect.maxX - width : rect.minX,
        y: rect.minY, width: width, height: rect.height))
  }
}

// MARK: - UsageDailyChart

/// Calendar day offsets keep gaps in the chart, including across daylight-saving changes.
nonisolated struct UsageTimeline {
  struct Point {
    let date: Date
    let offset: Int
    let cost: Double
  }

  let points: [Point]
  let days: Int
  let maximum: Double

  init(_ daily: [DailyCost], calendar: Calendar = .current) {
    var values: [Date: Double] = [:]
    for amount in daily where amount.costUsd.isFinite {
      guard let date = amount.day(in: calendar) else { continue }
      values[date, default: 0] += amount.costUsd
    }
    let dates = values.keys.sorted()
    let first = dates.first ?? .distantPast
    points = dates.compactMap { date in
      guard let cost = values[date], cost.isFinite,
        let offset = calendar.dateComponents([.day], from: first, to: date).day
      else { return nil }
      return Point(date: date, offset: offset, cost: cost)
    }
    days = max(1, (points.last?.offset ?? 0) + 1)
    let high = points.map(\.cost).max() ?? 0
    let step = high > 0 ? pow(10.0, floor(log10(high))) : 1
    let rounded = ceil(high / step) * step
    maximum = rounded.isFinite && rounded > 0 ? rounded : max(high, 1)
  }

  func value(at fraction: CGFloat) -> Point? {
    guard fraction.isFinite, fraction >= 0, fraction < 1 else { return nil }
    let offset = Int(fraction * CGFloat(days))
    return points.first { $0.offset == offset }
  }
}

struct UsageDailyChart {
  let daily: [DailyCost]
  var formatCost: @MainActor (Double) -> String = { formatCostUsd(costUsd: $0) }

  func makeView(in context: NativeViewContext) -> NativeView {
    UsagePlot(data: UsageTimeline(daily), format: formatCost, in: context)
  }
}

private final class UsagePlot: NativeLayoutView {
  private let data: UsageTimeline
  private let format: @MainActor (Double) -> String
  private let context: NativeViewContext
  private var plot = CGRect.zero
  private let callout = NativeSlot()
  private var selected: UsageTimeline.Point?
  #if os(macOS)
    private var tracking: NSTrackingArea?
  #endif

  init(
    data: UsageTimeline, format: @escaping @MainActor (Double) -> String,
    in context: NativeViewContext
  ) {
    self.data = data
    self.format = format
    self.context = context
    super.init(frame: .zero)
    identify("usage-daily-chart")
    callout.isHidden = true
    addSubview(callout)
    let values = data.points.map { "\(dayLabel($0.date)), \(format($0.cost))" }.joined(
      separator: ". ")
    describeContent("Daily cost")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
      setAccessibilityValue(values)
      postsFrameChangedNotifications = true
    #else
      isOpaque = false
      contentMode = .redraw
      isAccessibilityElement = true
      accessibilityTraits = .image
      accessibilityValue = values
      callout.isUserInteractionEnabled = false
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(selectDay)))
      addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(selectDay)))
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(selectDay)))
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 400, height: 200)
  }

  private func dayLabel(_ date: Date) -> String {
    date.formatted(.dateTime.month(.abbreviated).day().locale(context.locale))
  }

  private func label(_ text: String) -> NSAttributedString {
    NSAttributedString(
      string: text,
      attributes: [
        .font: context.font(.caption2),
        .foregroundColor: NativeColor.secondaryText,
      ])
  }

  private var widthPerDay: CGFloat { plot.width / CGFloat(data.days) }
  private func center(_ offset: Int) -> CGFloat {
    let distance = (CGFloat(offset) + 0.5) * widthPerDay
    return context.isRightToLeft ? plot.maxX - distance : plot.minX + distance
  }

  override func arrange(in rect: CGRect) {
    let axis =
      (0...4).map { label(format(data.maximum * (Double($0) / 4))).size().width }.max() ?? 0
    let reserve = min(rect.width / 3, axis + 8)
    let line = ceil(context.font(.caption2).pointSize * 1.5)
    let area = CGRect(
      x: context.isRightToLeft ? reserve : 0, y: line / 2,
      width: max(0, rect.width - reserve), height: max(0, rect.height - 2 * line))
    if area != plot {
      plot = area
      redraw()
    }
    guard let selected else { return }
    let size = callout.contentSizeThatFits(width: rect.width)
    let start = max(0, min(rect.width - size.width, center(selected.offset) - size.width / 2))
    callout.place(in: CGRect(x: start, y: 0, width: size.width, height: size.height))
  }

  private func redraw() {
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      guard let drawing = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let drawing = UIGraphicsGetCurrentContext() else { return }
    #endif
    guard plot.width > 0, plot.height > 0 else { return }
    drawAxes(in: drawing)
    let width = max(0.5, widthPerDay * 0.78)
    for point in data.points {
      let active = selected == nil || selected?.date == point.date
      let height = plot.height * CGFloat(max(0, point.cost) / data.maximum)
      let bar = CGRect(
        x: center(point.offset) - width / 2, y: plot.maxY - height,
        width: width, height: height)
      drawing.setFillColor(context.controlAccent.withAlphaComponent(active ? 1 : 0.5).cgColor)
      drawing.fill(bar)
    }
  }

  private func drawAxes(in drawing: CGContext) {
    drawing.setLineWidth(0.5)
    drawing.setStrokeColor(NativeColor.secondaryText.withAlphaComponent(0.25).cgColor)
    for step in 0...4 {
      let fraction = Double(step) / 4
      let baseline = plot.maxY - plot.height * fraction
      drawing.move(to: CGPoint(x: plot.minX, y: baseline))
      drawing.addLine(to: CGPoint(x: plot.maxX, y: baseline))
      drawing.strokePath()
      let text = label(format(data.maximum * fraction))
      let start = context.isRightToLeft ? plot.minX - text.size().width - 6 : plot.maxX + 6
      text.draw(at: CGPoint(x: start, y: baseline - text.size().height / 2))
    }
    guard let first = data.points.first else { return }
    let count = min(data.days, max(1, min(6, Int(plot.width / 66))))
    for index in 0..<count {
      let offset = index * (data.days - 1) / max(1, count - 1)
      guard let date = Calendar.current.date(byAdding: .day, value: offset, to: first.date) else {
        continue
      }
      let text = label(dayLabel(date))
      let start = min(
        plot.maxX - text.size().width, max(plot.minX, center(offset) - text.size().width / 2))
      text.draw(at: CGPoint(x: start, y: plot.maxY + 4))
    }
  }

  private func select(_ point: CGPoint?) {
    let next = point.flatMap { location -> UsageTimeline.Point? in
      guard plot.contains(location) else { return nil }
      let offset = context.isRightToLeft ? plot.maxX - location.x : location.x - plot.minX
      return data.value(at: offset / plot.width)
    }
    guard selected?.date != next?.date else { return }
    selected = next
    callout.isHidden = next == nil
    callout.content = next.map { point in
      let box = NativeStack(
        spacing: 2,
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny))
      box.backdrop = ThemeBackdrop(
        .card(tint: .surface, stroke: .border),
        in: context, radius: Theme.Radius.small)
      box.append(
        contentLabel(dayLabel(point.date), font: context.font(.callout), color: .secondaryText))
      box.append(
        contentLabel(
          format(point.cost),
          font: .monospacedDigitSystemFont(
            ofSize: context.font(.callout).pointSize, weight: .medium)))
      return box
    }
    redraw()
    requestLayout()
  }

  #if os(macOS)
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let next = NSTrackingArea(
        rect: .zero,
        options: [
          .inVisibleRect, .mouseMoved, .mouseEnteredAndExited,
          .activeAlways,
        ], owner: self)
      addTrackingArea(next)
      tracking = next
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
      select(convert(event.locationInWindow, from: nil))
    }
    override func mouseDown(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { select(nil) }
  #else
    @objc private func selectDay(_ gesture: UIGestureRecognizer) {
      if gesture is UIHoverGestureRecognizer && gesture.state == .ended {
        select(nil)
      } else {
        select(gesture.location(in: self))
      }
    }
  #endif
}
