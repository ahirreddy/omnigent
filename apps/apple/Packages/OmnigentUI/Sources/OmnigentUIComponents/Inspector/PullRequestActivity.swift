import Foundation

/// The comment header or event line in a pull request's chronological feed.
struct PullRequestActivity: Equatable {
  enum Mark: Equatable {
    case avatar(String, Double?)
    case symbol(String)
  }
  enum Font: Equatable { case author, text, code }
  struct Part: Equatable {
    let text: String
    var font: Font = .text
  }
  let mark: Mark
  let parts: [Part]
  let date: Date?
  let message: String?
  let link: String?
  let url: URL?
  let fullSHA: String?
  let previousSHA: String?

  init(comment: PullRequestCommentRow, hue: Double?) {
    mark = .avatar(comment.author.first.map { String($0).uppercased() } ?? "?", hue)
    parts = [Part(text: comment.author, font: .author)]
    date = comment.date
    message = nil
    url = comment.url
    link = nil
    fullSHA = nil
    previousSHA = nil
  }

  init(event: PullRequestTimelineRow) {
    fullSHA = event.sha
    date = event.date
    message = event.message
    url = event.url
    let current = event.sha.map { String($0.prefix(7)) }
    link = event.url == nil ? nil : current ?? "View event"
    var parts = [Part(text: event.author, font: .author)]
    switch event.kind {
    case .commit:
      mark = .symbol("smallcircle.filled.circle")
      parts.append(Part(text: "committed"))
      previousSHA = nil
    case .forcePush(let previous):
      mark = .symbol("arrow.triangle.branch")
      parts.append(Part(text: "force-pushed"))
      if let previous {
        parts.append(Part(text: "from"))
        parts.append(Part(text: String(previous.prefix(7)), font: .code))
      }
      parts.append(Part(text: current == nil ? "the branch" : "to"))
      previousSHA = previous
    }
    if event.url == nil, let current { parts.append(Part(text: current, font: .code)) }
    self.parts = parts
  }

  var isComment: Bool { if case .avatar = mark { true } else { false } }
}
