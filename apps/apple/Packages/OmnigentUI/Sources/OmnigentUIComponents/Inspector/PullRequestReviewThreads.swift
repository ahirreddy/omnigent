public import Foundation
import OmnigentCoreFFI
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
    row.append(
      contentLabel(comment.displayAuthor, font: context.font(.caption1, weight: .semibold)))
    if let date = comment.date {
      let time = contentLabel(
        Theme.relativeDate(date, now: .now), font: context.font(.caption1),
        color: .secondaryText)
      time.explain(date.formatted(date: .abbreviated, time: .shortened))
      row.append(time)
    }
    row.appendSpace()
    if let url = comment.pageURL {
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

// MARK: - PullRequestFileActions

/// What a changed file's header offers, as the web's `PullRequestFileActions` and
/// `PullRequestViewedToggle`.
nonisolated public struct PullRequestFileActionsState: Hashable, Sendable {
  /// The current path.
  public var path: String
  /// The old path of a renamed file.
  public var previousPath: String?
  /// "Open in GitHub".
  public var openLabel: String
  /// The file on the provider at the revision shown; `nil` explains why in
  /// ``openUnavailable``.
  public var openURL: URL?
  /// Why the file can't be opened.
  public var openUnavailable: String
  /// The file has earlier (outdated) comments to show or hide.
  public var hasEarlierComments = false
  /// Whether its earlier comments show.
  public var earlierCommentsShown = false
  /// Review conversations on the file.
  public var conversations = 0
  /// The Viewed mark shows.
  public var offersViewed = false
  /// Whether the file is viewed.
  public var viewed = false
  /// The file changed since it was viewed.
  public var changedSinceViewed = false

  /// Creates the state.
  public init(
    path: String, previousPath: String?, openLabel: String, openURL: URL?,
    openUnavailable: String
  ) {
    self.path = path
    self.previousPath = previousPath
    self.openLabel = openLabel
    self.openURL = openURL
    self.openUnavailable = openUnavailable
  }
}

/// A changed file's header controls: its conversation count, Copy path, a menu (earlier
/// comments, Copy path on a phone, Copy previous path, Open in the provider) and Viewed.
public struct PullRequestFileActionsView {
  private let state: PullRequestFileActionsState
  private let toggleEarlier: (@MainActor () -> Void)?
  private let toggleViewed: (@MainActor () -> Void)?

  /// Creates the controls.
  /// - Parameters:
  ///   - state: What they show.
  ///   - toggleEarlier: Shows or hides earlier comments.
  ///   - toggleViewed: Marks the file viewed or not.
  public init(
    state: PullRequestFileActionsState, toggleEarlier: (@MainActor () -> Void)?,
    toggleViewed: (@MainActor () -> Void)?
  ) {
    self.state = state
    self.toggleEarlier = toggleEarlier
    self.toggleViewed = toggleViewed
  }

  /// Creates the adaptive controls for a changed file.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestFileActions(frame: .zero)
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
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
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
      let group = NativeStack(spacing: Theme.Spacing.tiny, alignment: .end)
      let check = PullRequestCheckbox(
        title: "Viewed", isOn: state.viewed,
        accessibilityLabel: "Viewed \(state.path)", toggle: toggleViewed)
      group.append(check.makeView(in: context))
      if state.changedSinceViewed {
        group.append(
          contentCaption(
            "Changed since viewed", symbol: "exclamationmark.circle",
            in: context, color: Theme.warning.resolve(in: context)))
      }
      row.append(group)
    }
    return row
  }

  private func menu(compact: Bool, in context: NativeViewContext) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if state.hasEarlierComments, let toggleEarlier {
      entries.append(
        .action(
          .init(
            title: state.earlierCommentsShown
              ? "Hide earlier comments" : "Show earlier comments", run: toggleEarlier)))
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
    #if os(iOS)
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
    #endif
  }

  func refresh() {
    #if os(iOS)
      content = render?(traitCollection.horizontalSizeClass == .compact)
    #else
      content = render?(false)
    #endif
  }
}

/// "Earlier conversations and unavailable diffs": comments whose file the diff can't show,
/// grouped by path.
public struct PullRequestUnavailableCommentsView {
  private let groups: [PullRequestUnavailableComments]

  /// Creates the section.
  /// - Parameter groups: The comments, by file.
  public init(groups: [PullRequestUnavailableComments]) {
    self.groups = groups
  }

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
      contentLabel(
        "Earlier conversations and unavailable diffs",
        font: context.font(.callout, weight: .medium)))
    for group in groups {
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(top: Theme.Spacing.small), alignment: .center)
      row.append(
        reviewText(
          group.path, font: context.font(.caption1),
          color: .secondaryText), share: 1)
      if let actions = group.actions { row.append(actions) }
      stack.append(row)
      stack.append(group.comments)
    }
  }
}

/// A local review comment for the agent, as the web's `LocalReviewComment`: where it is, from
/// an earlier revision or addressed, its text, and edit and delete for its author.
nonisolated public struct PullRequestLocalCommentState: Hashable, Sendable, Identifiable {
  /// Id.
  public var id: String
  /// "New lines 3–5".
  public var lineLabel: String
  /// Written at another revision.
  public var earlier: Bool
  /// The agent addressed it.
  public var addressed: Bool
  /// Markdown.
  public var body: String
  /// The viewer may edit and delete it.
  public var canEdit: Bool

  /// Creates the state.
  public init(
    id: String, lineLabel: String, earlier: Bool, addressed: Bool, body: String, canEdit: Bool
  ) {
    self.id = id
    self.lineLabel = lineLabel
    self.earlier = earlier
    self.addressed = addressed
    self.body = body
    self.canEdit = canEdit
  }

  /// "Old lines 2–4", or "New line 7".
  public static func lineLabel(old: Bool, start: UInt64?, end: UInt64) -> String {
    "\(old ? "Old" : "New") lines \(start ?? end)\u{2013}\(end)"
  }
}

/// What local comments can do.
public struct PullRequestLocalCommentActions {
  /// Saves new text; answers whether it was saved.
  public var edit:
    (@MainActor (_ id: String, _ body: String, _ done: @escaping (Bool) -> Void) -> Void)?
  /// Deletes it.
  public var delete: (@MainActor (_ id: String) -> Void)?
  /// A change is in flight.
  public var isBusy = false

  /// No actions.
  public init() {}
}

/// The local comments under a line or a file header.
public struct PullRequestLocalCommentsView {
  private let comments: [PullRequestLocalCommentState]
  private let actions: PullRequestLocalCommentActions

  /// Creates the view.
  public init(comments: [PullRequestLocalCommentState], actions: PullRequestLocalCommentActions) {
    self.comments = comments
    self.actions = actions
  }

  /// Creates a list of local comments on the file.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = RequestCardList<RequestLocalCard>(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Refreshes comment cards and their actions as drafts change.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let cards = view as? RequestCardList<RequestLocalCard> else { return }
    cards.show(
      comments, make: { RequestLocalCard(frame: .zero) },
      update: { card, comment in
        card.show(comment, actions: actions, in: context)
      })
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
      column.backdrop = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.small)
      content = column
    }
    identify("pr-local-comment-\(comment.id)")
    describeContent("Local review comment")
    observation.bind { [draft] in
      draft.value != nil
    } update: { [weak self] editing in
      guard let self else { return }
      header.content = heading(comment, actions: actions, editing: editing, in: context)
      commands.isHidden = !editing || actions.edit == nil || !comment.canEdit
      if !commands.isHidden, let edit = actions.edit {
        let field = body.content as? ContentField
        let text = NativeValue(
          get: { [draft] in draft.value ?? "" }, set: { [draft] in draft.value = $0 })
        if field == nil {
          let editor = ContentField("Edit local comment", text: text, lines: 1...8, in: context)
          body.content = editor
          editor.focusWhenShown()
        }
        commands.content = ObservedContent(
          reading: { [draft] in
            draft.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
          },
          render: { [draft] empty in
            let save = ContentAction("Save", in: context) {
              guard let value = draft.value else { return }
              edit(comment.id, value) { saved in
                if saved, draft.value == value { draft.value = nil }
              }
            }
            save.isEnabled = context.isEnabled && !actions.isBusy && !empty
            let cancel = ContentAction("Cancel", in: context) { draft.value = nil }
            cancel.isEnabled = context.isEnabled && !actions.isBusy
            return NativeStack(.horizontal, spacing: Theme.Spacing.small, views: [save, cancel])
          })
      } else {
        body.content = MarkdownView(comment.body).makeView(in: context)
        commands.content = nil
      }
    }
  }

  private func heading(
    _ comment: PullRequestLocalCommentState, actions: PullRequestLocalCommentActions,
    editing: Bool, in context: NativeViewContext
  ) -> NativeView {
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(
      contentLabel(
        headerText(comment), font: context.font(.caption1),
        color: .secondaryText), share: 1)
    guard comment.canEdit else { return row }
    if actions.edit != nil {
      let edit = ContentAction(
        "Edit local comment", symbol: "pencil", iconOnly: true,
        in: context
      ) { [draft] in draft.value = comment.body }
      edit.explain("Edit comment")
      edit.isEnabled = context.isEnabled && !actions.isBusy && !editing
      row.append(edit)
    }
    if let remove = actions.delete {
      let delete = ContentAction(
        "Delete local comment", symbol: "trash", iconOnly: true,
        in: context
      ) { remove(comment.id) }
      delete.explain("Delete comment")
      delete.isEnabled = context.isEnabled && !actions.isBusy
      row.append(delete)
    }
    return row
  }

  private func headerText(_ comment: PullRequestLocalCommentState) -> String {
    var parts = ["Local comment", comment.lineLabel]
    if comment.earlier { parts.append("Earlier revision") }
    if comment.addressed { parts.append("Addressed") }
    return parts.joined(separator: " \u{00B7} ")
  }
}
