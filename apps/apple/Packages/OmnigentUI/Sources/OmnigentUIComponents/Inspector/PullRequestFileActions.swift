public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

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
