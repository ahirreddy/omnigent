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

  private struct Delimiters: Sendable {
    var lineComments: [[UInt16]]
    var blockComments: [(open: [UInt16], close: [UInt16])]
    var quotes: Set<UInt16>
    var multilineQuotes: Set<UInt16>
    var tripleQuotes: [[UInt16]]
  }

  private static let newline = UInt16(UInt8(ascii: "\n"))
  private let keywords: Set<String>
  private let delimiters: Delimiters
  private let markup: Bool

  /// Creates a highlighter for `language`.
  public init(language: SyntaxLanguage) {
    let rules = Self.rules(for: language)
    keywords = rules.keywords
    delimiters = Delimiters(
      lineComments: rules.comments.map { Array($0.utf16) },
      blockComments: rules.blocks.map { (Array($0.utf16), Array($1.utf16)) },
      quotes: Set(rules.quotes.flatMap(\.utf16)),
      multilineQuotes: Set(rules.multiline.flatMap(\.utf16)),
      tripleQuotes: rules.triple.map { Array($0.utf16) })
    markup = language == .markdown
  }

  /// Highlights a single `line`.
  public func spans(in line: String) -> [Span] {
    markup ? markupSpans(in: line, offset: 0) : scan(Array(line.utf16))
  }

  /// Highlights multi-line `text`.
  public func spans(inText text: String) -> [Span] {
    guard markup else { return scan(Array(text.utf16)) }
    var spans: [Span] = []
    var offset = 0
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
      spans += markupSpans(in: String(line), offset: offset)
      offset += line.utf16.count + 1
    }
    return spans
  }

  private func scan(_ characters: [UInt16]) -> [Span] {
    var spans: [Span] = []
    var index = 0
    while index < characters.count {
      if let (token, end) = delimited(characters, at: index) {
        spans.append(Span(token: token, range: index..<end))
        index = end
        continue
      }
      let unit = characters[index]
      if Self.isIdentifierStart(unit) {
        var end = index + 1
        while end < characters.count, Self.isIdentifierPart(characters[end]) { end += 1 }
        let word = String(decoding: characters[index..<end], as: UTF16.self)
        if keywords.contains(word) {
          spans.append(Span(token: .keyword, range: index..<end))
        } else if let first = word.unicodeScalars.first,
          CharacterSet.uppercaseLetters.contains(first)
        {
          spans.append(Span(token: .type, range: index..<end))
        }
        index = end
        continue
      }
      if Self.isDigit(unit), index == 0 || !Self.isIdentifierPart(characters[index - 1]) {
        var end = index + 1
        while end < characters.count,
          Self.isIdentifierPart(characters[end]) || characters[end] == 0x2E
        {
          end += 1
        }
        spans.append(Span(token: .number, range: index..<end))
        index = end
        continue
      }
      index += 1
    }
    return spans
  }

  private func delimited(_ characters: [UInt16], at index: Int) -> (SyntaxToken, Int)? {
    if delimiters.lineComments.contains(where: { Self.matches($0, in: characters, at: index) }) {
      return (.comment, characters[index...].firstIndex(of: Self.newline) ?? characters.count)
    }
    for block in delimiters.blockComments where Self.matches(block.open, in: characters, at: index)
    {
      return (.comment, Self.end(of: block.close, in: characters, from: index + block.open.count))
    }
    for triple in delimiters.tripleQuotes where Self.matches(triple, in: characters, at: index) {
      return (.string, Self.end(of: triple, in: characters, from: index + triple.count))
    }
    if delimiters.quotes.contains(characters[index]) {
      return (.string, stringEnd(characters, from: index, quote: characters[index]))
    }
    return nil
  }

  private func stringEnd(_ characters: [UInt16], from start: Int, quote: UInt16) -> Int {
    var index = start + 1
    let spansLines = delimiters.multilineQuotes.contains(quote)
    while index < characters.count {
      if characters[index] == 0x5C {
        index += 2
        continue
      }
      if characters[index] == quote { return index + 1 }
      if characters[index] == Self.newline, !spansLines { return index }
      index += 1
    }
    return min(index, characters.count)
  }

  private func markupSpans(in line: String, offset: Int) -> [Span] {
    let range = offset..<(offset + line.utf16.count)
    if line.hasPrefix("#") { return [Span(token: .type, range: range)] }
    if line.hasPrefix("```") || line.hasPrefix("    ") {
      return [Span(token: .string, range: range)]
    }
    if line.hasPrefix(">") { return [Span(token: .comment, range: range)] }
    return []
  }

  private static func matches(_ marker: [UInt16], in characters: [UInt16], at index: Int) -> Bool {
    !marker.isEmpty && index + marker.count <= characters.count
      && characters[index..<(index + marker.count)].elementsEqual(marker)
  }

  private static func end(of close: [UInt16], in characters: [UInt16], from start: Int) -> Int {
    var index = start
    while index + close.count <= characters.count {
      if matches(close, in: characters, at: index) { return index + close.count }
      index += 1
    }
    return characters.count
  }

  private static func isIdentifierStart(_ unit: UInt16) -> Bool {
    (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F
      || unit == 0x40 || unit == 0x24
  }

  private static func isIdentifierPart(_ unit: UInt16) -> Bool {
    isIdentifierStart(unit) || isDigit(unit)
  }

  private static func isDigit(_ unit: UInt16) -> Bool { unit >= 0x30 && unit <= 0x39 }

  private struct Rules {
    let keywords: Set<String>
    let comments: [String]
    let quotes: Set<Character>
    let blocks: [(String, String)]
    let multiline: [String]
    let triple: [String]

    init(
      _ words: String = "", comments: [String] = [], quotes: Set<Character> = ["\"", "'"],
      blocks: [(String, String)] = [("/*", "*/")], multiline: [String] = [], triple: [String] = []
    ) {
      keywords = Set(words.split(separator: " ").map(String.init))
      self.comments = comments
      self.quotes = quotes
      self.blocks = blocks
      self.multiline = multiline
      self.triple = triple
    }
  }

  private static let cWords =
    "break case const continue default do else enum for if return static struct switch typedef "
    + "void while true false null class public private protected new this import package try catch "
    + "throw finally interface extends implements final abstract int char long double float bool "
    + "unsigned include define"

  // swiftlint:disable:next cyclomatic_complexity
  private static func rules(for language: SyntaxLanguage) -> Rules {
    switch language {
    case .swift:
      Rules(
        "actor any as async await break case catch class continue default defer do else enum "
          + "extension false fileprivate for func guard if import in init inout internal is let "
          + "nil nonisolated open private protocol public repeat return self Self some static "
          + "struct super switch throw throws true try typealias var where while",
        comments: ["//"], quotes: ["\""], triple: ["\"\"\""])
    case .rust:
      Rules(
        "as async await break const continue crate dyn else enum extern false fn for if impl in "
          + "let loop match mod move mut pub ref return self Self static struct super trait true "
          + "type unsafe use where while", comments: ["//"], quotes: ["\""])
    case .python:
      Rules(
        "and as assert async await break class continue def del elif else except False finally for "
          + "from global if import in is lambda None nonlocal not or pass raise return True try "
          + "while with yield self",
        comments: ["#"], blocks: [], triple: ["\"\"\"", "'''"])
    case .javaScript, .typeScript:
      Rules(
        "async await break case catch class const continue default delete do else export extends "
          + "false finally for from function if import in instanceof interface let new null return "
          + "super switch this throw true try type typeof undefined var void while yield",
        comments: ["//"], quotes: ["\"", "'", "`"], multiline: ["`"])
    case .go:
      Rules(
        "break case chan const continue default defer else false for func go if import interface "
          + "map nil package range return select struct switch true type var",
        comments: ["//"], quotes: ["\"", "'", "`"], multiline: ["`"])
    case .ruby:
      Rules(
        "begin class def do else elsif end false if module nil require return self true unless "
          + "until when while yield", comments: ["#"], blocks: [])
    case .bash, .dockerfile, .makefile, .toml, .yaml:
      Rules(
        "if then else elif fi for in do done case esac function return export local true false "
          + "FROM RUN COPY ENV WORKDIR CMD ENTRYPOINT ARG null",
        comments: ["#"], blocks: [], triple: language == .toml ? ["\"\"\""] : [])
    case .sql:
      Rules(
        "SELECT FROM WHERE AND OR INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE JOIN LEFT ON "
          + "GROUP BY ORDER AS NULL select from where and or insert into update delete join",
        comments: ["--"])
    case .json: Rules("true false null", quotes: ["\""], blocks: [])
    case .html, .xml, .markdown: Rules(quotes: ["\""], blocks: [("<!--", "-->")])
    case .css: Rules("important")
    case .php: Rules(cWords + " function echo use", comments: ["//", "#"])
    case .c, .cpp, .cSharp, .java, .kotlin, .objectiveC, .scala:
      Rules(
        cWords + " fun val var object namespace using auto", comments: ["//"],
        triple: [.kotlin, .scala, .java].contains(language) ? ["\"\"\""] : [])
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
    "sh": .bash, "shell": .bash, "zsh": .bash, "console": .bash, "shellsession": .bash, "h": .c,
    "c++": .cpp, "cc": .cpp, "hpp": .cpp, "cxx": .cpp, "cs": .cSharp, "c#": .cSharp, "scss": .css,
    "less": .css, "docker": .dockerfile, "golang": .go, "htm": .html, "vue": .html,
    "svelte": .html, "js": .javaScript, "jsx": .javaScript, "mjs": .javaScript, "cjs": .javaScript,
    "jsonc": .json, "json5": .json, "jsonl": .json, "kt": .kotlin, "kts": .kotlin,
    "make": .makefile, "just": .makefile, "justfile": .makefile, "md": .markdown, "mdx": .markdown,
    "objc": .objectiveC, "objective-c": .objectiveC, "py": .python, "python3": .python,
    "rb": .ruby, "rs": .rust, "ts": .typeScript, "tsx": .typeScript, "mts": .typeScript,
    "svg": .xml, "plist": .xml, "yml": .yaml, "psql": .sql, "postgresql": .sql, "mysql": .sql,
    "sqlite": .sql,
  ]
}
