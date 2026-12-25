import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI
import Synchronization

#if os(macOS)
  import AppKit
  private typealias FontDesc = NSFontDescriptor
  typealias MTContent = MessageTextContentView
  typealias TTStyle = TranscriptTableTextStyle
#else
  import UIKit
  private typealias FontDesc = UIFontDescriptor
  typealias MTSelView = MessageTextSelectionView
#endif
typealias PlatformFont = NativeFont
typealias PlatformColor = NativeColor
typealias AStr = AttributedString
typealias MDBlock = MarkdownBlock
typealias MDTable = MarkdownTable
typealias MDAlign = MarkdownAlignment
typealias MTStyle = MessageTextStyle
typealias MTPalette = MessageTextPalette
typealias MTMetrics = MessageTextMetrics
typealias MsgDoc = MessageTextDocument
typealias MsgDocKey = MessageTextDocumentKey
typealias MTRaster = MessageTextRaster
typealias MTRasterKey = MessageTextRasterKey
typealias MTRasterStyle = MessageTextRasterStyle
typealias MTRun = MessageTextRun
typealias MTKit2 = MessageTextKit2
typealias MTCols = MessageTableColumns
typealias MTColors = MessageTableColors
typealias MTShape = MessageTextShape
typealias MTChrome = MessageTextChrome
typealias MTStamp = MessageTextChromeStamp
typealias MTPiece = MessageTextPiece
typealias MTSplit = MessageTextSplit
typealias MTMark = MessageBlockMark
typealias CtrlLimit = ControlSizeLimit
typealias RichReq = RichBlockRequest
typealias RichImg = RenderedRichBlock
typealias LayoutMgr = NSTextLayoutManager
typealias LayoutFrag = NSTextLayoutFragment
typealias MTCollector = MessageTextLayerCollector
typealias MTSpan = MessageTextBlockSpan
typealias CodeHdr = MessageCodeHeaderView
typealias TableCtrls = MessageTableControlsView
typealias MutPara = NSMutableParagraphStyle
nonisolated let cgMax = CGFloat.greatestFiniteMagnitude
nonisolated func zeroRect(_ size: CGSize) -> CGRect { CGRect(origin: .zero, size: size) }
nonisolated extension NSAttributedString {
  var fullRange: NSRange { nsRange(0, length) }
  func collect<Value>(_ key: Key, _ map: (Any) -> Value?) -> [(NSRange, Value)] {
    var found: [(NSRange, Value)] = []
    unsafe enumerateAttribute(key, in: fullRange) { val, rng, _ in
      if let val, let hit = map(val) { found.append((rng, hit)) }
    }
    return found
  }
}
nonisolated enum MessageTextPlatform {
  static var captionSize: CGFloat { PlatformFont.preferredFont(forTextStyle: .caption1).pointSize }
  struct LabelColors { var text, secondary, tertiary, separator: PlatformColor }
  static func italic(_ base: PlatformFont, serif: Bool = false) -> PlatformFont {
    let raw = base.fontDescriptor
    let desc = serif ? raw.withDesign(.serif) ?? raw : raw
    #if os(macOS)
      return NSFont(
        descriptor: desc.withSymbolicTraits(desc.symbolicTraits.union(.italic)),
        size: base.pointSize) ?? base
    #else
      return desc.withSymbolicTraits(desc.symbolicTraits.union(.traitItalic))
        .map { UIFont(descriptor: $0, size: base.pointSize) } ?? base
    #endif
  }
  static func font(family: String, size: CGFloat, weight: PlatformFont.Weight) -> PlatformFont? {
    let desc = FontDesc(fontAttributes: [.family: family])
      .addingAttributes([.traits: [FontDesc.TraitKey.weight: weight.rawValue]])
    #if os(macOS)
      return NSFont(descriptor: desc, size: size)
    #else
      let font = UIFont(descriptor: desc, size: size)
      return font.familyName == family ? font : nil
    #endif
  }
  static func tinted(_ image: CGImage, color: PlatformColor) -> CGImage? {
    let rect = cgRect(0, 0, CGFloat(image.width), CGFloat(image.height))
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = unsafe CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.draw(image, in: rect)
    ctx.setBlendMode(.sourceIn)
    ctx.setFillColor(color.cgColor)
    ctx.fill(rect)
    return ctx.makeImage()
  }
  @MainActor static func labelColors(isDark: Bool) -> LabelColors {
    #if os(macOS)
      var cols: [NSColor] = [
        .labelColor, .secondaryLabelColor, .tertiaryLabelColor, .separatorColor,
      ]
      NSAppearance.aqua(dark: isDark)?.performAsCurrentDrawingAppearance {
        cols = cols.map { $0.usingColorSpace(.sRGB) ?? $0 }
      }
      return .init(text: cols[0], secondary: cols[1], tertiary: cols[2], separator: cols[3])
    #else
      let trait = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
      func pick(_ col: UIColor) -> UIColor { col.resolvedColor(with: trait) }
      return .init(
        text: pick(.label), secondary: pick(.secondaryLabel), tertiary: pick(.tertiaryLabel),
        separator: pick(.separator))
    #endif
  }
  static func clear(_ size: CGSize) -> PlatformImage {
    #if os(macOS)
      NSImage(size: size, flipped: false) { _ in true }
    #else
      UIGraphicsImageRenderer(size: size).image { _ in }
    #endif
  }
  static func symbol(
    _ name: String, size: CGFloat, color: PlatformColor, description: String
  ) -> PlatformImage? {
    #if os(macOS)
      let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
      guard
        let sym = NSImage(systemSymbolName: name, accessibilityDescription: description)?
          .withSymbolConfiguration(cfg)
      else { return nil }
      let img = NSImage(size: sym.size, flipped: false) { rect in
        sym.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        return true
      }
      img.accessibilityDescription = description
      return img
    #else
      let cfg = UIImage.SymbolConfiguration(pointSize: size, weight: .regular)
      guard let sym = UIImage(systemName: name, withConfiguration: cfg) else { return nil }
      let img = sym.withTintColor(color, renderingMode: .alwaysOriginal)
      if Thread.isMainThread { MainActor.assumeIsolated { img.accessibilityLabel = description } }
      return img
    #endif
  }
}
nonisolated struct MessageCodeFont: Hashable, Sendable {
  var size, scale: Double
  var family: String
  var isHeavier: Bool
  @MainActor init(_ typ: CodeTypography = .shared) {
    (size, family, isHeavier, scale) = (typ.size, typ.family, typ.isHeavier, typ.scale)
  }
  func font(size base: CGFloat, weight: PlatformFont.Weight) -> PlatformFont {
    let pts = (base * scale).rounded()
    return
      (family.isEmpty ? nil : MessageTextPlatform.font(family: family, size: pts, weight: weight))
      ?? .monospacedSystemFont(ofSize: pts, weight: weight)
  }
}
nonisolated struct MessageTextStyle: Hashable, Sendable {
  var ramp: TypeRamp
  var code: MessageCodeFont
  var isDark, isRightToLeft: Bool
  var link, accent, codeSurface, hover, border: NativeColor
  var tableColors: MTColors
  var scale: CGFloat
  func hasSameLook(as other: Self) -> Bool {
    var copy = other
    copy.scale = scale
    return self == copy
  }
  @MainActor init(environment env: TabCtx, code: MessageCodeFont) {
    var ramp = env.typeRamp
    ramp.usesBoldText = env.legibilityWeight == .bold
    (self.ramp, self.code, scale) = (ramp, code, env.displayScale)
    (isDark, isRightToLeft, tableColors) = (
      env.isDark, env.isRightToLeft, MTColors(environment: env)
    )
    (link, accent, codeSurface) = (env.tint(.link), env.tint(.controlTint), env.tint(.codeSurface))
    (hover, border) = (env.tint(.hover), env.tint(.border))
  }
}
nonisolated extension TypeRamp {
  func weight(_ base: PlatformFont.Weight) -> PlatformFont.Weight {
    guard usesBoldText else { return base }
    return base == .regular
      ? .semibold : (base == .medium || base == .semibold) ? .bold : base == .bold ? .heavy : base
  }
}
nonisolated struct MessageTextPalette: @unchecked Sendable {
  let style: MTStyle
  private(set) var text: PlatformColor
  let secondary, tertiary, separator, link, accent, codeSurface, hover, border,
    inlineCodeBackground: PlatformColor
  let sectionFont, codeFont: PlatformFont
  private let tokenColors: [CodeToken: PlatformColor]
  var secondaryProse: Self {
    var copy = self
    copy.text = secondary
    return copy
  }
  @MainActor init(_ style: MTStyle) {
    self.style = style
    let lbl = MessageTextPlatform.labelColors(isDark: style.isDark)
    (text, secondary, tertiary, separator) = (lbl.text, lbl.secondary, lbl.tertiary, lbl.separator)
    (link, accent, codeSurface, hover) = (style.link, style.accent, style.codeSurface, style.hover)
    border = style.border
    inlineCodeBackground = lbl.secondary.withAlphaComponent(lbl.secondary.cgColor.alpha * 0.14)
    sectionFont = .systemFont(
      ofSize: MessageTextPlatform.captionSize, weight: style.ramp.weight(.medium))
    codeFont = style.code.font(
      size: style.ramp.code, weight: style.ramp.weight(style.code.isHeavier ? .medium : .regular))
    let toks: [CodeToken] =
      [.inserted, .deleted, .header]
      + [SyntaxToken.keyword, .string, .comment, .number, .type].map(CodeToken.syntax)
    let scheme: InterfaceScheme = style.isDark ? .dark : .light
    tokenColors = Dictionary(
      uniqueKeysWithValues: toks.map { ($0, CodeHighlighting.color($0, scheme: scheme)) })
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
    MessageTextPlatform.italic(
      PlatformFont.systemFont(ofSize: size, weight: style.ramp.weight(.regular)), serif: true)
  }
  func color(_ token: CodeToken) -> PlatformColor { tokenColors[token] ?? text }
}
nonisolated extension NSAttributedString.Key {
  static let messageFileCitation = Self("omnigent.message.file-citation")
  static let messageBlock = Self("omnigent.messageBlock")
  static let messageQuotes = Self("omnigent.messageQuotes")
  static let messageCopy = Self("omnigent.messageCopy")
  static let messageMath = Self("omnigent.messageMath")
  static let messageAccessibility = Self("omnigent.messageAccessibility")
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
    (self.image, self.size, self.baseline) = (image, size, baseline)
  }
}
nonisolated final class MessageCopyText: NSObject {
  let text: String
  init(_ text: String) { self.text = text }
  static var omitted: MessageCopyText { .init("") }
}
nonisolated extension NSAttributedString {
  func messageCopyText(in range: NSRange) -> String {
    var copied = ""
    unsafe enumerateAttribute(.messageCopy, in: NSIntersectionRange(range, fullRange)) {
      val, run, _ in
      copied +=
        (val as? MessageCopyText)?.text
        ?? attributedSubstring(from: run).string.replacing("\u{FFFC}", with: "")
    }
    return copied
  }
}
nonisolated final class MessageBlockMark: NSObject {
  enum Role {
    case codeHeader
    case codeLine(isLast: Bool)
    case tableToolbar(MTColors, rightToLeft: Bool)
    case tableRow(isHeader: Bool, isLast: Bool, width: CGFloat)
    case rule
  }
  let block: Int
  let role: Role
  let indent: CGFloat
  let tableColumns: MTCols?
  init(block: Int, role: Role, indent: CGFloat, tableColumns: MTCols? = nil) {
    (self.tableColumns, self.block, self.role, self.indent) = (tableColumns, block, role, indent)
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
  case table(MDTable)
  #if os(macOS)
    @MainActor func makeView(
      palette: MTPalette, wraps: Bool = true, wrapChanged: @escaping (Bool) -> Void
    ) -> NSView {
      switch self {
      case .code(let code, let lang):
        CodeHdr(language: lang, code: code, palette: palette).tabWith {
          ($0.wrapsLines, $0.wrapChanged) = (wraps, wrapChanged)
        }
      case .table(let table): TableCtrls(table: table, palette: palette)
      }
    }
  #endif
}
nonisolated extension NSTextContainer {
  func configureForMessageText(width: CGFloat? = nil) {
    (lineFragmentPadding, widthTracksTextView, heightTracksTextView) = (0, false, false)
    if let width { size = cgSize(width, MTKit2.unlimitedHeight) }
  }
}
nonisolated extension NSTextStorage {
  func replaceTail(from start: Int, with text: AttrStr) {
    beginEditing()
    replaceCharacters(
      in: nsRange(start, length - start),
      with: text.attributedSubstring(from: nsRange(start, text.length - start)))
    endEditing()
  }
}
nonisolated final class MessageTextDocument: @unchecked Sendable {
  let serial: UInt64
  let text: AttrStr
  let palette: MTPalette
  let chrome: [Int: MTChrome]
  let links: [(range: NSRange, url: URL)]
  let fileCitations: [(range: NSRange, path: String)]
  let hasWideBlocks, endsOpen: Bool
  let topInset: CGFloat
  var tailStart: Int { closedPrefix.length }
  let closedPrefix: MessageTextClosedPrefix
  #if os(macOS)
    private let prepared = Mutex<MessageTextPreparedLayout?>(nil)
    func offer(_ layout: MessageTextPreparedLayout) { prepared.withLock { $0 = layout } }
    func takePreparedLayout() -> MessageTextPreparedLayout? {
      prepared.withLock { kept in
        defer { kept = nil }
        return kept
      }
    }
  #endif
  private static let serials = Atomic<UInt64>(0)
  init(
    text: AttrStr, palette: MTPalette, chrome: [Int: MTChrome], hasWideBlocks: Bool,
    topInset: CGFloat = 0, tailStart: Int = 0, endsOpen: Bool = false,
    prefixOrigin: MessageTextClosedPrefix.Origin? = nil
  ) {
    serial = Self.serials.add(1, ordering: .relaxed).newValue
    (self.text, self.palette, self.chrome) = (text, palette, chrome)
    (self.hasWideBlocks, self.topInset, self.endsOpen) = (hasWideBlocks, topInset, endsOpen)
    closedPrefix = .init(length: max(0, min(tailStart, text.length)), origin: prefixOrigin)
    (links, fileCitations) = (Self.links(in: text), Self.citations(in: text))
  }
  static func citations(in text: AttrStr) -> [(range: NSRange, path: String)] {
    text.collect(.messageFileCitation) { $0 as? String }
  }
  static func links(in text: AttrStr) -> [(range: NSRange, url: URL)] {
    text.collect(.link) { ($0 as? URL) ?? ($0 as? String).flatMap(URL.init(string:)) }
  }
}
nonisolated struct MessageTextDocumentKey: Hashable, Sendable {
  var text: String
  var piece: Int
  var style: MTStyle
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
  private nonisolated let entries: Mutex<BoundedCache<MsgDocKey, MsgDoc>>
  private var style: MTStyle?
  nonisolated init(limit: Int) { entries = Mutex(.init(limit: limit)) }
  func document(for key: MsgDocKey, make: () -> MsgDoc) -> MsgDoc {
    if let style, !style.hasSameLook(as: key.style) {
      entries.withLock { $0.removeAll { kept, _ in !kept.style.hasSameLook(as: key.style) } }
    }
    style = key.style
    return prepare(for: key, make: make)
  }
  nonisolated func prepare(for key: MsgDocKey, forDisplay: Bool = false, make: () -> MsgDoc)
    -> MsgDoc
  {
    if let hit = entries.withLock({ forDisplay ? $0.renew(key) : $0.cached(key) }) { return hit }
    let built = make()
    return entries.withLock { $0.value(for: key) { built } }
  }
  nonisolated func cached(_ key: MsgDocKey) -> MsgDoc? { entries.withLock { $0.cached(key) } }
  var count: Int { entries.withLock { $0.count } }
}
nonisolated struct MessageTextSplit {
  var pieces: [MTPiece]
  let separatesControls: Bool
  let inlineTable: (index: Int, width: CGFloat)?
  private(set) var separatesTable = false
  var cited: [CitedPath]
  init(_ blocks: [MDBlock], ramp: TypeRamp, separatesControls: Bool = false) {
    var (pieces, run, runGap) = ([] as [MTPiece], [] as [MDBlock], CGFloat(0))
    var inlineTable: (index: Int, width: CGFloat)?
    func flush() {
      guard !run.isEmpty else { return }
      pieces.append(
        .init(
          id: pieces.count, gapAbove: runGap, content: .text(run),
          inlineMath: MDBlock.inlineMath(in: run)))
      run = []
    }
    for (idx, blk) in blocks.enumerated() {
      let gap = ramp.spacing(above: blk, after: idx > 0 ? blocks[idx - 1] : nil)
      let inline = Self.drawsAsText(blk, ramp: ramp, separatesControls: separatesControls) {
        if idx > 0, inlineTable == nil { inlineTable = (idx, $0) }
      }
      if inline {
        if run.isEmpty { runGap = gap }
        run.append(blk)
      } else {
        flush()
        pieces.append(.init(id: pieces.count, gapAbove: gap, content: .block(blk)))
      }
    }
    flush()
    (self.pieces, self.separatesControls) = (pieces, separatesControls)
    (self.inlineTable, cited) = (
      pieces.count == 1 ? inlineTable : nil, MDBlock.citedPaths(in: blocks)
    )
  }
  static func drawsAsText(
    _ block: MDBlock, ramp: TypeRamp, separatesControls: Bool = false,
    tableWidth: (CGFloat) -> Void = { _ in }
  ) -> Bool {
    #if os(iOS)
      if case .table(let tbl) = block {
        return !separatesControls && MTCols.fits(tbl, ramp: ramp, reportWidth: tableWidth)
      }
    #endif
    return switch block {
    case .paragraph, .heading, .rule, .html: true
    case .quote(let inner):
      inner.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
    case .list(_, _, let items):
      items.allSatisfy {
        $0.blocks.allSatisfy { drawsAsText($0, ramp: ramp, separatesControls: separatesControls) }
      }
    case .code(let lang, _): !separatesControls && CodeHighlighting.fenceName(lang) != "mermaid"
    case .table, .image, .math, .videos: false
    }
  }
  #if os(iOS)
    func separatingTable(ramp: TypeRamp) -> Self? {
      guard let idx = inlineTable?.index, let first = pieces.first,
        case .text(let blocks) = first.content, !separatesTable, blocks.indices.contains(idx),
        case .table = blocks[idx]
      else { return nil }
      let (pre, tbl, suf) = (
        Array(blocks.prefix(idx)), blocks[idx], Array(blocks.dropFirst(idx + 1))
      )
      func textPiece(_ id: Int, _ gap: CGFloat, _ blks: [MDBlock]) -> MTPiece {
        .init(id: id, gapAbove: gap, content: .text(blks), inlineMath: MDBlock.inlineMath(in: blks))
      }
      var res = self
      res.separatesTable = true
      res.pieces = [
        textPiece(first.id, first.gapAbove, pre),
        .init(
          id: first.id + 1, gapAbove: ramp.spacing(above: tbl, after: pre.last),
          content: .block(tbl)),
      ]
      if let next = suf.first {
        res.pieces.append(textPiece(first.id + 2, ramp.spacing(above: next, after: tbl), suf))
      }
      return res
    }
  #endif
}
nonisolated struct MessageTextPiece: Identifiable, Sendable {
  enum Content: Sendable {
    case text([MDBlock])
    case block(MDBlock)
  }
  let id: Int
  let gapAbove: CGFloat
  let content: Content
  var inlineMath: [String] = []
}
final class MessageTextSplits {
  static let shared = MessageTextSplits(limit: 1024)
  private var entries: BoundedCache<KeyTriple<String, TypeRamp, Bool>, MTSplit>
  init(limit: Int) { entries = .init(limit: limit) }
  func split(_ text: String, ramp: TypeRamp, separatesControls: Bool = false) -> MTSplit {
    entries.value(for: .init(first: text, second: ramp, third: separatesControls)) {
      MTSplit(
        MarkdownCache.shared.blocks(for: text), ramp: ramp, separatesControls: separatesControls)
    }
  }
}
nonisolated extension MarkdownBlock {
  static func inlineMath(in blocks: [Self]) -> [String] {
    var found: [String] = []
    func visit(_ blocks: [Self]) {
      for blk in blocks {
        switch blk {
        case .paragraph(let text):
          for run in text.runs {
            if let tex = run[MathSpanAttribute.self], !found.contains(tex) { found.append(tex) }
          }
        case .quote(let inner): visit(inner)
        case .list(_, _, let items): for item in items { visit(item.blocks) }
        default: break
        }
      }
    }
    visit(blocks)
    return found
  }
}
extension MarkdownBlock {
  func mapInlineText(includingTables: Bool, _ transform: (AStr) -> AStr) -> Self {
    switch self {
    case .paragraph(let text): .paragraph(transform(text))
    case .heading(let level, let text): .heading(level: level, text: transform(text))
    case .quote(let blks):
      .quote(blks.map { $0.mapInlineText(includingTables: includingTables, transform) })
    case .list(let ord, let start, let items):
      .list(
        ordered: ord, start: start,
        items: items.map {
          .init(
            blocks: $0.blocks.map { $0.mapInlineText(includingTables: includingTables, transform) },
            task: $0.task)
        })
    case .table(let tbl) where includingTables:
      .table(
        .init(
          header: tbl.header.map(transform), rows: tbl.rows.map { $0.map(transform) },
          alignments: tbl.alignments))
    case .table, .code, .rule, .html, .image, .math, .videos: self
    }
  }
  func linking(with links: WorkspaceFileLinks) -> Self {
    mapInlineText(includingTables: true, links.linking)
  }
}
