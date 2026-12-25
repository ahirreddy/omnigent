public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Review conversations and an optional new conversation editor for a diff line or file.
public struct PullRequestReviewThreadsView {
  private let threads: [PullRequestReviewThreadState]
  private let newThread: PullRequestNewThreadState?
  private let localComments: [PullRequestLocalCommentState]
  private let actions: PullRequestReviewActions
  private let localActions: PullRequestLocalCommentActions

  /// Creates the review threads view.
  public init(
    threads: [PullRequestReviewThreadState], newThread: PullRequestNewThreadState? = nil,
    localComments: [PullRequestLocalCommentState] = [], actions: PullRequestReviewActions,
    localActions: PullRequestLocalCommentActions = PullRequestLocalCommentActions()
  ) {
    (self.threads, self.newThread, self.localComments) = (threads, newThread, localComments)
    (self.actions, self.localActions) = (actions, localActions)
  }

  /// Builds the review conversations and an optional new thread editor.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestReviewContent()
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
      list.local.mountOrUpdate(
        make: { comments.makeView(in: context) }, update: { comments.update($0, in: context) })
    } else {
      list.local.content = nil
    }
    list.threads.isHidden = threads.isEmpty
    list.threads.show(
      threads, make: { RequestReviewThread() },
      update: { $0.show($1, actions: actions, in: context) })
    list.invalidateMeasurement()
  }
}

private final class RequestReviewContent: NativeSlot {
  let draft = RequestNewThread()
  let local = NativeSlot()
  let threads = RequestCardList<RequestReviewThread>()
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [draft, local, threads])
  }
}

private final class RequestReviewThread: NativeSlot {
  private enum Fold {
    case automatic
    case open
    case folded
  }
  private var fold = Fold.automatic
  private let original = NativeValue<Bool>.local(false)
  private let title = NativeSlot()
  private let conversation = NativeSlot()
  private let comments = RequestCardList<RequestReviewComment>()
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
      prCard(card, in: context)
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
        reviewText(text, font: .monospaced(size: context.font(.caption1).pointSize))
      }
      code.content = prPadded(disclosure, divider: true)
    } else {
      code.content = nil
    }
    comments.show(
      thread.comments, make: { RequestReviewComment() },
      update: { $0.show($1, thread: thread, actions: actions, in: context) })
    footer(thread, actions: actions, in: context)
    invalidateMeasurement()
  }

  private func heading(
    _ thread: PullRequestReviewThreadState, expanded: Bool,
    in context: NativeViewContext, toggle: @escaping @MainActor () -> Void
  ) -> NativeView {
    let row = prRow(
      insets: .init(Theme.Spacing.small),
      [
        contentIcon(expanded ? "chevron.down" : "chevron.forward", size: 11),
        contentIcon("text.bubble"),
      ])
    row.append(prLabel(thread.lineLabel, color: .primaryText, lines: 1, in: context), share: 1)
    var labels = [thread.lineLabel]
    if thread.outdated {
      row.append(contentCaption("Outdated", symbol: "clock.arrow.circlepath", in: context))
      labels.append("Outdated")
    }
    if thread.resolved {
      row.append(
        contentCaption(
          "Resolved", symbol: "checkmark.circle", in: context,
          color: ThemeColor.success.resolve(in: context)))
      labels.append("Resolved")
    }
    let count = "\(thread.comments.count)\(thread.hasOlderComments ? "+" : "")"
    row.append(
      contentLabel(
        count, font: .monospacedDigit(size: context.font(.callout).pointSize),
        color: .secondaryText))
    labels.append(count)
    let header = PressableContent(
      row, label: labels.joined(separator: ", "), in: context, action: toggle)
    header.button.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
    return header
  }

  private func footer(
    _ thread: PullRequestReviewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) {
    let column = NativeStack()
    if let resolution = actions.resolution?(thread.id) { column.append(resolution) }
    if let warning = thread.warning { column.append(prPadded(prLabel(warning, in: context))) }
    if thread.hasOlderComments, let load = actions.loadOlder {
      column.append(
        NativeStack(
          insets: .init(Theme.Spacing.small), alignment: .start,
          views: [ContentAction("Load more replies", in: context) { load(thread.id) }]))
    }
    details.content = column
    if thread.canReply, let send = actions.reply {
      var postAction: (@MainActor () -> Void)?
      if actions.canPublishImmediately { postAction = { send(thread.id) } }
      var stageAction: (@MainActor () -> Void)?
      if let stage = actions.stage { stageAction = { stage(thread.id) } }
      PullRequestCommentField(
        prompt: "Write a reply…", text: thread.reply, isBusy: actions.isBusy, problem: nil,
        destination: .provider(account: actions.account, providerName: actions.providerName),
        setText: { actions.setReply?(thread.id, $0) }, post: postAction, postTitle: "Reply",
        stageTitle: actions.stageTitle, stage: stageAction
      ).mount(in: reply, context: context)
    } else {
      reply.content = nil
      if !thread.reply.isEmpty {
        column.append(
          prPadded(
            prLabel(
              "Your reply draft is saved. Replying is unavailable with the current permissions.",
              in: context)))
      }
    }
  }
}

private final class RequestReviewComment: NativeSlot {
  private struct ThemeKey: Equatable {
    let dark: Bool
    let size: InterfaceTextSize
    let contrast: InterfaceContrast
    let rtl: Bool
  }
  private let heading = NativeSlot()
  private let tools = NativeSlot()
  private let body = NativeSlot()
  private var displayed: PullRequestReviewCommentRow?
  private var source: PullRequestSuggestionSource?
  private var themeKey: ThemeKey?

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
    let row = prRow([
      prLabel(
        comment.displayAuthor, style: .caption1, weight: .semibold, color: .primaryText,
        in: context)
    ])
    if let date = comment.date {
      let time = prLabel(Theme.relativeDate(date, now: .now), style: .caption1, in: context)
      time.explain(date.formatted(date: .abbreviated, time: .shortened))
      row.append(time)
    }
    row.appendSpace()
    if let url = comment.pageURL {
      row.append(
        prIconAction("Open review comment", symbol: "arrow.up.right.square", in: context) {
          context.openURL(url)
        })
    }
    (heading.content, tools.content) = (row, actions.commentTools?(thread.id, comment.id))
    tools.isHidden = tools.content == nil
    let nextKey = ThemeKey(
      dark: context.isDark, size: context.dynamicTypeSize, contrast: context.colorSchemeContrast,
      rtl: context.isRightToLeft)
    guard displayed != comment || source != thread.suggestionSource || themeKey != nextKey else {
      return
    }
    (displayed, source, themeKey) = (comment, thread.suggestionSource, nextKey)
    if comment.hidden {
      body.content = prLabel("Comment hidden on GitHub.", in: context)
    } else {
      let parts = NativeStack(spacing: Theme.Spacing.extraSmall)
      for part in PullRequestReviewBodyPart.split(comment.body) {
        switch part {
        case .markdown(let text): parts.append(MarkdownView(text).makeView(in: context))
        case .suggestion(let replacement):
          parts.append(prSuggestionView(source: source, replacement: replacement, in: context))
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

  func reset() { (field.content, heading.content, note.content) = (nil, nil, nil) }

  func show(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) {
    if content == nil {
      let card = NativeStack(views: [heading, note, contentDivider(), field])
      prCard(card, stroke: .focus, in: context)
      content = card
      identify("pr-new-review-thread")
    }
    heading.content = header(state, actions: actions, in: context)
    let canPost = !state.isStale && (state.toAgent ? state.offersAgent : state.offersProvider)
    if state.isStale {
      note.content = prPadded(
        prLabel(
          "The pull request changed. Your draft is saved; select its lines again before posting.",
          in: context))
    } else if !canPost {
      note.content = prPadded(
        prLabel("Your draft is saved. Commenting is currently unavailable.", in: context))
    } else {
      note.content = nil
    }
    var stageAction: (@MainActor () -> Void)?
    if canPost && !state.toAgent, let stage = actions.stage { stageAction = { stage(nil) } }
    PullRequestCommentField(
      prompt: state.toAgent ? "Leave a comment for your agent" : "Leave a comment",
      text: state.body, isBusy: actions.isBusy, problem: state.problem,
      destination: state.toAgent
        ? .agent : .newThread(account: actions.account, providerName: actions.providerName),
      setText: { actions.setNewBody?($0) },
      post: canPost && (state.toAgent || actions.canPublishImmediately) ? actions.postNew : nil,
      postTitle: "Comment", cancel: actions.cancelNew, stageTitle: actions.stageTitle,
      stage: stageAction
    ).mount(in: field, context: context)
  }

  private func header(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions,
    in context: NativeViewContext
  ) -> NativeView {
    let row = prRow(insets: .init(Theme.Spacing.small))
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

/// Header action state for a changed file in a pull request diff.
nonisolated public struct PullRequestFileActionsState: Hashable, Sendable {
  /// The current file path.
  public var path: String
  /// The old path of a renamed file.
  public var previousPath: String?
  /// Label for opening the file on the provider.
  public var openLabel: String
  /// Provider URL for the file at the shown revision.
  public var openURL: URL?
  /// Explanation shown when the file cannot be opened.
  public var openUnavailable: String
  /// Whether the file has earlier comments to toggle.
  public var hasEarlierComments = false
  /// Whether earlier comments are currently shown.
  public var earlierCommentsShown = false
  /// Count of review conversations on the file.
  public var conversations = 0
  /// Whether the Viewed checkbox is offered.
  public var offersViewed = false
  /// Whether the file is marked viewed.
  public var viewed = false
  /// Whether the file changed since it was last viewed.
  public var changedSinceViewed = false

  /// Creates the file actions state.
  public init(
    path: String, previousPath: String?, openLabel: String, openURL: URL?, openUnavailable: String
  ) {
    (self.path, self.previousPath, self.openLabel) = (path, previousPath, openLabel)
    (self.openURL, self.openUnavailable) = (openURL, openUnavailable)
  }
}

/// Adaptive header controls for a changed file in a pull request diff.
public struct PullRequestFileActionsView {
  private let state: PullRequestFileActionsState
  private let toggleEarlier: (@MainActor () -> Void)?
  private let toggleViewed: (@MainActor () -> Void)?

  /// Creates the file action controls.
  public init(
    state: PullRequestFileActionsState, toggleEarlier: (@MainActor () -> Void)?,
    toggleViewed: (@MainActor () -> Void)?
  ) {
    (self.state, self.toggleEarlier, self.toggleViewed) = (state, toggleEarlier, toggleViewed)
  }

  /// Creates the adaptive controls for a changed file.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestFileActions()
    update(view, in: context)
    return view
  }

  /// Updates the available file actions and their layout for the current width.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? RequestFileActions else { return }
    view.render = { compact in row(compact: compact, in: context) }
    view.refresh()
  }

  private func row(compact: Bool, in context: NativeViewContext) -> NativeView {
    let row = prRow()
    if state.conversations > 0 {
      let count = contentCaption(String(state.conversations), symbol: "text.bubble", in: context)
      let label =
        state.conversations == 1 ? "1 conversation" : "\(state.conversations) conversations"
      count.explain(label)
      count.describeContent(label)
      row.append(count)
    }
    if !compact {
      let copy = contentCopy(state.path, label: "Copy path \(state.path)", in: context)
      copy.explain("Copy path")
      row.append(copy)
    }
    row.append(
      contentMenu("More actions for \(state.path)", in: context) {
        menu(compact: compact, in: context)
      })
    if state.offersViewed, let toggleViewed {
      let group = NativeStack(
        spacing: Theme.Spacing.tiny, alignment: .end,
        views: [
          prCheckbox(
            "Viewed", isOn: state.viewed, label: "Viewed \(state.path)", in: context,
            toggle: toggleViewed)
        ])
      if state.changedSinceViewed {
        group.append(
          contentCaption(
            "Changed since viewed", symbol: "exclamationmark.circle", in: context,
            color: Theme.warning.resolve(in: context)))
      }
      row.append(group)
    }
    return row
  }

  private func menu(compact: Bool, in context: NativeViewContext) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if state.hasEarlierComments, let toggleEarlier {
      let title = state.earlierCommentsShown ? "Hide earlier comments" : "Show earlier comments"
      entries.append(.action(.init(title: title, run: toggleEarlier)))
    }
    if compact {
      entries.append(.action(.init(title: "Copy path") { Pasteboard.copy(state.path) }))
    }
    if let previous = state.previousPath {
      entries.append(.action(.init(title: "Copy previous path") { Pasteboard.copy(previous) }))
    }
    if let url = state.openURL {
      entries.append(.action(.init(title: state.openLabel) { context.openURL(url) }))
    } else {
      entries.append(
        .action(.init(title: state.openLabel, help: state.openUnavailable, enabled: false) {}))
    }
    return entries
  }
}

private final class RequestFileActions: NativeSlot {
  var render: (@MainActor (Bool) -> NativeView)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    onHorizontalSizeClassChange { [weak self] in self?.refresh() }
  }
  func refresh() { content = render?(isCompactHorizontalSizeClass) }
}

/// Earlier conversations whose file diff is unavailable, grouped by path.
public struct PullRequestUnavailableCommentsView {
  private let groups: [PullRequestUnavailableComments]

  /// Creates the unavailable-comments section.
  public init(groups: [PullRequestUnavailableComments]) { self.groups = groups }

  /// Builds a list of earlier conversations grouped by file.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = NativeStack(spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    update(view, in: context)
    return view.named("pr-unavailable-comments")
  }

  /// Rebuilds the groups for files that the current diff cannot display.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let stack = view as? NativeStack else { return }
    stack.reset()
    stack.append(
      prLabel(
        "Earlier conversations and unavailable diffs", weight: .medium, color: .primaryText,
        in: context))
    for group in groups {
      let row = prRow(insets: .init(top: Theme.Spacing.small))
      row.append(
        reviewText(group.path, font: context.font(.caption1), color: .secondaryText), share: 1)
      if let actions = group.actions { row.append(actions) }
      stack.append(row)
      stack.append(group.comments)
    }
  }
}

/// A local review comment left for the agent on a pull request diff.
nonisolated public struct PullRequestLocalCommentState: Hashable, Sendable, Identifiable {
  /// Stable comment identifier.
  public var id: String
  /// Formatted line range label.
  public var lineLabel: String
  /// Whether the comment was written on an earlier revision.
  public var earlier: Bool
  /// Whether the agent has addressed this comment.
  public var addressed: Bool
  /// Markdown body text.
  public var body: String
  /// Whether the viewer can edit and delete the comment.
  public var canEdit: Bool

  /// Creates a local comment state.
  public init(
    id: String, lineLabel: String, earlier: Bool, addressed: Bool, body: String, canEdit: Bool
  ) {
    (self.id, self.lineLabel, self.earlier) = (id, lineLabel, earlier)
    (self.addressed, self.body, self.canEdit) = (addressed, body, canEdit)
  }

  /// Formats a line range label for old or new diff lines.
  public static func lineLabel(old: Bool, start: UInt64?, end: UInt64) -> String {
    "\(old ? "Old" : "New") lines \(start ?? end)\u{2013}\(end)"
  }
}

/// Handlers for editing and deleting local review comments.
public struct PullRequestLocalCommentActions {
  /// Saves updated body text and reports whether it succeeded.
  public var edit:
    (@MainActor (_ id: String, _ body: String, _ done: @escaping @MainActor (Bool) -> Void) -> Void)?
  /// Deletes the local comment with the given identifier.
  public var delete: (@MainActor (_ id: String) -> Void)?
  /// Whether a local comment mutation is in flight.
  public var isBusy = false

  /// Creates default empty local comment actions.
  public init() {}
}

/// List of local review comments shown under a diff line or file header.
public struct PullRequestLocalCommentsView {
  private let comments: [PullRequestLocalCommentState]
  private let actions: PullRequestLocalCommentActions

  /// Creates the local comments view.
  public init(comments: [PullRequestLocalCommentState], actions: PullRequestLocalCommentActions) {
    (self.comments, self.actions) = (comments, actions)
  }

  /// Creates a list of local comments on the file.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestCardList<RequestLocalCard>()
    update(view, in: context)
    return view
  }

  /// Refreshes comment cards and their actions as drafts change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let cards = view as? RequestCardList<RequestLocalCard> else { return }
    cards.show(
      comments, make: { RequestLocalCard() },
      update: { $0.show($1, actions: actions, in: context) })
  }
}

private final class RequestLocalCard: NativeSlot {
  private let draft = NativeValue<String?>.local(nil)
  private let observation = NativeObservation()
  private let header = NativeSlot()
  private let body = NativeSlot()
  private let commands = NativeSlot()

  func show(
    _ comment: PullRequestLocalCommentState, actions: PullRequestLocalCommentActions,
    in context: NativeViewContext
  ) {
    if content == nil {
      let column = NativeStack(
        spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.small),
        views: [header, body, commands])
      prCard(column, in: context)
      content = column
    }
    identify("pr-local-comment-\(comment.id)", label: "Local review comment")
    let enabled = context.isEnabled && !actions.isBusy
    observation.bind { [draft] in
      draft.value != nil
    } update: { [weak self] editing in
      guard let self else { return }
      header.content = heading(comment, actions: actions, editing: editing, in: context)
      commands.isHidden = !editing || actions.edit == nil || !comment.canEdit
      if !commands.isHidden, let edit = actions.edit {
        if !(body.content is ContentField) {
          let text = NativeValue(
            get: { [draft] in draft.value ?? "" }, set: { [draft] in draft.value = $0 })
          let editor = ContentField("Edit local comment", text: text, lines: 1...8, in: context)
          body.content = editor
          editor.focusWhenShown()
        }
        commands.content = ObservedContent(
          reading: { [draft] in
            draft.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
          },
          render: { [draft] empty in
            prRow([
              prAction("Save", enabled: enabled && !empty, in: context) {
                guard let value = draft.value else { return }
                edit(comment.id, value) { saved in
                  if saved, draft.value == value { draft.value = nil }
                }
              },
              prAction("Cancel", enabled: enabled, in: context) { draft.value = nil },
            ])
          })
      } else {
        (body.content, commands.content) = (MarkdownView(comment.body).makeView(in: context), nil)
      }
    }
  }

  private func heading(
    _ comment: PullRequestLocalCommentState, actions: PullRequestLocalCommentActions,
    editing: Bool, in context: NativeViewContext
  ) -> NativeView {
    let parts =
      ["Local comment", comment.lineLabel]
      + (comment.earlier ? ["Earlier revision"] : []) + (comment.addressed ? ["Addressed"] : [])
    let row = prRow()
    row.append(
      prLabel(parts.joined(separator: " \u{00B7} "), style: .caption1, in: context), share: 1)
    let enabled = context.isEnabled && !actions.isBusy
    guard comment.canEdit else { return row }
    if actions.edit != nil {
      row.append(
        prIconAction(
          "Edit local comment", symbol: "pencil", help: "Edit comment",
          enabled: enabled && !editing, in: context
        ) { [draft] in draft.value = comment.body })
    }
    if let remove = actions.delete {
      row.append(
        prIconAction(
          "Delete local comment", symbol: "trash", help: "Delete comment", enabled: enabled,
          in: context
        ) { remove(comment.id) })
    }
    return row
  }
}
