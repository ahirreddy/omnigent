import SwiftUI

/// The Comments tab: the PR's conversation comments with its commits and force pushes in one
/// chronological feed, as the web's `PullRequestCommentsTab`, and a field that posts a comment.
struct PullRequestCommentsView: View {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  /// The comment being written, kept by the detail view across tab switches; without it the
  /// view keeps its own.
  var keptDraft: Binding<String>?

  var body: some View {
    VStack(spacing: 0) {
      #if os(macOS)
        MacPullRequestActivityList(feed: PullRequestActivityFeed(view: self))
      #else
        MobilePullRequestActivityList(feed: PullRequestActivityFeed(view: self))
      #endif
      if state.canComment, let post = extras.actions.comment {
        Divider()
        PullRequestCommentsComposer(state: state, extras: extras, keptDraft: keptDraft, post: post)
      }
    }
  }

  @ViewBuilder var notes: some View {
    if state.commentsPartial {
      Text("Some comments are unavailable.").font(.callout).foregroundStyle(.secondary)
    }
    if state.timelinePartial {
      HStack(spacing: Theme.Spacing.extraSmall) {
        Text("Some commit and push history is unavailable.")
        if let url = URL(string: state.url) {
          Button("View on \(state.providerName)") { open?(url) }
            #if os(macOS)
              .buttonStyle(.link)
            #else
              .buttonStyle(.borderless)
            #endif
        }
      }
      .font(.callout)
      .foregroundStyle(.secondary)
    }
    if state.comments.isEmpty, state.timeline.isEmpty, !state.commentsPartial,
      !state.timelinePartial
    {
      Text("No comments yet.").font(.callout).foregroundStyle(.secondary)
    }
  }

}

private struct PullRequestCommentsComposer: View {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let keptDraft: Binding<String>?
  let post: @MainActor (String, @escaping @MainActor (Bool) -> Void) -> Void

  @State private var ownDraft = ""

  private var draft: String {
    get { keptDraft?.wrappedValue ?? ownDraft }
    nonmutating set {
      if let keptDraft { keptDraft.wrappedValue = newValue } else { ownDraft = newValue }
    }
  }

  var body: some View {
    PullRequestCommentField(
      prompt: "Leave a comment\u{2026}", text: draft, isBusy: extras.isBusy,
      problem: extras.actions.commentProblem?(draft),
      destination: .provider(account: state.account, providerName: state.providerName),
      setText: { draft = $0 },
      post: {
        let body = draft
        post(body) { posted in
          if posted, draft == body { draft = "" }
        }
      },
      postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment",
      postsOnCommandReturn: true)
  }
}

/// One comment: author, when, the Markdown body, and a link to it on the provider.
struct PullRequestCommentCard: View {
  let comment: PullRequestCommentRow
  let providerName: String
  let hue: Double?
  let open: (@MainActor (URL) -> Void)?
  var tools: AnyView?
  @Environment(\.markdownOutputRendering) private var rendering

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.extraSmall) {
      PullRequestActivityView(
        activity: .init(comment: comment, hue: hue), provider: providerName, open: open)
      commentBody.textSelection(.enabled)
      tools
    }
    .padding(Theme.Spacing.small)
    .frame(maxWidth: .infinity, alignment: .leading)
    .cardSurface(cornerRadius: Theme.Radius.small)
  }

  @ViewBuilder private var commentBody: some View {
    #if os(macOS)
      if rendering == .rich {
        MessageTextMarkdownView(text: comment.body).readingProseStyle().tint(Theme.link)
      } else {
        MarkdownView(comment.body)
      }
    #else
      MarkdownView(comment.body)
    #endif
  }
}

enum PullRequestAuthorAvatar {
  /// Each author's hue in degrees, by lowercased name: evenly spaced, authors sorted by their
  /// reversed names so shared suffixes sit together, as the web's `pullRequestAuthorHues`.
  static func hues(_ authors: [String]) -> [String: Double] {
    let names = Set(authors.lazy.map { $0.lowercased() })
    let sorted = names.map { (author: $0, reversed: String($0.reversed())) }
      .sorted { $0.reversed < $1.reversed }
    return Dictionary(
      uniqueKeysWithValues: sorted.enumerated().map { index, entry in
        (entry.author, Double(index) * 360 / Double(sorted.count))
      })
  }
}
