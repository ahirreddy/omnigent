#if os(macOS)
  import AppKit
  import SwiftUI

  /// A patch line keeps selectable source text and paints its noninteractive gutter directly.
  struct MacDiffLineFace: NSViewRepresentable {
    enum Line: Equatable {
      case unified(DiffLine, compact: Bool)
      case side(SplitCell?)

      var text: String {
        switch self {
        case .unified(let line, _): line.text
        case .side(let cell): cell?.text ?? ""
        }
      }

      var kind: DiffLineKind? {
        switch self {
        case .unified(let line, _): line.kind
        case .side(let cell): cell?.kind
        }
      }

      var codeOffset: CGFloat {
        switch self {
        case .unified(_, let compact):
          (compact ? DiffGutter.compactWidth + 4 : 2 * (DiffGutter.width + 4)) + 16
        case .side: DiffGutter.width + 8
        }
      }

      var missingNewline: Bool {
        if case .unified(let line, _) = self { return line.missingNewline }
        return false
      }
    }

    let line: Line
    let highlight: Range<Int>?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    init(_ line: Line, highlight: Range<Int>?) {
      self.line = line
      self.highlight = highlight
    }

    func makeNSView(context: Context) -> MacPatchLineView { MacPatchLineView() }

    func updateNSView(_ view: MacPatchLineView, context: Context) {
      view.show(line, highlight: highlight, scheme: scheme, rightToLeft: direction == .rightToLeft)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacPatchLineView, context: Context)
      -> CGSize?
    {
      let natural = nsView.naturalWidth
      let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural
      switch line {
      case .unified: return CGSize(width: max(natural, proposed), height: WorkspaceTheme.lineHeight)
      case .side: return CGSize(width: proposed, height: WorkspaceTheme.lineHeight)
      }
    }
  }

  final class MacPatchLineView: NSView {
    let code = NSTextField(labelWithString: "")
    private var endMark: NSImageView?
    private var line: MacDiffLineFace.Line?
    private var highlight: Range<Int>?
    private var scheme: ColorScheme?
    private var rightToLeft = false
    private var bodyFont: NSFont?
    private var gutterFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private var codeWidth: CGFloat = 0
    private var background = NSColor.clear
    private var gutterBackground = NSColor.clear

    var naturalWidth: CGFloat {
      (line?.codeOffset ?? 0) + codeWidth + (line?.missingNewline == true ? 16 : 0) + 16
    }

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

    func show(
      _ line: MacDiffLineFace.Line, highlight: Range<Int>?, scheme: ColorScheme, rightToLeft: Bool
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
      gutterBackground = NSColor(WorkspaceTheme.gutterBackground(scheme))
      background = NSColor(WorkspaceTheme.lineBackground(line.kind, scheme))
      updateSource(line, highlight: highlight, font: codeFont, scheme: scheme)
      updateEndMark(visible: line.missingNewline)
      needsLayout = true
      needsDisplay = true
    }

    private func updateSource(
      _ line: MacDiffLineFace.Line, highlight: Range<Int>?, font codeFont: NSFont,
      scheme: ColorScheme
    ) {
      let text = DiffText.display(line.text)
      let attributed = NSMutableAttributedString(
        string: text, attributes: [.font: codeFont, .foregroundColor: NSColor.labelColor])
      let mark: (Range<String.Index>?, Color)?
      if let highlight {
        mark = (DiffText.match(highlight, in: text), WorkspaceTheme.matchBackground(scheme))
      } else if case .side(let cell?) = line {
        mark = (cell.changedRange(in: text), WorkspaceTheme.spanBackground(cell.kind, scheme))
      } else {
        mark = nil
      }
      if let mark, let range = mark.0 {
        attributed.addAttributes(
          [
            .backgroundColor: NSColor(mark.1),
            .font: NSFontManager.shared.convert(codeFont, toHaveTrait: .boldFontMask),
          ], range: NSRange(range, in: text))
      }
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
      let gutterWidth: CGFloat
      switch line {
      case .unified: gutterWidth = line.codeOffset - 16
      case .side: gutterWidth = line.codeOffset
      }
      gutterBackground.setFill()
      NSRect(
        x: rightToLeft ? bounds.width - gutterWidth : 0, y: 0, width: gutterWidth,
        height: bounds.height
      ).fill()
      switch line {
      case .unified(let value, let compact):
        let width = compact ? DiffGutter.compactWidth : DiffGutter.width
        for (index, number) in DiffGutter.numbers(value, compact: compact).enumerated() {
          if let number {
            draw(
              String(number), trailing: CGFloat(index) * (width + 4) + width, font: gutterFont,
              color: .tertiaryLabelColor)
          }
        }
        if value.kind != .context, let font = bodyFont {
          draw(
            value.kind == .added ? "+" : "-", trailing: gutterWidth + 12, font: font,
            color: value.kind == .added ? .systemGreen : .systemRed)
        }
      case .side(let cell):
        if let cell {
          draw(
            String(cell.number), trailing: DiffGutter.width, font: gutterFont,
            color: .tertiaryLabelColor)
        }
      }
    }

    private func draw(_ value: String, trailing: CGFloat, font: NSFont, color: NSColor) {
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
      let size = value.size(withAttributes: attributes)
      value.draw(
        at: NSPoint(
          x: rightToLeft ? bounds.width - trailing : trailing - size.width,
          y: floor((bounds.height - size.height) / 2)), withAttributes: attributes)
    }
  }
#endif
