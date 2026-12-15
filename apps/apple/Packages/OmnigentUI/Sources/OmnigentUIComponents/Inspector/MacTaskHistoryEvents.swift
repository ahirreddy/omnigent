#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacTaskHistoryDocument: NSView {
    private let content = TaskHistoryEventLayout()
    private var rtl = false
    private var gap: CGFloat { Theme.Spacing.small }
    private var restart: NSAttributedString { content.restart }
    override var isFlipped: Bool { true }

    func show(_ entries: [TaskHistoryLine], environment: NativeViewContext) {
      let direction = environment.layoutDirection == .rightToLeft
      guard content.update(entries, environment: environment) || rtl != direction else { return }
      rtl = direction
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
      for index in geometry.firstVisible(at: dirtyRect.minY)..<content.lines.count {
        let line = content.lines[index]
        let frame = geometry.frames[index]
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
        let columns = content.columns(for: line, in: frame, rtl: rtl)
        line.tint.setFill()
        NSBezierPath(ovalIn: columns.dot).fill()
        line.text.draw(with: columns.label, options: [.usesLineFragmentOrigin, .usesFontLeading])
        line.time.draw(in: columns.time)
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
