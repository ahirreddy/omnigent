public import SwiftUI

/// A choice from the pull request host's Markdown completion search.
public struct PullRequestMarkdownChoice: Hashable, Sendable {
  /// The entire token to insert, including its prefix.
  public let insert: String
  /// The provider display name or title.
  public let title: String

  /// Creates a host-backed choice.
  public init(insert: String, title: String) {
    self.insert = insert
    self.title = title
  }
}

/// A completion source bound to one authenticated pull request.
public struct PullRequestMarkdownSearch: Sendable {
  /// Stable identity for server, account and PR.
  public let scope: String
  /// Search for references after # and people after @.
  public let search: @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]

  /// Creates a search for text entered in this pull request.
  public init(
    scope: String,
    search: @escaping @MainActor @Sendable (Bool, String) async -> [PullRequestMarkdownChoice]
  ) {
    self.scope = scope
    self.search = search
  }
}

extension EnvironmentValues {
  @Entry var pullRequestMarkdownSearch: PullRequestMarkdownSearch?
}

extension View {
  /// Shows source-backed suggestions for the token at the insertion point.
  public func pullRequestCompletions(text: Binding<String>, selection: Binding<TextSelection?>)
    -> some View
  {
    modifier(PullRequestMarkdownCompletions(text: text, selection: selection))
  }
}

struct PullRequestCompletionToken: Hashable {
  let references: Bool
  let query: String
  let range: Range<String.Index>

  static func read(_ text: String, caret: String.Index) -> Self? {
    guard let caret = caret.samePosition(in: text) else { return nil }
    func tokenCharacter(_ character: Character) -> Bool {
      character.isASCII && (character.isLetter || character.isNumber || "_./-".contains(character))
    }
    guard caret == text.endIndex || !tokenCharacter(text[caret]) else { return nil }
    var start = caret
    while start > text.startIndex, tokenCharacter(text[text.index(before: start)]) {
      start = text.index(before: start)
    }
    guard start > text.startIndex else { return nil }
    let sign = text.index(before: start)
    guard text[sign] == "#" || text[sign] == "@" else { return nil }
    if sign > text.startIndex {
      let preceding = text[text.index(before: sign)]
      guard preceding.isWhitespace || "([{\"'>*_~".contains(preceding) else { return nil }
    }
    let lineStart =
      text[..<sign].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
    let line = text[lineStart..<sign]
    guard !line.hasPrefix("    "), !line.drop(while: { $0 == " " }).hasPrefix("```"),
      !line.drop(while: { $0 == " " }).hasPrefix("~~~"),
      line.filter({ $0 == "`" }).count.isMultiple(of: 2)
    else { return nil }
    if let link = line.range(of: "](", options: .backwards), !line[link.upperBound...].contains(")")
    {
      return nil
    }
    let query = String(text[start..<caret])
    let references = text[sign] == "#"
    guard
      references
        ? !query.contains("/")
        : (query.isEmpty
          || query.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*(?:\/[A-Za-z0-9_.-]*)?/) != nil)
    else { return nil }
    return Self(references: references, query: query, range: sign..<caret)
  }

  func inserting(_ pick: String, in text: String) -> (text: String, caret: String.Index) {
    let suffix = text[range.upperBound...]
    let space = suffix.first?.isWhitespace == true ? "" : " "
    let prefix = text[..<range.lowerBound]
    let updated = prefix + pick + space + suffix
    return (
      String(updated), updated.index(updated.startIndex, offsetBy: prefix.count + pick.count + 1)
    )
  }
}

private struct PullRequestMarkdownCompletions: ViewModifier {
  @Binding var text: String
  @Binding var selection: TextSelection?
  @Environment(\.pullRequestMarkdownSearch) private var source
  @State private var results: [PullRequestMarkdownChoice] = []
  @State private var finished: Request?

  private struct Request: Hashable {
    let scope: String
    let token: PullRequestCompletionToken
  }
  private var request: Request? {
    guard let source, case .selection(let range) = selection?.indices, range.isEmpty,
      let token = PullRequestCompletionToken.read(text, caret: range.lowerBound)
    else { return nil }
    return Request(scope: source.scope, token: token)
  }

  func body(content: Content) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      content
      if let request, finished == request {
        ForEach(results.prefix(8), id: \.insert) { row in
          Button("\(row.insert)  \(row.title)") { insert(row, for: request) }
            .buttonStyle(.borderless).controlSize(.small)
        }
      }
    }.task(id: request) {
      guard let request, let source else { return }
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled else { return }
      let rows = await source.search(request.token.references, request.token.query)
      guard !Task.isCancelled else { return }
      finished = request
      results = rows
    }
  }

  private func insert(_ row: PullRequestMarkdownChoice, for requested: Request) {
    guard request == requested else { return }
    let edit = requested.token.inserting(row.insert, in: text)
    text = edit.text
    selection = TextSelection(insertionPoint: edit.caret)
    finished = nil
  }
}
