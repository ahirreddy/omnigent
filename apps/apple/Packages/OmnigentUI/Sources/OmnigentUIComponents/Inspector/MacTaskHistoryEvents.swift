#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacTaskHistoryEvents: NSViewRepresentable {
    let entries: [TaskHistoryLine]

    func makeNSView(context: Context) -> MacTaskHistoryDocument { MacTaskHistoryDocument() }

    func updateNSView(_ document: MacTaskHistoryDocument, context: Context) {
      document.show(entries, environment: context.environment)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacTaskHistoryDocument, context: Context
    )
      -> CGSize?
    {
      guard let width = proposal.width, width.isFinite else { return nil }
      return CGSize(width: width, height: nsView.layoutLines(width: width).height)
    }
  }

  final class MacTaskHistoryDocument: NSView {
    struct Geometry {
      var frames: [CGRect]
      var height: CGFloat
    }

    private struct Line {
      let entry: TaskHistoryLine
      let text: NSAttributedString
      let time: NSAttributedString
      let timeWidth: CGFloat
      let tint: NSColor
    }

    private let font = NSFont.preferredFont(forTextStyle: .caption1)
    private let separatorFont = NSFont.preferredFont(forTextStyle: .caption2)
    private let gap = Theme.Spacing.small
    private var textHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) }
    private var lines: [Line] = []
    private var entries: [TaskHistoryLine] = []
    private var primary: NSColor?
    private var secondary: NSColor?
    private var previousStyle: InspectorTaskAppearance?
    private var locale: Locale?
    private var restart = NSAttributedString()
    private var layouts = BoundedCache<CGFloat, Geometry>(limit: 4)

    override var isFlipped: Bool { true }

    func show(_ next: [TaskHistoryLine], environment: EnvironmentValues) {
      let style = InspectorTaskAppearance(environment, expanded: true, flashed: false)
      let primary = NSColor(ThemeColor.primary.resolve(in: environment))
      let secondary = NSColor(Theme.secondary.resolve(in: environment))
      let restyle =
        style != previousStyle || primary != self.primary || secondary != self.secondary
        || environment.locale != locale
      guard entries != next || restyle else { return }
      previousStyle = style
      self.primary = primary
      self.secondary = secondary
      locale = environment.locale
      let timeFont = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
      restart = NSAttributedString(
        string: String(localized: "Restarted", locale: environment.locale),
        attributes: [.font: separatorFont, .foregroundColor: secondary])
      let previous = lines
      lines = next.enumerated().map { index, entry in
        if !restyle, previous.indices.contains(index), previous[index].entry == entry {
          return previous[index]
        }
        let text = NSMutableAttributedString(
          string: entry.label, attributes: [.font: font, .foregroundColor: primary])
        text.append(
          NSAttributedString(
            string: entry.detailSuffix, attributes: [.font: font, .foregroundColor: secondary]))
        let time = NSAttributedString(
          string: entry.timeText, attributes: [.font: timeFont, .foregroundColor: secondary])
        return Line(
          entry: entry, text: text, time: time, timeWidth: ceil(time.size().width),
          tint: NSColor(TaskStyle.segment(entry.state).resolve(in: environment)))
      }
      entries = next
      layouts = BoundedCache(limit: 4)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      needsDisplay = true
    }

    func layoutLines(width: CGFloat) -> Geometry {
      layouts.value(for: width) {
        var frames: [CGRect] = []
        var top: CGFloat = 0
        let separatorHeight = ceil(restart.size().height)
        for line in lines {
          if line.entry.restarted { top += separatorHeight + gap }
          let labelWidth = max(1, width - 6 - 2 * gap - line.timeWidth)
          let rect = line.text.boundingRect(
            with: CGSize(width: labelWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
          let height = max(textHeight, ceil(rect.height))
          frames.append(CGRect(x: 0, y: top, width: width, height: height))
          top += height + gap
        }
        return Geometry(frames: frames, height: max(0, top - gap))
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      let geometry = layoutLines(width: bounds.width)
      let separatorSize = restart.size()
      for (line, frame) in zip(lines, geometry.frames) {
        if line.entry.restarted {
          let separator = CGRect(
            x: 0, y: frame.minY - gap - ceil(separatorSize.height),
            width: bounds.width, height: ceil(separatorSize.height))
          if separator.intersects(dirtyRect) {
            drawRestart(in: separator, width: separatorSize.width)
          }
        }
        if frame.maxY <= dirtyRect.minY { continue }
        if frame.minY >= dirtyRect.maxY { break }
        line.tint.setFill()
        let dot = CGRect(x: 0, y: frame.minY + ceil(font.ascender) - 6, width: 6, height: 6)
        NSBezierPath(ovalIn: dot).fill()
        let time = CGRect(
          x: frame.maxX - line.timeWidth, y: frame.minY, width: line.timeWidth,
          height: textHeight)
        let label = CGRect(
          x: dot.maxX + gap, y: frame.minY,
          width: max(0, time.minX - dot.maxX - 2 * gap), height: frame.height)
        line.text.draw(with: label, options: [.usesLineFragmentOrigin, .usesFontLeading])
        line.time.draw(in: time)
      }
    }

    private func drawRestart(in rect: CGRect, width: CGFloat) {
      let title = CGRect(
        x: max(0, (rect.width - width) / 2), y: rect.minY,
        width: min(rect.width, ceil(width)), height: rect.height)
      NSColor.separatorColor.setFill()
      NSRect(x: 0, y: floor(rect.midY), width: max(0, title.minX - gap), height: 1).fill()
      NSRect(
        x: title.maxX + gap, y: floor(rect.midY), width: max(0, bounds.width - title.maxX - gap),
        height: 1
      ).fill()
      restart.draw(in: title)
    }

    override func accessibilityChildren() -> [Any] {
      let geometry = layoutLines(width: bounds.width)
      return zip(lines, geometry.frames).map { line, frame in
        let item = NSAccessibilityElement()
        item.setAccessibilityRole(.staticText)
        item.setAccessibilityParent(self)
        let text = (line.entry.restarted ? restart.string + ", " : "") + line.text.string
        item.setAccessibilityLabel(text + ", " + line.time.string)
        item.setAccessibilityFrameInParentSpace(
          CGRect(
            x: frame.minX, y: bounds.height - frame.maxY, width: frame.width, height: frame.height))
        return item
      }
    }
  }
#endif
