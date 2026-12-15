import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias DecisionFilesBase = NSView
  typealias DecisionFileSymbol = NSImage
#else
  import UIKit
  typealias DecisionFilesBase = UIView
  typealias DecisionFileSymbol = UIImage
#endif

/// One native accessibility element per changed path, sized by the enclosing request card.
struct DecisionFileRows {
  let files: [DecisionFileChange]
  let code: MessageCodeFont
}

#if os(macOS)
  extension DecisionFileRows: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionFilesView
    func makeControl(context: Context) -> DecisionFilesView { DecisionFilesView(frame: .zero) }
    func refresh(_ view: DecisionFilesView, context: Context) {
      view.update(files, style: DecisionFileStyle(context.environment, code: code))
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: DecisionFilesView, context: Context)
      -> CGSize?
    {
      nsView.size(at: proposal.width)
    }
  }
#else
  extension DecisionFileRows: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = DecisionFilesView
    func makeControl(context: Context) -> DecisionFilesView { DecisionFilesView(frame: .zero) }
    func refresh(_ view: DecisionFilesView, context: Context) {
      view.update(files, style: DecisionFileStyle(context.environment, code: code))
    }
    func measure(_ proposal: ControlSizeLimit, control uiView: DecisionFilesView, context: Context)
      -> CGSize?
    {
      uiView.size(at: proposal.width)
    }
  }
#endif

struct DecisionFileStyle: Equatable {
  let name: PlatformFont
  let caption: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let added: PlatformColor
  let removed: PlatformColor
  let separator: PlatformColor
  let rtl: Bool
  let pixel: CGFloat

  init(_ environment: NativeViewContext, code: MessageCodeFont) {
    #if os(macOS)
      let base = NSFont.preferredFont(forTextStyle: .caption1)
      name = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      separator = .separatorColor
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: environment.dynamicTypeSize.category)
      let base = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      if environment.layoutWidth == .compact {
        let footnote = UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits)
        name = .monospacedSystemFont(ofSize: footnote.pointSize, weight: .regular)
      } else {
        name = code.font(size: 12, weight: code.isHeavier ? .medium : .regular)
      }
      separator = .separator
    #endif
    caption = .monospacedDigitSystemFont(ofSize: base.pointSize, weight: .regular)
    primary = NativeColor.primaryText.resolved(in: environment)
    secondary = NativeColor.secondaryText.resolved(in: environment)
    added = ThemeColor.diffAdded.resolve(in: environment)
    removed = ThemeColor.diffRemoved.resolve(in: environment)
    rtl = environment.layoutDirection == .rightToLeft
    pixel = 1 / max(1, environment.displayScale)
  }

  func text(_ value: String, font: PlatformFont, color: PlatformColor, truncation: NSLineBreakMode)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.alignment = rtl ? .right : .left
    paragraph.lineBreakMode = truncation
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func symbol(_ kind: DecisionFileChange.Kind?) -> DecisionFileSymbol? {
    let symbol = FileChangeList.symbol(kind)
    #if os(macOS)
      return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [secondary]))
    #else
      return UIImage(systemName: symbol)?.withTintColor(secondary, renderingMode: .alwaysOriginal)
    #endif
  }
}

final class DecisionFilesView: DecisionFilesBase {
  private var rows: [DecisionFileRow] = []
  private var files: [DecisionFileChange] = []
  private var style: DecisionFileStyle?

  func update(_ files: [DecisionFileChange], style: DecisionFileStyle) {
    guard files != self.files || style != self.style else { return }
    if !self.files.elementsEqual(files, by: { $0.id == $1.id }) {
      var available = Dictionary(grouping: zip(self.files, rows).reversed(), by: { $0.0.id })
      rows = files.map { file in
        if let previous = available[file.id]?.popLast() { return previous.1 }
        let row = DecisionFileRow(frame: .zero)
        addSubview(row)
        return row
      }
      for unused in available.values {
        for (_, row) in unused { row.removeFromSuperview() }
      }
    }
    self.files = files
    self.style = style
    for (index, row) in rows.enumerated() {
      row.update(files[index], style: style, divides: index > 0)
    }
    #if os(macOS)
      setAccessibilityChildren(rows)
      needsLayout = true
    #else
      accessibilityElements = rows
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  func size(at proposed: CGFloat?) -> CGSize {
    let width =
      proposed.flatMap { $0.isFinite ? max(0, $0) : nil } ?? rows.map(\.idealWidth).max() ?? 0
    return CGSize(width: width, height: rows.reduce(0) { $0 + $1.height(at: width) })
  }

  private func placeRows() {
    var top: CGFloat = 0
    for row in rows {
      let height = row.height(at: bounds.width)
      row.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
      top += height
    }
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      placeRows()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      placeRows()
    }
  #endif
}
