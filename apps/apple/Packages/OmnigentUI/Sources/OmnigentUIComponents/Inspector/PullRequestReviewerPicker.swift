import Foundation
import OmnigentPlatform

/// The reviewer picker, as the web's: people and teams to request a review from, with the
/// pending requests checked, the PR's author left out, and a typed login or `org/team` offered
/// when the provider didn't list it.
struct PullRequestReviewerPicker: RequestPicker {
  let choices: PullRequestChoices
  /// Chip ids with a pending request.
  let requested: Set<String>
  /// The PR's author, whom the provider refuses as a reviewer.
  let author: String?
  /// The provider lists more candidates than were read.
  let truncated: Bool
  var search: (@MainActor (String) async -> Void)?
  let toggle: (String, Bool) -> Void

  var title: String { "Request a review" }
  var label: String { "Reviewers" }
  var prompt: String { "Filter or type a login…" }
  var selected: Set<String> { requested }
  var size: CGSize { CGSize(width: 300, height: 340) }

  func matches(_ query: String) -> RequestMatches {
    let result = result(query)
    var footer: String?
    if truncated, case .loaded = choices {
      footer = "Showing the first \(result.listedCount). Type a login to request anyone else."
    }
    return RequestMatches(rows: result.rows, footer: footer)
  }

  private struct ReviewerResult {
    var listedCount = 0
    var typed: PullRequestChip?
    var people: [PullRequestChip] = []
    var teams: [PullRequestChip] = []
    var notice: String?
    var failed = false

    var rows: [RequestChoiceRow] {
      var result: [RequestChoiceRow] = []
      if let typed { result.append(.choice(typed, typed: true)) }
      if let notice { result.append(.notice(notice, failed: failed)) }
      if !people.isEmpty {
        result.append(.heading("People"))
        result.append(contentsOf: people.map { .choice($0) })
      }
      if !teams.isEmpty {
        result.append(.heading("Teams"))
        result.append(contentsOf: teams.map { .choice($0) })
      }
      return result
    }

  }

  private func result(_ filter: String) -> ReviewerResult {
    var result = ReviewerResult()
    result.typed = Self.typedReviewer(filter)
    switch choices {
    case .idle, .loading:
      result.notice = "Loading reviewers…"
    case .failed(let message):
      result.notice = message
      result.failed = true
    case .loaded(let items):
      let author = author?.lowercased()
      let query = filter.trimmingCharacters(in: .whitespaces)
      for item in items {
        let team = item.id.hasPrefix("team:")
        guard team || item.title.lowercased() != author else { continue }
        result.listedCount += 1
        if result.typed?.id == item.id { result.typed = nil }
        guard
          query.isEmpty || item.title.localizedCaseInsensitiveContains(query)
            || item.detail?.localizedCaseInsensitiveContains(query) == true
        else { continue }
        if team { result.teams.append(item) } else { result.people.append(item) }
      }
      if result.people.isEmpty, result.teams.isEmpty, result.typed == nil {
        result.notice = result.listedCount == 0 ? "No one to request." : "No reviewers match."
      }
    }
    return result
  }

  /// A typed `login`, `@login` or `org/team` as a reviewer chip, as the web's `typedReviewer`;
  /// `nil` when it can't be one.
  static func typedReviewer(_ query: String) -> PullRequestChip? {
    var text = query.trimmingCharacters(in: .whitespaces)
    if text.hasPrefix("@") { text.removeFirst() }
    let team = text.split(separator: "/", omittingEmptySubsequences: false)
    if team.count == 2, isName(team[0], extra: "-"), isName(team[1], extra: "_.-") {
      let slug = String(team[1])
      return PullRequestChip(
        id: "team:\(slug.lowercased())", title: "Request review from Team \(slug)")
    }
    guard let first = text.unicodeScalars.first, isAlphanumeric(first),
      isName(Substring(text), extra: "_-")
    else { return nil }
    return PullRequestChip(id: "user:\(text.lowercased())", title: "Request review from \(text)")
  }

  private static func isName(_ text: Substring, extra: String) -> Bool {
    !text.isEmpty
      && text.unicodeScalars.allSatisfy { isAlphanumeric($0) || extra.unicodeScalars.contains($0) }
  }

  private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))
  }
}
