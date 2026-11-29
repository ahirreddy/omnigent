import Foundation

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
