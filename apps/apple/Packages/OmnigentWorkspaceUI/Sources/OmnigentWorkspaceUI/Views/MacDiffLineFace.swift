#if os(macOS)
  import AppKit
  import SwiftUI

  /// A patch line keeps selectable source text and paints its noninteractive gutter directly.
  struct MacDiffLineFace: NSViewRepresentable {
    let line: PatchLineFace
    let highlight: Range<Int>?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.layoutDirection) private var direction

    init(_ line: PatchLineFace, highlight: Range<Int>?) {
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
      line.size(proposal, natural: nsView.naturalWidth)
    }
  }

  final class MacPatchLineView: NSView {
    let code = NSTextField(labelWithString: "")
    private var endMark: NSImageView?
    private var line: PatchLineFace?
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
      _ line: PatchLineFace, highlight: Range<Int>?, scheme: ColorScheme, rightToLeft: Bool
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
      _ line: PatchLineFace, highlight: Range<Int>?, font codeFont: NSFont,
      scheme: ColorScheme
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
      }
    }
  }
#endif
