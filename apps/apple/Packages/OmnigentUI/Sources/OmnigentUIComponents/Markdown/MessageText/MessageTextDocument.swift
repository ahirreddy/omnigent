import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Synchronization

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

typealias PlatformFont = NativeFont
typealias PlatformColor = NativeColor

nonisolated enum MessageTextPlatform {
  static var captionSize: CGFloat { PlatformFont.preferredFont(forTextStyle: .caption1).pointSize }

  struct LabelColors {
    var text: PlatformColor
    var secondary: PlatformColor
    var tertiary: PlatformColor
    var separator: PlatformColor
  }

  static func tinted(_ image: CGImage, color: PlatformColor) -> CGImage? {
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = unsafe CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.draw(image, in: rect)
    context.setBlendMode(.sourceIn)
    context.setFillColor(color.cgColor)
    context.fill(rect)
    return context.makeImage()
  }
}

nonisolated struct MessageCodeFont: Hashable, Sendable {
  var size: Double
  var family: String
  var isHeavier: Bool
  var scale: Double

  @MainActor init(_ typography: CodeTypography = .shared) {
    size = typography.size
    family = typography.family
    isHeavier = typography.isHeavier
    scale = typography.scale
  }

  func font(size base: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
    let points = (base * scale).rounded()
    guard !family.isEmpty else { return .monospacedSystemFont(ofSize: points, weight: weight) }
    return MessageTextPlatform.font(family: family, size: points, weight: weight)
      ?? .monospacedSystemFont(ofSize: points, weight: weight)
  }
}

nonisolated struct MessageTextStyle: Hashable, Sendable {
  var ramp: TypeRamp
  var code: MessageCodeFont
  var isDark: Bool
  var isRightToLeft: Bool
  var link: NativeColor
  var accent: NativeColor
  var codeSurface: NativeColor
  var tableColors: MessageTableColors
  var hover: NativeColor
  var border: NativeColor
  var scale: CGFloat

  func hasSameLook(as other: Self) -> Bool {
    var other = other
    other.scale = scale
    return self == other
  }

  @MainActor init(environment: NativeViewContext, code: MessageCodeFont) {
    ramp = environment.typeRamp
    ramp.usesBoldText = environment.legibilityWeight == .bold
    self.code = code
    scale = environment.displayScale
    isDark = environment.colorScheme == .dark
    isRightToLeft = environment.layoutDirection == .rightToLeft
    link = ThemeColor.link.resolve(in: environment)
    accent = ThemeColor.controlTint.resolve(in: environment)
    codeSurface = ThemeColor.codeSurface.resolve(in: environment)
    tableColors = MessageTableColors(environment: environment)
    hover = ThemeColor.hover.resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment)
  }
}

nonisolated extension TypeRamp {
  func weight(_ base: PlatformFont.Weight) -> PlatformFont.Weight {
    guard usesBoldText else { return base }
    switch base {
    case .regular: return .semibold
    case .medium, .semibold: return .bold
    case .bold: return .heavy
    default: return base
    }
  }
}

nonisolated struct MessageTextPalette: @unchecked Sendable {
  let style: MessageTextStyle
  private(set) var text: PlatformColor
  let secondary: PlatformColor
  let tertiary: PlatformColor
  let separator: PlatformColor
  let link: PlatformColor
  let accent: PlatformColor
  let codeSurface: PlatformColor
  let hover: PlatformColor
  let border: PlatformColor
  let inlineCodeBackground: PlatformColor
  let sectionFont: PlatformFont
  let codeFont: PlatformFont
  private let tokenColors: [CodeToken: PlatformColor]

  var secondaryProse: Self {
    var palette = self
    palette.text = secondary
    return palette
  }

  @MainActor init(_ style: MessageTextStyle) {
    self.style = style
    let labels = MessageTextPlatform.labelColors(isDark: style.isDark)
    text = labels.text
    secondary = labels.secondary
    tertiary = labels.tertiary
    separator = labels.separator
    inlineCodeBackground = labels.secondary.withAlphaComponent(
      labels.secondary.cgColor.alpha * 0.14)
    link = style.link
    accent = style.accent
    codeSurface = style.codeSurface
    hover = style.hover
    border = style.border
    sectionFont = .systemFont(
      ofSize: MessageTextPlatform.captionSize, weight: style.ramp.weight(.medium))
    codeFont = style.code.font(
      size: style.ramp.code, weight: style.ramp.weight(style.code.isHeavier ? .medium : .regular))
    let tokens: [CodeToken] =
      [.inserted, .deleted, .header]
      + [SyntaxToken.keyword, .string, .comment, .number, .type].map(CodeToken.syntax)
    tokenColors = Dictionary(
      uniqueKeysWithValues: tokens.map { ($0, Self.color($0, isDark: style.isDark)) })
  }

  func font(size: CGFloat, weight: PlatformFont.Weight = .regular, italic: Bool = false)
    -> PlatformFont
  {
    let base = PlatformFont.systemFont(ofSize: size, weight: style.ramp.weight(weight))
    return italic ? MessageTextPlatform.italic(base) : base
  }

  func inlineCode(size: CGFloat, strong: Bool) -> PlatformFont {
    .monospacedSystemFont(ofSize: size, weight: style.ramp.weight(strong ? .semibold : .regular))
  }

  func math(size: CGFloat) -> PlatformFont {
    MessageTextPlatform.serifItalic(size: size, weight: style.ramp.weight(.regular))
  }

  func color(_ token: CodeToken) -> PlatformColor { tokenColors[token] ?? text }

  @MainActor private static func color(_ token: CodeToken, isDark dark: Bool) -> PlatformColor {
    switch token {
    case .syntax(let syntax): WorkspaceTheme.tokenColor(syntax, dark ? .dark : .light)
    case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
    case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    case .header: dark ? StatusColors.info.dark : StatusColors.info.light
    }
  }
}

nonisolated extension NSAttributedString.Key {
  static let messageFileCitation = Self("omnigent.message.file-citation")
  static let messageBlock = NSAttributedString.Key("omnigent.messageBlock")
  static let messageQuotes = NSAttributedString.Key("omnigent.messageQuotes")
  static let messageCopy = NSAttributedString.Key("omnigent.messageCopy")
  static let messageMath = NSAttributedString.Key("omnigent.messageMath")
  static let messageAccessibility = NSAttributedString.Key("omnigent.messageAccessibility")
}

nonisolated final class MessageAccessibilityMark: NSObject {
  enum Kind: Equatable {
    case heading(level: Int)
    case number(String)
    case task(label: String)
    case bullet
  }
  let kind: Kind
  init(_ kind: Kind) { self.kind = kind }
}

nonisolated final class MessageMathMark: NSObject, @unchecked Sendable {
  let image: CGImage
  let size: CGSize
  let baseline: CGFloat

  init(image: CGImage, size: CGSize, baseline: CGFloat) {
    self.image = image
    self.size = size
    self.baseline = baseline
  }
}

nonisolated final class MessageCopyText: NSObject {
  let text: String
  init(_ text: String) { self.text = text }
  static var omitted: MessageCopyText { MessageCopyText("") }
}

nonisolated extension NSAttributedString {
  func messageCopyText(in range: NSRange) -> String {
    let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
    var copied = ""
    unsafe enumerateAttribute(.messageCopy, in: range) { value, run, _ in
      if let replacement = value as? MessageCopyText {
        copied += replacement.text
      } else {
        copied += attributedSubstring(from: run).string.replacing("\u{FFFC}", with: "")
      }
    }
    return copied
  }
}

nonisolated final class MessageBlockMark: NSObject {
  enum Role {
    case codeHeader
    case codeLine(isLast: Bool)
    case tableToolbar(MessageTableColors, rightToLeft: Bool)
    case tableRow(isHeader: Bool, isLast: Bool, width: CGFloat)
    case rule
  }

  let block: Int
  let role: Role
  let indent: CGFloat
  let tableColumns: MessageTableColumns?

  init(block: Int, role: Role, indent: CGFloat, tableColumns: MessageTableColumns? = nil) {
    self.tableColumns = tableColumns
    self.block = block
    self.role = role
    self.indent = indent
  }
}

nonisolated final class MessageQuoteMarks: NSObject {
  let bars: [MessageQuoteBar]
  init(_ bars: [MessageQuoteBar]) { self.bars = bars }
}

nonisolated struct MessageQuoteBar: Hashable, Sendable {
  var id: Int
  var leading: CGFloat
}

nonisolated enum MessageTextChrome: Sendable {
  case code(code: String, language: String?)
  case table(MarkdownTable)
}

nonisolated final class MessageTextDocument: @unchecked Sendable {
  let serial: UInt64
  let text: NSAttributedString
  let palette: MessageTextPalette
  let chrome: [Int: MessageTextChrome]
  let links: [(range: NSRange, url: URL)]
  let fileCitations: [(range: NSRange, path: String)]
  let hasWideBlocks: Bool
  let topInset: CGFloat
  var tailStart: Int { closedPrefix.length }
  let closedPrefix: MessageTextClosedPrefix
  let endsOpen: Bool
  fileprivate let prepared = Mutex<PlatformPreparedLayout?>(nil)
  private static let serials = Atomic<UInt64>(0)

  init(
    text: NSAttributedString, palette: MessageTextPalette, chrome: [Int: MessageTextChrome],
    hasWideBlocks: Bool, topInset: CGFloat = 0, tailStart: Int = 0,
    endsOpen: Bool = false, prefixOrigin: MessageTextClosedPrefix.Origin? = nil
  ) {
    serial = Self.serials.add(1, ordering: .relaxed).newValue
    self.text = text
    self.palette = palette
    self.chrome = chrome
    self.hasWideBlocks = hasWideBlocks
    self.topInset = topInset
    closedPrefix = MessageTextClosedPrefix(
      length: max(0, min(tailStart, text.length)), origin: prefixOrigin)
    self.endsOpen = endsOpen
    links = Self.links(in: text)
    fileCitations = Self.citations(in: text)
  }

  static func citations(in text: NSAttributedString) -> [(range: NSRange, path: String)] {
    var cited: [(NSRange, String)] = []
    unsafe text.enumerateAttribute(
      .messageFileCitation, in: NSRange(location: 0, length: text.length)
    ) {
      value, range, _ in if let path = value as? String { cited.append((range, path)) }
    }
    return cited
  }

  static func links(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
    var links: [(range: NSRange, url: URL)] = []
    unsafe text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) {
      value, range, _ in
      if let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) {
        links.append((range, url))
      }
    }
    return links
  }
}

nonisolated struct MessageTextDocumentKey: Hashable, Sendable {
  var text: String
  var piece: Int
  var style: MessageTextStyle
  var linked: [URL?]
  var math: [String] = []
  var separatesControls = false
  var separatesTable = false
}

nonisolated struct MessageTextSource: Hashable, Sendable {
  var text: String
  var piece: Int
  var separatesControls = false
}

final class MessageTextDocuments {
  nonisolated static let shared = MessageTextDocuments(limit: 512)
  private nonisolated let entries: Mutex<BoundedCache<MessageTextDocumentKey, MessageTextDocument>>
  private var style: MessageTextStyle?

  nonisolated init(limit: Int) { entries = Mutex(BoundedCache(limit: limit)) }

  func document(for key: MessageTextDocumentKey, make: () -> MessageTextDocument)
    -> MessageTextDocument
  {
    if let style, !style.hasSameLook(as: key.style) {
      entries.withLock { $0.removeAll { kept, _ in !kept.style.hasSameLook(as: key.style) } }
    }
    style = key.style
    return prepare(for: key, make: make)
  }

  nonisolated func prepare(
    for key: MessageTextDocumentKey, forDisplay: Bool = false, make: () -> MessageTextDocument
  ) -> MessageTextDocument {
    let existing = entries.withLock { forDisplay ? $0.renew(key) : $0.cached(key) }
    if let existing { return existing }
    let built = make()
    return entries.withLock { $0.value(for: key) { built } }
  }

  nonisolated func cached(_ key: MessageTextDocumentKey) -> MessageTextDocument? {
    entries.withLock { $0.cached(key) }
  }

  var count: Int { entries.withLock { $0.count } }
}

nonisolated struct MessageTextSplit {
  var pieces: [MessageTextPiece]
  let separatesControls: Bool
  let inlineTable: (index: Int, width: CGFloat)?
  private(set) var separatesTable = false
  var cited: [CitedPath]

  init(_ blocks: [MarkdownBlock], ramp: TypeRamp, separatesControls: Bool = false) {
    var pieces: [MessageTextPiece] = []
    var run: [MarkdownBlock] = []
    var runGap: CGFloat = 0
    var inlineTable: (index: Int, width: CGFloat)?
    func flush() {
      guard !run.isEmpty else { return }
      pieces.append(
        MessageTextPiece(
          id: pieces.count, gapAbove: runGap, content: .text(run),
          inlineMath: MarkdownBlock.inlineMath(in: run)))
      run = []
    }
    for (index, block) in blocks.enumerated() {
      let gap = ramp.spacing(above: block, after: index > 0 ? blocks[index - 1] : nil)
      let inline = Self.drawsAsText(block, ramp: ramp, separatesControls: separatesControls) {
        if index > 0, inlineTable == nil { inlineTable = (index, $0) }
      }
      if inline {
        if run.isEmpty { runGap = gap }
        run.append(block)
      } else {
        flush()
        pieces.append(MessageTextPiece(id: pieces.count, gapAbove: gap, content: .block(block)))
      }
    }
    flush()
    self.pieces = pieces
    self.inlineTable = pieces.count == 1 ? inlineTable : nil
    self.separatesControls = separatesControls
    cited = MarkdownBlock.citedPaths(in: blocks)
  }

  static func drawsAsText(
    _ block: MarkdownBlock, ramp: TypeRamp, separatesControls: Bool = false,
    tableWidth: (CGFloat) -> Void = { _ in }
  ) -> Bool {
    switch block {
    case .paragraph, .heading, .rule, .html: true
    case .quote(let blocks):
      blocks.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
    case .list(_, _, let items):
      items.allSatisfy {
        $0.blocks.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
      }
    case .code(let language, _):
      !separatesControls && CodeHighlighting.fenceName(language) != "mermaid"
    case .table(let table):
      drawsTableAsText(
        table, ramp: ramp, separatesControls: separatesControls, tableWidth: tableWidth)
    case .image, .math, .videos: false
    }
  }
}

nonisolated struct MessageTextPiece: Identifiable, Sendable {
  enum Content: Sendable {
    case text([MarkdownBlock])
    case block(MarkdownBlock)
  }

  let id: Int
  let gapAbove: CGFloat
  let content: Content
  var inlineMath: [String] = []
}

final class MessageTextSplits {
  static let shared = MessageTextSplits(limit: 1024)

  private struct Key: Hashable {
    var text: String
    var ramp: TypeRamp
    var separatesControls: Bool
  }

  private var entries: BoundedCache<Key, MessageTextSplit>
  init(limit: Int) { entries = BoundedCache(limit: limit) }

  func split(_ text: String, ramp: TypeRamp, separatesControls: Bool = false) -> MessageTextSplit {
    entries.value(for: Key(text: text, ramp: ramp, separatesControls: separatesControls)) {
      MessageTextSplit(
        MarkdownCache.shared.blocks(for: text), ramp: ramp, separatesControls: separatesControls)
    }
  }
}

nonisolated extension MarkdownBlock {
  static func inlineMath(in blocks: [MarkdownBlock]) -> [String] {
    var found: [String] = []
    func visit(_ blocks: [MarkdownBlock]) {
      for block in blocks {
        switch block {
        case .paragraph(let text):
          for run in text.runs {
            if let tex = run[MathSpanAttribute.self], !found.contains(tex) { found.append(tex) }
          }
        case .quote(let inner): visit(inner)
        case .list(_, _, let items): for item in items { visit(item.blocks) }
        case .heading, .code, .table, .rule, .html, .image, .math, .videos: break
        }
      }
    }
    visit(blocks)
    return found
  }
}

extension MarkdownBlock {
  func linking(with links: WorkspaceFileLinks) -> MarkdownBlock {
    switch self {
    case .paragraph(let text): return .paragraph(links.linking(text))
    case .heading(let level, let text): return .heading(level: level, text: links.linking(text))
    case .quote(let blocks): return .quote(blocks.map { $0.linking(with: links) })
    case .list(let ordered, let start, let items):
      return .list(
        ordered: ordered, start: start,
        items: items.map {
          MarkdownListItem(blocks: $0.blocks.map { $0.linking(with: links) }, task: $0.task)
        })
    case .table(var table):
      table.header = table.header.map(links.linking)
      table.rows = table.rows.map { $0.map(links.linking) }
      return .table(table)
    case .code, .rule, .html, .image, .math, .videos: return self
    }
  }
}

#if os(macOS)
  private typealias PlatformPreparedLayout = MessageTextPreparedLayout

  nonisolated extension MessageTextPlatform {
    private static func italicFont(_ descriptor: NSFontDescriptor, size: CGFloat, fallback: NSFont)
      -> NSFont
    {
      NSFont(
        descriptor: descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)),
        size: size) ?? fallback
    }

    static func italic(_ base: PlatformFont) -> PlatformFont {
      italicFont(base.fontDescriptor, size: base.pointSize, fallback: base)
    }

    static func serifItalic(size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
      let base = NSFont.systemFont(ofSize: size, weight: weight)
      return italicFont(
        base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: size, fallback: base)
    }

    static func font(family: String, size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont? {
      let descriptor = NSFontDescriptor(fontAttributes: [.family: family])
        .addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]])
      return NSFont(descriptor: descriptor, size: size)
    }

    @MainActor static func labelColors(isDark: Bool) -> LabelColors {
      let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
      func resolved(_ color: NSColor) -> NSColor {
        var resolved = color
        appearance?.performAsCurrentDrawingAppearance {
          resolved = color.usingColorSpace(.sRGB) ?? color
        }
        return resolved
      }
      return LabelColors(
        text: resolved(.labelColor), secondary: resolved(.secondaryLabelColor),
        tertiary: resolved(.tertiaryLabelColor), separator: resolved(.separatorColor))
    }

    static func clear(_ size: CGSize) -> PlatformImage {
      NSImage(size: size, flipped: false) { _ in true }
    }

    static func symbol(_ name: String, size: CGFloat, color: PlatformColor, description: String)
      -> PlatformImage?
    {
      let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
      guard
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: description)?
          .withSymbolConfiguration(configuration)
      else { return nil }
      let image = NSImage(size: symbol.size, flipped: false) { rect in
        symbol.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
      }
      image.accessibilityDescription = description
      return image
    }

    static func markHeading(_ content: NSMutableAttributedString, level: Int) {}
  }

  nonisolated extension MessageTextDocument {
    func offer(_ layout: MessageTextPreparedLayout) { prepared.withLock { $0 = layout } }
    func takePreparedLayout() -> MessageTextPreparedLayout? {
      prepared.withLock { kept in
        defer { kept = nil }
        return kept
      }
    }
  }

  nonisolated extension MessageTextSplit {
    fileprivate static func drawsTableAsText(
      _ table: MarkdownTable, ramp: TypeRamp, separatesControls: Bool, tableWidth: (CGFloat) -> Void
    ) -> Bool { false }
  }
#else
  private nonisolated enum PlatformPreparedLayout: Sendable {}

  nonisolated extension MessageTextPlatform {
    private static func italicFont(_ descriptor: UIFontDescriptor, size: CGFloat, fallback: UIFont)
      -> UIFont
    {
      descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic))
        .map { UIFont(descriptor: $0, size: size) } ?? fallback
    }

    static func italic(_ base: PlatformFont) -> PlatformFont {
      italicFont(base.fontDescriptor, size: base.pointSize, fallback: base)
    }

    static func serifItalic(size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
      let base = UIFont.systemFont(ofSize: size, weight: weight)
      return italicFont(
        base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: size, fallback: base)
    }

    static func font(family: String, size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont? {
      let descriptor = UIFontDescriptor(fontAttributes: [.family: family])
        .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight.rawValue]])
      let font = UIFont(descriptor: descriptor, size: size)
      return font.familyName == family ? font : nil
    }

    @MainActor static func labelColors(isDark: Bool) -> LabelColors {
      let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
      return LabelColors(
        text: .label.resolvedColor(with: traits),
        secondary: .secondaryLabel.resolvedColor(with: traits),
        tertiary: .tertiaryLabel.resolvedColor(with: traits),
        separator: .separator.resolvedColor(with: traits))
    }

    static func clear(_ size: CGSize) -> PlatformImage {
      UIGraphicsImageRenderer(size: size).image { _ in }
    }

    static func symbol(_ name: String, size: CGFloat, color: PlatformColor, description: String)
      -> PlatformImage?
    {
      let configuration = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
      guard let symbol = UIImage(systemName: name, withConfiguration: configuration) else {
        return nil
      }
      let image = symbol.withTintColor(color, renderingMode: .alwaysOriginal)
      if Thread.isMainThread { MainActor.assumeIsolated { image.accessibilityLabel = description } }
      return image
    }

    static func markHeading(_ content: NSMutableAttributedString, level: Int) {
      content.addAttribute(
        .accessibilityTextHeadingLevel, value: level,
        range: NSRange(location: 0, length: content.length))
    }
  }

  nonisolated extension MessageTextSplit {
    fileprivate static func drawsTableAsText(
      _ table: MarkdownTable, ramp: TypeRamp, separatesControls: Bool, tableWidth: (CGFloat) -> Void
    ) -> Bool {
      !separatesControls && MessageTableColumns.fits(table, ramp: ramp, reportWidth: tableWidth)
    }

    func separatingTable(ramp: TypeRamp) -> Self? {
      guard let index = inlineTable?.index, let first = pieces.first,
        case .text(let blocks) = first.content, !separatesTable,
        blocks.indices.contains(index), case .table = blocks[index]
      else { return nil }
      let prefix = Array(blocks.prefix(index))
      let table = blocks[index]
      var result = self
      result.separatesTable = true
      result.pieces = [
        MessageTextPiece(
          id: first.id, gapAbove: first.gapAbove, content: .text(prefix),
          inlineMath: MarkdownBlock.inlineMath(in: prefix)),
        MessageTextPiece(
          id: first.id + 1, gapAbove: ramp.spacing(above: table, after: prefix.last),
          content: .block(table)),
      ]
      let suffix = Array(blocks.dropFirst(index + 1))
      if let next = suffix.first {
        result.pieces.append(
          MessageTextPiece(
            id: first.id + 2, gapAbove: ramp.spacing(above: next, after: table),
            content: .text(suffix), inlineMath: MarkdownBlock.inlineMath(in: suffix)))
      }
      return result
    }
  }
#endif
