#if os(macOS)
  import AppKit

  final class SourceGutter: NSRulerView {
    struct Badge {
      let line: Int
      let rect: CGRect
      let comments: [FileCommentLine]
    }

    weak var owner: MacSourceScrollView?
    var font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    var markedRect: CGRect?
    var markedColor = NSColor.clear
    private var numbers: [(Int, CGRect)] = []
    private var buttons: [Int: NSButton] = [:]
    private var commentIDs: [Int: String] = [:]

    func show(_ numbers: [(Int, CGRect)], badges: [Badge]) {
      self.numbers = numbers
      let visible = Set(badges.map(\.line))
      for key in buttons.keys where !visible.contains(key) {
        buttons.removeValue(forKey: key)?.removeFromSuperview()
        commentIDs.removeValue(forKey: key)
      }
      for badge in badges {
        let line = badge.line
        let comments = badge.comments
        guard let first = comments.first else { continue }
        let button: NSButton
        if let existing = buttons[line] {
          button = existing
        } else {
          button = NSButton(title: String(line), target: self, action: #selector(openComment(_:)))
          button.image = NSImage(
            systemSymbolName: "text.bubble.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
          button.imagePosition = .imageLeading
          button.alignment = .right
          button.isBordered = false
          button.tag = line
          addSubview(button)
          buttons[line] = button
        }
        button.font = font
        button.setAccessibilityLabel("\(comments.count) comments on line \(line)")
        button.setAccessibilityIdentifier("workspace.code.comment.\(line)")
        button.frame = CGRect(
          x: 0, y: badge.rect.minY, width: ruleThickness - 10, height: badge.rect.height)
        commentIDs[line] = first.id
      }
      needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
      if let markedRect {
        markedColor.setFill()
        rect.intersection(
          CGRect(x: 0, y: markedRect.minY, width: ruleThickness, height: markedRect.height)
        ).fill()
      }
      let attrs: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor.tertiaryLabelColor,
      ]
      for (number, row) in numbers where row.intersects(rect) {
        let label = NSAttributedString(string: String(number), attributes: attrs)
        let size = label.size()
        label.draw(
          at: CGPoint(x: ruleThickness - 10 - ceil(size.width), y: row.midY - ceil(size.height) / 2)
        )
      }
    }

    override func menu(for event: NSEvent) -> NSMenu? { owner?.sourceMenu(for: event) }

    @objc private func openComment(_ sender: NSButton) {
      if let id = commentIDs[sender.tag] { owner?.showComment(id) }
    }
  }
#endif
