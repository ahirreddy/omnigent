import CoreGraphics
import Foundation
import Markdown
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
private nonisolated enum TerminalScheme {
  private static let table: [String: String] = [
    "nord.1": "0E2A35869496616B6DEFB68EE590A8B3E1A792B3F473A6F2EDC4E5F5E3B5A5E0D5E5737F",
    "nord.0": "ECEFF44C566A7B8394B4602FA3497A4E7A3A355E862F5F8F7D5F8E8A6A1E3A7C80BF616A",
    "dracula.1": "282A36D7D8DC6272A4FFB86CFF79C650FA7BBE95F98BE9FDD6BCFAF1FA8C8BE9FDFF5555",
    "dracula.0": "F7F5FD2A27346C664BA34D14A3144D14710A7C3AED036A96644AC9846E15036A96CB3A2A",
    "github.1": "0D1117C9D1D98B949EFFA657D2A8FF7EE78758A6FF79C0FFD2A8FFE3B34139C5CFFF7B72",
    "github.0": "F6F8FA1F232859636E9538008250DF1163290969DA0550AE6639BA7D4E001B7C83CF222E",
    "catppuccin.1": "1E1E2EBAC2DE7F849CFAB387F5C2E7A6E3A189B4FA74C7ECB4BEFEF9E2AF94E2D5F38BA8",
    "catppuccin.0": "EFF1F54C4F697C7F93FE640BEA76CB40A02B1E66F5209FB58839EFDF8E1D179299D20F39",
    "gruvbox.1": "282828D5C4A1928374FE8019D3869BB8BB2683A59883A598D3869BFABD2F8EC07CFB4934",
    "gruvbox.0": "FBF1C73C38367C6F64AF3A038F3F7179740E0766780766788F3F71B57614427B589D0006",
    "solarized.1": "002B36839496586E75CB4B16D33682859900268BD2268BD26C71C4B589002AA198DC322F",
    "solarized.0": "FDF6E3586E75839496CB4B16D33682859900268BD2268BD26C71C4B589002AA198DC322F",
    "default.1": "0E0B19C4BFD36F6884F5A97FF07AB09EE6A872B7F58AB4F8C9A7F0F3E3B58FE3D6E65B77",
    "default.0": "FFFFFF2B28386E6A7CB4501AC42C721E7A3A1967B51D5FA87A3FB07A5A000F7C74C8324C",
  ]
  static func colors(for theme: OmnigentTheme, dark: Bool) -> [SRGB] {
    let hit = OmnigentTheme.builtIn.first {
      $0.dark.link == theme.dark.link && $0.light.link == theme.light.link
    }
    let baseID = theme.id == "custom" ? (hit?.id ?? OmnigentTheme.omni.id) : theme.id
    let raw = table[baseID + (dark ? ".1" : ".0")] ?? table["default" + (dark ? ".1" : ".0")] ?? ""
    var (colors, idx) = ([] as [SRGB], raw.startIndex)
    while let next = raw.index(idx, offsetBy: 6, limitedBy: raw.endIndex) {
      colors.append(
        SRGB(hex: UInt32(raw[idx..<next], radix: 16) ?? 0, isDisplayP3: baseID == "nord" && dark))
      idx = next
    }
    if theme.id == "custom" {
      let pal = dark ? theme.dark : theme.light
      colors[0] = pal.canvas.map(SRGB.init) ?? (dark ? colors[0] : .white)
      (colors[4], colors[6]) = (SRGB(pal.accent), SRGB(pal.link))
    }
    return colors
  }
}
/// Color palette for the CLI transcript appearance.
nonisolated public struct CLIPalette: Hashable, Sendable {
  var canvas, band, composerBand, body, userText, prompt, bullet, heading: SRGB
  var bold, italic, code, link, path, quote, strong, marker: SRGB
  var rule, dim, placeholder, failure, added, needsYou, selection: SRGB
  static let fallback = Self(theme: .omni, dark: true, increasedContrast: false)
  static func textMinimum(increased: Bool) -> Double { increased ? 7 : 4.5 }
  static func bodyMinimum(increased: Bool) -> Double { increased ? 8.5 : 5.5 }
  init(theme: OmnigentTheme, dark: Bool, increasedContrast: Bool) {
    let raw = TerminalScheme.colors(for: theme, dark: dark)
    let (inc, isDark) = (increasedContrast, raw[0].isDark)
    let (text, minBody) = (Self.textMinimum(increased: inc), Self.bodyMinimum(increased: inc))
    let (graphic, lift): (Double, SRGB) = (inc ? 4.5 : 3.0, isDark ? .white : .black)
    let base = Self.withHeadroom(
      raw[0], toward: isDark ? .black : .white, text: lift, minimum: minBody + 1.5)
    let band = Self.band(base, lift: lift, amount: isDark ? (inc ? 0.22 : 0.15) : 0.07, text: text)
    let compBand = Self.band(
      base, lift: lift, amount: isDark ? (inc ? 0.18 : 0.11) : 0.05, text: text)
    let bands = [band, compBand]
    func put(_ idx: Int, _ min: Double = text, on bgs: [SRGB] = [base]) -> SRGB {
      raw[idx].ensuringContrast(min, against: bgs)
    }
    (canvas, self.band, composerBand, body) = (base, band, compBand, put(1, minBody))
    (userText, prompt) = (put(1, on: bands), put(2, graphic, on: bands))
    (bullet, marker, heading, bold) = (put(2, graphic), put(10, graphic), put(3), put(4))
    (italic, code, link, path, quote) = (put(4), put(5), put(6), put(7), put(8))
    (strong, dim, failure) = (put(9), put(2), put(11))
    (rule, placeholder) = (base.mixed(with: raw[1], by: inc ? 0.45 : 0.16), put(2, on: [compBand]))
    let diff = SRGB(dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light)
    let brand = SRGB((dark ? theme.dark : theme.light).brandAccent)
    (added, needsYou, selection) = (
      diff.ensuringContrast(text, against: [base]), brand.ensuringContrast(text, against: [base]),
      raw[6].mixed(with: base, by: 0.6)
    )
  }
  static func withHeadroom(_ base: SRGB, toward away: SRGB, text: SRGB, minimum: Double) -> SRGB {
    var (col, step) = (base, 0)
    while SRGB.contrast(text, col) < minimum, step < 50 {
      (col, step) = (col.mixed(with: away, by: 0.05), step + 1)
    }
    return col
  }
  static func band(_ canvas: SRGB, lift: SRGB, amount: Double, text: Double) -> SRGB {
    var (amt, band) = (amount, canvas.mixed(with: lift, by: amount))
    let strongest: SRGB = lift == .white ? .white : .black
    while SRGB.contrast(strongest, band) < text + 0.5, amt > 0.02 {
      (amt, band) = (amt - 0.02, canvas.mixed(with: lift, by: amt - 0.02))
    }
    return band
  }
  func canvasTheme(_ theme: OmnigentTheme, dark: Bool) -> OmnigentTheme {
    var copy = theme
    let path = dark ? \OmnigentTheme.dark : \OmnigentTheme.light
    (copy[keyPath: path].canvas, copy[keyPath: path].canvasGlow) = (canvas.color, false)
    return copy
  }
  private struct CacheKey: Hashable {
    let theme: OmnigentTheme
    let dark, increased: Bool
  }
  @MainActor private static var palettes: [CacheKey: Self] = [:]
  @MainActor private static var themes: [CacheKey: OmnigentTheme] = [:]
  @MainActor fileprivate static func apply(to ctx: inout TabCtx) {
    let (theme, dark) = (ctx.omnigentTheme, ctx.isDark)
    let key = CacheKey(theme: theme, dark: dark, increased: ctx.colorSchemeContrast == .increased)
    let pal = palettes[key] ?? Self(theme: theme, dark: dark, increasedContrast: key.increased)
    (palettes[key], ctx.cliPalette) = (pal, pal)
    let tKey = CacheKey(theme: theme, dark: dark, increased: false)
    let made =
      themes[tKey].flatMap {
        $0.palette(for: dark ? .dark : .light).canvas == pal.canvas.color ? $0 : nil
      } ?? pal.canvasTheme(theme, dark: dark)
    (themes[tKey], ctx.omnigentTheme) = (made, made)
  }
}
extension NativeViewContext {
  private enum CLIKey: NativeContextKey { static let defaultValue = CLIPalette.fallback }
  var cliPalette: CLIPalette {
    get { self[CLIKey.self] }
    set { self[CLIKey.self] = newValue }
  }
  mutating func applyCLIPalette() { CLIPalette.apply(to: &self) }
  func cliFont(weight: NativeFont.Weight = .regular) -> NativeFont {
    .monospaced(size: CLIFontSize(self).points, weight: weight)
  }
}
nonisolated struct SRGB: Hashable, Sendable, CustomStringConvertible {
  var red, green, blue: Double
  var isDisplayP3 = false
  static let (white, black) = (Self(red: 1, green: 1, blue: 1), Self(red: 0, green: 0, blue: 0))
  init(red: Double, green: Double, blue: Double, isDisplayP3: Bool = false) {
    (self.red, self.green, self.blue, self.isDisplayP3) = (
      min(max(red, 0), 1), min(max(green, 0), 1), min(max(blue, 0), 1), isDisplayP3
    )
  }
  init(hex: UInt32, isDisplayP3: Bool = false) {
    self.init(
      red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255, isDisplayP3: isDisplayP3)
  }
  init(_ color: NativeColor) {
    let parts = color.components
    self.init(red: Double(parts.red), green: Double(parts.green), blue: Double(parts.blue))
  }
  var color: NativeColor {
    isDisplayP3
      ? NativeColor(displayP3Red: red, green: green, blue: blue, alpha: 1)
      : NativeColor(red: red, green: green, blue: blue, alpha: 1)
  }
  var platformColor: PlatformColor {
    if isDisplayP3 { return PlatformColor(displayP3Red: red, green: green, blue: blue, alpha: 1) }
    #if os(macOS)
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }
  var description: String {
    "#"
      + [red, green, blue].map {
        let hex = String(Int(($0 * 255).rounded()), radix: 16)
        return hex.count == 1 ? "0" + hex : hex
      }.joined()
  }
  var luminance: Double {
    let lin: (Double) -> Double = { $0 <= 0.040_45 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
    let (redW, greenW, blueW) = isDisplayP3 ? (0.2290, 0.6917, 0.0793) : (0.2126, 0.7152, 0.0722)
    return redW * lin(red) + greenW * lin(green) + blueW * lin(blue)
  }
  var isDark: Bool { luminance < 0.18 }
  static func contrast(_ lhs: Self, _ rhs: Self) -> Double {
    (max(lhs.luminance, rhs.luminance) + 0.05) / (min(lhs.luminance, rhs.luminance) + 0.05)
  }
  func mixed(with other: Self, by amount: Double) -> Self {
    let wgt = min(max(amount, 0), 1)
    return Self(
      red: red + (other.red - red) * wgt, green: green + (other.green - green) * wgt,
      blue: blue + (other.blue - blue) * wgt, isDisplayP3: isDisplayP3)
  }
  func ensuringContrast(_ minimum: Double, against bgs: [Self]) -> Self {
    func passes(_ col: Self) -> Bool { bgs.allSatisfy { Self.contrast(col, $0) >= minimum } }
    guard !passes(self) else { return self }
    let preferred: Self = (bgs.map(\.luminance).max() ?? 0) < 0.18 ? .white : .black
    for target in [preferred, preferred == .white ? Self.black : .white] {
      var step = 0.02
      while step <= 1 {
        let candidate = mixed(with: target, by: step)
        if passes(candidate) { return candidate }
        step += 0.02
      }
    }
    return preferred
  }
}
struct CLIFontSize {
  let points: CGFloat
  init(_ ctx: TabCtx) { points = ctx.transcriptAppearance.fontSize * ctx.bodyScale }
  nonisolated static let (lineSpacingRatio, characterRatio) = (CGFloat(0.22), CGFloat(0.602))
  nonisolated static let lineHeightRatio: CGFloat = 1.22
  var character: CGFloat { points * Self.characterRatio }
  var lineSpacing: CGFloat { points * Self.lineSpacingRatio }
  var lineHeight: CGFloat { points * Self.lineHeightRatio }
  var line: CGFloat { lineHeight + lineSpacing }
  var blankLine: CGFloat { line + lineSpacing }
}
struct TranscriptColumnInsets {
  let leading, trailing: CGFloat
  init(layoutWidth: LayoutWidth, hasHinge: Bool, cliPoints: CGFloat? = nil) {
    let gutter =
      cliPoints.map { CLIMetrics.gutter(points: $0, layoutWidth: layoutWidth) }
      ?? Gap.chatGutter(layoutWidth, hasHinge: hasHinge)
    leading = gutter + (cliPoints != nil && layoutWidth == .regular ? TurnRail.restingEdge : 0)
    trailing = hasHinge ? Gap.small : gutter
  }
}
nonisolated enum CLIMetrics {
  @MainActor static func gutter(points: CGFloat, layoutWidth: LayoutWidth) -> CGFloat {
    let markers = points * CLIFontSize.characterRatio * CGFloat(markerColumns)
    return max(layoutWidth == .compact ? compactGutter : gutter, markers + Gap.extraSmall)
  }
  static let (gutter, compactGutter): (CGFloat, CGFloat) = (16, 10)
  static let (blockGap, bandPadding): (CGFloat, CGFloat) = (14, 14)
  static let markerColumns = 2
}
struct TranscriptTableCLIColumn: Equatable {
  let leading, width: CGFloat
  init(
    rowWidth: CGFloat, points: CGFloat, layoutWidth: LayoutWidth, maxWidth: CGFloat, scale: CGFloat,
    snap: CGFloat? = nil, contentCeiling: CGFloat? = nil, hasHinge: Bool = false
  ) {
    let sides = TranscriptColumnInsets(
      layoutWidth: layoutWidth, hasHinge: hasHinge, cliPoints: points)
    let limit = layoutWidth == .compact ? CGFloat.infinity : maxWidth
    var content = max(0, min(limit, rowWidth - sides.leading - sides.trailing))
    var placed = content
    if let snap {
      if let contentCeiling, content >= contentCeiling {
        content = contentCeiling
      } else if content < limit {
        content = (content / snap).rounded(.down) * snap
        placed = content
      }
    }
    let origin = max(0, (rowWidth - (placed + sides.leading + sides.trailing)) / 2) + sides.leading
    let scale = max(1, scale)
    (leading, width) = ((origin * scale).rounded() / scale, content)
  }
}
nonisolated struct CLITextStyle: Hashable, Sendable {
  var points, scale: CGFloat
  var palette: CLIPalette
  var promptCommands: [SlashCommand] = []
  var commandTint: SRGB?
  var metrics: CLITextMetrics { CLITextMetrics(points: points, scale: scale) }
}
extension CLITextStyle {
  @MainActor init(resolved values: TabCtx, points: CGFloat) {
    let tint = values.controlAccent.resolved(in: values).components
    self.init(
      points: points, scale: max(1, values.displayScale), palette: values.cliPalette,
      promptCommands: values.promptCommands,
      commandTint: SRGB(red: Double(tint.red), green: Double(tint.green), blue: Double(tint.blue)))
  }
}
nonisolated struct CLITextMetrics: Equatable, Sendable {
  let points, scale, lineHeight, textKitLineHeight: CGFloat
  init(points: CGFloat, scale: CGFloat) {
    let font = PlatformFont.monospacedSystemFont(ofSize: points, weight: .regular)
    let (asc, desc) = (font.ascender.rounded(), -font.descender)
    (self.points, self.scale) = (points, max(scale, 1))
    (lineHeight, textKitLineHeight) = (asc + desc.rounded(.up), asc + desc.rounded())
  }
  var character: CGFloat { points * CLIFontSize.characterRatio }
  var lineSpacing: CGFloat { points * CLIFontSize.lineSpacingRatio }
  var estimatedLineHeight: CGFloat { points * CLIFontSize.lineHeightRatio }
  var line: CGFloat { estimatedLineHeight + lineSpacing }
  var blankLine: CGFloat { line + lineSpacing }
  var pitch: CGFloat { lineHeight + lineSpacing }
  var textKitSpacing: CGFloat { pitch - textKitLineHeight }
  func ceiled(_ value: CGFloat) -> CGFloat { (value * scale - 0.001).rounded(.up) / scale }
  func rounded(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
  func textHeight(lines: Int) -> CGFloat {
    ceiled(CGFloat(max(1, lines)) * lineHeight + CGFloat(max(0, lines - 1)) * lineSpacing)
  }
  func font(weight: PlatformFont.Weight = .regular, italic: Bool = false) -> PlatformFont {
    let base = PlatformFont.monospacedSystemFont(ofSize: points, weight: weight)
    return italic ? MessageTextPlatform.italic(base) : base
  }
}
nonisolated enum SourceTint: UInt8, Hashable, Sendable {
  case none, heading, bold, italic, code, link, fence
  func color(in pal: CLIPalette) -> SRGB? {
    switch self {
    case .none: nil
    case .heading: pal.heading
    case .bold: pal.bold
    case .italic: pal.italic
    case .code, .fence: pal.code
    case .link: pal.link
    }
  }
}
nonisolated enum SourceTinting {
  struct Span: Hashable, Sendable {
    var range: Range<Int>
    var tint: SourceTint
    var link: URL?
  }
  @MainActor private static var memo = BoundedCache<String, [Span]>(limit: 512)
  @MainActor static func cached(_ str: String) -> [Span] { memo.value(for: str) { spans(in: str) } }
  static func spans(in text: String) -> [Span] {
    text.isEmpty
      ? [] : spans(in: MarkdownStream<Span>.topLevelBlocks(text), source: text[...], base: 0)
  }
  private static let markupTints: [ObjectIdentifier: SourceTint] = [
    ObjectIdentifier(Heading.self): .heading, ObjectIdentifier(Strong.self): .bold,
    ObjectIdentifier(Emphasis.self): .italic, ObjectIdentifier(InlineCode.self): .code,
    ObjectIdentifier(Markdown.Link.self): .link, ObjectIdentifier(CodeBlock.self): .fence,
  ]
  static func spans(in blocks: [any Markup], source: Substring, base: Int) -> [Span] {
    let (lineStarts, end) = (lineStartOffsets(source), base + source.utf8.count)
    var spans: [Span] = []
    func offset(_ loc: SourceLocation) -> Int? {
      loc.line >= 1 && loc.line <= lineStarts.count
        ? base + lineStarts[loc.line - 1] + loc.column - 1 : nil
    }
    func visit(_ markup: any Markup) {
      if let tint = markupTints[ObjectIdentifier(type(of: markup))], let range = markup.range,
        let low = offset(range.lowerBound), let high = offset(range.upperBound), low < high
      {
        let link = MarkdownParser.safeURL((markup as? Markdown.Link)?.destination)
        spans.append(Span(range: low..<min(high, end), tint: tint, link: link))
      }
      for child in markup.children { visit(child) }
    }
    for block in blocks { visit(block) }
    return spans
  }
  static func lineStartOffsets(_ text: Substring) -> [Int] {
    var (starts, offset) = ([0], 0)
    for byte in text.utf8 {
      offset += 1
      if byte == UInt8(ascii: "\n") { starts.append(offset) }
    }
    return starts
  }
  static func forEachRun(_ txt: String, spans: [Span], visit: (Substring, SourceTint, URL?) -> Void)
  {
    let utf8 = txt.utf8
    var (tints, links) = ([SourceTint](repeating: .none, count: utf8.count), SourceLinks(txt))
    for span in spans {
      for idx in span.range where idx < tints.count { tints[idx] = span.tint }
      if let link = span.link { links.claim(span.range, for: link) }
    }
    var (start, startIndex) = (0, utf8.startIndex)
    while start < tints.count {
      var end = start + 1
      while end < tints.count, tints[end] == tints[start], links.isSame(end, start) { end += 1 }
      let endIndex = utf8.index(startIndex, offsetBy: end - start)
      visit(txt[startIndex..<endIndex], tints[start], links.url(at: start))
      (start, startIndex) = (end, endIndex)
    }
  }
  static func attributed(_ txt: String, spans: [Span], palette pal: CLIPalette, cursor: Bool)
    -> AttributedString
  {
    var res = AttributedString()
    forEachRun(txt, spans: spans) { slice, tint, link in
      var piece = AttributedString(String(slice))
      if let col = tint.color(in: pal) ?? (link != nil ? pal.link : nil) {
        piece.foregroundColor = col.color
      }
      if let link { piece.link = link }
      if link != nil || tint == .link { piece.underlineStyle = .single }
      res.append(piece)
    }
    if cursor {
      var block = AttributedString(CLICursor.glyph)
      block.foregroundColor = pal.body.color.applyingOpacity(0.75)
      res.append(block)
    }
    return res
  }
}
private nonisolated struct SourceLinks {
  private var urls: [URL] = []
  private var own: [Int32] = []
  private let count: Int
  init(_ text: String) {
    let utf8 = text.utf8
    count = utf8.count
    var (offset, index) = (0, utf8.startIndex)
    for addr in MarkdownAutolink.addresses(in: text) {
      offset += utf8.distance(from: index, to: addr.range.lowerBound)
      let len = utf8.distance(from: addr.range.lowerBound, to: addr.range.upperBound)
      claim(offset..<(offset + len), for: addr.url)
      (offset, index) = (offset + len, addr.range.upperBound)
    }
  }
  mutating func claim(_ range: Range<Int>, for url: URL) {
    if own.isEmpty { own = [Int32](repeating: -1, count: count) }
    urls.append(url)
    for idx in range where idx < count { own[idx] = Int32(urls.count - 1) }
  }
  func url(at idx: Int) -> URL? { !own.isEmpty && own[idx] >= 0 ? urls[Int(own[idx])] : nil }
  func isSame(_ lhs: Int, _ rhs: Int) -> Bool { own.isEmpty || own[lhs] == own[rhs] }
}
nonisolated enum CLICursor { static let glyph = "\u{2588}" }
func cliSourceText(
  _ text: String, streaming: Bool = false, refs: [SourceTinting.Span] = [], tintsMD: Bool = true,
  color: KeyPath<CLIPalette, SRGB> = \.body, cmd: Range<Int>? = nil, in ctx: TabCtx
) -> NativeCLIText {
  NativeCLIText(frame: .zero).tabWith {
    $0.showSource(
      text, streaming: streaming, refs: refs, tintsMD: tintsMD, color: color, cmd: cmd, in: ctx)
  }
}
struct CLIStyledMarkdown {
  let text: String
  var isStreaming = false
  func makeView(in ctx: TabCtx) -> NativeCLIText {
    NativeCLIText(frame: .zero).tabWith { update($0, in: ctx) }
  }
  func update(_ view: NativeCLIText, in ctx: TabCtx) {
    let spec: CLITextSpec =
      isStreaming
      ? .blocks(Self.withCursor(view.markdown.blocks(for: text, isStreaming: true))) : .styled(text)
    view.show(spec, in: ctx)
  }
  static func withCursor(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
    var res = blocks
    let cursor = AttributedString(CLICursor.glyph)
    switch res.last {
    case .paragraph(let txt): res[res.count - 1] = .paragraph(txt + cursor)
    case .heading(let lvl, let txt): res[res.count - 1] = .heading(level: lvl, text: txt + cursor)
    case .code(let lang, let code):
      res[res.count - 1] = .code(language: lang, code: code + CLICursor.glyph)
    default: res.append(.paragraph(cursor))
    }
    return res
  }
}
nonisolated enum CLIInline {
  static func styled(_ text: AttributedString, palette pal: CLIPalette) -> AttributedString {
    var res = AttributedString()
    let runs = Array(text.runs)
    for (idx, run) in runs.enumerated() {
      var piece = AttributedString(text[run.range])
      piece.backgroundColor = nil
      let intent = run.inlinePresentationIntent ?? []
      let col =
        intent.contains(.code)
        ? pal.code
        : (intent.contains(.stronglyEmphasized)
          ? pal.bold : (intent.contains(.emphasized) ? pal.italic : nil))
      if let col { piece.foregroundColor = col.color }
      if let link = run.link {
        (piece.foregroundColor, piece.underlineStyle) = (pal.link.color, .single)
        res.append(piece)
        let next = idx + 1 < runs.count ? runs[idx + 1].link : nil
        if next != link, String(text[run.range].characters) != link.absoluteString {
          var url = AttributedString(link.absoluteString)
          (url.link, url.foregroundColor, url.underlineStyle) = (link, pal.link.color, .single)
          res.append(AttributedString(" (") + url + AttributedString(")"))
        }
        continue
      }
      res.append(piece)
    }
    return res
  }
}
@MainActor final class CLICodeHighlightCache {
  static let shared = CLICodeHighlightCache(limit: 128)
  private struct Key: Hashable {
    var code: String
    var language: String?
    var palette: CLIPalette
  }
  private var entries: BoundedCache<Key, AttributedString>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
  func attributed(_ code: String, language: String?, palette pal: CLIPalette) -> AttributedString {
    entries.value(for: Key(code: code, language: language, palette: pal)) {
      var colored = CodeHighlighting.attributed(
        code, spans: CodeSpanCache.shared.spans(code, language: language)
      ) { Self.color($0, pal).color }
      for run in colored.runs where run.foregroundColor == nil {
        colored[run.range].foregroundColor = pal.body.color
      }
      return colored
    }
  }
  nonisolated static func color(_ token: CodeToken, _ pal: CLIPalette) -> SRGB {
    switch token {
    case .syntax(.keyword): pal.italic
    case .syntax(.string): pal.code
    case .syntax(.comment): pal.dim
    case .syntax(.number): pal.heading
    case .syntax(.type): pal.marker
    case .inserted: pal.added
    case .deleted: pal.failure
    case .header: pal.strong
    }
  }
}
nonisolated extension UserPrompt {
  struct Run: Hashable, Sendable {
    let text: String
    let isQuote: Bool
    var isQuestion = false
    var isNote = false
  }
  static func source(_ row: Row) -> String {
    QuestionReplyMarkdown.text(row.questionReplies) ?? row.text
  }
  static func runs(_ text: String) -> [Run] {
    let replies = QuestionReplyMarkdown.replies(in: text)
    if !replies.isEmpty {
      return replies.flatMap { reply -> [Run] in
        let ans = Run(text: reply.answer, isQuote: false)
        return reply.question.map {
          [
            Run(text: QuestionReplyMarkdown.quotePrefix + $0, isQuote: false, isQuestion: true),
            ans,
          ]
        } ?? [ans]
      }
    }
    if let design = DesignRequest.parse(text) {
      let note = [design.subject] + (design.noScreenshot ? [DesignRequest.noScreenshotNote] : [])
      let sub = Run(text: "↳ " + note.nlJoined, isQuote: false, isNote: true)
      return (design.request.isEmpty ? [] : quoteRuns(design.request)) + [sub]
    }
    return quoteRuns(text)
  }
  private static func quoteRuns(_ text: String) -> [Run] {
    guard text.contains(">") else { return [Run(text: text, isQuote: false)] }
    var (runs, lines) = ([] as [Run], [] as [Substring])
    var (isQuoting, isInFence) = (false, false)
    func close() {
      let joined = lines.nlJoined.trimmingCharacters(in: .newlines)
      if !joined.isEmpty { runs.append(Run(text: joined, isQuote: isQuoting)) }
      lines = []
    }
    for line in text.rawLines {
      let indented = line.drop { $0 == " " }
      if indented.hasPrefix("```") || indented.hasPrefix("~~~") { isInFence.toggle() }
      let isQuote = !isInFence && indented.hasPrefix(">")
      if isQuote != isQuoting {
        close()
        isQuoting = isQuote
      }
      let rest = isQuote ? indented.dropFirst() : line
      lines.append(isQuote && rest.first == " " ? rest.dropFirst() : rest)
    }
    close()
    return runs
  }
}
func cliUserText(
  _ text: String, refs: ChatPullRequestReferences? = nil, tintsCommand: Bool = false, in ctx: TabCtx
) -> NativeView {
  let runs = UserPrompt.runs(text)
  if runs.count == 1, let only = runs.first, !only.isQuote, !only.isNote, !only.isQuestion {
    let cmd = tintsCommand ? PromptCommand.range(in: only.text, commands: ctx.promptCommands) : nil
    let spans = refs?.resolve(only.text)?.spans ?? []
    return cliSourceText(
      only.text, refs: spans, tintsMD: false, color: \.userText, cmd: cmd, in: ctx)
  }
  return vCol(
    runs.map { run -> NativeView in
      let tint: KeyPath<CLIPalette, SRGB> =
        run.isQuestion || run.isNote ? \.dim : (run.isQuote ? \.quote : \.userText)
      let block = cliSourceText(
        run.text, refs: refs?.resolve(run.text)?.spans ?? [], tintsMD: false, color: tint, in: ctx)
      if run.isQuestion { return block.named("question-reply-quote") }
      if run.isNote { return block.named("design-request-subject") }
      guard run.isQuote else { return block }
      let bar = ThemeBackdrop(
        .card(tint: .system(ctx.cliPalette.quote.color.applyingOpacity(0.6))), in: ctx)
      let row = NativeStack.iconRow(bar, fixed: 2, block, spacing: Gap.small, alignment: .fill)
      row.describeContent("Quote: \(run.text)")
      return row
    })
}
