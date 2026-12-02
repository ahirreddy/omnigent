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
    private let content = TaskHistoryEventLayout()
    private var gap: CGFloat { Theme.Spacing.small }
    private var restart: NSAttributedString { content.restart }
    override var isFlipped: Bool { true }

    func show(_ entries: [TaskHistoryLine], environment: EnvironmentValues) {
      guard content.update(entries, environment: environment) else { return }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      needsDisplay = true
    }

    func layoutLines(width: CGFloat) -> TaskHistoryEventLayout.Geometry {
      content.geometry(width: width)
    }

    override func draw(_ dirtyRect: NSRect) {
      let geometry = layoutLines(width: bounds.width)
      let separatorSize = restart.size()
      for (line, frame) in zip(content.lines, geometry.frames) {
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
        let dot = CGRect(x: 0, y: frame.minY + ceil(content.font.ascender) - 6, width: 6, height: 6)
        NSBezierPath(ovalIn: dot).fill()
        let time = CGRect(
          x: frame.maxX - line.timeWidth, y: frame.minY, width: line.timeWidth,
          height: content.lineHeight)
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
      return zip(content.lines, geometry.frames).map { line, frame in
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
