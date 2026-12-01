#if os(macOS)
  import AppKit

  final class RecentSessionButton: MacPressButton {
    var choose: ((_ commit: Bool) -> Void)?
    private(set) var session: RecentSessionRow?
    private var selected = false
    private var nameWidth: CGFloat = 0
    private var agentWidth: CGFloat = 0
    private var name = NSAttributedString(string: "")
    private var agent = NSAttributedString(string: "")
    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

    private static let textHeight = ceil(
      "M".size(withAttributes: [.font: font]).height)
    static let rowHeight = textHeight + 2 * Theme.Spacing.extraSmall
    private static let paragraph: NSParagraphStyle = {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      return style
    }()

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(activate)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ row: RecentSessionRow, selected: Bool) {
      let changed = session != row
      guard changed || self.selected != selected else { return }
      if changed {
        if session?.id != row.id { cancelPress() }
        session = row
        setAccessibilityIdentifier("recent-session-\(row.id)")
        setAccessibilityLabel("\(row.title), \(row.agent)")
      }
      self.selected = selected
      name = Self.text(row.title, color: selected ? .white : .labelColor)
      agent = Self.text(
        row.agent, color: selected ? .white.withAlphaComponent(0.85) : .secondaryLabelColor)
      if changed {
        nameWidth = ceil(name.size().width)
        agentWidth = ceil(agent.size().width)
      }
      setAccessibilitySelected(selected)
      needsDisplay = true
    }

    private static func text(_ string: String, color: NSColor) -> NSAttributedString {
      NSAttributedString(
        string: string,
        attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    override func draw(_ dirtyRect: NSRect) {
      if selected {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
      }
      let content = bounds.insetBy(dx: Theme.Spacing.small, dy: 0)
      let width = min(agentWidth, max(0, content.width * 0.5))
      let visibleNameWidth = min(nameWidth, max(0, content.width - width - Theme.Spacing.medium))
      let leftToRight = userInterfaceLayoutDirection == .leftToRight
      let height = Self.textHeight
      let textOriginY = (bounds.height - height) * 0.5
      name.draw(
        in: NSRect(
          x: leftToRight ? content.minX : content.maxX - visibleNameWidth, y: textOriginY,
          width: visibleNameWidth, height: height))
      agent.draw(
        in: NSRect(
          x: leftToRight ? content.maxX - width : content.minX, y: textOriginY, width: width,
          height: height))
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      choose?(false)
    }
    @objc private func activate() { choose?(true) }
  }
#endif
