import SwiftUI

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

  final class Line {
    let entry: TaskHistoryLine
    let text: NSAttributedString
    let time: NSAttributedString
    let timeWidth: CGFloat
    let tint: PlatformColor
    private var heights = BoundedCache<CGFloat, CGFloat>(limit: 3)

    init(_ entry: TaskHistoryLine, layout: TaskHistoryEventLayout, environment: EnvironmentValues) {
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
      tint = PlatformColor(TaskStyle.segment(entry.state).resolve(in: environment))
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
  private var weight: LegibilityWeight?
  private var locale: Locale?
  private var layouts = BoundedCache<CGFloat, Geometry>(limit: 4)
  private var entries: [TaskHistoryLine] = []
  var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }

  func update(_ next: [TaskHistoryLine], environment: EnvironmentValues) -> Bool {
    let style = InspectorTaskAppearance(environment, expanded: true, flashed: false)
    let ink = PlatformColor(ThemeColor.primary.resolve(in: environment))
    let muted = PlatformColor(Theme.secondary.resolve(in: environment))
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

  private func updateFonts(_ environment: EnvironmentValues) {
    #if os(macOS)
      let separatorFont = NSFont.preferredFont(forTextStyle: .caption2)
      let timeWeight = NSFont.Weight.regular
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let bold = environment.legibilityWeight == .bold
      font = bold ? .boldSystemFont(ofSize: caption.pointSize) : caption
      let timeWeight = bold ? UIFont.Weight.bold : .regular
      let separatorFont = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits)
      stacked = environment.dynamicTypeSize.isAccessibilitySize
    #endif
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
