import SwiftUI

/// One ordered source for both platform lists. Only comments and the partial-feed notice need a host.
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
  private let notes: AnyView
  private let tools: (@MainActor (String) -> AnyView?)?

  init(view: PullRequestCommentsView) {
    pullRequestURL = view.state.url
    let entries = view.state.feed
    let hasNotes = entries.isEmpty || view.state.timelinePartial || view.state.commentsPartial
    rows = (hasNotes ? [.notes] : []) + entries.map(Row.entry)
    hues = PullRequestAuthorAvatar.hues(view.state.comments.map(\.author))
    notes = AnyView(view.notes)
    provider = view.state.providerName
    open = view.open
    tools = view.extras.commentTools
  }

  @ViewBuilder func hosted(_ row: Row) -> some View {
    switch row {
    case .notes: notes
    case .entry(.comment(let comment)):
      PullRequestCommentCard(
        comment: comment, providerName: provider, hue: hues[comment.author.lowercased()],
        open: open, tools: tools?(comment.id))
    case .entry(.event): EmptyView()
    }
  }
}
