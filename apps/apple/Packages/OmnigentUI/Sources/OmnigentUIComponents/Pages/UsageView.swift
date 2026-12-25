import Foundation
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
  private let (heading, dates, status) = (NativeSlot(), NativeSlot(), NativeSlot())
  private let (summary, breakdowns, sessions) = (NativeSlot(), NativeSlot(), NativeSlot())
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
    let header = vCol(Theme.Spacing.medium, [heading, dates])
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
      ) {
        [weak self] _ in
        self?.refreshDates()
        self?.report()
      })
    refreshDates()
    let ready = !state.isLoading && state.loadError == nil
    (summary.isHidden, sessions.isHidden, breakdowns.isHidden) = (!ready, !ready, !ready)
    if let error = state.loadError {
      let col = vCol(
        insets: .init(horizontal: 0, vertical: Theme.Spacing.section), alignment: .center,
        [
          contentCaption(
            "Failed to load usage data", symbol: "exclamationmark.triangle", in: context,
            color: .primaryText), context.formDetail(error),
          input.actions.retry.map { context.button("Retry", action: $0) },
        ])
      status.display(col.named("usage-load-error"))
    } else if state.isLoading {
      status.display(
        vCol(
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
      summary.content = vCol(Theme.Spacing.section, [card, section("Daily cost", chart)])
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
      { [start] in start.value },
      { [weak self, end] in
        self?.start.value = min($0, end.value)
        self?.report()
      })
    let until = NativeValue(
      { [end] in end.value },
      { [weak self, start] in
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
    vCol([context.text(title, style: .callout, weight: .medium, color: .secondaryText), view])
  }
  private func empty(_ title: String) -> NativeView {
    SizedContent(inspectorCentered(context.muted(title)), height: 80)
  }
  private func breakdown(_ amounts: [CostShare]) -> NativeView {
    guard let input, !amounts.isEmpty else { return empty("No data") }
    let maximum = amounts.map(\.costUsd).filter(\.isFinite).max() ?? 0
    return vCol(
      insets: .init(horizontal: 0, vertical: 8),
      amounts.map { amount in
        let row = hRow()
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
    guard let drawing = currentGraphicsContext, plot.width > 0, plot.height > 0 else { return }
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
        guard let date = Calendar.current.date(byAdding: .day, value: offset, to: first.date) else {
          continue
        }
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
        let box = vCol(
          2, insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny),
          [
            context.muted(dayLabel(point.date)),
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
enum UsageSessionSort: String, CaseIterable, Identifiable {
  case recent, cost, title
  var id: Self { self }
  var title: String {
    switch self {
    case .recent: "Last active"
    case .cost: "Cost"
    case .title: "Session"
    }
  }
  var order: [KeyPathComparator<UsageSessionRow>] {
    var comp = (self == .cost ? UsageSessionColumn.cost : self == .title ? .title : .updatedAt)
      .comparator
    if self != .title { comp.order = .reverse }
    return [comp]
  }
  init(_ order: [KeyPathComparator<UsageSessionRow>]) {
    let col = order.first.flatMap(UsageSessionColumn.match)
    self = col == .cost ? .cost : col == .title ? .title : .recent
  }
}
private enum UsageSessionColumn: String, CaseIterable {
  case title, model, harness, updatedAt, cost
  var heading: String.LocalizationValue {
    switch self {
    case .title: "Session"
    case .model: "Model"
    case .harness: "Harness"
    case .updatedAt: "Last active"
    case .cost: "Cost"
    }
  }
  var comparator: KeyPathComparator<UsageSessionRow> {
    switch self {
    case .title: KeyPathComparator(\UsageSessionRow.title)
    case .model: KeyPathComparator(\UsageSessionRow.model)
    case .harness: KeyPathComparator(\UsageSessionRow.harness)
    case .updatedAt: KeyPathComparator(\UsageSessionRow.updatedAt)
    case .cost: KeyPathComparator(\UsageSessionRow.costUSD)
    }
  }
  var share: CGFloat { self == .title ? 2 : 1 }
  static func match(_ comparator: KeyPathComparator<UsageSessionRow>) -> Self? {
    allCases.first {
      var candidate = $0.comparator
      candidate.order = comparator.order
      return candidate == comparator
    }
  }
}
struct UsageSessionList {
  let sessions: [UsageSessionRow]
  let sortOrder: NativeValue<[KeyPathComparator<UsageSessionRow>]>
  let openSession: (@MainActor (String) -> Void)?
  var compact = true
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = UsageSessionContent(frame: .zero)
    view.show(self, in: context)
    return view
  }
  fileprivate func picker(in context: NativeViewContext) -> NativeView {
    context.formChoice(
      "Sort by",
      selection: NativeValue(
        { UsageSessionSort(sortOrder.value) },
        { if $0.order != sortOrder.value { sortOrder.value = $0.order } }),
      options: UsageSessionSort.allCases.map { ($0, $0.title) }, identifier: "usage-sessions-sort")
  }
  private func relative(_ date: Date, in context: NativeViewContext) -> String {
    date.formatted(.relative(presentation: .named).locale(context.locale))
  }
  fileprivate func row(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView {
    let info = "\(session.model) · \(session.harness) · \(relative(session.updatedAt, in: context))"
    let copy = vCol(
      Theme.Spacing.tiny,
      [
        context.text(session.title, color: context.controlAccent, lines: 2),
        context.text(info, style: .caption1, color: .secondaryText, lines: 1),
      ])
    let cost = contentLabel(
      session.costText, font: .monospacedDigit(size: context.font(.body).pointSize))
    let label = NativeStack.spread(
      copy, [cost], spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    return context.pressable(
      label, label: "\(session.title), \(info), \(session.costText)",
      id: "usage-session-\(session.id)", enabled: openSession != nil
    ) { openSession?(session.id) }
  }
  fileprivate func columnHeadings(in context: NativeViewContext) -> NativeView {
    let row = hRow()
    for col in UsageSessionColumn.allCases {
      var current = col.comparator
      current.order = sortOrder.value.first?.order ?? .forward
      let active = sortOrder.value.first == current
      let symbol = active ? (current.order == .forward ? "chevron.up" : "chevron.down") : nil
      row.append(
        ContentAction(
          String(localized: col.heading, locale: context.locale), symbol: symbol, in: context
        ) {
          var next = col.comparator
          if active && current.order == .forward { next.order = .reverse }
          sortOrder.value = [next]
        }, share: col.share)
    }
    return row
  }
  fileprivate func tableRow(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView
  {
    guard !compact else { return row(session, in: context) }
    let line = hRow(insets: .init(horizontal: 0, vertical: Theme.Spacing.small))
    let cells: [NativeView] = [
      context.button(session.title, enabled: openSession != nil) { openSession?(session.id) },
      context.text(session.model, lines: 1), context.text(session.harness, lines: 1),
      context.text(relative(session.updatedAt, in: context)),
      contentLabel(session.costText, font: .monospacedDigit(size: context.font(.body).pointSize)),
    ]
    for (cell, col) in zip(cells, UsageSessionColumn.allCases) {
      line.append(cell, share: col.share)
    }
    return line
  }
}
private final class UsageSessionContent: NativeSlot {
  private let (sort, table) = (NativeSlot(), NativeSlot())
  private var (listView, wideTable): (UsageNativeSessionList?, NativeView?) = (nil, nil)
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = vCol([sort, table])
    identify("usage-sessions")
  }
  func show(_ input: UsageSessionList, in context: NativeViewContext) {
    if !input.compact, let wide = updateMacUsageTable(wideTable, input, in: context) {
      sort.display(nil)
      (listView, wideTable, table.content) = (nil, wide, wide)
    } else {
      sort.display(input.compact ? input.picker(in: context) : input.columnHeadings(in: context))
      wideTable = nil
      let list = listView ?? UsageNativeSessionList(scrolls: platformValue(mac: false, ios: true))
      listView = list
      list.show(input, in: context)
      table.content = list
    }
    invalidateMeasurement()
  }
}
private final class UsageNativeSessionList: NativeLayoutView {
  private let list: NativeListView<Int, String>
  private var input: UsageSessionList?
  private var sessionsByID: [String: UsageSessionRow] = [:]
  private var context = NativeViewContext()
  private var backdrop: ThemeBackdrop?
  init(scrolls: Bool) {
    list = NativeListView(
      style: .plain, scrolls: scrolls, rowHeight: .measured(estimated: 68) { _, _ in 68 })
    super.init(frame: .zero)
    (list.selectionMode, list.highlightStyle, list.showsSeparators) = (.none, .none, true)
    (list.allowsInnerControlFocus, list.acceptsFirstResponder) = (true, false)
    if scrolls { list.maximumHeight = 650 }
    list.rowHeight = .measured(estimated: 68) { [weak self] id, width in
      guard let self, let input, let session = sessionsByID[id] else { return 68 }
      return max(
        44, ceil(rowView(for: session, input: input).contentSizeThatFits(width: width).height))
    }
    list.makeRow = { _ in NativeSlot() }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let slot = view as? NativeSlot, let input, let session = sessionsByID[id]
      else { return }
      slot.content = rowView(for: session, input: input)
    }
    list.tableView.configureAccessibility(label: "Sessions")
    addSubview(list)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ next: UsageSessionList, in context: NativeViewContext) {
    let layoutChanged = input?.compact != next.compact
    (input, self.context) = (next, context)
    sessionsByID = Dictionary(
      next.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if platformValue(mac: true, ios: false) {
      if let backdrop {
        backdrop.configure(.card(), in: context)
      } else {
        let card = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        insert(card, below: list)
        backdrop = card
      }
    }
    list.apply(rows: next.sessions.map(\.id), forceReload: layoutChanged)
    if layoutChanged { list.invalidateRowHeights() }
    invalidateMeasurement()
  }
  private func rowView(for session: UsageSessionRow, input: UsageSessionList) -> NativeView {
    platformValue(mac: false, ios: !input.compact)
      ? input.tableRow(session, in: context) : input.row(session, in: context)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = list.preferredSize(in: limit)
    return platformValue(
      mac: size, ios: CGSize(width: size.width, height: max(140, min(650, size.height))))
  }
  override func arrange(in rect: CGRect) {
    backdrop?.place(in: rect)
    list.place(in: rect)
  }
}
#if os(macOS)
  private func updateMacUsageTable(
    _ existing: NativeView?, _ input: UsageSessionList, in context: NativeViewContext
  ) -> NativeView? {
    let table = (existing as? MacUsageSessionsTableView) ?? MacUsageSessionsTableView(frame: .zero)
    table.apply(input, in: context)
    return table
  }
  private final class UsageValueFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
      var rect = super.drawingRect(forBounds: bounds)
      let height = min(rect.height, cellSize.height)
      rect.origin.y += floor((rect.height - height) / 2)
      rect.size.height = height
      return rect
    }
  }
  private final class MacUsageSessionsTableView: NativeLayoutView, NSTableViewDataSource,
    NSTableViewDelegate
  {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var input: UsageSessionList?
    private var context = NativeViewContext()
    private var rows: [UsageSessionRow] = []
    private var order: [KeyPathComparator<UsageSessionRow>] = []
    private var locale: Locale?
    private var font = NativeFont.systemFont(ofSize: NSFont.systemFontSize)
    private var costFont = NativeFont.monospacedDigit(size: NSFont.systemFontSize)
    private var applyingOrder = false
    private var clock: Timer?
    private var canOpen: Bool { input?.openSession != nil && context.isEnabled }
    override init(frame: CGRect) {
      super.init(frame: frame)
      (table.style, table.rowSizeStyle, table.rowHeight) = (.inset, .custom, 24)
      table.intercellSpacing = NSSize(width: 17, height: 0)
      table.usesAlternatingRowBackgroundColors = true
      table.allowsColumnReordering = false
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.identify("usage-sessions")
      for field in UsageSessionColumn.allCases {
        let col = NSTableColumn(identifier: .init(field.rawValue))
        (col.minWidth, col.width) = field == .cost ? (60, 80) : (10, 100)
        col.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
        table.addTableColumn(col)
      }
      (table.delegate, table.dataSource) = (self, self)
      (scroll.autohidesScrollers, scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (
        true, true, true
      )
      scroll.documentView = table
      addSubview(scroll)
    }
    isolated deinit { clock?.invalidate() }
    override func arrange(in rect: CGRect) { scroll.place(in: rect) }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(
        width: limit.width ?? 640,
        height: max(240, min(680, CGFloat(input?.sessions.count ?? 0) * 28 + 40)))
    }
    func apply(_ next: UsageSessionList, in environment: NativeViewContext) {
      let newOrder = next.sortOrder.value
      let changed = input?.sessions != next.sessions || order != newOrder
      let nextFont = environment.font(.body, weight: .regular)
      let appearanceChanged =
        locale != environment.locale
        || canOpen != (next.openSession != nil && environment.isEnabled)
        || font != nextFont || context.layoutDirection != environment.layoutDirection
      (input, context) = (next, environment)
      if appearanceChanged {
        font = nextFont
        costFont = .monospacedDigit(
          size: font.pointSize, weight: environment.legibilityWeight == .bold ? .semibold : .regular
        )
        (table.userInterfaceLayoutDirection, table.rowHeight) = (
          environment.layoutDirection, max(24, font.lineHeight + 8)
        )
      }
      if table.isEnabled != environment.isEnabled { table.isEnabled = environment.isEnabled }
      if locale != environment.locale {
        locale = environment.locale
        for (col, field) in zip(table.tableColumns, UsageSessionColumn.allCases) {
          col.title = String(localized: field.heading, locale: environment.locale)
        }
      }
      if order != newOrder {
        (order, applyingOrder) = (newOrder, true)
        table.sortDescriptors = newOrder.compactMap { sort in
          UsageSessionColumn.match(sort).map {
            NSSortDescriptor(key: $0.rawValue, ascending: sort.order == .forward)
          }
        }
        applyingOrder = false
      }
      if changed { reload(next.sessions.sorted(using: newOrder)) }
      if changed || appearanceChanged { refreshVisible() }
    }
    private func reload(_ next: [UsageSessionRow]) {
      guard rows.count != next.count || !zip(rows, next).allSatisfy({ $0.id == $1.id }) else {
        rows = next
        return
      }
      let window = unsafe table.window
      let responder = window?.firstResponder as? MacPressButton
      let focused = responder.flatMap {
        let index = table.row(for: $0)
        return rows.indices.contains(index) ? rows[index].id : nil
      }
      rows = next
      table.reloadData()
      invalidateMeasurement()
      guard let focused, let window else { return }
      Task { @MainActor [weak self, weak window, weak responder] in
        guard let self, let window, unsafe table.window === window,
          window.firstResponder === responder || window.firstResponder === window
            || window.firstResponder === table
        else { return }
        guard let index = rows.firstIndex(where: { $0.id == focused }) else {
          window.makeFirstResponder(table)
          return
        }
        table.scrollRowToVisible(index)
        scroll.scrollToVisible(scroll.convert(table.rect(ofRow: index), from: table))
        if let btn = table.view(atColumn: 0, row: index, makeIfNecessary: true) {
          window.makeFirstResponder(btn)
        }
      }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
      guard !applyingOrder, let binding = input?.sortOrder else { return }
      let newOrder: [KeyPathComparator<UsageSessionRow>] = tableView.sortDescriptors.compactMap {
        guard let key = $0.key, let field = UsageSessionColumn(rawValue: key) else { return nil }
        var comparator = field.comparator
        comparator.order = $0.ascending ? .forward : .reverse
        return comparator
      }
      if binding.value != newOrder { binding.value = newOrder }
    }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let column, let field = UsageSessionColumn(rawValue: column.identifier.rawValue),
        rows.indices.contains(row)
      else { return nil }
      let view = table.makeView(withIdentifier: column.identifier, owner: self) ?? makeCell(field)
      view.identifier = column.identifier
      configure(view, field, row: row)
      return view
    }
    private func makeCell(_ field: UsageSessionColumn) -> NSView {
      if field == .title {
        let btn = MacPressButton(frame: .zero)
        btn.configurePlainPress(target: self, action: #selector(openSession(_:)))
        btn.setLeadingAlignment()
        (btn.font, btn.lineBreakMode) = (font, .byTruncatingTail)
        btn.setButtonTint(.controlAccent)
        return btn
      }
      let label = NSTextField(labelWithString: "")
      label.cell = UsageValueFieldCell(textCell: "")
      (label.isEditable, label.isSelectable, label.isBordered, label.drawsBackground) = (
        false, false, false, false
      )
      (label.lineBreakMode, label.font) = (.byTruncatingTail, field == .cost ? costFont : font)
      return label
    }
    @objc private func openSession(_ sender: NSButton) {
      let row = table.row(for: sender)
      if canOpen, rows.indices.contains(row) { input?.openSession?(rows[row].id) }
    }
    private func configure(_ view: NSView, _ field: UsageSessionColumn, row index: Int) {
      let row = rows[index]
      let alignment: NSTextAlignment = context.layoutDirection == .rightToLeft ? .right : .left
      if let btn = view as? NSButton {
        (btn.font, btn.alignment) = (font, alignment)
        if btn.title != row.title { btn.title = row.title }
        if btn.isEnabled != canOpen {
          if !canOpen, unsafe btn.window?.firstResponder === btn {
            Task { @MainActor [weak self, weak btn] in
              if self?.canOpen == false { btn?.isEnabled = false }
            }
          } else {
            btn.isEnabled = canOpen
          }
        }
        return
      }
      guard let label = view as? NSTextField else { return }
      (label.font, label.alignment) = (field == .cost ? costFont : font, alignment)
      let text: String
      switch field {
      case .title: return
      case .model: text = row.model
      case .harness: text = row.harness
      case .cost: text = row.costText
      case .updatedAt:
        let now = Date.now
        let style = Date.AnchoredRelativeFormatStyle(
          anchor: row.updatedAt, presentation: .named, locale: locale ?? .current)
        text = style.format(now)
        if let next = style.discreteInput(after: now) { wake(at: next) }
      }
      if label.stringValue != text { label.stringValue = text }
    }
    private func wake(at date: Date) {
      if let clock, clock.fireDate <= date { return }
      clock?.invalidate()
      let next = Timer(
        fireAt: max(date, .now.addingTimeInterval(0.05)), interval: 0, target: self,
        selector: #selector(tick), userInfo: nil, repeats: false)
      clock = next
      RunLoop.main.add(next, forMode: .common)
    }
    @objc private func tick() {
      clock = nil
      refreshVisible(dateOnly: true)
    }
    private func refreshVisible(dateOnly: Bool = false) {
      let range = table.rows(in: table.visibleRect)
      guard range.length > 0, range.location < rows.count else { return }
      for row in range.location..<min(NSMaxRange(range), rows.count) {
        for (index, field) in UsageSessionColumn.allCases.enumerated()
        where !dateOnly || field == .updatedAt {
          if let view = table.view(atColumn: index, row: row, makeIfNecessary: false) {
            configure(view, field, row: row)
          }
        }
      }
    }
  }
#else
  private func updateMacUsageTable(
    _ existing: NativeView?, _ input: UsageSessionList, in context: NativeViewContext
  ) -> NativeView? { nil }
#endif
