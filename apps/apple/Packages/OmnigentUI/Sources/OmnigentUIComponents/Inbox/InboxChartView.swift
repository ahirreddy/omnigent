import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct InboxChartView {
  let chart: InboxChart

  func makeView(in context: NativeViewContext) -> NativeView {
    let column = NativeStack(spacing: Theme.Spacing.small)
    column.append(contentLabel(chart.title, font: context.font(.callout, weight: .medium)))
    column.append(InboxChartPlot(chart: chart, context: context), fixed: 192)
    if let source = chart.source {
      let label = "Source: \(source)"
      if let url = chart.sourceURL {
        column.append(ContentAction(label, in: context) { context.openURL(url) })
      } else {
        column.append(contentLabel(label, font: context.font(.caption1), color: .secondaryText))
      }
    }
    return column.named("inbox-chart")
  }

  /// A value with the chart's unit, as the web: `12 ms`, `40%`, `1.25`, at most two decimals.
  nonisolated static func format(_ value: Double, unit: String?) -> String {
    let text: String
    if value.rounded() == value, abs(value) < 1e15 {
      text = String(Int64(value))
    } else {
      let hundredths = (value * 100).rounded() / 100
      text =
        hundredths.rounded() == hundredths && abs(hundredths) < 1e15
        ? String(Int64(hundredths)) : "\(hundredths)"
    }
    guard let unit, !unit.isEmpty else { return text }
    return unit == "%" ? "\(text)%" : "\(text) \(unit)"
  }
}

/// Uses separate positive and negative stacks so the zero line and both extrema are visible.
nonisolated struct InboxPlotScale {
  struct Point {
    let index: Int
    let value: Double
    let start: Double
    var end: Double { start + value }
  }

  let series: [[Point]]
  let lower: Double
  let upper: Double

  init(_ chart: InboxChart) {
    var positive = [Double](repeating: 0, count: chart.labels.count)
    var negative = positive
    var high = 0.0
    var low = 0.0
    series = chart.series.map { data in
      data.values.prefix(chart.labels.count).enumerated().compactMap { index, value in
        guard let value, value.isFinite else { return nil }
        let baseline = value >= 0 ? positive[index] : negative[index]
        let point = Point(index: index, value: value, start: baseline)
        guard point.end.isFinite else { return nil }
        if chart.isBar {
          if value >= 0 { positive[index] = point.end } else { negative[index] = point.end }
        }
        high = max(high, point.end)
        low = min(low, point.end)
        return point
      }
    }
    lower = low
    upper = high > low ? high : low + 1
  }
}

private final class InboxChartPlot: NativeLayoutView {
  private let chart: InboxChart
  private let scale: InboxPlotScale
  private let font: NativeFont
  private let colors: [NativeColor]
  private let muted = NativeColor.secondaryText

  init(chart: InboxChart, context: NativeViewContext) {
    self.chart = chart
    scale = InboxPlotScale(chart)
    font = context.font(.caption2)
    colors = [
      context.controlAccent, .systemOrange, .systemTeal, .systemPink, .systemGreen, .systemPurple,
    ]
    super.init(frame: .zero)
    let values = scale.series.enumerated().map { index, points in
      let series = points.map { point in
        "\(chart.labels[point.index]) \(InboxChartView.format(point.value, unit: chart.unit))"
      }
      return ([chart.series[index].name] + series).joined(separator: ", ")
    }.joined(separator: ". ")
    #if os(macOS)
      setAccessibilityElement(true)
      setAccessibilityRole(.image)
      setAccessibilityLabel(chart.title)
      setAccessibilityValue(values)
    #else
      contentMode = .redraw
      isOpaque = false
      isAccessibilityElement = true
      accessibilityTraits = .image
      accessibilityLabel = chart.title
      accessibilityValue = values
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func label(_ text: String, color: NativeColor? = nil) -> NSAttributedString {
    NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color ?? muted])
  }

  override func draw(_ rect: CGRect) {
    #if os(macOS)
      guard let drawing = NSGraphicsContext.current?.cgContext else { return }
    #else
      guard let drawing = UIGraphicsGetCurrentContext() else { return }
    #endif
    guard !chart.labels.isEmpty else { return }
    let ticks = (0...4).map { index in
      let value = scale.lower + Double(index) * (scale.upper - scale.lower) / 4
      return label(InboxChartView.format(value, unit: chart.unit))
    }
    let axis = min(bounds.width / 3, ticks.map { ceil($0.size().width) }.max() ?? 0)
    let line = ceil(font.ascender - font.descender + font.leading) + 5
    let top = chart.markers.isEmpty ? line / 2 : line
    let bottom = chart.series.count > 1 ? 2 * line : line
    let plot = CGRect(
      x: 0, y: top, width: bounds.width - axis - 8,
      height: bounds.height - top - bottom)
    guard plot.width > 0, plot.height > 0 else { return }
    let step = plot.width / CGFloat(chart.labels.count)
    if let band = chart.highlight {
      let start = step * CGFloat(max(0, band.lowerBound))
      let end = step * CGFloat(min(chart.labels.count - 1, band.upperBound) + 1)
      drawing.setFillColor(colors[0].applyingOpacity(0.12).cgColor)
      drawing.fill(CGRect(x: start, y: top, width: max(0, end - start), height: plot.height))
    }
    drawTicks(ticks, in: plot, step: step, drawing: drawing)
    for index in scale.series.indices {
      drawSeries(index, in: plot, step: step, drawing: drawing)
    }
    drawMarkers(in: plot, step: step, drawing: drawing)
    if chart.series.count > 1 { drawLegend(height: line) }
  }

  private func drawTicks(
    _ ticks: [NSAttributedString], in plot: CGRect, step: CGFloat,
    drawing: CGContext
  ) {
    drawing.setLineWidth(0.5)
    drawing.setLineDash(phase: 0, lengths: [3, 3])
    drawing.setStrokeColor(muted.applyingOpacity(0.45).cgColor)
    for (index, text) in ticks.enumerated() {
      let top = plot.maxY - CGFloat(index) * plot.height / 4
      drawing.move(to: CGPoint(x: 0, y: top))
      drawing.addLine(to: CGPoint(x: plot.maxX, y: top))
      drawing.strokePath()
      text.draw(at: CGPoint(x: plot.maxX + 6, y: top - text.size().height / 2))
    }
    drawing.setLineDash(phase: 0, lengths: [])
    var next: CGFloat = 0
    for (index, value) in chart.labels.enumerated() {
      let text = label(value)
      let left = min(
        max(0, (CGFloat(index) + 0.5) * step - text.size().width / 2),
        plot.maxX - text.size().width)
      if left >= next {
        text.draw(at: CGPoint(x: left, y: plot.maxY + 2))
        next = left + text.size().width + 6
      }
    }
  }

  private func drawSeries(_ index: Int, in plot: CGRect, step: CGFloat, drawing: CGContext) {
    let color = colors[index % colors.count]
    let heavy = chart.series[index].emphasis
    drawing.setFillColor(color.applyingOpacity(heavy || chart.series.count == 1 ? 1 : 0.6).cgColor)
    drawing.setStrokeColor(color.cgColor)
    drawing.setLineWidth(heavy ? 3 : 1.5)
    var previous: CGPoint?
    func position(_ value: Double) -> CGFloat {
      plot.maxY - plot.height * (value - scale.lower) / (scale.upper - scale.lower)
    }
    for point in scale.series[index] {
      let center = (CGFloat(point.index) + 0.5) * step
      let end = position(point.end)
      if chart.isBar {
        let start = position(point.start)
        drawing.fill(
          CGRect(
            x: center - step * 0.36, y: min(start, end), width: 0.72 * step,
            height: abs(start - end)))
      } else {
        let next = CGPoint(x: center, y: end)
        if let previous {
          let middle = (previous.x + center) / 2
          drawing.addCurve(
            to: next, control1: CGPoint(x: middle, y: previous.y),
            control2: CGPoint(x: middle, y: end))
        } else {
          drawing.move(to: next)
        }
        previous = next
        if scale.series[index].count == 1 {
          drawing.fillEllipse(in: CGRect(x: center - 2, y: end - 2, width: 4, height: 4))
        }
      }
    }
    drawing.strokePath()
  }

  private func drawMarkers(in plot: CGRect, step: CGFloat, drawing: CGContext) {
    drawing.setLineDash(phase: 0, lengths: [4, 3])
    drawing.setLineWidth(1)
    drawing.setStrokeColor(muted.cgColor)
    for (index, title) in chart.markers.sorted(by: { $0.key < $1.key })
    where chart.labels.indices.contains(index) {
      let center = (CGFloat(index) + 0.5) * step
      drawing.move(to: CGPoint(x: center, y: plot.minY))
      drawing.addLine(to: CGPoint(x: center, y: plot.maxY))
      drawing.strokePath()
      let text = label(title)
      text.draw(
        at: CGPoint(
          x: max(0, min(center - text.size().width / 2, plot.width - text.size().width)), y: 0))
    }
  }

  private func drawLegend(height: CGFloat) {
    let width = bounds.width / CGFloat(chart.series.count)
    for (index, series) in chart.series.enumerated() {
      let color = colors[index % colors.count]
      let text = label("● \(series.name)", color: color)
      text.draw(
        in: CGRect(
          x: CGFloat(index) * width, y: bounds.maxY - height,
          width: width, height: height))
    }
  }
}
