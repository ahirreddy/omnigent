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
    (list.draft.isHidden, list.local.isHidden) = (newThread == nil, localComments.isEmpty)
    list.threads.isHidden = threads.isEmpty
    if let newThread {
      list.draft.show(newThread, actions: actions, in: context)
    } else {
      list.draft.reset()
    }
    if !localComments.isEmpty {
      let comments = PullRequestLocalCommentsView(comments: localComments, actions: localActions)
      list.local.mountOrUpdate(
        make: { comments.makeView(in: context) }, update: { comments.update($0, in: context) })
    } else {
      list.local.content = nil
    }
    list.threads.show(threads, make: RequestReviewThread.init) {
      $0.show($1, actions: actions, in: context)
    }
    list.invalidateMeasurement()
  }
}
private final class RequestReviewContent: NativeSlot {
  let (draft, local) = (RequestNewThread(), NativeSlot())
  let threads = RequestCardList<RequestReviewThread>()
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = vCol([draft, local, threads])
  }
}
private final class RequestReviewThread: NativeSlot {
  private var manualExpand: Bool?
  private let (original, title) = (NativeValue<Bool>.local(false), NativeSlot())
  private let (conversation, comments) = (NativeSlot(), RequestCardList<RequestReviewComment>())
  private let (details, reply, code) = (NativeSlot(), NativeSlot(), NativeSlot())
  func show(
    _ thread: PullRequestReviewThreadState, actions: PullRequestReviewActions,
    in ctx: NativeViewContext
  ) {
    let expanded = manualExpand ?? (!thread.resolved || !thread.reply.isEmpty)
    if content == nil {
      let card = NativeStack(views: [title, conversation])
      ctx.prCard(card)
      content = card
      identify("pr-review-thread-\(thread.id)")
    }
    title.content = heading(thread, expanded: expanded, in: ctx) { [weak self] in
      self?.manualExpand = !expanded
      self?.show(thread, actions: actions, in: ctx)
    }
    conversation.isHidden = !expanded
    guard expanded else { return }
    if conversation.content == nil {
      conversation.content = NativeStack(views: [contentDivider(), code, comments, details, reply])
    }
    code.content = thread.originalContext.flatMap { text in
      text.isEmpty
        ? nil
        : prPadded(
          contentDisclosure("Original code context", expanded: original, in: ctx) {
            reviewText(text, font: .monospaced(size: ctx.font(.caption1).pointSize))
          }, divider: true)
    }
    comments.show(thread.comments, make: RequestReviewComment.init) {
      $0.show($1, thread: thread, actions: actions, in: ctx)
    }
    footer(thread, actions: actions, in: ctx)
    invalidateMeasurement()
  }
  private func heading(
    _ thread: PullRequestReviewThreadState, expanded: Bool, in ctx: NativeViewContext,
    toggle: @escaping @MainActor () -> Void
  ) -> NativeView {
    let count = "\(thread.comments.count)\(thread.hasOlderComments ? "+" : "")"
    let chevron = contentIcon(expanded ? "chevron.down" : "chevron.forward", size: 11)
    let row = hRow([chevron, contentIcon("text.bubble")], insets: .small)
    row.append(ctx.prLabel(thread.lineLabel, color: .primaryText, lines: 1), share: 1)
    var labels = [thread.lineLabel]
    if thread.outdated {
      row.append(contentCaption("Outdated", symbol: "clock.arrow.circlepath", in: ctx))
      labels.append("Outdated")
    }
    if thread.resolved {
      let badge = contentCaption(
        "Resolved", symbol: "checkmark.circle", in: ctx, color: ctx.tint(.success))
      row.append(badge)
      labels.append("Resolved")
    }
    let countFont = NativeFont.monospacedDigit(size: ctx.font(.callout).pointSize)
    row.append(contentLabel(count, font: countFont, color: .secondaryText))
    let header = PressableContent(
      row, label: (labels + [count]).joined(separator: ", "), in: ctx, action: toggle)
    header.button.configureAccessibility(value: expanded ? "Expanded" : "Collapsed")
    return header
  }
  private func footer(
    _ thread: PullRequestReviewThreadState, actions: PullRequestReviewActions,
    in ctx: NativeViewContext
  ) {
    let loadRow =
      thread.hasOlderComments
      ? actions.loadOlder.map { load in
        NativeStack(
          insets: .small, alignment: .start,
          views: [
            ContentAction("Load more replies", in: ctx) { load(thread.id) }
          ])
      } : nil
    let items: [NativeView?] = [
      actions.resolution?(thread.id), thread.warning.map { prPadded(ctx.prLabel($0)) }, loadRow,
    ]
    let column = NativeStack(views: items.compactMap(\.self))
    details.content = column
    if thread.canReply, let send = actions.reply {
      let field = PullRequestCommentField(
        prompt: "Write a reply…", text: thread.reply, isBusy: actions.isBusy, problem: nil,
        destination: .provider(account: actions.account, providerName: actions.providerName),
        setText: { actions.setReply?(thread.id, $0) },
        post: actions.canPublishImmediately ? { @MainActor in send(thread.id) } : nil,
        postTitle: "Reply",
        stageTitle: actions.stageTitle,
        stage: actions.stage.map { action in { @MainActor in action(thread.id) } }
      )
      field.mount(in: reply, context: ctx)
    } else {
      reply.content = nil
      if !thread.reply.isEmpty {
        let msg = "Your reply draft is saved. Replying is unavailable with the current permissions."
        column.append(prPadded(ctx.prLabel(msg)))
      }
    }
  }
}
private final class RequestReviewComment: NativeSlot {
  private let (heading, tools, body) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var displayed: PullRequestReviewCommentRow?
  private var (source, styleKey): (PullRequestSuggestionSource?, InspectorRenderKey?) = (nil, nil)
  func show(
    _ comment: PullRequestReviewCommentRow, thread: PullRequestReviewThreadState,
    actions: PullRequestReviewActions, in ctx: NativeViewContext
  ) {
    if content == nil {
      content = NativeStack(views: [
        vCol(Space.extraSmall, insets: .small, [heading, tools, body]), contentDivider(),
      ])
    }
    let time = comment.date.map { date -> NativeView in
      let label = ctx.prCap(Theme.relativeDate(date, now: .now))
      label.explain(date.formatted(date: .abbreviated, time: .shortened))
      return label
    }
    let author = ctx.prLabel(
      comment.displayAuthor, style: .caption1, weight: .semibold, color: .primaryText)
    let row = hRow([author, time])
    row.appendSpace()
    if let url = comment.pageURL {
      row.append(ctx.prIcon("Open review comment", "arrow.up.right.square") { ctx.openURL(url) })
    }
    heading.content = row
    tools.display(actions.commentTools?(thread.id, comment.id))
    let nextKey = InspectorRenderKey(ctx)
    guard displayed != comment || source != thread.suggestionSource || styleKey != nextKey else {
      return
    }
    (displayed, source, styleKey) = (comment, thread.suggestionSource, nextKey)
    body.content =
      comment.hidden
      ? ctx.prLabel("Comment hidden on GitHub.")
      : vCol(
        Space.extraSmall,
        PullRequestReviewBodyPart.split(comment.body).map {
          switch $0 {
          case .markdown(let text): MarkdownView(text).makeView(in: ctx)
          case .suggestion(let text): prSuggestionView(source: source, replacement: text, in: ctx)
          }
        })
  }
}
private final class RequestNewThread: NativeSlot {
  private let (heading, note, field) = (NativeSlot(), NativeSlot(), NativeSlot())
  func reset() { (field.content, heading.content, note.content) = (nil, nil, nil) }
  func show(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions, in ctx: NativeViewContext
  ) {
    if content == nil {
      let card = NativeStack(views: [heading, note, contentDivider(), field])
      ctx.prCard(card, stroke: .focus)
      content = card
      identify("pr-new-review-thread")
    }
    heading.content = header(state, actions: actions, in: ctx)
    let canPost = !state.isStale && (state.toAgent ? state.offersAgent : state.offersProvider)
    let noticeText: String? =
      state.isStale
      ? "The pull request changed. Your draft is saved; select its lines again before posting."
      : (canPost ? nil : "Your draft is saved. Commenting is currently unavailable.")
    note.content = noticeText.map { prPadded(ctx.prLabel($0)) }
    PullRequestCommentField(
      prompt: state.toAgent ? "Leave a comment for your agent" : "Leave a comment",
      text: state.body, isBusy: actions.isBusy, problem: state.problem,
      destination: state.toAgent
        ? .agent : .newThread(account: actions.account, providerName: actions.providerName),
      setText: { actions.setNewBody?($0) },
      post: canPost && (state.toAgent || actions.canPublishImmediately) ? actions.postNew : nil,
      postTitle: "Comment", cancel: actions.cancelNew, stageTitle: actions.stageTitle,
      stage: canPost && !state.toAgent ? actions.stage.map { action in { action(nil) } } : nil
    ).mount(in: field, context: ctx)
  }
  private func header(
    _ state: PullRequestNewThreadState, actions: PullRequestReviewActions, in ctx: NativeViewContext
  ) -> NativeView {
    let row = hRow(insets: .small)
    row.append(
      contentCaption(
        "Comment on \(state.lineLabel.lowercased())", symbol: "plus.bubble", in: ctx,
        color: .primaryText), share: 1)
    if let choose = actions.setNewToAgent, state.offersAgent {
      let enabled = ctx.setting(
        \.isEnabled, ctx.isEnabled && !actions.isBusy && state.offersProvider)
      let picker = ContentSegments(
        "Comment destination", labels: ["GitHub", "Agent"],
        selection: NativeValue({ state.toAgent ? 1 : 0 }, { choose($0 == 1) }), in: enabled)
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
  ) { (self.state, self.toggleEarlier, self.toggleViewed) = (state, toggleEarlier, toggleViewed) }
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
  private func row(compact: Bool, in ctx: NativeViewContext) -> NativeView {
    let line = hRow()
    if state.conversations > 0 {
      let view = contentCaption(String(state.conversations), symbol: "text.bubble", in: ctx)
      let label =
        state.conversations == 1 ? "1 conversation" : "\(state.conversations) conversations"
      view.explain(label)
      view.describeContent(label)
      line.append(view)
    }
    if !compact {
      let btn = contentCopy(state.path, label: "Copy path \(state.path)", in: ctx)
      btn.explain("Copy path")
      line.append(btn)
    }
    line.append(
      contentMenu("More actions for \(state.path)", in: ctx) { menu(compact: compact, in: ctx) })
    if state.offersViewed, let toggle = toggleViewed {
      line.append(
        vCol(
          Space.tiny, alignment: .end,
          [
            ctx.prCheck(
              "Viewed", isOn: state.viewed, label: "Viewed \(state.path)", toggle: toggle),
            state.changedSinceViewed
              ? contentCaption(
                "Changed since viewed", symbol: "exclamationmark.circle", in: ctx,
                color: ctx.tint(Theme.warning)) : nil,
          ]))
    }
    return line
  }
  private func menu(compact: Bool, in ctx: NativeViewContext) -> [TabMenuEntry] {
    var items: [TabMenuEntry] = []
    if state.hasEarlierComments, let toggle = toggleEarlier {
      items.append(
        .item(
          state.earlierCommentsShown ? "Hide earlier comments" : "Show earlier comments",
          run: toggle))
    }
    if compact { items.append(.item("Copy path") { Pasteboard.copy(state.path) }) }
    if let prev = state.previousPath {
      items.append(.item("Copy previous path") { Pasteboard.copy(prev) })
    }
    items.append(
      state.openURL.map { url in .item(state.openLabel) { ctx.openURL(url) } }
        ?? .item(state.openLabel, help: state.openUnavailable, enabled: false) {})
    return items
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
    let view = vCol(insets: .medium)
    update(view, in: context)
    return view.named("pr-unavailable-comments")
  }
  /// Rebuilds the groups for files that the current diff cannot display.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let stack = view as? NativeStack else { return }
    stack.reset()
    stack.append(
      context.prLabel(
        "Earlier conversations and unavailable diffs", weight: .medium, color: .primaryText))
    for group in groups {
      stack.append(
        NativeStack.spread(
          reviewText(group.path, font: context.font(.caption1), color: .secondaryText),
          [group.actions], insets: .init(top: Space.small)))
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
    (
      @MainActor (_ id: String, _ body: String, _ done: @escaping @MainActor (Bool) -> Void) -> Void
    )?
  /// Deletes the local comment with the given identifier.
  public var delete: (@MainActor (_ id: String) -> Void)?
  /// Whether a local comment mutation is in flight.
  public var isBusy = false
  /// Creates default empty local comment actions.
  public init() {}
}
struct PullRequestLocalCommentsView {
  let comments: [PullRequestLocalCommentState]
  let actions: PullRequestLocalCommentActions
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestCardList<RequestLocalCard>()
    update(view, in: context)
    return view
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? RequestCardList<RequestLocalCard>)?.show(comments, make: RequestLocalCard.init) {
      $0.show($1, actions: actions, in: context)
    }
  }
}
private final class RequestLocalCard: NativeSlot {
  private let (draft, observation) = (NativeValue<String?>.local(nil), NativeObservation())
  private let (header, body, commands) = (NativeSlot(), NativeSlot(), NativeSlot())
  func show(
    _ comment: PullRequestLocalCommentState, actions: PullRequestLocalCommentActions,
    in ctx: NativeViewContext
  ) {
    if content == nil {
      let col = vCol([header, body, commands], insets: .small)
      ctx.prCard(col)
      content = col
    }
    identify("pr-local-comment-\(comment.id)", label: "Local review comment")
    let enabled = ctx.isEnabled && !actions.isBusy
    observation.bind(
      { [draft] in draft.value != nil },
      update: { [weak self] editing in
        guard let self else { return }
        header.content = heading(comment, actions: actions, editing: editing, in: ctx)
        commands.isHidden = !editing || actions.edit == nil || !comment.canEdit
        if !commands.isHidden, let edit = actions.edit {
          if !(body.content is ContentField) {
            let editor = ContentField(
              "Edit local comment", text: draft.orEmpty(), lines: 1...8, in: ctx)
            body.content = editor
            editor.focusWhenShown()
          }
          commands.content = ObservedContent({ [draft] in draft.value?.trimmed.isEmpty != false }) {
            [draft] empty in
            let save = ctx.prAction("Save", enabled: enabled && !empty) {
              if let value = draft.value {
                edit(comment.id, value) { if $0, draft.value == value { draft.value = nil } }
              }
            }
            return hRow([save, ctx.prAction("Cancel", enabled: enabled) { draft.value = nil }])
          }
        } else {
          (body.content, commands.content) = (MarkdownView(comment.body).makeView(in: ctx), nil)
        }
      })
  }
  private func heading(
    _ comment: PullRequestLocalCommentState, actions: PullRequestLocalCommentActions, editing: Bool,
    in ctx: NativeViewContext
  ) -> NativeView {
    let parts =
      ["Local comment", comment.lineLabel] + (comment.earlier ? ["Earlier revision"] : [])
      + (comment.addressed ? ["Addressed"] : [])
    let enabled = ctx.isEnabled && !actions.isBusy
    let controls: [NativeView?] =
      comment.canEdit
      ? [
        actions.edit.map { _ in
          ctx.prIcon(
            "Edit local comment", "pencil", help: "Edit comment", enabled: enabled && !editing
          ) { [draft] in draft.value = comment.body }
        },
        actions.delete.map { remove in
          ctx.prIcon("Delete local comment", "trash", help: "Delete comment", enabled: enabled) {
            remove(comment.id)
          }
        },
      ] : []
    return NativeStack.spread(ctx.prCap(parts.joined(separator: " \u{00B7} ")), controls)
  }
}
