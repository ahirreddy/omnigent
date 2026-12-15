public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The review conversations on one line of the diff, or a file's that no line holds, with the
/// new conversation being written there.
public struct PullRequestReviewThreadsView {
  private let threads: [PullRequestReviewThreadState]
  private let newThread: PullRequestNewThreadState?
  private let localComments: [PullRequestLocalCommentState]
  private let actions: PullRequestReviewActions
  private let localActions: PullRequestLocalCommentActions

  /// Creates the view.
  /// - Parameters:
  ///   - threads: The conversations.
  ///   - newThread: The one being written here.
  ///   - localComments: Local comments for the agent here.
  ///   - actions: What they can do.
  ///   - localActions: What the local comments can do.
  public init(
    threads: [PullRequestReviewThreadState], newThread: PullRequestNewThreadState? = nil,
    localComments: [PullRequestLocalCommentState] = [], actions: PullRequestReviewActions,
    localActions: PullRequestLocalCommentActions = PullRequestLocalCommentActions()
  ) {
    self.threads = threads
    self.newThread = newThread
    self.localComments = localComments
    self.actions = actions
    self.localActions = localActions
  }

  /// Builds the review conversations and an optional new thread editor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestReviewContent(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Applies the latest review threads and draft to the conversation list.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let list = view as? RequestReviewContent else { return }
    list.draft.isHidden = newThread == nil
    if let newThread {
      list.draft.show(newThread, actions: actions, in: context)
    } else {
      list.draft.reset()
    }
    list.local.isHidden = localComments.isEmpty
    if !localComments.isEmpty {
      let comments = PullRequestLocalCommentsView(comments: localComments, actions: localActions)
      if let current = list.local.content {
        comments.update(current, in: context)
      } else {
        list.local.content = comments.makeView(in: context)
      }
    } else {
      list.local.content = nil
    }
    list.threads.isHidden = threads.isEmpty
    list.threads.show(
      threads, make: { RequestReviewThread(frame: .zero) },
      update: { view, thread in
        view.show(thread, actions: actions, in: context)
      })
    list.invalidateMeasurement()
  }
}

private final class RequestReviewContent: NativeSlot {
  let draft = RequestNewThread(frame: .zero)
  let local = NativeSlot()
  let threads = RequestCardList<RequestReviewThread>(frame: .zero)

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [draft, local, threads])
  }
}

/// Retain the editor and disclosure states during changes to the provider's review state.
private final class RequestReviewThread: NativeSlot {
  private enum Fold { case automatic, open, folded }
  private var fold = Fold.automatic
  private let original = NativeValue<Bool>.local(false)
  private let title = NativeSlot()
  private let conversation = NativeSlot()
  private let comments = RequestCardList<RequestReviewComment>(frame: .zero)
  private let details = NativeSlot()
  private let reply = NativeSlot()
  private let code = NativeSlot()

  func show(
    _ thread: PullRequestReviewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) {
    let expanded: Bool =
      switch fold {
      case .automatic: !thread.resolved || !thread.reply.isEmpty
      case .open: true
      case .folded: false
      }
    if content == nil {
      let card = NativeStack(views: [title, conversation])
      card.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
      content = card
      identify("pr-review-thread-\(thread.id)")
    }
    title.content = heading(thread, expanded: expanded, in: context) { [weak self] in
      self?.fold = expanded ? .folded : .open
      self?.show(thread, actions: actions, in: context)
    }
    conversation.isHidden = !expanded
    guard expanded else { return }
    if conversation.content == nil {
      conversation.content = NativeStack(views: [contentDivider(), code, comments, details, reply])
    }
    if let text = thread.originalContext, !text.isEmpty {
      let disclosure = contentDisclosure("Original code context", expanded: original, in: context) {
        let font = NativeFont.monospacedSystemFont(
          ofSize: context.font(.caption1).pointSize, weight: .regular)
        return reviewText(text, font: font)
      }
      code.content = NativeStack(views: [
        NativeStack(insets: .init(Theme.Spacing.small), views: [disclosure]), contentDivider(),
      ])
    } else {
      code.content = nil
    }
    comments.show(
      thread.comments, make: { RequestReviewComment(frame: .zero) },
      update: { view, comment in
        view.show(comment, thread: thread, actions: actions, in: context)
      })
    footer(thread, actions: actions, in: context)
    invalidateMeasurement()
  }

  private func heading(
    _ thread: PullRequestReviewThreadState, expanded: Bool,
    in context: NativeViewContext, toggle: @escaping @MainActor () -> Void
  ) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
      alignment: .center)
    row.append(contentIcon(expanded ? "chevron.down" : "chevron.forward", size: 11))
    row.append(contentIcon("text.bubble"))
    row.append(contentLabel(thread.lineLabel, font: context.font(.callout), lines: 1), share: 1)
    var labels = [thread.lineLabel]
    if thread.outdated {
      row.append(contentCaption("Outdated", symbol: "clock.arrow.circlepath", in: context))
      labels.append("Outdated")
    }
    if thread.resolved {
      row.append(
        contentCaption(
          "Resolved", symbol: "checkmark.circle",
          in: context, color: ThemeColor.success.resolve(in: context)))
      labels.append("Resolved")
    }
    let count = "\(thread.comments.count)\(thread.hasOlderComments ? "+" : "")"
    row.append(
      contentLabel(
        count,
        font: .monospacedDigitSystemFont(
          ofSize: context.font(.callout).pointSize, weight: .regular), color: .secondaryText))
    labels.append(count)
    let header = PressableContent(
      row, label: labels.joined(separator: ", "), in: context, action: toggle)
    #if os(macOS)
      header.button.setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
    #else
      header.button.accessibilityValue = expanded ? "Expanded" : "Collapsed"
    #endif
    return header
  }

  private func footer(
    _ thread: PullRequestReviewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) {
    let column = NativeStack()
    if let resolution = actions.resolution?(thread.id) { column.append(resolution) }
    if let warning = thread.warning { column.append(reviewNote(warning, in: context)) }
    if thread.hasOlderComments, let load = actions.loadOlder {
      let older = ContentAction("Load more replies", in: context) { load(thread.id) }
      column.append(
        NativeStack(insets: .init(Theme.Spacing.small), alignment: .start, views: [older]))
    }
    details.content = column
    if thread.canReply, let send = actions.reply {
      let field = PullRequestCommentField(
        prompt: "Write a reply…", text: thread.reply, isBusy: actions.isBusy, problem: nil,
        destination: .provider(account: actions.account, providerName: actions.providerName),
        setText: { actions.setReply?(thread.id, $0) },
        post: actions.canPublishImmediately ? { @MainActor in send(thread.id) } : nil,
        postTitle: "Reply", stageTitle: actions.stageTitle,
        stage: actions.stage.map { stage in { @MainActor in stage(thread.id) } })
      if let current = reply.content {
        field.update(current, in: context)
      } else {
        reply.content = field.makeView(in: context)
      }
    } else {
      reply.content = nil
      if !thread.reply.isEmpty {
        column.append(
          reviewNote(
            "Your reply draft is saved. Replying is unavailable with the current permissions.",
            in: context))
      }
    }
  }
}

private final class RequestReviewComment: NativeSlot {
  private let heading = NativeSlot()
  private let tools = NativeSlot()
  private let body = NativeSlot()
  private var displayed: PullRequestReviewCommentRow?
  private var source: PullRequestSuggestionSource?
  private var style: PullRequestIntroLine.Style?

  func show(
    _ comment: PullRequestReviewCommentRow, thread: PullRequestReviewThreadState,
    actions: PullRequestReviewActions, in context: NativeViewContext
  ) {
    if content == nil {
      let column = NativeStack(
        spacing: Theme.Spacing.extraSmall, insets: .init(Theme.Spacing.small),
        views: [heading, tools, body])
      content = NativeStack(views: [column, contentDivider()])
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(contentLabel(comment.author, font: context.font(.caption1, weight: .semibold)))
    if let date = comment.date {
      let time = contentLabel(
        Theme.relativeDate(date, now: .now), font: context.font(.caption1),
        color: .secondaryText)
      time.explain(date.formatted(date: .abbreviated, time: .shortened))
      row.append(time)
    }
    row.appendSpace()
    if let url = comment.url {
      row.append(
        ContentAction(
          "Open review comment", symbol: "arrow.up.right.square",
          iconOnly: true, in: context
        ) { context.openURL(url) })
    }
    heading.content = row
    tools.content = actions.commentTools?(thread.id, comment.id)
    tools.isHidden = tools.content == nil
    let nextStyle = PullRequestIntroLine.Style(context)
    guard displayed != comment || source != thread.suggestionSource || style != nextStyle else {
      return
    }
    displayed = comment
    source = thread.suggestionSource
    style = nextStyle
    if comment.hidden {
      body.content = contentLabel(
        "Comment hidden on GitHub.", font: context.font(.callout), color: .secondaryText)
    } else {
      let parts = NativeStack(spacing: Theme.Spacing.extraSmall)
      for part in PullRequestReviewBodyPart.split(comment.body) {
        switch part {
        case .markdown(let text): parts.append(MarkdownView(text).makeView(in: context))
        case .suggestion(let replacement):
          parts.append(
            PullRequestSuggestionView(source: source, replacement: replacement).makeView(
              in: context))
        }
      }
      body.content = parts
    }
  }
}

private final class RequestNewThread: NativeSlot {
  private let heading = NativeSlot()
  private let note = NativeSlot()
  private let field = NativeSlot()

  func reset() {
    field.content = nil
    heading.content = nil
    note.content = nil
  }

  func show(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) {
    if content == nil {
      let card = NativeStack(views: [heading, note, contentDivider(), field])
      card.backdrop = ThemeBackdrop(.card(stroke: .focus), in: context, radius: Theme.Radius.small)
      content = card
      identify("pr-new-review-thread")
    }
    heading.content = header(state, actions: actions, in: context)
    let canPost = !state.isStale && (state.toAgent ? state.offersAgent : state.offersProvider)
    if state.isStale {
      note.content = reviewNote(
        "The pull request changed. Your draft is saved; select its lines again before posting.",
        in: context)
    } else if !canPost {
      note.content = reviewNote(
        "Your draft is saved. Commenting is currently unavailable.", in: context)
    } else {
      note.content = nil
    }
    let editor = PullRequestCommentField(
      prompt: state.toAgent ? "Leave a comment for your agent" : "Leave a comment",
      text: state.body, isBusy: actions.isBusy, problem: state.problem,
      destination: state.toAgent
        ? .agent : .newThread(account: actions.account, providerName: actions.providerName),
      setText: { actions.setNewBody?($0) },
      post: canPost && (state.toAgent || actions.canPublishImmediately) ? actions.postNew : nil,
      postTitle: "Comment", cancel: actions.cancelNew, stageTitle: actions.stageTitle,
      stage: canPost && !state.toAgent
        ? actions.stage.map { stage in { @MainActor in stage(nil) } } : nil)
    if let current = field.content {
      editor.update(current, in: context)
    } else {
      field.content = editor.makeView(in: context)
    }
  }

  private func header(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(Theme.Spacing.small), alignment: .center)
    row.append(
      contentCaption(
        "Comment on \(state.lineLabel.lowercased())", symbol: "plus.bubble",
        in: context, color: .primaryText), share: 1)
    if let choose = actions.setNewToAgent, state.offersAgent {
      var enabled = context
      enabled.isEnabled = context.isEnabled && !actions.isBusy && state.offersProvider
      let picker = ContentSegments(
        "Comment destination", labels: ["GitHub", "Agent"],
        selection: NativeValue(get: { state.toAgent ? 1 : 0 }, set: { choose($0 == 1) }),
        in: enabled)
      picker.content?.identify("pr-comment-destination")
      #if os(macOS)
        if let segments = picker.content as? NSSegmentedControl {
          segments.setToolTip("Post a review comment on the GitHub pull request.", forSegment: 0)
          segments.setToolTip("Leave a comment for your agent in this session.", forSegment: 1)
        }
      #endif
      row.append(picker)
    }
    return row
  }
}

private func reviewNote(_ text: String, in context: NativeViewContext) -> NativeView {
  let note = contentLabel(text, font: context.font(.callout), color: .secondaryText)
  return NativeStack(insets: .init(Theme.Spacing.small), views: [note])
}
