#if os(macOS)
  import OmnigentPlatform
  import AppKit

  struct SearchResultFonts: Equatable {
    let body = CodeTypography.shared.nativeFont(size: 12)
    let gutter = CodeTypography.shared.nativeFont(size: 11)
    let bold: NSFont

    init() {
      bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
    }

    var rowHeight: CGFloat {
      ceil(max(body.ascender - body.descender, gutter.ascender - gutter.descender)) + 6
    }
  }

  final class MacSearchMatchCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("search-line")
    private(set) var match: ContentMatch?
    private(set) var preview = NSAttributedString()
    private var number = NSAttributedString()
    private var fonts: SearchResultFonts?
    private var scheme: InterfaceScheme?
    var open: ((ContentMatch) -> Void)?

    func show(_ match: ContentMatch, fonts: SearchResultFonts, scheme: InterfaceScheme) {
      guard self.match != match || self.fonts != fonts || self.scheme != scheme else { return }
      self.match = match
      self.fonts = fonts
      self.scheme = scheme
      number = NSAttributedString(
        string: String(match.line),
        attributes: [
          .font: fonts.gutter, .foregroundColor: NSColor.tertiaryLabelColor,
        ])
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      let text = NSMutableAttributedString(
        string: match.text,
        attributes: [
          .font: fonts.body, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ])
      if let range = match.match.utf16Range(in: match.text) {
        text.addAttributes(
          [.backgroundColor: WorkspaceTheme.matchBackground(scheme), .font: fonts.bold],
          range: NSRange(range, in: match.text))
      }
      preview = text
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel("Line \(match.line): \(match.text)")
      needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
      guard let match, let open else { return false }
      open(match)
      return true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let fonts else { return }
      let numberSize = number.size()
      let gutter = max(28, ceil(numberSize.width))
      let leading = 10 + gutter + 8
      let width = max(0, bounds.width - leading - 10)
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      let bodyHeight = ceil(fonts.body.ascender - fonts.body.descender + fonts.body.leading)
      let top = floor((bounds.height - bodyHeight) / 2)
      let numberX = rightToLeft ? bounds.width - 10 - gutter : 10 + gutter - numberSize.width
      number.draw(at: .init(x: numberX, y: top + fonts.body.ascender - fonts.gutter.ascender))
      preview.draw(
        in: .init(x: rightToLeft ? 10 : leading, y: top, width: width, height: bounds.height - top))
    }
  }

  final class MacSearchFileCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("search-file")
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private(set) var path: String?
    private var matchCount = 0
    private var symbol: String?

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.contentTintColor = .secondaryLabelColor
      addSubview(icon)
      name.font = .systemFont(ofSize: 12, weight: .semibold)
      name.lineBreakMode = .byTruncatingTail
      folder.font = .systemFont(ofSize: 11)
      folder.textColor = .secondaryLabelColor
      folder.lineBreakMode = .byTruncatingHead
      count.font = .systemFont(ofSize: 10, weight: .semibold)
      count.alignment = .center
      count.wantsLayer = true
      count.layer?.cornerRadius = 7
      for label in [name, folder, count] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        addSubview(label)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ file: ContentSearchFile) {
      guard path != file.path || matchCount != file.matches.count else { return }
      path = file.path
      matchCount = file.matches.count
      name.stringValue = WorkspacePaths.name(of: file.path)
      folder.stringValue = WorkspacePaths.directory(of: file.path)
      count.stringValue = String(matchCount)
      let nextSymbol = FileIcons.symbol(forName: name.stringValue)
      if nextSymbol != symbol {
        symbol = nextSymbol
        icon.image = NSImage(systemSymbolName: nextSymbol, accessibilityDescription: nil)
      }
      setAccessibilityLabel(file.path)
      setAccessibilityValue(count.stringValue)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, width: CGFloat, height: CGFloat) {
        view.frame = .init(
          x: rightToLeft ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2), width: max(0, width), height: height)
      }
      let badgeWidth = ceil(count.intrinsicContentSize.width) + 10
      let trailing = max(0, bounds.width - 10 - badgeWidth)
      let nameWidth = min(ceil(name.intrinsicContentSize.width), max(0, trailing - 34))
      place(icon, leading: 10, width: 13, height: 14)
      place(name, leading: 29, width: nameWidth, height: 17)
      place(folder, leading: 35 + nameWidth, width: trailing - nameWidth - 39, height: 16)
      place(count, leading: trailing, width: badgeWidth, height: 15)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      count.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
    }
  }
#endif
