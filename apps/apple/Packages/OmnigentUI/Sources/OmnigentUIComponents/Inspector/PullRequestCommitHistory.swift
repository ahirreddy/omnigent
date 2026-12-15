import Foundation

struct PullRequestCommitHistory {
  static let openInTabTitle = "Open Commit in New Tab"
  let rows: [PullRequestCommitRow]
  let open: (@MainActor (String) -> Void)?
  let openInTab: (@MainActor (String) -> Void)?

  func activate(_ sha: String, newTab: Bool) {
    guard let open else { return }
    (newTab ? openInTab ?? open : open)(sha)
  }
}

extension PullRequestCommitRow {
  var historyTitle: String { title.isEmpty ? sha : title }

  func historyLabel(now: Date) -> String {
    [historyTitle, shortSha, author, date.map { Theme.relativeDate($0, now: now) }]
      .compactMap { $0 }.joined(separator: ", ")
  }
}
