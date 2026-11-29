import Foundation

/// The linked pull request used for exact number and URL lookups in QuickPick.
nonisolated public struct PalettePullRequest: Hashable, Sendable {
  let number: UInt64
  let url: String
  let identity: String?

  /// Creates the reference from the server's list record.
  public init(number: UInt64, url: String, repository: String? = nil) {
    identity = repository.flatMap { $0.isEmpty ? nil : $0 }.map { "\($0)#\(number)" }
    self.number = number
    self.url = url
  }
}

nonisolated enum PalettePullRequestLookup: Equatable {
  case number(UInt64)
  case link(String)

  init?(_ query: String) {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.hasPrefix("#"), let number = UInt64(value.dropFirst()) {
      self = .number(number)
      return
    }
    guard let link = Self.key(value),
      link.range(
        of: #"/(pull|merge_requests|pullrequest|pull-requests)/[0-9]+(/|$)"#,
        options: .regularExpression) != nil
    else { return nil }
    self = .link(link)
  }

  func matches(_ entry: PaletteEntry) -> Bool {
    guard let request = entry.pullRequest else { return false }
    switch self {
    case .number(let number): return request.number == number
    case .link(let link):
      guard let stored = Self.key(request.url) else { return false }
      return link == stored || link.hasPrefix(stored + "/")
    }
  }

  private static func key(_ text: String) -> String? {
    guard var parts = URLComponents(string: text.lowercased()),
      ["https", "http"].contains(parts.scheme), parts.host != nil
    else { return nil }
    parts.query = nil
    parts.fragment = nil
    return parts.string?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  }
}
