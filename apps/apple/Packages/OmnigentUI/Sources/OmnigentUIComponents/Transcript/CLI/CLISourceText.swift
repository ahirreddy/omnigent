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

/// The role a span of markdown source plays, for Plain rendering's light tinting.
nonisolated enum SourceTint: UInt8, Hashable, Sendable {
  case none
  case heading
  case bold
  case italic
  case code
  case link
  case fence
}

/// Finds the spans of markdown source to tint, with the same `swift-markdown` parser the rich
/// renderer uses, through its source ranges. The text itself is never changed: Plain shows the
/// agent's output byte for byte.
nonisolated enum SourceTinting {
  struct Span: Hashable, Sendable {
    /// UTF-8 offsets into the source.
    var range: Range<Int>
    var tint: SourceTint
    /// Where a link's source goes, when it may be opened.
    var link: URL?
  }

  static func spans(in text: String) -> [Span] {
    guard !text.isEmpty else { return [] }
    return spans(in: MarkdownStream<Span>.topLevelBlocks(text), source: text[...], base: 0)
  }

  /// The spans of top-level blocks parsed from `source`, which starts at UTF-8 offset `base` of
  /// the whole text (``MarkdownStream``).
  static func spans(in blocks: [any Markup], source: Substring, base: Int) -> [Span] {
    let lineStarts = lineStartOffsets(source)
    let end = base + source.utf8.count
    var spans: [Span] = []
    func offset(_ location: SourceLocation) -> Int? {
      guard location.line >= 1, location.line <= lineStarts.count else { return nil }
      return base + lineStarts[location.line - 1] + location.column - 1
    }
    func visit(_ markup: any Markup) {
      if let tint = tint(for: markup), let range = markup.range,
        let lower = offset(range.lowerBound), let upper = offset(range.upperBound),
        lower < upper
      {
        let link = MarkdownParser.safeURL((markup as? Markdown.Link)?.destination)
        spans.append(Span(range: lower..<min(upper, end), tint: tint, link: link))
      }
      for child in markup.children { visit(child) }
    }
    blocks.forEach(visit)
    return spans
  }

  private static func tint(for markup: any Markup) -> SourceTint? {
    switch markup {
    case is Heading: .heading
    case is Strong: .bold
    case is Emphasis: .italic
    case is InlineCode: .code
    case is Markdown.Link: .link
    case is CodeBlock: .fence
    default: nil
    }
  }

  static func lineStartOffsets(_ text: Substring) -> [Int] {
    var starts = [0]
    var offset = 0
    for byte in text.utf8 {
      offset += 1
      if byte == UInt8(ascii: "\n") { starts.append(offset) }
    }
    return starts
  }

  /// The source with each span's color; later (inner) spans win over the ones around them.
  /// Links, and web addresses written out anywhere in the text, open when clicked.
  static func attributed(
    _ text: String, spans: [Span], palette: CLIPalette, cursor: Bool
  ) -> AttributedString {
    let utf8 = text.utf8
    var tints = [SourceTint](repeating: .none, count: utf8.count)
    var links = SourceLinks(text)
    for span in spans {
      for index in span.range where index < tints.count { tints[index] = span.tint }
      if let link = span.link { links.claim(span.range, for: link) }
    }
    var result = AttributedString()
    var start = 0
    var startIndex = utf8.startIndex
    while start < tints.count {
      var end = start + 1
      while end < tints.count, tints[end] == tints[start], links.isSame(end, start) { end += 1 }
      // Span edges come from the parser, so they fall on character boundaries.
      let endIndex = utf8.index(startIndex, offsetBy: end - start)
      var piece = AttributedString(String(text[startIndex..<endIndex]))
      if let color = color(tints[start], palette: palette) { piece.foregroundColor = color }
      if let link = links.url(at: start) {
        piece.link = link
        if tints[start] == .none { piece.foregroundColor = palette.link.color }
        piece.underlineStyle = .single
      } else if tints[start] == .link {
        piece.underlineStyle = .single
      }
      result.append(piece)
      start = end
      startIndex = endIndex
    }
    if cursor { result.append(CLICursor.attributed(palette)) }
    return result
  }

  private static func color(_ tint: SourceTint, palette: CLIPalette) -> NativeColor? {
    switch tint {
    case .none: nil
    case .heading: palette.heading.color
    case .bold: palette.bold.color
    case .italic: palette.italic.color
    case .code: palette.code.color
    case .link: palette.link.color
    case .fence: palette.code.color
    }
  }
}

/// Which link each byte of a source belongs to. Text with no link keeps no table.
nonisolated struct SourceLinks {
  private var urls: [URL] = []
  /// An index into `urls` per UTF-8 byte, or -1; empty until the first claim.
  private var owners: [Int32] = []
  private let count: Int

  /// The web addresses written out in `text`; a markdown link claimed later wins over them.
  init(_ text: String) {
    let utf8 = text.utf8
    count = utf8.count
    var offset = 0
    var index = utf8.startIndex
    for address in MarkdownAutolink.addresses(in: text) {
      offset += utf8.distance(from: index, to: address.range.lowerBound)
      let length = utf8.distance(from: address.range.lowerBound, to: address.range.upperBound)
      claim(offset..<offset + length, for: address.url)
      offset += length
      index = address.range.upperBound
    }
  }

  mutating func claim(_ range: Range<Int>, for url: URL) {
    if owners.isEmpty { owners = [Int32](repeating: -1, count: count) }
    urls.append(url)
    for index in range where index < count { owners[index] = Int32(urls.count - 1) }
  }

  func url(at index: Int) -> URL? {
    guard !owners.isEmpty, owners[index] >= 0 else { return nil }
    return urls[Int(owners[index])]
  }

  func isSame(_ index: Int, _ other: Int) -> Bool {
    owners.isEmpty || owners[index] == owners[other]
  }
}

/// A bounded cache of tint spans, so scrolling re-parses nothing.
@MainActor
final class SourceTintCache {
  static let shared = SourceTintCache(limit: 512)

  private var entries: BoundedCache<String, [SourceTinting.Span]>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  func spans(for text: String) -> [SourceTinting.Span] {
    entries.value(for: text) { SourceTinting.spans(in: text) }
  }
}

/// One view's tinted source: unchanged inputs return the same string, and a growing stream
/// parses only its open block (``MarkdownStream``).
@MainActor
final class SourceTintMemo {
  private struct Key: Equatable {
    var text: String
    var palette: CLIPalette
    var cursor: Bool
    var referenceSpans: [SourceTinting.Span]
    var tintsMarkdown: Bool
  }

  private var key: Key?
  private var attributed = AttributedString()
  private var links: [LinkSpan] = []
  private var linksAreFound = false
  private var stream = MarkdownStream(convert: SourceTinting.spans)

  /// The current string's links, found once per string.
  var linkSpans: [LinkSpan] {
    if linksAreFound { return links }
    links = LinkGeometry.spans(in: attributed)
    linksAreFound = true
    return links
  }

  func attributed(
    _ text: String, palette: CLIPalette, isStreaming: Bool, tintsMarkdown: Bool,
    referenceSpans: [SourceTinting.Span] = []
  ) -> AttributedString {
    let key = Key(
      text: text, palette: palette, cursor: isStreaming, referenceSpans: referenceSpans,
      tintsMarkdown: tintsMarkdown)
    if key == self.key { return attributed }
    let spans: [SourceTinting.Span] =
      !tintsMarkdown
      ? [] : isStreaming ? stream.elements(for: text) : SourceTintCache.shared.spans(for: text)
    attributed = SourceTinting.attributed(
      text, spans: spans + referenceSpans, palette: palette, cursor: isStreaming)
    linksAreFound = false
    self.key = key
    return attributed
  }
}

/// The streaming block cursor.
nonisolated enum CLICursor {
  static let glyph = "\u{2588}"

  static func attributed(_ palette: CLIPalette) -> AttributedString {
    var cursor = AttributedString(glyph)
    cursor.foregroundColor = palette.body.color.applyingOpacity(0.75)
    return cursor
  }
}

/// Plain output: the text exactly as emitted, monospaced, whitespace kept, lightly tinted.
struct CLISourceText {
  let text: String
  var isStreaming = false
  var referenceSpans: [SourceTinting.Span] = []
  /// Tint markdown syntax; off for raw tool output.
  var tintsMarkdown = true
  var color: KeyPath<CLIPalette, SRGB> = \.body
  /// A sent prompt's leading command, in characters, drawn in the composer's tint.
  var command: Range<Int>?

  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

extension NativeViewContext {
  func cliFont(weight: NativeFont.Weight = .regular) -> NativeFont {
    .monospacedSystemFont(ofSize: CLIFontSize(self).points, weight: weight)
  }
}

// MARK: - CLIStyledMarkdown

/// Styled output: the shared markdown parse (``MarkdownParser``) drawn the way the Codex CLI
/// draws it: heading markers kept and colored, accent bold and italic, green inline code, blue
/// underlined links followed by their URL, `>` down a quote's lines and ruled tables.
struct CLIStyledMarkdown {
  let text: String
  var isStreaming = false

  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeCLIText, in context: NativeViewContext) {
    if isStreaming {
      let blocks = view.markdown.blocks(for: text, isStreaming: true)
      view.show(.blocks(Self.withCursor(blocks)), in: context)
    } else {
      view.show(.styled(text), in: context)
    }
  }

  static func withCursor(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
    var result = blocks
    let cursor = AttributedString(CLICursor.glyph)
    switch result.last {
    case .paragraph(let text): result[result.count - 1] = .paragraph(text + cursor)
    case .heading(let level, let text):
      result[result.count - 1] = .heading(level: level, text: text + cursor)
    case .code(let language, let code):
      result[result.count - 1] = .code(language: language, code: code + CLICursor.glyph)
    default: result.append(.paragraph(cursor))
    }
    return result
  }
}

/// Inline markdown restyled with CLI colors.
nonisolated enum CLIInline {
  static func styled(_ text: AttributedString, palette: CLIPalette) -> AttributedString {
    var result = AttributedString()
    let runs = Array(text.runs)
    for (index, run) in runs.enumerated() {
      var piece = AttributedString(text[run.range])
      piece.backgroundColor = nil
      let intent = run.inlinePresentationIntent ?? []
      if intent.contains(.code) {
        piece.foregroundColor = palette.code.color
      } else if intent.contains(.stronglyEmphasized) {
        piece.foregroundColor = palette.bold.color
      } else if intent.contains(.emphasized) {
        piece.foregroundColor = palette.italic.color
      }
      if let link = run.link {
        piece.foregroundColor = palette.link.color
        piece.underlineStyle = .single
        result.append(piece)
        let next = index + 1 < runs.count ? runs[index + 1].link : nil
        let label = String(text[run.range].characters)
        // The URL follows the link text, as a terminal shows it, unless the text is the URL.
        if next != link, label != link.absoluteString {
          var url = AttributedString(link.absoluteString)
          url.link = link
          url.foregroundColor = palette.link.color
          url.underlineStyle = .single
          result.append(AttributedString(" ("))
          result.append(url)
          result.append(AttributedString(")"))
        }
        continue
      }
      result.append(piece)
    }
    return result
  }
}

/// Fenced code colored with the CLI palette, as a terminal theme colors it: keywords in the
/// emphasis color, strings green, comments dim, numbers in the heading color and types cyan;
/// diffs add green and remove red. Cached by code, language and palette.
@MainActor
final class CLICodeHighlightCache {
  static let shared = CLICodeHighlightCache(limit: 128)

  private struct Key: Hashable {
    var code: String
    var language: String?
    var palette: CLIPalette
  }

  private var entries: BoundedCache<Key, AttributedString>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  func attributed(_ code: String, language: String?, palette: CLIPalette) -> AttributedString {
    entries.value(for: Key(code: code, language: language, palette: palette)) {
      var colored = CodeHighlighting.attributed(
        code, spans: CodeSpanCache.shared.spans(code, language: language)
      ) { Self.color($0, palette).color }
      for run in colored.runs where run.foregroundColor == nil {
        colored[run.range].foregroundColor = palette.body.color
      }
      return colored
    }
  }

  nonisolated static func color(_ token: CodeToken, _ palette: CLIPalette) -> SRGB {
    switch token {
    case .syntax(.keyword): palette.italic
    case .syntax(.string): palette.code
    case .syntax(.comment): palette.dim
    case .syntax(.number): palette.heading
    case .syntax(.type): palette.marker
    case .inserted: palette.added
    case .deleted: palette.failure
    case .header: palette.strong
    }
  }
}

// MARK: - CLIMarkdownLists

/// A nested list starts four columns from its parent's marker.
enum CLIListView {
  nonisolated static let nestedColumns = 4
}

nonisolated enum CLIListMarker {
  static func glyph(ordered: Bool, task: MarkdownTask) -> String {
    switch task {
    case .checked: "\u{2611}"
    case .unchecked: "\u{2610}"
    case .none: ordered ? "" : "\u{2022}"
    }
  }

  /// What VoiceOver reads for the marker; empty for a plain bullet, which says nothing.
  static func label(_ number: Int?, task: MarkdownTask) -> String {
    let state: String? =
      switch task {
      case .checked: "Done"
      case .unchecked: "Not done"
      case .none: nil
      }
    return [number.map(String.init), state].compactMap(\.self).joined(separator: ", ")
  }
}

/// Stacks a list's items one line pitch apart, or a blank line apart once any item takes more
/// than one line, as the Codex CLI spaces a list.
nonisolated struct CLIListLayout {
  let lineHeight: CGFloat
  let compact: CGFloat
  let loose: CGFloat

  /// The gap between items of these heights.
  func gap(heights: [CGFloat]) -> CGFloat {
    heights.contains { $0 > lineHeight * 1.5 } ? loose : compact
  }

}

extension MarkdownBlock {
  /// The fewest characters a line is taken to hold when bounding a block's lines.
  nonisolated static let narrowestLine = 16

  /// An upper bound on the lines the block draws in a column at least ``narrowestLine`` wide.
  nonisolated var lineBound: Int {
    switch self {
    case .paragraph(let text), .heading(_, let text):
      Self.lineBound(String(text.characters)) + 1
    case .code(_, let code): Self.lineBound(code)
    case .html(let text), .math(let text): Self.lineBound(text)
    case .videos: Self.lineBound(mediaLabel(namingSource: true))
    case .image(let source, let alt):
      Self.lineBound(source + alt) + 1
    case .quote(let blocks): blocks.reduce(blocks.count) { $0 + $1.lineBound }
    case .list(_, _, let items):
      items.reduce(0) { total, item in
        total + item.blocks.reduce(item.blocks.count + 1) { $0 + $1.lineBound }
      }
    case .table(let table): 2 * (table.rows.count + 2)
    case .rule: 1
    }
  }

  private nonisolated static func lineBound(_ text: String) -> Int {
    text.split(separator: "\n", omittingEmptySubsequences: false)
      .reduce(0) { $0 + $1.count / narrowestLine + 1 }
  }
}

// MARK: - CLIUserText

nonisolated extension UserPrompt {
  /// A run of a prompt: plain text, or a Markdown block quote without its `>` markers.
  struct Run: Hashable, Sendable {
    let text: String
    let isQuote: Bool
    /// A reply's quoted question, `↪ Re: <question>`, over its answer.
    var isQuestion = false
    /// What a design-tool message was about, `↳ <subject>`, under its words.
    var isNote = false
  }

  /// The text `row`'s prompt draws from: a reply to an agent's questions as its reply's text
  /// (``QuestionReplyMarkdown``), any other prompt as its text.
  static func source(_ row: Row) -> String {
    QuestionReplyMarkdown.text(row.questionReplies) ?? row.text
  }

  /// `text` split into plain and block-quote runs, as a reply that quotes the transcript sends
  /// it. Lines inside fenced code are never quotes. A reply's text gives each question's quoted
  /// line and then its answer as typed; a design-tool message its words, then its subject.
  static func runs(_ text: String) -> [Run] {
    let replies = QuestionReplyMarkdown.replies(in: text)
    if !replies.isEmpty {
      return replies.flatMap { reply in
        let answer = Run(text: reply.answer, isQuote: false)
        guard let question = reply.question else { return [answer] }
        let quoted = QuestionReplyMarkdown.quotePrefix + question
        return [Run(text: quoted, isQuote: false, isQuestion: true), answer]
      }
    }
    if let design = DesignRequest.parse(text) {
      let note = [design.subject] + (design.noScreenshot ? [DesignRequest.noScreenshotNote] : [])
      let subject = Run(
        text: "\u{21B3} " + note.joined(separator: "\n"), isQuote: false, isNote: true)
      return (design.request.isEmpty ? [] : quoteRuns(design.request)) + [subject]
    }
    return quoteRuns(text)
  }

  /// `text` split into plain and block-quote runs.
  private static func quoteRuns(_ text: String) -> [Run] {
    guard text.contains(">") else { return [Run(text: text, isQuote: false)] }
    var runs: [Run] = []
    var lines: [Substring] = []
    var isQuoting = false
    var isInFence = false
    func close() {
      let joined = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
      if !joined.isEmpty { runs.append(Run(text: joined, isQuote: isQuoting)) }
      lines = []
    }
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      let indented = line.drop { $0 == " " }
      if indented.hasPrefix("```") || indented.hasPrefix("~~~") { isInFence.toggle() }
      let isQuote = !isInFence && indented.hasPrefix(">")
      if isQuote != isQuoting {
        close()
        isQuoting = isQuote
      }
      lines.append(isQuote ? unquoted(indented) : line)
    }
    close()
    return runs
  }

  private static func unquoted(_ line: Substring) -> Substring {
    let rest = line.dropFirst()
    return rest.first == " " ? rest.dropFirst() : rest
  }
}

/// A user prompt in CLI style: the text as typed, with quoted transcript text (a reply's quote
/// blocks) set off by a bar in the quote color, and an answered question's quoted line dim.
struct CLIUserText {
  let text: String
  var references: ChatPullRequestReferences?
  /// Tints a leading command the session knows (``PromptCommand``); not for a message from
  /// another session, with attachments, or a reply to questions.
  var tintsCommand = false

  func makeView(in context: NativeViewContext) -> NativeView {
    let runs = UserPrompt.runs(text)
    if runs.count == 1, let only = runs.first, !only.isQuote, !only.isNote, !only.isQuestion {
      return CLISourceText(
        text: only.text, referenceSpans: references?.resolve(only.text)?.spans ?? [],
        tintsMarkdown: false, color: \.userText,
        command: tintsCommand
          ? PromptCommand.range(in: only.text, commands: context.promptCommands) : nil
      ).makeView(in: context)
    }
    let stack = NativeStack(spacing: Theme.Spacing.small)
    for run in runs {
      let tint: KeyPath<CLIPalette, SRGB> =
        run.isQuestion || run.isNote ? \.dim : (run.isQuote ? \.quote : \.userText)
      let block = CLISourceText(
        text: run.text, referenceSpans: references?.resolve(run.text)?.spans ?? [],
        tintsMarkdown: false, color: tint
      ).makeView(in: context)
      if run.isQuestion {
        stack.append(block.named("question-reply-quote"))
      } else if run.isNote {
        stack.append(block.named("design-request-subject"))
      } else if run.isQuote {
        let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .fill)
        row.append(
          ThemeBackdrop(
            .card(tint: .system(context.cliPalette.quote.color.applyingOpacity(0.6))),
            in: context), fixed: 2)
        row.append(block, share: 1)
        row.describeContent("Quote: \(run.text)")
        stack.append(row)
      } else {
        stack.append(block)
      }
    }
    return stack
  }
}
