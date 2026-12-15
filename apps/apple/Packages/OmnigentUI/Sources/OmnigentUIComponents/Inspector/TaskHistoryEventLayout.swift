import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
