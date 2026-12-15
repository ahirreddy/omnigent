import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

  init(_ daily: [UsageAmount], calendar: Calendar = .current) {
    var values: [Date: Double] = [:]
    for amount in daily where amount.costUSD.isFinite {
      guard let date = amount.day(in: calendar) else { continue }
      values[date, default: 0] += amount.costUSD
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
  let daily: [UsageAmount]
  let formatCost: @MainActor (Double) -> String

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
