#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A patch line draws its gutter beside selectable text and an optional review target.
  final class MacPatchLineView: NSView {
    let code: NSTextField = PatchSourceField(labelWithString: "")
    private var endMark: NSImageView?
    private var review: PatchLineReview? { reviewButton?.review }
    private var reviewButton: PatchReviewButton?
    private var line: PatchLineFace?
    private var highlight: Range<Int>?
    private var scheme: InterfaceScheme?
    private var rightToLeft = false
    private var bodyFont: NSFont?
    private var gutterFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private var codeWidth: CGFloat = 0
    private var background = NSColor.clear
    private var gutterBackground = NSColor.clear

    var measuredSourceWidth: CGFloat {
      max(0, codeWidth - 4) + (line?.missingNewline == true ? 16 : 0)
    }

    var naturalWidth: CGFloat { (line?.codeOffset ?? 0) + measuredSourceWidth + 20 }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      code.isSelectable = true
      code.maximumNumberOfLines = 1
      code.lineBreakMode = .byTruncatingTail
      addSubview(code)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func updateReview(_ next: PatchLineReview?) {
      let old = review
      if let next {
        let button =
          reviewButton ?? PatchReviewButton(title: "", target: self, action: #selector(chooseLine))
        if reviewButton == nil {
          button.isTransparent = true
          button.isBordered = false
          button.toolTip = "Comment on this line; Shift-click to choose a range"
          addSubview(button)
          reviewButton = button
        }
        button.review = next
        button.setAccessibilityLabel(next.label)
      } else {
        reviewButton?.removeFromSuperview()
        reviewButton = nil
      }
      if old?.gutter != next?.gutter { needsLayout = true }
      if old?.selected != next?.selected || old?.gutter != next?.gutter { needsDisplay = true }
    }

    @objc private func chooseLine() {
      review?.choose(extend: NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
    }

    private var reviewRect: CGRect {
      let width = review?.gutter ?? 0
      return CGRect(
        x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: bounds.height)
    }

    func show(
      _ line: PatchLineFace, highlight: Range<Int>?, scheme: InterfaceScheme, rightToLeft: Bool
    ) {
      let codeFont = CodeTypography.shared.nativeFont(size: 12)
      let gutter = CodeTypography.shared.nativeFont(size: 11)
      guard
        self.line != line || self.highlight != highlight || self.scheme != scheme
          || self.rightToLeft != rightToLeft || bodyFont != codeFont || gutterFont != gutter
      else { return }
      self.line = line
      self.scheme = scheme
      self.highlight = highlight
      self.rightToLeft = rightToLeft
      bodyFont = codeFont
      gutterFont = gutter
      gutterBackground = WorkspaceTheme.gutterBackground(scheme)
      background = WorkspaceTheme.lineBackground(line.kind, scheme)
      updateSource(line, highlight: highlight, font: codeFont, scheme: scheme)
      updateEndMark(visible: line.missingNewline)
      needsLayout = true
      needsDisplay = true
    }

    private func updateSource(
      _ line: PatchLineFace, highlight: Range<Int>?, font codeFont: NSFont,
      scheme: InterfaceScheme
    ) {
      let attributed = line.attributedSource(highlight: highlight, font: codeFont, scheme: scheme)
      code.font = codeFont
      code.attributedStringValue = attributed
      code.setAccessibilityElement(line.kind != nil)
      codeWidth = ceil(attributed.size().width) + 4
      code.alignment = rightToLeft ? .right : .left
    }

    private func updateEndMark(visible: Bool) {
      if visible, endMark == nil {
        let mark = NSImageView(
          image: NSImage(
            systemSymbolName: "return", accessibilityDescription: "No newline at end of file")
            ?? NSImage())
        mark.contentTintColor = .systemRed
        mark.toolTip = "No newline at end of file"
        addSubview(mark)
        endMark = mark
      }
      endMark?.isHidden = !visible
    }

    override func layout() {
      super.layout()
      reviewButton?.frame = reviewRect
      guard let line, let font = bodyFont else { return }
      let height = ceil(font.ascender - font.descender + font.leading) + 2
      let width = max(0, bounds.width - line.codeOffset)
      code.frame = CGRect(
        x: rightToLeft ? 0 : line.codeOffset, y: floor((bounds.height - height) / 2), width: width,
        height: height)
      if line.missingNewline {
        let start = line.codeOffset + codeWidth + 4
        endMark?.frame = CGRect(
          x: rightToLeft ? bounds.width - start - 10 : start, y: floor(bounds.midY - 5), width: 10,
          height: 10)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let line else { return }
      background.setFill()
      dirtyRect.fill()
      gutterBackground.setFill()
      line.gutterRect(in: bounds, rightToLeft: rightToLeft).fill()
      if let bodyFont {
        line.drawGutter(in: bounds, rightToLeft: rightToLeft, body: bodyFont, gutter: gutterFont)
        if review?.selected == true {
          NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
          reviewRect.fill()
        }
      }
    }
  }

  /// A review click can outlive the row under the pointer while the table scrolls or updates.
  private final class PatchReviewButton: NSButton {
    var review: PatchLineReview?
    private var pressedAnchor: DiffLineAnchor?

    override func mouseDown(with event: NSEvent) {
      pressedAnchor = isEnabled ? review?.anchor : nil
    }

    override func mouseUp(with event: NSEvent) {
      defer { pressedAnchor = nil }
      guard isEnabled, let review, pressedAnchor == review.anchor,
        bounds.contains(convert(event.locationInWindow, from: nil))
      else { return }
      review.choose(extend: event.modifierFlags.contains(.shift))
    }
  }

  /// A plain click navigates the diff. A drag or word selection keeps the field editor for copying.
  private final class PatchSourceField: NSTextField {
    override func mouseDown(with event: NSEvent) {
      super.mouseDown(with: event)
      guard let scroll = enclosingScrollView as? MacFileDiffScroll,
        let editor = currentEditor(), editor.selectedRange.length == 0
      else { return }
      unsafe window?.makeFirstResponder(scroll.documentView)
    }
  }
#endif
