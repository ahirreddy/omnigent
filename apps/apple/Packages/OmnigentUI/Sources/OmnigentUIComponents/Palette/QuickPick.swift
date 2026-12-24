import Foundation
import OmnigentCoreFFI

/// A QuickPick field keeps its own boundaries, so a fuzzy token cannot span two aliases.
nonisolated struct QuickPickField {
  enum Role { case title, detail, alias }
  enum Strategy { case contiguous, fuzzy, words }

  enum Quality: Int, Comparable {
    case exact, prefix, wordStart, interior, subsequence

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  struct Hit {
    let kind: Quality
    let penalty: Double
    let offsets: [Int]
  }

  let characters: [Character]
  let weight: Int
  let role: Role
  let strategy: Strategy

  init(_ text: String, weight: Int, role: Role = .alias, strategy: Strategy) {
    self.characters = Self.fold(text)
    self.weight = weight
    self.role = role
    self.strategy = strategy
  }

  static func fold(_ value: String) -> [Character] {
    Array(
      value.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        .lowercased().replacingOccurrences(of: "ς", with: "σ"))
  }

  private func startsWord(at index: Int) -> Bool {
    index == 0 || !(characters[index - 1].isLetter || characters[index - 1].isNumber)
  }

  func match(_ token: [Character], contiguousOnly: Bool = false) -> Hit? {
    guard !token.isEmpty, token.count <= characters.count else { return nil }
    if let hit = substring(token) { return hit }
    guard !contiguousOnly else { return nil }
    switch strategy {
    case .contiguous: return nil
    case .fuzzy: return fuzzy(token)
    case .words: return wordPieces(token)
    }
  }

  private func substring(_ token: [Character]) -> Hit? {
    var interior: Hit?
    for start in 0...(characters.count - token.count) where characters[start] == token[0] {
      let range = start..<(start + token.count)
      guard characters[range].elementsEqual(token) else { continue }
      let kind: Quality
      if start == 0 {
        kind = token.count == characters.count ? .exact : .prefix
      } else {
        kind = startsWord(at: start) ? .wordStart : .interior
      }
      let hit = Hit(
        kind: kind, penalty: Double(start + characters.count - token.count), offsets: Array(range))
      if kind != .interior { return hit }
      if interior == nil { interior = hit }
    }
    return interior
  }

  /// Prefer the final path component. Sample at most sixteen starts in each search.
  private func fuzzy(_ token: [Character]) -> Hit? {
    let filename = characters.lastIndex(where: { $0 == "/" || $0 == "\\" }).map { $0 + 1 } ?? 0
    if filename < characters.count, let hit = fuzzy(token, in: filename..<characters.count) {
      let length = Double(characters.count - filename)
      return Hit(
        kind: .subsequence, penalty: hit.penalty * (2 - Double(token.count) / length) / 2,
        offsets: hit.offsets)
    }
    guard filename > 0, let hit = fuzzy(token, in: characters.indices) else { return nil }
    return Hit(kind: .subsequence, penalty: hit.penalty * 10, offsets: hit.offsets)
  }

  private func fuzzy(_ token: [Character], in range: Range<Int>) -> Hit? {
    let starts = range.filter { characters[$0] == token[0] }
    let count = min(starts.count, 16)
    var best: Hit?
    for rank in 0..<count {
      let start = starts[rank * (starts.count - 1) / max(count - 1, 1)]
      guard let hit = scan(token, from: start, to: range.upperBound) else { continue }
      if hit.penalty < (best?.penalty ?? .infinity) { best = hit }
    }
    return best
  }

  private func scan(_ token: [Character], from start: Int, to end: Int) -> Hit? {
    var previous = start
    var sequential = false
    var penalty = startsWord(at: start) ? 1 : 3
    var offsets = [start]
    for character in token.dropFirst() {
      guard let next = characters[(previous + 1)..<end].firstIndex(of: character) else {
        return nil
      }
      if next == previous + 1 {
        if !sequential { penalty += 1 }
        sequential = true
      } else {
        penalty += next - previous + (startsWord(at: next) ? 0 : 2)
        sequential = false
      }
      previous = next
      offsets.append(next)
    }
    return Hit(kind: .subsequence, penalty: Double(penalty), offsets: offsets)
  }

  /// A command abbreviation starts each piece at a word boundary, then may skip letters inside it.
  private func wordPieces(_ token: [Character]) -> Hit? {
    let words = characters.indices.split { !characters[$0].isLetter && !characters[$0].isNumber }
    var matches: [Int: Hit] = [0: Hit(kind: .subsequence, penalty: 0, offsets: [])]
    for word in words {
      guard let start = word.first, let end = word.last else { continue }
      var next = matches.mapValues {
        Hit(kind: .subsequence, penalty: $0.penalty + 1, offsets: $0.offsets)
      }
      if let complete = matches[token.count] { next[token.count] = complete }
      for (progress, match) in matches.sorted(by: { $0.key < $1.key })
      where progress < token.count && token[progress] == characters[start] {
        var offsets = match.offsets
        var position = start
        var consumed = progress
        var penalty = match.penalty + 1
        while consumed < token.count {
          offsets.append(position)
          consumed += 1
          if penalty < (next[consumed]?.penalty ?? .infinity) {
            next[consumed] = Hit(kind: .subsequence, penalty: penalty, offsets: offsets)
          }
          guard consumed < token.count, position < end,
            let following = characters[(position + 1)...end].firstIndex(of: token[consumed])
          else { break }
          penalty += Double(following - position - 1)
          position = following
        }
      }
      matches = next
    }
    return matches[token.count]
  }
}

// MARK: - QuickPickIndex

/// The folded search fields of recently used rows, scoped to the open palette.
nonisolated final class QuickPickIndex {
  private struct Key: Hashable {
    let source: QuickPickMatch.Source
    let entry: PaletteEntry
  }

  private var records = BoundedCache<Key, [QuickPickField]>(limit: 4_096)

  func fields(
    for entry: PaletteEntry, source: QuickPickMatch.Source,
    build: (PaletteEntry) -> [QuickPickField]
  ) -> [QuickPickField] {
    records.value(for: Key(source: source, entry: entry)) { build(entry) }
  }
}

// MARK: - QuickPickMatch

/// The same field order as QuickPick: a session ranks by its title and aliases, a command by
/// whether its label, other visible text, or an abbreviation matched.
nonisolated struct QuickPickMatch {
  typealias Field = QuickPickField

  enum Source: String { case session, command, server }

  enum Tier: Int, Comparable {
    case exactLabel, labelWord, labelSubstring, otherField, abbreviation

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  private struct Result {
    let rank: Rank
    let index: Int
    let entry: PaletteEntry
  }

  struct Rank: Comparable {
    var tier = Tier.exactLabel
    var phrase = false
    var worst = Field.Quality.exact
    var total = 0
    var penalty: Double = 0
    var weight = 0
    var titleOffsets = Set<Int>()
    var detailOffsets = Set<Int>()

    static func < (lhs: Self, rhs: Self) -> Bool {
      if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
      if lhs.phrase != rhs.phrase { return lhs.phrase }
      if lhs.phrase, lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
      return (lhs.worst, lhs.total, lhs.penalty, -lhs.weight) < (
        rhs.worst, rhs.total, rhs.penalty, -rhs.weight
      )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
      !(lhs < rhs || rhs < lhs)
    }

    mutating func add(_ hit: Field.Hit, field: Field) {
      worst = max(worst, hit.kind)
      total += hit.kind.rawValue
      weight += field.weight
      penalty += hit.penalty
      switch field.role {
      case .title: titleOffsets.formUnion(hit.offsets)
      case .detail: detailOffsets.formUnion(hit.offsets)
      case .alias: break
      }
    }
  }

  let tokens: [[Character]]
  let phrase: [Character]
  let source: Source
  let index: QuickPickIndex?

  init(_ query: String, source: Source, index: QuickPickIndex? = nil) {
    self.index = index
    self.source = source
    let value = source == .session ? query : Self.withoutEllipsis(query)
    tokens = value.split(whereSeparator: \.isWhitespace).map { word in
      let digits = word.dropFirst()
      let numbered =
        word.first == "#" && !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
      return Field.fold(String(numbered ? digits : word))
    }
    phrase = tokens.count > 1 ? Array(tokens.joined(separator: [" "])) : []
  }

  private static func withoutEllipsis(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix = trimmed.hasSuffix("…") ? 1 : trimmed.hasSuffix("...") ? 3 : 0
    let value = trimmed.dropLast(suffix).trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? trimmed : value
  }

  func results(_ entries: [PaletteEntry]) -> [PaletteEntry] {
    guard !tokens.isEmpty else { return entries }
    let matches = entries.enumerated().compactMap { index, entry -> Result? in
      guard let rank = match(entry) else { return nil }
      return Result(rank: rank, index: index, entry: entry)
    }
    return matches.sorted { lhs, rhs in
      lhs.rank == rhs.rank ? lhs.index < rhs.index : lhs.rank < rhs.rank
    }.map { $0.entry }
  }

  func match(_ entry: PaletteEntry) -> Rank? {
    guard !tokens.isEmpty else { return nil }
    let fields = index?.fields(for: entry, source: source, build: prepare) ?? prepare(entry)
    if source == .session { return candidate(fields) }
    if let label = fields.first, var rank = candidate([label], contiguous: true) {
      if rank.worst == .exact && (tokens.count == 1 || rank.phrase) {
        rank.tier = .exactLabel
      } else {
        rank.tier = rank.worst <= .wordStart ? .labelWord : .labelSubstring
      }
      return rank
    }
    if var rank = candidate(fields, contiguous: true) {
      rank.tier = .otherField
      return rank
    }
    guard var rank = candidate(fields) else { return nil }
    rank.tier = .abbreviation
    return rank
  }

  private func prepare(_ entry: PaletteEntry) -> [Field] {
    if source == .session, case .session(let id) = entry.target {
      let label = Field(entry.title, weight: 30, role: .title, strategy: .fuzzy)
      var fields = [label, Field(id, weight: 10, strategy: .contiguous)]
      if let identity = entry.pullRequest?.identity {
        fields.append(Field(identity, weight: 10, strategy: .contiguous))
      }
      fields += entry.keywords.filter { $0 != id && !$0.isEmpty }.map {
        Field($0, weight: 10, strategy: .fuzzy)
      }
      return fields
    }
    let strategy: Field.Strategy = source == .command ? .words : .fuzzy
    let label = Field(
      Self.withoutEllipsis(entry.title), weight: 30, role: .title, strategy: strategy)
    var fields = [label]
    if !entry.detail.isEmpty {
      fields.append(Field(entry.detail, weight: 20, role: .detail, strategy: strategy))
    }
    fields += entry.keywords.map { Field($0, weight: 10, strategy: strategy) }
    return fields
  }

  private func candidate(_ fields: [Field], contiguous: Bool = false) -> Rank? {
    if !phrase.isEmpty {
      let phrases = fields.compactMap { field -> Rank? in
        guard let hit = field.match(phrase, contiguousOnly: true) else { return nil }
        var rank = Rank(phrase: true)
        rank.add(hit, field: field)
        rank.titleOffsets = rank.titleOffsets.filter { !field.characters[$0].isWhitespace }
        rank.detailOffsets = rank.detailOffsets.filter { !field.characters[$0].isWhitespace }
        return rank
      }
      if let best = phrases.min() { return best }
    }
    var rank = Rank()
    for token in tokens {
      let hits = fields.compactMap { field in
        field.match(token, contiguousOnly: contiguous).map { (hit: $0, field: field) }
      }
      guard
        let best = hits.min(by: {
          ($0.hit.kind, $0.hit.penalty, -$0.field.weight) < (
            $1.hit.kind, $1.hit.penalty, -$1.field.weight
          )
        })
      else { return nil }
      rank.add(best.hit, field: best.field)
    }
    return rank
  }

  func highlighted(_ entry: PaletteEntry) -> (title: AttributedString, detail: AttributedString) {
    let rank = match(entry)
    return (
      emphasize(entry.title, at: rank?.titleOffsets ?? []),
      emphasize(entry.detail, at: rank?.detailOffsets ?? [])
    )
  }

  private func emphasize(_ value: String, at offsets: Set<Int>) -> AttributedString {
    var text = AttributedString(value)
    guard !offsets.isEmpty else { return text }
    let indices = Array(value.indices)
    for offset in offsets where indices.indices.contains(offset) {
      let index = indices[offset]
      if let range = Range(index..<value.index(after: index), in: text) {
        text[range].inlinePresentationIntent = .stronglyEmphasized
      }
    }
    return text
  }
}
