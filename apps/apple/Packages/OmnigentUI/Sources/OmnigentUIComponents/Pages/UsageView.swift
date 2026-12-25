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
    (self.state, self.actions) = (state, actions)
  }

  /// Builds the cost summary and session breakdown.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = UsagePage()
    update(view, in: context)
    return view
  }

  /// Refreshes the displayed report for the latest usage data.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? UsagePage)?.show(self, in: context)
  }
}

private final class UsagePage: ScrollPage {
  override var narrowBelow: CGFloat { platformValue(mac: 510, ios: 570) }
  override var usesAdaptiveGutter: Bool { false }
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
  private var compact: Bool { context.layoutWidth == .compact }

  init() {
    super.init(spacing: Theme.Spacing.section)
    let header = NativeStack.column(spacing: Theme.Spacing.medium, [heading, dates])
    page.fields.set([header, status, summary, breakdowns, sessions])
    sorting.bind({ [order] in order.value }, update: { [weak self] _ in self?.refreshSessions() })
  }

  func show(_ input: UsageView, in context: NativeViewContext) {
    self.input = input
    super.show(in: context)
  }

  override func renderContent() {
    guard let input else { return }
    let state = input.state
    heading.content = ContentPair(
      context.text("Usage", style: .largeTitle, weight: .semibold),
      context.segmentedPicker(
        "Range", options: UsageRange.allCases, label: \.title, selection: range, id: "usage-range"
      ) { [weak self] _ in
        self?.refreshDates()
        self?.report()
      })
    refreshDates()
    let ready = !state.isLoading && state.loadError == nil
    (summary.isHidden, sessions.isHidden, breakdowns.isHidden) = (!ready, !ready, !ready)
    if let error = state.loadError {
      let col = NativeStack.column(
        insets: .init(horizontal: 0, vertical: Theme.Spacing.section), alignment: .center,
        [
          contentCaption(
            "Failed to load usage data", symbol: "exclamationmark.triangle", in: context,
            color: .primaryText),
          context.formDetail(error),
          input.actions.retry.map { context.button("Retry", action: $0) },
        ])
      status.display(col.named("usage-load-error"))
    } else if state.isLoading {
      status.display(
        NativeStack.column(
          insets: .init(Theme.Spacing.section), alignment: .center, [NativeSpinner(size: .small)]))
    } else {
      status.display(nil)
      let chart =
        state.daily.isEmpty
        ? empty("No spend recorded in this range")
        : UsageDailyChart(daily: state.daily, formatCost: input.actions.formatCost).makeView(
          in: context)
      let costFont = NativeFont.monospacedDigit(
        size: context.font(.title1).pointSize, weight: .semibold)
      let card = context.formSection(views: [
        context.formDetail("Total cost"),
        contentLabel(state.totalText, font: costFont).named("usage-total"),
        context.formDetail(
          state.sessions.count == 1 ? "1 session" : "\(state.sessions.count) sessions"),
      ])
      card.spacing = Theme.Spacing.extraSmall
      summary.content = NativeStack.column(
        spacing: Theme.Spacing.section, [card, section("Daily cost", chart)])
      let stack = NativeStack(
        compact ? .vertical : .horizontal,
        spacing: compact ? Theme.Spacing.section : Theme.Spacing.large,
        alignment: compact ? .fill : .start)
      let share: CGFloat = compact ? 0 : 1
      stack.append(section("Cost by harness", breakdown(state.byHarness)), share: share)
      stack.append(section("Cost by model", breakdown(state.byModel)), share: share)
      breakdowns.content = stack
      refreshSessions()
    }
  }

  private func refreshDates() {
    guard range.value == .custom else {
      dates.display(nil)
      return
    }
    let from = NativeValue(
      get: { [start] in start.value },
      set: { [weak self, end] in
        self?.start.value = min($0, end.value)
        self?.report()
      })
    let until = NativeValue(
      get: { [end] in end.value },
      set: { [weak self, start] in
        self?.end.value = max(start.value, min(.now, $0))
        self?.report()
      })
    dates.display(
      NativeStack(
        compact ? .vertical : .horizontal, spacing: Theme.Spacing.medium, alignment: .start,
        views: [
          PageDatePicker(
            "From", selection: from, bounds: { [end] in .distantPast...end.value }, in: context),
          PageDatePicker(
            "to", selection: until, bounds: { [start] in start.value...Date.now }, in: context),
        ]
      ).named("usage-custom-range"))
  }

  private func report() { input?.actions.setRange?(range.value, start.value, end.value) }
  private func section(_ title: String, _ view: NativeView) -> NativeView {
    NativeStack.column([
      context.text(title, style: .callout, weight: .medium, color: .secondaryText), view,
    ])
  }
  private func empty(_ title: String) -> NativeView {
    SizedContent(
      inspectorCentered(context.text(title, style: .callout, color: .secondaryText)), height: 80)
  }

  private func breakdown(_ amounts: [CostShare]) -> NativeView {
    guard let input, !amounts.isEmpty else { return empty("No data") }
    let maximum = amounts.map(\.costUsd).filter(\.isFinite).max() ?? 0
    return NativeStack.column(
      insets: .init(horizontal: 0, vertical: 8),
      amounts.map { amount in
        let row = NativeStack.row()
        let label = context.text(amount.name, style: .caption1, lines: 1)
        label.explain(amount.name)
        row.append(label, share: 1)
        let ratio = maximum > 0 && amount.costUsd.isFinite ? amount.costUsd / maximum : 0
        row.append(UsageAmountBar(fraction: CGFloat(ratio), in: context), share: 2)
        row.append(context.formDetail(input.actions.formatCost(amount.costUsd)))
        return row
      })
  }

  private func refreshSessions() {
    guard let input, !sessions.isHidden else { return }
    guard !input.state.sessions.isEmpty else {
      sessions.content = section("Sessions", empty("No sessions in this range"))
      return
    }
    let rows =
      platformValue(mac: !compact, ios: false)
      ? input.state.sessions : input.state.sessions.sorted(using: order.value)
    let list = UsageSessionList(
      sessions: rows, sortOrder: order, openSession: input.actions.openSession, compact: compact)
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
    (self.fraction, bar) = (
      max(0, min(1, fraction)), ThemeBackdrop(.card(tint: .accent), in: context, radius: 2)
    )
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
      x: isLayoutRightToLeft ? rect.maxX - width : rect.minX, y: rect.minY, width: width,
      height: rect.height)
  }
}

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
      if let date = amount.day(in: calendar) { values[date, default: 0] += amount.costUsd }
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

  init(
    data: UsageTimeline, format: @escaping @MainActor (Double) -> String,
    in context: NativeViewContext
  ) {
    (self.data, self.format, self.context) = (data, format, context)
    super.init(frame: .zero)
    callout.isHidden = true
    callout.setInteractionEnabled(false)
    addSubview(callout)
    let values = data.points.map { "\(dayLabel($0.date)), \(format($0.cost))" }.joined(
      separator: ". ")
    configureAccessibility(
      id: "usage-daily-chart", label: "Daily cost", value: values, role: .image, isElement: true)
    makeTransparentDrawing(redraw: true)
    configurePointerTracking()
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
      attributes: [.font: context.font(.caption2), .foregroundColor: NativeColor.secondaryText])
  }
  private var widthPerDay: CGFloat { plot.width / CGFloat(data.days) }
  private func center(_ offset: Int) -> CGFloat {
    let distance = (CGFloat(offset) + 0.5) * widthPerDay
    return context.isRightToLeft ? plot.maxX - distance : plot.minX + distance
  }

  override func arrange(in rect: CGRect) {
    let axis = (0...4).map { label(format(data.maximum * Double($0) / 4)).size().width }.max() ?? 0
    let reserve = min(rect.width / 3, axis + 8)
    let line = ceil(context.font(.caption2).pointSize * 1.5)
    let area = CGRect(
      x: context.isRightToLeft ? reserve : 0, y: line / 2,
      width: max(0, rect.width - reserve), height: max(0, rect.height - 2 * line))
    if area != plot {
      plot = area
      setNeedsRedraw()
    }
    guard let selected else { return }
    let size = callout.contentSizeThatFits(width: rect.width)
    let start = max(0, min(rect.width - size.width, center(selected.offset) - size.width / 2))
    callout.place(x: start, y: 0, width: size.width, height: size.height)
  }

  override func draw(_ rect: CGRect) {
    guard let drawing = currentDrawingContext(), plot.width > 0, plot.height > 0 else { return }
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
    if let first = data.points.first {
      let count = min(data.days, max(1, min(6, Int(plot.width / 66))))
      for index in 0..<count {
        let offset = index * (data.days - 1) / max(1, count - 1)
        guard let date = Calendar.current.date(byAdding: .day, value: offset, to: first.date)
        else { continue }
        let text = label(dayLabel(date))
        let start = min(
          plot.maxX - text.size().width, max(plot.minX, center(offset) - text.size().width / 2))
        text.draw(at: CGPoint(x: start, y: plot.maxY + 4))
      }
    }
    let width = max(0.5, widthPerDay * 0.78)
    for point in data.points {
      let active = selected == nil || selected?.date == point.date
      let height = plot.height * CGFloat(max(0, point.cost) / data.maximum)
      drawing.setFillColor(context.controlAccent.withAlphaComponent(active ? 1 : 0.5).cgColor)
      drawing.fill(
        CGRect(
          x: center(point.offset) - width / 2, y: plot.maxY - height, width: width, height: height))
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
    callout.display(
      next.map { point in
        let box = NativeStack.column(
          spacing: 2, insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny),
          [
            context.text(dayLabel(point.date), style: .callout, color: .secondaryText),
            contentLabel(
              format(point.cost),
              font: .monospacedDigit(size: context.font(.callout).pointSize, weight: .medium)),
          ])
        box.backdrop = ThemeBackdrop(
          .card(tint: .surface, stroke: .border), in: context, radius: Theme.Radius.small)
        return box
      })
    setNeedsRedraw()
    requestLayout()
  }

  #if os(macOS)
    private var tracking: NSTrackingArea?
    private func configurePointerTracking() { postsFrameChangedNotifications = true }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let next = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .activeAlways],
        owner: self)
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
    private func configurePointerTracking() {
      for gesture in [
        UITapGestureRecognizer(target: self, action: #selector(selectDay)),
        UILongPressGestureRecognizer(target: self, action: #selector(selectDay)),
        UIHoverGestureRecognizer(target: self, action: #selector(selectDay)),
      ] { addGestureRecognizer(gesture) }
    }
    @objc private func selectDay(_ gesture: UIGestureRecognizer) {
      select(
        gesture is UIHoverGestureRecognizer && gesture.state == .ended
          ? nil : gesture.location(in: self))
    }
  #endif
}
