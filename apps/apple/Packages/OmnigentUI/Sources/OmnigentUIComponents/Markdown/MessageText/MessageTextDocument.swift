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

/// The platform's font and color, so a message's text builds the same on the Mac and on iOS.
typealias PlatformFont = NativeFont
typealias PlatformColor = NativeColor

/// What building a message's text needs from the platform's fonts, colors and symbols.
nonisolated enum MessageTextPlatform {
  /// The size of the caption text style, which a code block's language label is set in.
  static var captionSize: CGFloat {
    PlatformFont.preferredFont(forTextStyle: .caption1).pointSize
  }

  /// The label colors, resolved for a light or dark appearance.
  struct LabelColors {
    var text: PlatformColor
    var secondary: PlatformColor
    var tertiary: PlatformColor
    var separator: PlatformColor
  }

  /// A template image tinted with `color`, preserving transparency.
  static func tinted(_ image: CGImage, color: PlatformColor) -> CGImage? {
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      // No buffer is passed: Core Graphics allocates and owns it.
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

  #if os(macOS)
    private static func italicFont(
      _ descriptor: NSFontDescriptor, size: CGFloat, fallback: NSFont
    ) -> NSFont {
      NSFont(
        descriptor: descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.italic)),
        size: size) ?? fallback
    }

    /// `base` in its italic face, or `base` where it has none.
    static func italic(_ base: PlatformFont) -> PlatformFont {
      italicFont(base.fontDescriptor, size: base.pointSize, fallback: base)
    }

    /// The system font's serif italic at `size`, which inline math is set in.
    static func serifItalic(size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
      let base = NSFont.systemFont(ofSize: size, weight: weight)
      return italicFont(
        base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: size, fallback: base)
    }

    /// The font of `family` at `size` and `weight`, or `nil` where it isn't installed.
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

    /// A clear image `size` points large: room in a line for something drawn behind the text.
    static func clear(_ size: CGSize) -> PlatformImage {
      NSImage(size: size, flipped: false) { _ in true }
    }

    /// A monochrome symbol with transparent cutouts.
    static func symbol(
      _ name: String, size: CGFloat, color: PlatformColor, description: String
    ) -> PlatformImage? {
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
  #else
    private static func italicFont(
      _ descriptor: UIFontDescriptor, size: CGFloat, fallback: UIFont
    ) -> UIFont {
      descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic))
        .map { UIFont(descriptor: $0, size: size) } ?? fallback
    }

    /// `base` in its italic face, or `base` where it has none.
    static func italic(_ base: PlatformFont) -> PlatformFont {
      italicFont(base.fontDescriptor, size: base.pointSize, fallback: base)
    }

    /// The system font's serif italic at `size`, which inline math is set in.
    static func serifItalic(size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
      let base = UIFont.systemFont(ofSize: size, weight: weight)
      return italicFont(
        base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor, size: size, fallback: base)
    }

    /// The font of `family` at `size` and `weight`, or `nil` where it isn't installed.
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

    /// A clear image `size` points large: room in a line for something drawn behind the text.
    static func clear(_ size: CGSize) -> PlatformImage {
      UIGraphicsImageRenderer(size: size).image { _ in }
    }

    /// A monochrome symbol with transparent cutouts.
    static func symbol(
      _ name: String, size: CGFloat, color: PlatformColor, description: String
    ) -> PlatformImage? {
      let configuration = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
      guard let symbol = UIImage(systemName: name, withConfiguration: configuration) else {
        return nil
      }
      let image = symbol.withTintColor(color, renderingMode: .alwaysOriginal)
      // Attachments also render off the main actor. UIKit owns the image’s accessibility state.
      if Thread.isMainThread { MainActor.assumeIsolated { image.accessibilityLabel = description } }
      return image
    }
  #endif
}

/// A snapshot of the code typography selected in Settings › Appearance.
nonisolated struct MessageCodeFont: Hashable, Sendable {
  var size: Double
  var family: String
  var isHeavier: Bool
  /// How much larger than the default the code font is.
  var scale: Double

  @MainActor init(_ typography: CodeTypography = .shared) {
    size = typography.size
    family = typography.family
    isHeavier = typography.isHeavier
    scale = typography.scale
  }

  /// The code font for text whose size is `base` at the default setting, as
  /// ``CodeTypography/font(size:)`` makes it.
  func font(size base: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
    let points = (base * scale).rounded()
    guard !family.isEmpty else { return .monospacedSystemFont(ofSize: points, weight: weight) }
    return MessageTextPlatform.font(family: family, size: points, weight: weight)
      ?? .monospacedSystemFont(ofSize: points, weight: weight)
  }
}

/// What a message's text is built with: the type ramp, the code font and the theme's colors,
/// resolved. Equal styles build equal text, so it keys the built text.
nonisolated struct MessageTextStyle: Hashable, Sendable {
  var ramp: TypeRamp
  var code: MessageCodeFont
  var isDark: Bool
  var isRightToLeft: Bool
  var link: NativeColor
  /// A sent prompt's leading command (``PromptCommand``), in the composer's tint.
  var accent: NativeColor
  var codeSurface: NativeColor
  var tableColors: MessageTableColors
  var hover: NativeColor
  var border: NativeColor
  /// Pixels per point, used to align line baselines to the display.
  var scale: CGFloat

  /// Whether text in this style looks as in `other`'s, on whatever display: only the scale
  /// differs, as between windows on two displays.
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
    func resolved(_ color: ThemeColor) -> NativeColor {
      color.resolve(in: environment)
    }
    link = resolved(.link)
    accent = resolved(.controlTint)
    codeSurface = resolved(.codeSurface)
    tableColors = MessageTableColors(environment: environment)
    hover = resolved(.hover)
    border = resolved(.border)
  }
}

nonisolated extension TypeRamp {
  /// Keep emphasis distinct from ordinary text when the reader enables Bold Text.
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

/// A style's fonts and colors as the platform's text draws them, resolved once on the main actor
/// so text can be built off it. Fonts and colors don't change once made.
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
  /// The code block header's language label (`Theme.Typography.section`).
  let sectionFont: PlatformFont
  /// Code blocks and raw HTML.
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
    // The parser's inline code fill: `NativeColor.secondaryText.applyingOpacity(0.14)`.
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

  /// The prose font at `size`, with `weight`, italic when `italic`.
  func font(size: CGFloat, weight: PlatformFont.Weight = .regular, italic: Bool = false)
    -> PlatformFont
  {
    let base = PlatformFont.systemFont(ofSize: size, weight: style.ramp.weight(weight))
    return italic ? MessageTextPlatform.italic(base) : base
  }

  /// Inline code at `size`, semibold inside strong text, as ``TypeRamp/sizingCode(in:size:)``.
  func inlineCode(size: CGFloat, strong: Bool) -> PlatformFont {
    .monospacedSystemFont(ofSize: size, weight: style.ramp.weight(strong ? .semibold : .regular))
  }

  /// Inline math in its Unicode form, as ``TypeRamp/sizingMath(in:size:)`` sets it.
  func math(size: CGFloat) -> PlatformFont {
    MessageTextPlatform.serifItalic(size: size, weight: style.ramp.weight(.regular))
  }

  /// A code token's color, as ``CodeHighlighting`` colors it.
  func color(_ token: CodeToken) -> PlatformColor {
    tokenColors[token] ?? text
  }

  @MainActor private static func color(_ token: CodeToken, isDark dark: Bool) -> PlatformColor {
    let color: NativeColor =
      switch token {
      case .syntax(let syntax): WorkspaceTheme.tokenColor(syntax, dark ? .dark : .light)
      case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
      case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
      case .header: dark ? StatusColors.info.dark : StatusColors.info.light
      }
    return color
  }
}

nonisolated extension NSAttributedString.Key {
  static let messageFileCitation = Self("omnigent.message.file-citation")
  /// The block a paragraph belongs to, for the layers and controls drawn with it.
  static let messageBlock = NSAttributedString.Key("omnigent.messageBlock")
  /// The quotes a paragraph sits in, for their bars.
  static let messageQuotes = NSAttributedString.Key("omnigent.messageQuotes")
  /// What a copy gives for this text instead (``MessageCopyText``): nothing for a list marker
  /// or a code header's line, the Unicode form for typeset math.
  static let messageCopy = NSAttributedString.Key("omnigent.messageCopy")
  /// Typeset inline math the layers draw over its clear attachment (``MessageMathMark``).
  static let messageMath = NSAttributedString.Key("omnigent.messageMath")
  /// What accessibility makes of a heading's text or a list marker
  /// (``MessageAccessibilityMark``).
  static let messageAccessibility = NSAttributedString.Key("omnigent.messageAccessibility")
}

/// The heading or list marker that VoiceOver announces.
nonisolated final class MessageAccessibilityMark: NSObject {
  enum Kind: Equatable {
    case heading(level: Int)
    /// An ordered list's number, read as text.
    case number(String)
    /// A task's checkbox, an image read by its label.
    case task(label: String)
    /// A bullet, which reads as nothing.
    case bullet
  }

  let kind: Kind

  init(_ kind: Kind) {
    self.kind = kind
  }
}

/// Typeset inline math: its image in the text's color, its size and its baseline from the top.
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

/// The text a copy gives for a range of message text. Each is its own object, so two pieces
/// side by side stay apart.
nonisolated final class MessageCopyText: NSObject {
  let text: String

  init(_ text: String) {
    self.text = text
  }

  /// Copies as nothing.
  static var omitted: MessageCopyText { MessageCopyText("") }
}

nonisolated extension NSAttributedString {
  /// Plain text without list markers or placeholder lines, with math converted to Unicode.
  func messageCopyText(in range: NSRange) -> String {
    let range = NSIntersectionRange(range, NSRange(location: 0, length: length))
    var copied = ""
    // The block's third argument is AppKit's stop pointer, unused here.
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

/// What one paragraph of message text is part of: a code block's header or line, a table row
/// or a rule. ``MessageTextLayersView`` draws them from the laid-out lines.
nonisolated final class MessageBlockMark: NSObject {
  enum Role {
    /// The band a code block's language label and Copy button sit on.
    case codeHeader
    case codeLine(isLast: Bool)
    case tableToolbar(MessageTableColors, rightToLeft: Bool)
    case tableRow(isHeader: Bool, isLast: Bool, width: CGFloat)
    case rule
  }

  let block: Int
  let role: Role
  /// The block's leading edge.
  let indent: CGFloat

  let tableColumns: MessageTableColumns?

  init(block: Int, role: Role, indent: CGFloat, tableColumns: MessageTableColumns? = nil) {
    self.tableColumns = tableColumns
    self.block = block
    self.role = role
    self.indent = indent
  }
}

/// The quotes around a paragraph, outermost first: each one's bar and its leading edge.
nonisolated final class MessageQuoteMarks: NSObject {
  let bars: [MessageQuoteBar]

  init(_ bars: [MessageQuoteBar]) {
    self.bars = bars
  }
}

/// One quote's bar.
nonisolated struct MessageQuoteBar: Hashable, Sendable {
  var id: Int
  var leading: CGFloat
}

/// A control drawn over a block: a code block's header or a table's Copy menu.
nonisolated enum MessageTextChrome: Sendable {
  case code(code: String, language: String?)
  case table(MarkdownTable)
}

/// A run of a message's markdown as one attributed string, built once per text and style and
/// shared by every view that shows it (``MessageTextDocuments``). Built on or off the main
/// actor; nothing in it changes after, except a prepared layout handed over once.
nonisolated final class MessageTextDocument: @unchecked Sendable {
  /// Tells documents apart without hashing their text: views and heights are kept by it.
  let serial: UInt64
  let text: NSAttributedString
  let palette: MessageTextPalette
  /// Each block's control, by block.
  let chrome: [Int: MessageTextChrome]
  /// Each link and where it is.
  let links: [(range: NSRange, url: URL)]
  let fileCitations: [(range: NSRange, path: String)]
  /// Code blocks span the column, so a user's bubble holding one is as wide as it can be.
  let hasWideBlocks: Bool
  /// Space above the first line: TextKit drops a first paragraph's spacing, so the view adds it.
  let topInset: CGFloat
  /// Where the last block starts: a streaming answer's next text changes nothing before it.
  var tailStart: Int { closedPrefix.length }
  let closedPrefix: MessageTextClosedPrefix
  /// Its last block is still streaming, so its code is plain.
  let endsOpen: Bool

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
    ) { value, range, _ in
      if let path = value as? String { cited.append((range, path)) }
    }
    return cited
  }

  /// Each link in `text` and where it is.
  static func links(in text: NSAttributedString) -> [(range: NSRange, url: URL)] {
    var links: [(range: NSRange, url: URL)] = []
    // The block's third argument is AppKit's stop pointer, unused here.
    let whole = NSRange(location: 0, length: text.length)
    unsafe text.enumerateAttribute(.link, in: whole) { value, range, _ in
      if let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:)) {
        links.append((range, url))
      }
    }
    return links
  }

  #if os(macOS)
    /// Its text laid out off the main actor, for the first view that shows it.
    private let prepared = Mutex<MessageTextPreparedLayout?>(nil)

    /// Keeps `layout` for the next view that shows this document.
    func offer(_ layout: MessageTextPreparedLayout) {
      prepared.withLock { $0 = layout }
    }

    /// The layout prepared off the main actor, once; a text container shows in one view.
    func takePreparedLayout() -> MessageTextPreparedLayout? {
      prepared.withLock { kept in
        defer { kept = nil }
        return kept
      }
    }
  #endif
}

/// What a document is built from: one text piece of a message, its style and which of the
/// workspace paths it cites link.
nonisolated struct MessageTextDocumentKey: Hashable, Sendable {
  var text: String
  var piece: Int
  var style: MessageTextStyle
  var linked: [URL?]
  /// The inline math typeset into it, by TeX; none in a document laid out ahead.
  var math: [String] = []
  /// A standalone text piece can exclude code or a table drawn inline in the transcript.
  var separatesControls = false
  /// A narrow answer can keep code inline and move its table to a scrolling grid.
  var separatesTable = false
}

/// Which piece of which message a text view shows.
nonisolated struct MessageTextSource: Hashable, Sendable {
  var text: String
  var piece: Int
  var separatesControls = false
}

/// Built documents, so a row scrolled back into view finds its text already built.
final class MessageTextDocuments {
  nonisolated static let shared = MessageTextDocuments(limit: 512)

  private nonisolated let entries: Mutex<BoundedCache<MessageTextDocumentKey, MessageTextDocument>>
  /// The look the last document was asked for in.
  private var style: MessageTextStyle?

  nonisolated init(limit: Int) {
    entries = Mutex(BoundedCache(limit: limit))
  }

  func document(
    for key: MessageTextDocumentKey, make: () -> MessageTextDocument
  ) -> MessageTextDocument {
    // A new theme, text size or code font leaves the old one's documents unused.
    if let style, !style.hasSameLook(as: key.style) {
      entries.withLock { $0.removeAll { kept, _ in !kept.style.hasSameLook(as: key.style) } }
    }
    style = key.style
    return prepare(for: key, make: make)
  }

  /// Build outside the lock. If a row and a worker race, both must use the same serial
  /// for their measurements and drawings.
  nonisolated func prepare(
    for key: MessageTextDocumentKey, forDisplay: Bool = false, make: () -> MessageTextDocument
  ) -> MessageTextDocument {
    // A queued drawing depends on this serial while background layout fills the cache.
    let existing = entries.withLock { forDisplay ? $0.renew(key) : $0.cached(key) }
    if let existing { return existing }
    let built = make()
    return entries.withLock { $0.value(for: key) { built } }
  }

  /// The document built for `key`, if one was.
  nonisolated func cached(_ key: MessageTextDocumentKey) -> MessageTextDocument? {
    entries.withLock { $0.cached(key) }
  }

  /// Documents kept, for tests.
  var count: Int { entries.withLock { $0.count } }
}

/// A message split into runs of blocks drawn as text and the blocks between them.
nonisolated struct MessageTextSplit {
  var pieces: [MessageTextPiece]
  let separatesControls: Bool
  /// The first top-level table after a run of text. A narrower column can scroll it separately.
  let inlineTable: (index: Int, width: CGFloat)?
  private(set) var separatesTable = false
  /// The workspace paths the message cites.
  var cited: [CitedPath]

  /// Splits `blocks` where a block can't be text: display math, a diagram, an image or a
  /// table too wide.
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

  #if os(iOS)
    /// Retain the drawing before a scrolling table. The native stack lays out the rest.
    func separatingTable(ramp: TypeRamp) -> Self? {
      guard let index = inlineTable?.index, let first = pieces.first,
        case .text(let blocks) = first.content, !separatesTable,
        blocks.indices.contains(index), case .table = blocks[index]
      else { return nil }
      let prefix = Array(blocks.prefix(index))
      let table = blocks[index]
      let gap = ramp.spacing(above: table, after: prefix.last)
      var result = self
      result.separatesTable = true
      result.pieces = [
        MessageTextPiece(
          id: first.id, gapAbove: first.gapAbove, content: .text(prefix),
          inlineMath: MarkdownBlock.inlineMath(in: prefix)),
        MessageTextPiece(id: first.id + 1, gapAbove: gap, content: .block(table)),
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
  #endif

  /// Whether `block` draws as text. A list or quote holding a block that can't stays whole,
  /// drawn as ``MarkdownView`` draws it.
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
    #if os(macOS)
      // The grid keeps the same selectable cells and scroll position when a table gains focus.
      case .table: false
    #else
      case .table(let table):
        !separatesControls && MessageTableColumns.fits(table, ramp: ramp, reportWidth: tableWidth)
    #endif
    case .image, .math, .videos: false
    }
  }
}

/// One piece of a split message.
nonisolated struct MessageTextPiece: Identifiable, Sendable {
  enum Content: Sendable {
    case text([MarkdownBlock])
    case block(MarkdownBlock)
  }

  let id: Int
  /// The gap above it, as ``TypeRamp/spacing(above:after:)`` gives it.
  let gapAbove: CGFloat
  let content: Content
  /// The TeX of the inline math its paragraphs typeset, in order, without repeats.
  var inlineMath: [String] = []
}

/// Split messages by text and ramp, so a row built again splits nothing.
final class MessageTextSplits {
  static let shared = MessageTextSplits(limit: 1024)

  private struct Key: Hashable {
    var text: String
    var ramp: TypeRamp
    var separatesControls: Bool
  }

  private var entries: BoundedCache<Key, MessageTextSplit>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  func split(_ text: String, ramp: TypeRamp, separatesControls: Bool = false) -> MessageTextSplit {
    entries.value(for: Key(text: text, ramp: ramp, separatesControls: separatesControls)) {
      MessageTextSplit(
        MarkdownCache.shared.blocks(for: text), ramp: ramp, separatesControls: separatesControls)
    }
  }
}

nonisolated extension MarkdownBlock {
  /// The TeX of the inline math in `blocks`' paragraphs, in lists and quotes too, in order and
  /// without repeats: what ``MarkdownParagraphText`` typesets.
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
  /// The block with the workspace paths it cites linked, once they are known to exist.
  func linking(with links: WorkspaceFileLinks) -> MarkdownBlock {
    switch self {
    case .paragraph(let text):
      return .paragraph(links.linking(text))
    case .heading(let level, let text):
      return .heading(level: level, text: links.linking(text))
    case .quote(let blocks):
      return .quote(blocks.map { $0.linking(with: links) })
    case .list(let ordered, let start, let items):
      let linked = items.map {
        MarkdownListItem(blocks: $0.blocks.map { $0.linking(with: links) }, task: $0.task)
      }
      return .list(ordered: ordered, start: start, items: linked)
    case .table(var table):
      table.header = table.header.map { links.linking($0) }
      table.rows = table.rows.map { $0.map { links.linking($0) } }
      return .table(table)
    case .code, .rule, .html, .image, .math, .videos:
      return self
    }
  }
}
