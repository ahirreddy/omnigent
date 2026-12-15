import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias ActivityList = MacPullRequestActivityList
#else
  import UIKit
  private typealias ActivityList = MobilePullRequestActivityList
#endif

/// The Comments tab: the PR's conversation comments with its commits and force pushes in one
/// chronological feed, as the web's `PullRequestCommentsTab`, and a field that posts a comment.
struct PullRequestCommentsView {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  /// The comment being written, kept by the detail view across tab switches; without it the
  /// view keeps its own.
  var keptDraft: NativeValue<String>?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let content = RequestCommentsContent(frame: .zero)
    update(content, in: context)
    return content
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCommentsContent)?.show(self, in: context)
  }

  func notes(in context: NativeViewContext) -> NativeView {
    let notes = NativeStack(spacing: Theme.Spacing.extraSmall)
    func label(_ text: String) -> NativeView {
      contentLabel(text, font: context.font(.callout), color: .secondaryText)
    }
    if state.commentsPartial { notes.append(label("Some comments are unavailable.")) }
    if state.timelinePartial {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
      row.append(label("Some commit and push history is unavailable."), share: 1)
      if let url = URL(string: state.url) {
        row.append(ContentAction("View on \(state.providerName)", in: context) { open?(url) })
      }
      notes.append(row)
    }
    if state.comments.isEmpty && state.timeline.isEmpty && !state.commentsPartial
      && !state.timelinePartial
    {
      notes.append(label("No comments yet."))
    }
    return notes
  }
}

private final class RequestCommentsContent: NativeLayoutView {
  @Observable fileprivate final class Draft { var text = "" }

  private let feed = NativeSlot(frame: .zero)
  private let field = NativeSlot(frame: .zero)
  private let divider = contentDivider()
  private let draft = Draft()
  private let observation = NativeObservation()

  override init(frame: CGRect) {
    super.init(frame: frame)
    let column = NativeStack()
    column.append(feed, share: 1)
    column.append(divider)
    column.append(field)
    addSubview(column)
  }

  func show(_ source: PullRequestCommentsView, in context: NativeViewContext) {
    let list = ActivityList(feed: PullRequestActivityFeed(view: source, in: context))
    if let view = feed.content as? BoundControl<ActivityList> {
      view.apply(list, in: context)
    } else {
      feed.content = list.makeView(in: context)
    }
    guard source.state.canComment, let post = source.extras.actions.comment else {
      observation.cancel()
      field.content = nil
      divider.isHidden = true
      return
    }
    divider.isHidden = false
    let text =
      source.keptDraft
      ?? NativeValue(get: { [draft] in draft.text }, set: { [draft] in draft.text = $0 })
    observation.bind {
      text.value
    } update: { [weak self] value in
      guard let self else { return }
      let form = PullRequestCommentField(
        prompt: "Leave a comment…", text: value, isBusy: source.extras.isBusy,
        problem: source.extras.actions.commentProblem?(value),
        destination: .provider(
          account: source.state.account, providerName: source.state.providerName),
        setText: { text.value = $0 },
        post: {
          let body = text.value
          guard source.extras.actions.commentProblem?(body) == nil else { return }
          post(body) { posted in
            if posted, text.value == body { text.value = "" }
          }
        },
        postTitle: "Comment", lineLimit: 1...6, identifier: "pr-comment", postsOnCommandReturn: true
      )
      if let view = self.field.content {
        form.update(view, in: context)
      } else {
        self.field.content = form.makeView(in: context)
      }
    }
  }
}

struct PullRequestCommentCard {
  let comment: PullRequestCommentRow
  let providerName: String
  let hue: Double?
  let open: (@MainActor (URL) -> Void)?
  var tools: NativeView?

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let row = NativeStack(spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small))
    row.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
    row.append(
      PullRequestActivityView(
        activity: .init(comment: comment, hue: hue),
        provider: providerName, open: open
      ).makeView(in: context))
    row.append(MarkdownView(comment.body).makeView(in: context))
    if let tools { row.append(tools) }
    return row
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
