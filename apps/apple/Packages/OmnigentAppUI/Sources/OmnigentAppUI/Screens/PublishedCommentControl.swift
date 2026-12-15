import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The published comment’s counts and actions authorized by the host.
struct PublishedCommentControl {
  let panel: SessionPanelStore
  let target: PublishedCommentTarget
  let id: String
  let canEdit: Bool
  static func view(
    _ panel: SessionPanelStore, canEdit: Bool, thread: String?, id: String,
    in context: NativeViewContext = .init()
  )
    -> NativeView?
  {
    guard let target = panel.publishedComment(thread: thread, id: id) else { return nil }
    return Self(panel: panel, target: target, id: id, canEdit: canEdit).makeView(in: context)
  }

  private static let choices = [
    ("THUMBS_UP", "👍", "Thumbs up"), ("THUMBS_DOWN", "👎", "Thumbs down"),
    ("LAUGH", "😄", "Laugh"), ("HOORAY", "🎉", "Hooray"), ("CONFUSED", "😕", "Confused"),
    ("HEART", "❤️", "Heart"), ("ROCKET", "🚀", "Rocket"), ("EYES", "👀", "Eyes"),
  ]

  private var busy: Bool { panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite }

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 6)
    var environment = context
    environment.presentationAnchor = line
    environment.isEnabled = context.isEnabled && !busy
    for item in target.rights.reactions {
      guard let choice = Self.choices.first(where: { $0.0 == item.content }) else { continue }
      let label = contentLabel("\(choice.1) \(item.count)", font: context.font(.caption1))
      label.explain(choice.2)
      label.describeContent("\(choice.2), \(item.count)")
      line.append(label)
    }
    if canEdit && target.rights.canReact
      && (panel.servesPullRequestMethod("AddReaction")
        || panel.servesPullRequestMethod("RemoveReaction"))
    {
      line.append(contentMenu("React", symbol: "face.smiling", in: environment) { reactions })
    }
    if canEdit, target.rights.canEdit, panel.servesPullRequestMethod("EditComment") {
      line.append(
        ContentAction("Edit", in: environment) {
          environment.presentSheet(
            "Edit comment", size: CGSize(width: 460, height: 340), showsDone: false, content: editor
          )
        })
    }
    if canEdit, target.rights.canDelete, panel.servesPullRequestMethod("DeleteComment") {
      line.append(
        ContentAction("Delete", in: environment) {
          environment.confirm(
            "Delete this comment?",
            message: "This removes the published comment from the pull request.",
            accept: "Delete comment", destructive: true
          ) {
            Task { await panel.deletePublishedComment(target, id: id) }
          }
        })
    }
    return line
  }

  private var reactions: [TabMenuEntry] {
    Self.choices.compactMap { choice in
      let reacted = target.rights.reactions.first { $0.content == choice.0 }?.viewerReacted == true
      guard panel.servesPullRequestMethod(reacted ? "RemoveReaction" : "AddReaction") else {
        return nil
      }
      return .action(
        .init(title: "\(reacted ? "Remove" : "Add") \(choice.1) \(choice.2)") {
          Task {
            await panel.reactToPublishedComment(target, id: id, content: choice.0, add: !reacted)
          }
        })
    }
  }

  func editor(in context: NativeViewContext) -> NativeView {
    let draft = NativeValue.local(target.body)
    let field = PullRequestMarkdownField("Edit comment", text: draft, lines: 5...12, in: context)
    let controls = ObservedContent {
      let column = NativeStack(spacing: 12)
      let problem = reviewCommentProblem(body: draft.value)
      if let issue = problem ?? panel.editError?.message {
        column.append(contentLabel(issue, font: context.font(.body), color: .secondaryText))
      }
      let cancel = ContentAction("Cancel", in: context, action: context.dismiss)
      let save = ContentAction("Save changes", in: context) {
        let body = draft.value
        Task {
          if await panel.editPublishedComment(target, id: id, body: body) { context.dismiss() }
        }
      }
      save.isEnabled =
        !busy && problem == nil
        && !draft.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      column.append(NativeStack(.horizontal, spacing: 8, views: [cancel, save]))
      return column
    }
    return NativeScrollPane(
      content: NativeStack(
        spacing: 12, insets: .init(horizontal: 16, vertical: 16), views: [field, controls]))
  }
}
