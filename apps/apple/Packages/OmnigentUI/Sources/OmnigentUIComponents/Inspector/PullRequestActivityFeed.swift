import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Both platforms resolve comment tools only when the list needs a visible row.
struct PullRequestActivityFeed {
  enum Row: Identifiable {
    case notes
    case entry(PullRequestFeedEntry)

    var id: String {
      switch self {
      case .notes: "notes"
      case .entry(let item): item.id
      }
    }

    var event: PullRequestTimelineRow? {
      if case .entry(.event(let event)) = self { event } else { nil }
    }
  }

  let pullRequestURL: String
  let rows: [Row]
  let provider: String
  let open: (@MainActor (URL) -> Void)?
  private let hues: [String: Double]
  let notes: NativeView
  private let tools: (@MainActor (String) -> NativeView?)?

  init(view: PullRequestCommentsView, in context: NativeViewContext = .init()) {
    pullRequestURL = view.state.url
    let entries = view.state.feed
    let hasNotes = entries.isEmpty || view.state.timelinePartial || view.state.commentsPartial
    rows = (hasNotes ? [.notes] : []) + entries.map(Row.entry)
    hues = PullRequestAuthorAvatar.hues(view.state.comments.map(\.author))
    notes = view.notes(in: context)
    provider = view.state.providerName
    open = view.open
    tools = view.extras.commentTools
  }

  func commentCard(for row: Row) -> PullRequestCommentCard? {
    guard case .entry(.comment(let comment)) = row else { return nil }
    return PullRequestCommentCard(
      comment: comment, providerName: provider, hue: hues[comment.author.lowercased()],
      open: open, tools: tools?(comment.id))
  }
}
