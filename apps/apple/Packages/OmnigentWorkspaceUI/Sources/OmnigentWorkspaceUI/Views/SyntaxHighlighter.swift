import Foundation
public import OmnigentCoreFFI

/// Token class assigned by `SyntaxHighlighter`.
nonisolated public enum SyntaxToken: Hashable, Sendable {
  /// A language keyword.
  case keyword
  /// A string or character literal.
  case string
  /// A comment.
  case comment
  /// A numeric literal.
  case number
  /// A capitalized type identifier or markup heading.
  case type
}
/// Lightweight lexical highlighter for source code and Markdown.
nonisolated public struct SyntaxHighlighter: Sendable {
  /// Colored UTF-16 span within a line or document.
  public struct Span: Hashable, Sendable {
    /// Assigned token class.
    public var token: SyntaxToken
    /// UTF-16 code-unit range.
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
  /// Highlights a single `line`.
  public func spans(in line: String) -> [Span] { markup ? markupSpans(in: line, offset: 0) : scan(Array(line.utf16)) }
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
  /// Maps a fenced code block info string to a supported `SyntaxLanguage`, if any.
  public init?(fenceName: String) {
    let name = fenceName.lowercased()
    guard let language = Self(rawValue: name) ?? Self.fenceAliases[name] else { return nil }
    self = language
  }
  private static let fenceAliases: [String: Self] = [
    "sh": .bash, "shell": .bash, "zsh": .bash, "console": .bash, "shellsession": .bash, "h": .c, "c++": .cpp, "cc": .cpp, "hpp": .cpp, "cxx": .cpp,
    "cs": .cSharp, "c#": .cSharp, "scss": .css, "less": .css, "docker": .dockerfile, "golang": .go, "htm": .html, "vue": .html, "svelte": .html,
    "js": .javaScript, "jsx": .javaScript, "mjs": .javaScript, "cjs": .javaScript, "jsonc": .json, "json5": .json, "jsonl": .json, "kt": .kotlin,
    "kts": .kotlin, "make": .makefile, "just": .makefile, "justfile": .makefile, "md": .markdown, "mdx": .markdown, "objc": .objectiveC,
    "objective-c": .objectiveC, "py": .python, "python3": .python, "rb": .ruby, "rs": .rust, "ts": .typeScript, "tsx": .typeScript, "mts": .typeScript,
    "svg": .xml, "plist": .xml, "yml": .yaml, "psql": .sql, "postgresql": .sql, "mysql": .sql, "sqlite": .sql]
}
