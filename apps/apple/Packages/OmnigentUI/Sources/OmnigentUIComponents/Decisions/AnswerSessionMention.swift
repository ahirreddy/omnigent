import Foundation
public import OmnigentPlatform

/// A session the account can tag in a question's typed answer.
nonisolated public struct AnswerSession: Identifiable, Hashable, Sendable {
  /// The server session id.
  public let id: String
  /// The title safe to display in a session marker.
  public let title: String
  /// Whether the session was spawned by the answering agent.
  public let isSubagent: Bool

  /// Creates a session choice from the server's id and title.
  public init(id: String, title: String, isSubagent: Bool = false) {
    self.id = id
    let words = title.split { $0.isWhitespace || "\"[]".contains($0) }
    self.title = words.isEmpty ? "Untitled session" : words.joined(separator: " ")
    self.isSubagent = isSubagent
  }

  var marker: String {
    "[Session: \"\(title)\" id=\(id) subagent=\(isSubagent ? "yes" : "no")]"
  }

  var hasValidID: Bool {
    !id.isEmpty
      && id.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || [45, 58, 95].contains($0)
      }
  }
}

/// Loaded sidebar rows and title search for the current conversation's server.
public struct AnswerSessionDirectory: Sendable {
  let loaded: @MainActor @Sendable () -> [AnswerSession]
  let search: @MainActor @Sendable (String) async -> [AnswerSession]

  /// Supplies the local session list and the server's title search.
  public init(
    loaded: @escaping @MainActor @Sendable () -> [AnswerSession],
    search: @escaping @MainActor @Sendable (String) async -> [AnswerSession]
  ) {
    self.loaded = loaded
    self.search = search
  }
}

extension NativeViewContext {
  /// The current conversation's session picker for question answers.
  public var answerSessionDirectory: AnswerSessionDirectory? {
    get { self[AnswerSessionDirectoryOption.self] }
    set { self[AnswerSessionDirectoryOption.self] = newValue }
  }

  private enum AnswerSessionDirectoryOption: NativeContextKey {
    static let defaultValue: AnswerSessionDirectory? = nil
  }
}

nonisolated struct AnswerSessionTag: Hashable {
  let session: AnswerSession
  /// Visible label including a disambiguating suffix when two tagged sessions share a title.
  let label: String

  init(session: AnswerSession, existing: [Self]) {
    self.session = session
    if let same = existing.first(where: { $0.session.id == session.id }) {
      label = same.label
      return
    }
    let taken = Set(existing.map(\.label))
    let title = session.title
    guard taken.contains(title) else {
      label = title
      return
    }
    let suffixes = [String(session.id.prefix(6)), String(session.id.prefix(12)), session.id]
    if let available = suffixes.map({ "\(title) (\($0))" }).first(where: { !taken.contains($0) }) {
      label = available
      return
    }
    var suffix = 2
    while taken.contains("\(title) (\(suffix))") { suffix += 1 }
    label = "\(title) (\(suffix))"
  }

  private static let hint =
    "[Tagged sessions: read with sys_session_get_history; if asked to message one, use "
    + "sys_session_send if it is your own subagent and that tool is available, otherwise sys_session_message]"

  enum Part: Equatable {
    case text(String)
    case session(id: String, title: String, subagent: Bool)
  }

  /// Only an actual tagged answer carries the tool hint at the very end.
  static func splitSubmitted(_ text: String) -> [Part] {
    let end = text.trimmingSuffix(while: \.isWhitespace)
    guard let hint = end.range(of: "[Tagged sessions:", options: .backwards),
      end.last == "]", !end[hint.upperBound...].dropLast().contains("]")
    else { return [.text(text)] }
    let body = String(end[..<hint.lowerBound]).trimmingSuffix(while: \.isWhitespace)
    let marker = #/\[Session: "([^"\]]*)" id=([A-Za-z0-9_:-]+) subagent=(yes|no)\]/#
    var parts: [Part] = []
    var start = body.startIndex
    for match in body.matches(of: marker) {
      if start < match.range.lowerBound {
        parts.append(.text(String(body[start..<match.range.lowerBound])))
      }
      let (_, title, id, subagent) = match.output
      parts.append(.session(id: String(id), title: String(title), subagent: subagent == "yes"))
      start = match.range.upperBound
    }
    guard !parts.isEmpty else { return [.text(text)] }
    if start < body.endIndex { parts.append(.text(String(body[start...]))) }
    return parts
  }

  static func expand(_ text: String, tags: [Self]) -> String {
    let tags = tags.filter(\.session.hasValidID)
    let ranges = ComposerTokens.mentions(in: text, paths: tags.map(\.label))
    guard !ranges.isEmpty else { return text }
    let markers = Dictionary(
      tags.map { ("@" + $0.label, $0.session.marker) }, uniquingKeysWith: { first, _ in first })
    var result = text
    for offsets in ranges.reversed() {
      let lower = result.index(result.startIndex, offsetBy: offsets.lowerBound)
      let upper = result.index(lower, offsetBy: offsets.count)
      if let marker = markers[String(result[lower..<upper])] {
        result.replaceSubrange(lower..<upper, with: marker)
      }
    }
    result = result.trimmingCharacters(in: .whitespacesAndNewlines)
    if result.hasSuffix(hint) { return result }
    return result + "\n\n" + hint
  }
}
