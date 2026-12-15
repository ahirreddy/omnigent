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

  private func breakdown(_ amounts: [UsageAmount]) -> NativeView {
    guard let input, !amounts.isEmpty else { return empty("No data") }
    let maximum = amounts.map(\.costUSD).filter(\.isFinite).max() ?? 0
    let list = NativeStack(spacing: Theme.Spacing.small, insets: .init(horizontal: 0, vertical: 8))
    for amount in amounts {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      let label = contentLabel(amount.label, font: context.font(.caption1), lines: 1)
      label.explain(amount.label)
      row.append(label, share: 1)
      let ratio = maximum > 0 && amount.costUSD.isFinite ? amount.costUSD / maximum : 0
      row.append(UsageAmountBar(fraction: CGFloat(ratio), in: context), share: 2)
      row.append(context.formDetail(input.actions.formatCost(amount.costUSD)))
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
