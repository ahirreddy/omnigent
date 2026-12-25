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

nonisolated enum SourceTint: UInt8, Hashable, Sendable {
  case none
  case heading
  case bold
  case italic
  case code
  case link
  case fence
}

nonisolated enum SourceTinting {
  struct Span: Hashable, Sendable {
    var range: Range<Int>
    var tint: SourceTint
    var link: URL?
  }
  static func spans(in text: String) -> [Span] {
    guard !text.isEmpty else { return [] }
    return spans(in: MarkdownStream<Span>.topLevelBlocks(text), source: text[...], base: 0)
  }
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
      (start, startIndex) = (end, endIndex)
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

nonisolated struct SourceLinks {
  private var urls: [URL] = []
  private var owners: [Int32] = []
  private let count: Int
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

@MainActor
final class SourceTintCache {
  static let shared = SourceTintCache(limit: 512)
  private var entries: BoundedCache<String, [SourceTinting.Span]>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
  func spans(for text: String) -> [SourceTinting.Span] {
    entries.value(for: text) { SourceTinting.spans(in: text) }
  }
}

nonisolated enum CLICursor {
  static let glyph = "\u{2588}"
  static func attributed(_ palette: CLIPalette) -> AttributedString {
    var cursor = AttributedString(glyph)
    cursor.foregroundColor = palette.body.color.applyingOpacity(0.75)
    return cursor
  }
}

struct CLISourceText {
  let text: String
  var isStreaming = false
  var referenceSpans: [SourceTinting.Span] = []
  var tintsMarkdown = true
  var color: KeyPath<CLIPalette, SRGB> = \.body
  var command: Range<Int>?
  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    view.show(self, in: context)
    return view
  }
}

extension NativeViewContext {
  func cliFont(weight: NativeFont.Weight = .regular) -> NativeFont {
    .monospaced(size: CLIFontSize(self).points, weight: weight)
  }
}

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

@MainActor
final class CLICodeHighlightCache {
  static let shared = CLICodeHighlightCache(limit: 128)

  private struct Key: Hashable {
    var code: String
    var language: String?
    var palette: CLIPalette
  }
  private var entries: BoundedCache<Key, AttributedString>
  init(limit: Int) { entries = BoundedCache(limit: limit) }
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

extension MarkdownBlock {
  nonisolated static let narrowestLine = 16
  nonisolated var lineBound: Int {
    switch self {
    case .paragraph(let text), .heading(_, let text): Self.lineBound(String(text.characters)) + 1
    case .code(_, let code): Self.lineBound(code)
    case .html(let text), .math(let text): Self.lineBound(text)
    case .videos: Self.lineBound(mediaLabel(namingSource: true))
    case .image(let source, let alt): Self.lineBound(source + alt) + 1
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

struct CLIUserText {
  let text: String
  var references: ChatPullRequestReferences?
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
