import CoreGraphics
import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  typealias MacCodeBlock = NativeCodeBlock
#else
  import UIKit
  typealias MobileBoundedCodeBlock = NativeCodeBlock
#endif
/// Token class assigned by `SyntaxHighlighter`.
nonisolated public enum SyntaxToken: Hashable, Sendable {
  case keyword, string, comment, number, type
}
/// Lightweight lexical highlighter for source code and Markdown.
nonisolated public struct SyntaxHighlighter: Sendable {
  /// Colored UTF-16 span within a line or document.
  public struct Span: Hashable, Sendable {
    public var token: SyntaxToken
    public var range: Range<Int>
  }
  private static let newline: UInt16 = 0x0A
  private let keywords: Set<String>, lineComments: [[UInt16]], blockComments: [(open: [UInt16], close: [UInt16])]
  private let quotes: Set<UInt16>, multilineQuotes: Set<UInt16>, tripleQuotes: [[UInt16]], markup: Bool
  /// Creates a highlighter for `language`.
  public init(language: SyntaxLanguage) {
    let rules = Self.rules(for: language)
    (keywords, lineComments, blockComments, quotes, multilineQuotes, tripleQuotes, markup) = (
      rules.keywords, rules.comments.map { Array($0.utf16) }, rules.blocks.map { (Array($0.utf16), Array($1.utf16)) },
      Set(rules.quotes.flatMap(\.utf16)), Set(rules.multiline.flatMap(\.utf16)), rules.triple.map { Array($0.utf16) }, language == .markdown)
  }
  /// Highlights multi-line `text`.
  public func spans(inText text: String) -> [Span] {
    guard markup else { return scan(Array(text.utf16)) }
    var (spans, offset): ([Span], Int) = ([], 0)
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      spans += markupSpans(in: String(line), offset: offset)
      offset += line.utf16.count + 1
    }
    return spans
  }
  private func scan(_ chars: [UInt16]) -> [Span] {
    var (spans, index): ([Span], Int) = ([], 0)
    while index < chars.count {
      if let (token, end) = delimited(chars, at: index) {
        spans.append(Span(token: token, range: index..<end))
        index = end
        continue
      }
      let unit = chars[index]
      if Self.isIdentStart(unit) {
        var end = index + 1
        while end < chars.count, Self.isIdentPart(chars[end]) { end += 1 }
        let word = String(decoding: chars[index..<end], as: UTF16.self)
        if keywords.contains(word) { spans.append(Span(token: .keyword, range: index..<end)) }
        else if let first = word.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first) { spans.append(Span(token: .type, range: index..<end)) }
        index = end
      } else if Self.isDigit(unit), index == 0 || !Self.isIdentPart(chars[index - 1]) {
        var end = index + 1
        while end < chars.count, Self.isIdentPart(chars[end]) || chars[end] == 0x2E { end += 1 }
        spans.append(Span(token: .number, range: index..<end))
        index = end
      } else { index += 1 }
    }
    return spans
  }
  private func delimited(_ chars: [UInt16], at index: Int) -> (SyntaxToken, Int)? {
    if lineComments.contains(where: { Self.matches($0, in: chars, at: index) }) { return (.comment, chars[index...].firstIndex(of: Self.newline) ?? chars.count) }
    for block in blockComments where Self.matches(block.open, in: chars, at: index) { return (.comment, Self.end(of: block.close, in: chars, from: index + block.open.count)) }
    for triple in tripleQuotes where Self.matches(triple, in: chars, at: index) { return (.string, Self.end(of: triple, in: chars, from: index + triple.count)) }
    guard quotes.contains(chars[index]) else { return nil }
    let (quote, multiline) = (chars[index], multilineQuotes.contains(chars[index]))
    var pos = index + 1
    while pos < chars.count {
      if chars[pos] == 0x5C { pos += 2 }
      else if chars[pos] == quote { return (.string, pos + 1) }
      else if chars[pos] == Self.newline, !multiline { return (.string, pos) }
      else { pos += 1 }
    }
    return (.string, min(pos, chars.count))
  }
  private func markupSpans(in line: String, offset: Int) -> [Span] {
    let token: SyntaxToken? = line.hasPrefix("#") ? .type : (line.hasPrefix("```") || line.hasPrefix("    ")) ? .string : line.hasPrefix(">") ? .comment : nil
    return token.map { [Span(token: $0, range: offset..<(offset + line.utf16.count))] } ?? []
  }
  private static func matches(_ marker: [UInt16], in chars: [UInt16], at index: Int) -> Bool {
    !marker.isEmpty && index + marker.count <= chars.count && chars[index..<(index + marker.count)].elementsEqual(marker)
  }
  private static func end(of close: [UInt16], in chars: [UInt16], from start: Int) -> Int {
    var index = start
    while index + close.count <= chars.count {
      if matches(close, in: chars, at: index) { return index + close.count }
      index += 1
    }
    return chars.count
  }
  private static func isIdentStart(_ unit: UInt16) -> Bool {
    (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) || unit == 0x5F || unit == 0x40 || unit == 0x24
  }
  private static func isIdentPart(_ unit: UInt16) -> Bool { isIdentStart(unit) || isDigit(unit) }
  private static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }
  private struct Rules {
    let keywords: Set<String>, comments: [String], quotes: Set<Character>, blocks: [(String, String)], multiline: [String], triple: [String]
    init(_ words: String = "", comments: [String] = [], quotes: Set<Character> = ["\"", "'"], blocks: [(String, String)] = [("/*", "*/")], multiline: [String] = [], triple: [String] = []) {
      (keywords, self.comments, self.quotes, self.blocks, self.multiline, self.triple) = (Set(words.split(separator: " ").map(String.init)), comments, quotes, blocks, multiline, triple)
    }
  }
  private static let cWords = "break case const continue default do else enum for if return static struct switch typedef void while true false null class public private protected new this import package try catch throw finally interface extends implements final abstract int char long double float bool unsigned include define"
  // swiftlint:disable:next cyclomatic_complexity
  private static func rules(for language: SyntaxLanguage) -> Rules {
    switch language {
    case .swift: Rules("actor any as async await break case catch class continue default defer do else enum extension false fileprivate for func guard if import in init inout internal is let nil nonisolated open private protocol public repeat return self Self some static struct super switch throw throws true try typealias var where while", comments: ["//"], quotes: ["\""], triple: ["\"\"\""])
    case .rust: Rules("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while", comments: ["//"], quotes: ["\""])
    case .python: Rules("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield self", comments: ["#"], blocks: [], triple: ["\"\"\"", "'''"])
    case .javaScript, .typeScript: Rules("async await break case catch class const continue default delete do else export extends false finally for from function if import in instanceof interface let new null return super switch this throw true try type typeof undefined var void while yield", comments: ["//"], quotes: ["\"", "'", "`"], multiline: ["`"])
    case .go: Rules("break case chan const continue default defer else false for func go if import interface map nil package range return select struct switch true type var", comments: ["//"], quotes: ["\"", "'", "`"], multiline: ["`"])
    case .ruby: Rules("begin class def do else elsif end false if module nil require return self true unless until when while yield", comments: ["#"], blocks: [])
    case .bash, .dockerfile, .makefile, .toml, .yaml: Rules("if then else elif fi for in do done case esac function return export local true false FROM RUN COPY ENV WORKDIR CMD ENTRYPOINT ARG null", comments: ["#"], blocks: [], triple: language == .toml ? ["\"\"\""] : [])
    case .sql: Rules("SELECT FROM WHERE AND OR INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE JOIN LEFT ON GROUP BY ORDER AS NULL select from where and or insert into update delete join", comments: ["--"])
    case .json: Rules("true false null", quotes: ["\""], blocks: [])
    case .html, .xml, .markdown: Rules(quotes: ["\""], blocks: [("<!--", "-->")])
    case .css: Rules("important")
    case .php: Rules(cWords + " function echo use", comments: ["//", "#"])
    case .c, .cpp, .cSharp, .java, .kotlin, .objectiveC, .scala: Rules(cWords + " fun val var object namespace using auto", comments: ["//"], triple: [.kotlin, .scala, .java].contains(language) ? ["\"\"\""] : [])
    }
  }
}
nonisolated extension SyntaxLanguage {
  private static let rawNames: [Self: String] = [
    .bash: "bash", .c: "c", .cpp: "cpp", .cSharp: "csharp", .css: "css", .dockerfile: "dockerfile", .go: "go", .html: "html",
    .java: "java", .javaScript: "javascript", .json: "json", .kotlin: "kotlin", .makefile: "makefile", .markdown: "markdown",
    .objectiveC: "objectiveC", .php: "php", .python: "python", .ruby: "ruby", .rust: "rust", .scala: "scala", .sql: "sql",
    .swift: "swift", .toml: "toml", .typeScript: "typescript", .xml: "xml", .yaml: "yaml",
  ]
  private static let fenceAliases: [String: Self] = [
    "sh": .bash, "shell": .bash, "zsh": .bash, "console": .bash, "shellsession": .bash, "h": .c, "c++": .cpp, "cc": .cpp, "hpp": .cpp, "cxx": .cpp,
    "cs": .cSharp, "c#": .cSharp, "scss": .css, "less": .css, "docker": .dockerfile, "golang": .go, "htm": .html, "vue": .html, "svelte": .html,
    "js": .javaScript, "jsx": .javaScript, "mjs": .javaScript, "cjs": .javaScript, "jsonc": .json, "json5": .json, "jsonl": .json, "kt": .kotlin,
    "kts": .kotlin, "make": .makefile, "just": .makefile, "justfile": .makefile, "md": .markdown, "mdx": .markdown, "objc": .objectiveC,
    "objective-c": .objectiveC, "py": .python, "python3": .python, "rb": .ruby, "rs": .rust, "ts": .typeScript, "tsx": .typeScript, "mts": .typeScript,
    "svg": .xml, "plist": .xml, "yml": .yaml, "psql": .sql, "postgresql": .sql, "mysql": .sql, "sqlite": .sql]
  /// Canonical lowercase name used by Markdown fence lookup.
  public var rawValue: String { Self.rawNames[self] ?? "" }
  /// Looks up a language from its canonical name.
  public init?(rawValue: String) {
    guard let match = Self.rawNames.first(where: { $0.value == rawValue }) else { return nil }
    self = match.key
  }
  /// Maps a fenced code block info string to a supported `SyntaxLanguage`, if any.
  public init?(fenceName: String) {
    let name = fenceName.lowercased()
    guard let language = Self(rawValue: name) ?? Self.fenceAliases[name] else { return nil }
    self = language
  }
}
nonisolated enum CodeLanguageName {
  static func entry(for language: String?) -> (label: String, ext: String)? { CodeHighlighting.fenceName(language).flatMap { known[$0] } }
  static func label(for language: String?) -> String {
    guard let name = CodeHighlighting.fenceName(language) else { return "Code" }
    return known[name]?.label ?? language?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? name
  }
  private static let known: [String: (label: String, ext: String)] = {
    let table =
      "bash:Bash:sh c:C:c c#,cs,csharp:C#:cs c++,cpp:C++:cpp css:CSS:css console:Console:sh "
      + "diff,patch:Diff:diff dockerfile:Dockerfile:dockerfile go,golang:Go:go html:HTML:html "
      + "java:Java:java javascript,js:JavaScript:js json:JSON:json jsx:JSX:jsx kotlin:Kotlin:kt "
      + "makefile:Makefile:mk markdown,md:Markdown:md plaintext,text:Text:txt py,python:Python:py "
      + "rb,ruby:Ruby:rb rs,rust:Rust:rs scss:SCSS:scss sh,shell:Shell:sh sql:SQL:sql "
      + "swift:Swift:swift toml:TOML:toml ts,typescript:TypeScript:ts tsx:TSX:tsx xml:XML:xml yaml,yml:YAML:yaml zsh:Zsh:sh"
    return table.split(separator: " ").reduce(into: [:]) { map, item in
      let parts = item.split(separator: ":")
      for key in parts[0].split(separator: ",") { map[String(key)] = (String(parts[1]), String(parts[2])) }
    }
  }()
}
nonisolated enum CodeToken: Hashable, Sendable {
  case syntax(SyntaxToken), inserted, deleted, header
}
nonisolated struct CodeSpan: Hashable, Sendable {
  var token: CodeToken
  var range: Range<Int>
}
nonisolated enum CodeHighlighting {
  static func exceedsLineCap(_ code: String, maxLines: Int) -> Bool {
    let cap = max(1, maxLines)
    return code.utf8.lazy.filter { $0 == 10 }.prefix(cap).count == cap
  }
  static func fenceName(_ language: String?) -> String? { language?.split(whereSeparator: \.isWhitespace).first?.lowercased() }
  static func supports(_ language: String?) -> Bool {
    fenceName(language).map { $0 == "diff" || $0 == "patch" || SyntaxLanguage(fenceName: $0) != nil } ?? false
  }
  static func spans(_ code: String, language: String?) -> [CodeSpan] {
    guard let name = fenceName(language) else { return [] }
    if name == "diff" || name == "patch" {
      var (spans, offset) = ([] as [CodeSpan], 0)
      for line in code.rawLines {
        let len = line.utf16.count
        let tok: CodeToken? = ["+++", "---", "@@", "diff ", "index "].contains { line.hasPrefix($0) } ? .header : line.hasPrefix("+") ? .inserted : line.hasPrefix("-") ? .deleted : nil
        if let tok, len > 0 { spans.append(.init(token: tok, range: offset..<offset + len)) }
        offset += len + 1
      }
      return spans
    }
    guard let syn = SyntaxLanguage(fenceName: name) else { return [] }
    return SyntaxHighlighter(language: syn).spans(inText: code).map { .init(token: .syntax($0.token), range: $0.range) }
  }
  @MainActor static func attributed(_ code: String, spans: [CodeSpan], scheme: InterfaceScheme) -> AStr { attributed(code, spans: spans) { color($0, scheme: scheme) } }
  static func attributed(_ code: String, spans: [CodeSpan], color: (CodeToken) -> NativeColor) -> AStr {
    guard !spans.isEmpty else { return AStr(code) }
    let utf16 = code.utf16
    var (res, pos, off) = (AStr(), code.startIndex, 0)
    for span in spans where span.range.lowerBound >= off {
      guard let low = utf16.index(pos, offsetBy: span.range.lowerBound - off, limitedBy: utf16.endIndex),
        let high = utf16.index(low, offsetBy: span.range.count, limitedBy: utf16.endIndex),
        let start = String.Index(low, within: code), let end = String.Index(high, within: code)
      else { continue }
      res.append(AStr(code[pos..<start]))
      var piece = AStr(code[start..<end])
      piece.foregroundColor = color(span.token)
      res.append(piece)
      (pos, off) = (end, span.range.upperBound)
    }
    res.append(AStr(code[pos...]))
    return res
  }
  private static let syntaxColors: [SyntaxToken: (NativeColor, NativeColor)] = [
    .keyword: (NativeColor(red: 0.99, green: 0.47, blue: 0.66, alpha: 1), NativeColor(red: 0.61, green: 0.14, blue: 0.58, alpha: 1)),
    .string: (NativeColor(red: 0.99, green: 0.55, blue: 0.40, alpha: 1), NativeColor(red: 0.77, green: 0.10, blue: 0.09, alpha: 1)),
    .comment: (NativeColor(red: 0.50, green: 0.55, blue: 0.60, alpha: 1), NativeColor(red: 0.36, green: 0.42, blue: 0.47, alpha: 1)),
    .number: (NativeColor(red: 0.82, green: 0.75, blue: 0.47, alpha: 1), NativeColor(red: 0.11, green: 0.00, blue: 0.81, alpha: 1)),
    .type: (NativeColor(red: 0.36, green: 0.85, blue: 1.0, alpha: 1), NativeColor(red: 0.04, green: 0.31, blue: 0.47, alpha: 1)),
  ]
  @MainActor static func color(_ token: CodeToken, scheme: InterfaceScheme) -> NativeColor {
    let dark = scheme == .dark
    return switch token {
    case .syntax(let syn): syntaxColors[syn].map { dark ? $0.0 : $0.1 } ?? .primaryLabel
    case .inserted: dark ? StatusColors.diffAdded.dark : StatusColors.diffAdded.light
    case .deleted: dark ? StatusColors.diffRemoved.dark : StatusColors.diffRemoved.light
    case .header: dark ? StatusColors.info.dark : StatusColors.info.light
    }
  }
}
@MainActor final class CodeHighlightCache {
  static let shared = CodeHighlightCache(limit: 256)
  private var entries: BoundedCache<KeyTriple<String, String?, Bool>, AStr>
  init(limit: Int) { entries = .init(limit: limit) }
  func attributed(_ code: String, language: String?, scheme: InterfaceScheme) -> AStr? {
    CodeHighlighting.supports(language)
      ? entries.value(for: .init(first: code, second: language, third: scheme == .dark)) {
        CodeHighlighting.attributed(code, spans: CodeSpanCache.shared.spans(code, language: language), scheme: scheme)
      } : nil
  }
}
struct NativeCodeBlock: NativeControlConfiguration {
  let code: String
  let language: String?
  let maxLines: Int?
  @NativeValue var wraps: Bool
  let isOpen: Bool
  let codeFont: MessageCodeFont
  typealias Coordinator = Void
  typealias Control = Panel
  func makeControl(context: Context) -> Panel { Panel() }
  func refresh(_ view: Panel, context: Context) {
    let env = context.environment
    #if os(iOS)
      view.applyLayoutDirection(env.isRightToLeft)
    #endif
    view.show(self, style: MTStyle(environment: env, code: codeFont), isEnabled: env.isEnabled, direction: env.layoutDirection)
  }
  func measure(_ proposal: CtrlLimit, control view: Panel, context: Context) -> CGSize? {
    if let wid = proposal.width, wid.isFinite { return cgSize(wid, view.height(for: wid)) }
    #if os(macOS)
      guard maxLines == nil else { return nil }
      let wid = view.preferredWidth
      return cgSize(wid, view.height(for: wid))
    #else
      return nil
    #endif
  }
  final class Panel: NativeLayoutView {
    private static let (inset, headerH) = (Gap.large, MTMetrics.codeHeaderHeight)
    private let rule = NativeView(frame: .zero)
    private var (palette, maxHeight, header, code, language) = (nil as MTPalette?, nil as CGFloat?, nil as CodeHdr?, nil as String?, nil as String?)
    private var (plain, wraps, fillsViewport) = (false, true, false)
    #if os(macOS)
      let scroll = InnerScrollView()
      let textView: NSTextView
      private let (storage, engine, container) = (NSTextStorage(), NSLayoutManager(), NSTextContainer())
      private var (measuredSize, measuredWidth, naturalWidth) = (nil as CGSize?, nil as CGFloat?, nil as CGFloat?)
      private var codeStorage: NSTextStorage { storage }
      override init(frame: CGRect) {
        storage.addLayoutManager(engine)
        engine.addTextContainer(container)
        container.configureForMessageText()
        textView = NSTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        (textView.isEditable, textView.isSelectable, textView.drawsBackground, textView.isHorizontallyResizable, textView.isVerticallyResizable) = (false, true, false, false, false)
        textView.textContainerInset = cgSize(Self.inset, Self.inset)
        textView.a11y(label: sloc("Code"))
        (scroll.drawsBackground, scroll.autohidesScrollers, scroll.documentView) = (false, true, textView)
        addSubviews([scroll, rule])
        rule.configureAccessibility(isElement: false)
        backingLayer?.masksToBounds = true
        configureAccessibility(role: .group, isElement: true)
      }
    #else
      let (text, sideways) = (UITextView(usingTextLayoutManager: false), UIScrollView())
      private var (unwrappedWidth, measurement) = (nil as CGFloat?, nil as CGSize?)
      private var codeStorage: NSTextStorage { text.textStorage }
      override init(frame: CGRect) {
        super.init(frame: frame)
        let pad = Self.inset
        text.configureReadOnly(scrollable: true, inset: UIEdgeInsets(top: pad, left: pad, bottom: pad, right: pad))
        text.alwaysBounceVertical = false
        text.a11y(id: "markdown.code.text", label: sloc("Code"))
        sideways.configureHorizontalStrip()
        sideways.addSubview(text)
        addSubviews([sideways, rule])
        (accessibilityContainerType, clipsToBounds) = (.semanticGroup, true)
      }
    #endif
    private func updateStorage(_ block: NativeCodeBlock, palette: MTPalette, restyle: Bool) {
      let keepsPrefix = code.map { block.code.utf8.starts(with: $0.utf8) } ?? false
      let appendOnly = keepsPrefix && !restyle && language == block.language && plain == block.isOpen
        && (block.isOpen || !CodeHighlighting.supports(language)) && codeStorage.length > 0
      #if os(macOS)
        let ranges = keepsPrefix ? textView.selectedRanges : [NSValue(range: NSRange())]
      #else
        let (sel, off) = (keepsPrefix ? text.selectedRange : NSRange(), keepsPrefix ? text.contentOffset : .zero)
      #endif
      if appendOnly {
        let start = String.Index(utf16Offset: codeStorage.length, in: block.code)
        let attrs = unsafe codeStorage.attributes(at: codeStorage.length - 1, effectiveRange: nil)
        codeStorage.append(AttrStr(string: String(block.code.unicodeScalars[start...]), attributes: attrs))
      } else {
        let fmt = palette.highlighted(block.code, language: block.language, plain: block.isOpen)
        let (para, lineH) = (MutPara(), palette.style.ramp.codeLineHeight)
        (para.minimumLineHeight, para.maximumLineHeight) = (lineH, lineH)
        fmt.addAttribute(.paragraphStyle, value: para, range: fmt.fullRange)
        codeStorage.setAttributedString(fmt)
      }
      #if os(macOS)
        if textView.selectedRanges != ranges { textView.selectedRanges = ranges }
        (measuredSize, naturalWidth) = (nil, nil)
      #else
        if text.selectedRange != sel { text.selectedRange = sel }
        if text.contentOffset != off { text.setContentOffset(off, animated: false) }
        if !keepsPrefix { sideways.contentOffset = .zero }
        (unwrappedWidth, measurement) = (nil, nil)
      #endif
    }
    func show(_ block: NativeCodeBlock, style: MTStyle, isEnabled: Bool = true, direction: InterfaceDirection = .leftToRight) {
      let restyle = palette?.style != style
      if restyle {
        let colors = MTPalette(style)
        palette = colors
        setSurface(background: colors.codeSurface, border: colors.border, borderWidth: 1, cornerRadius: Theme.Radius.large, continuous: false)
        rule.setSurface(background: colors.border)
        #if os(macOS)
          let lineH = style.ramp.codeLineHeight
          let glyph = MessageTextBuilder.glyphHeight(colors.codeFont, lineHeight: lineH, scale: style.scale)
          textView.textContainerInset = cgSize(Self.inset, max(0, Self.inset - (lineH - glyph)))
          header?.removeFromSuperview()
          let ctrls = CodeHdr(language: block.language, code: block.code, palette: colors, showsLanguage: true)
          ctrls.setSurface(background: colors.hover)
          addSubview(ctrls)
          header = ctrls
        #else
          if let header {
            header.apply(colors)
          } else {
            let btns = CodeHdr(code: block.code, language: block.language, palette: colors, showsLanguage: true, unwrap: {})
            addSubview(btns)
            header = btns
            accessibilityElements = ([btns.languageLabel, btns.wrapButton, btns.downloadButton, btns.copyButton, text] as [Any?]).compactMap { $0 }
          }
        #endif
      }
      let changed = code?.utf8.elementsEqual(block.code.utf8) != true || language != block.language
      if changed {
        a11y(label: sloc("Code block, \(CodeLanguageName.label(for: block.language))"))
        header?.setContent(code: block.code, language: block.language)
      }
      if restyle || changed || plain != block.isOpen, let palette { updateStorage(block, palette: palette, restyle: restyle) }
      (code, language, plain) = (block.code, block.language, block.isOpen)
      let limit = block.maxLines.map { CGFloat($0) * style.ramp.codeLineHeight + Gap.extraLarge }
      if changed || maxHeight != limit { fillsViewport = block.maxLines.map { CodeHighlighting.exceedsLineCap(block.code, maxLines: $0) } ?? false }
      header?.wrapChanged = { [binding = block.$wraps] in binding.wrappedValue = $0 }
      #if os(macOS)
        if let header {
          header.rightToLeft = direction == .rightToLeft
          for btn in [header.wrapButton, header.downloadButton, header.copyButton] { btn.isEnabled = isEnabled }
        }
        if wraps != block.wraps || maxHeight != limit {
          (measuredSize, wraps, maxHeight) = (nil, block.wraps, limit)
          (scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (limit != nil, !wraps)
          if wraps { scroll.contentView.scroll(to: cgPoint(0, scroll.contentView.bounds.minY)) }
        }
        let needsMeasure = measuredSize == nil
      #else
        if restyle || wraps != block.wraps {
          (wraps, measurement) = (block.wraps, nil)
          if wraps { sideways.contentOffset = .zero }
        }
        if changed || maxHeight != limit { (maxHeight, measurement) = (limit, nil) }
        let needsMeasure = measurement == nil
      #endif
      if header?.wrapsLines != wraps { header?.wrapsLines = wraps }
      if needsMeasure { invalidateMeasurement() }
    }
    override func arrange(in rect: CGRect) {
      header?.place(x: 0, y: 0, width: rect.width, height: Self.headerH)
      rule.place(x: 0, y: Self.headerH, width: rect.width, height: 1)
      let body = cgRect(0, Self.headerH + 1, rect.width, max(0, rect.height - Self.headerH - 1))
      #if os(macOS)
        scroll.place(in: body)
        let wid = scroll.contentSize.width
        guard wid > 0 else { return }
        let content = documentSize(wrappingAt: wraps ? wid : nil)
        let size = cgSize(wraps ? wid : max(wid, content.width), max(scroll.contentSize.height, content.height))
        if textView.frame.size != size { textView.setFrameSize(size) }
      #else
        sideways.place(in: body)
        let size = cgSize(documentWidth(for: rect.width), body.height)
        if sideways.contentSize != size { sideways.contentSize = size }
        sideways.isScrollEnabled = size.width > rect.width
        if text.frame.size != size { text.frame = CGRect(origin: .zero, size: size) }
      #endif
    }
    #if os(macOS)
      private func documentSize(wrappingAt wid: CGFloat?) -> CGSize {
        let lineW = wid.map { max(1, $0 - 2 * Self.inset) } ?? .greatestFiniteMagnitude
        if measuredWidth == lineW, let measuredSize { return measuredSize }
        container.containerSize = cgSize(lineW, .greatestFiniteMagnitude)
        engine.ensureLayout(for: container)
        let used = engine.usedRect(for: container)
        let textH = max(palette?.style.ramp.codeLineHeight ?? 0, used.maxY, engine.extraLineFragmentUsedRect.maxY)
        var textW = used.maxX
        if wid == nil {
          textW = 0
          unsafe engine.enumerateLineFragments(forGlyphRange: nsRange(0, engine.numberOfGlyphs)) { _, occupied, _, _, _ in textW = max(textW, occupied.maxX) }
        }
        let size = cgSize(ceil(textW) + 2 * Self.inset, ceil(textH) + 2 * Self.inset)
        (measuredWidth, measuredSize) = (lineW, size)
        return size
      }
      var preferredWidth: CGFloat {
        let headerW = header?.preferredWidth ?? 0
        guard wraps else { return headerW }
        let wid = naturalWidth ?? documentSize(wrappingAt: nil).width
        naturalWidth = wid
        return max(headerW, wid)
      }
      func height(for wid: CGFloat) -> CGFloat {
        if fillsViewport, let maxHeight { return Self.headerH + 1 + maxHeight }
        let (size, visW) = (documentSize(wrappingAt: wraps ? wid : nil), scroll.contentSize.width)
        if wraps, scroll.frame.width > 0, abs(visW - wid) > 0.5 { _ = documentSize(wrappingAt: visW) }
        return Self.headerH + 1 + min(maxHeight ?? .greatestFiniteMagnitude, size.height + scroll.legacyHorizontalBarHeight(overflows: !wraps && size.width > wid))
      }
    #else
      private func documentWidth(for wid: CGFloat) -> CGFloat {
        guard !wraps else { return wid }
        let nat = unwrappedWidth ?? ceil(text.textStorage.size().width) + Self.inset * 2 + 1
        unwrappedWidth = nat
        return max(wid, nat)
      }
      func height(for wid: CGFloat) -> CGFloat {
        if let measurement, measurement.width == wid { return measurement.height }
        let cap = maxHeight ?? .greatestFiniteMagnitude
        let body = fillsViewport ? cap : min(cap, ceil(text.sizeThatFits(cgSize(max(1, documentWidth(for: wid)), .greatestFiniteMagnitude)).height))
        let hgt = Self.headerH + 1 + body
        measurement = cgSize(wid, hgt)
        return hgt
      }
    #endif
  }
}
