import Foundation

/// What a draft's tints follow: the session's commands and skills, whether the draft runs as a
/// shell command, and the paths tagged as mentions.
nonisolated public struct ComposerTokenSource: Hashable, Sendable {
  /// The `/` menu's commands and skills.
  public var commands: [SlashCommand]
  /// The draft runs as a shell command, so its `!` is tinted.
  public var isShell: Bool
  /// Workspace paths tagged with `@`.
  public var mentions: [String]

  /// Creates a source.
  /// - Parameters:
  ///   - commands: Commands and skills.
  ///   - isShell: A shell command.
  ///   - mentions: Tagged paths.
  public init(commands: [SlashCommand] = [], isShell: Bool = false, mentions: [String] = []) {
    self.commands = commands
    self.isShell = isShell
    self.mentions = mentions
  }
}

/// What the composer tints in a draft, as the web's `composerHighlight`: a leading command or
/// skill the session knows (an unknown `/word` stays plain, as it won't run), the `!` of a
/// shell command, and `@` paths tagged as mentions. Display only; the draft is never changed.
nonisolated struct ComposerTokens: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case command
    case shell
    case mention
  }

  /// One tinted run, in characters from the start of the draft.
  struct Token: Hashable, Sendable {
    var kind: Kind
    var range: Range<Int>
  }

  /// The tinted runs, in text order.
  let tokens: [Token]

  /// The tokens of `draft`.
  init(draft: String, source: ComposerTokenSource) {
    var tokens: [Token] = []
    if source.isShell, let bang = draft.firstIndex(of: "!") {
      let start = draft.distance(from: draft.startIndex, to: bang)
      tokens.append(Token(kind: .shell, range: start..<start + 1))
    } else if let command = Self.command(in: draft, commands: source.commands) {
      tokens.append(Token(kind: .command, range: command))
    }
    let taken = tokens.map(\.range)
    let mentions = Self.mentions(in: draft, paths: source.mentions).filter { range in
      !taken.contains { $0.overlaps(range) }
    }
    tokens += mentions.map { Token(kind: .mention, range: $0) }
    self.tokens = tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }
  }

  /// The leading known command or skill (the web's `matchSlashCommandInvocation`): the longest
  /// one the trimmed draft starts with, followed by its end or whitespace. Commands run in any
  /// case, as the main chat's built-ins do; a skill matches as written.
  static func command(in draft: String, commands: [SlashCommand]) -> Range<Int>? {
    guard !commands.isEmpty else { return nil }
    let content = draft.drop(while: \.isWhitespace)
    guard let initial = content.unicodeScalars.first else { return nil }
    // Ordinary prose cannot invoke a catalog made up entirely of slash commands and dollar skills.
    if initial != "/", initial != "$", commands.allSatisfy({ $0.prefix == "/" || $0.prefix == "$" })
    {
      return nil
    }
    let firstWord = content.prefix { !$0.isWhitespace }
    let word = String(firstWord)
    let lowercasedWord = word.lowercased()
    let known = commands.contains { command in
      command.isSkill ? command.id == word : command.id.lowercased() == lowercasedWord
    }
    guard known else { return nil }
    let leading = draft.distance(from: draft.startIndex, to: content.startIndex)
    return leading..<leading + word.count
  }

  /// Where tagged `@` paths sit (the web's `findMentionTokens`): a token starts a word and ends
  /// at whitespace, punctuation or the end; a longer token wins over one it contains.
  static func mentions(in draft: String, paths: [String]) -> [Range<Int>] {
    let bytes = draft.utf8
    guard !paths.isEmpty, let first = bytes.firstIndex(of: UInt8(ascii: "@")),
      let last = bytes.lastIndex(of: UInt8(ascii: "@"))
    else { return [] }
    let tokens = Set(paths.map { "@\($0)" }).map(Array.init).sorted { $0.count > $1.count }
    let firstIndex = String.Index(first, within: draft) ?? draft.startIndex
    let lastIndex = String.Index(last, within: draft) ?? draft.endIndex
    // Keep the adjacent characters for word boundaries and match paths by whole graphemes.
    let lower = firstIndex == draft.startIndex ? firstIndex : draft.index(before: firstIndex)
    let upper =
      draft.index(
        lastIndex, offsetBy: (tokens.first?.count ?? 0) + 1, limitedBy: draft.endIndex
      ) ?? draft.endIndex
    let characters = Array(draft[lower..<upper])
    let starts = characters.indices.filter { index in
      characters[index].unicodeScalars.first == "@"
        && (index == 0 || characters[index - 1].isWhitespace)
    }
    guard !starts.isEmpty else { return [] }
    let offset = draft.distance(from: draft.startIndex, to: lower)
    var occupied = Array(repeating: false, count: characters.count)
    var ranges: [Range<Int>] = []
    for needle in tokens {
      for start in starts where needle.count <= characters.count - start && !occupied[start] {
        let end = start + needle.count
        guard characters[start..<end].elementsEqual(needle),
          end == characters.count || endsToken(characters[end]),
          !occupied[start..<end].contains(true)
        else { continue }
        for index in start..<end { occupied[index] = true }
        ranges.append((start + offset)..<(end + offset))
      }
    }
    return ranges.sorted { $0.lowerBound < $1.lowerBound }
  }

  private static func endsToken(_ character: Character) -> Bool {
    character.isWhitespace || ".,;:!?)]}'\"".contains(character)
  }
}
