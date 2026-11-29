import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// The published comment’s counts and actions authorized by the host.
struct PublishedCommentControl: View {
  let panel: SessionPanelStore
  let target: PublishedCommentTarget
  let id: String
  let canEdit: Bool
  @State private var editing: PublishedCommentTarget?
  @State private var removing: PublishedCommentTarget?
  @State private var bodyDraft = ""
  @State private var selection: TextSelection?

  static func view(_ panel: SessionPanelStore, canEdit: Bool, thread: String?, id: String)
    -> AnyView?
  {
    guard let target = panel.publishedComment(thread: thread, id: id) else { return nil }
    return AnyView(Self(panel: panel, target: target, id: id, canEdit: canEdit))
  }

  private static let choices = [
    ("THUMBS_UP", "👍", "Thumbs up"), ("THUMBS_DOWN", "👎", "Thumbs down"),
    ("LAUGH", "😄", "Laugh"), ("HOORAY", "🎉", "Hooray"), ("CONFUSED", "😕", "Confused"),
    ("HEART", "❤️", "Heart"), ("ROCKET", "🚀", "Rocket"), ("EYES", "👀", "Eyes"),
  ]

  var body: some View {
    HStack {
      ForEach(target.rights.reactions, id: \.content) { item in
        if let choice = Self.choices.first(where: { $0.0 == item.content }) {
          Text("\(choice.1) \(item.count)").help(choice.2)
        }
      }
      if canEdit && target.rights.canReact
        && (panel.servesPullRequestMethod("AddReaction")
          || panel.servesPullRequestMethod("RemoveReaction"))
      {
        Menu("React", systemImage: "face.smiling") {
          ForEach(Self.choices, id: \.0) { choice in
            let reacted =
              target.rights.reactions.first { $0.content == choice.0 }?.viewerReacted == true
            if panel.servesPullRequestMethod(reacted ? "RemoveReaction" : "AddReaction") {
              Button("\(reacted ? "Remove" : "Add") \(choice.1) \(choice.2)") {
                Task {
                  await panel.reactToPublishedComment(
                    target, id: id, content: choice.0, add: !reacted)
                }
              }
            }
          }
        }
      }
      if canEdit, target.rights.canEdit, panel.servesPullRequestMethod("EditComment") {
        Button("Edit") {
          editing = target
          bodyDraft = target.body
        }
      }
      if canEdit, target.rights.canDelete, panel.servesPullRequestMethod("DeleteComment") {
        Button("Delete", role: .destructive) { removing = target }
      }
    }
    .controlSize(.small)
    .disabled(panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite)
    .sheet(isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
      if let original = editing {
        VStack(alignment: .leading, spacing: 12) {
          Text("Edit comment").font(.headline)
          TextEditor(text: $bodyDraft, selection: $selection)
            .frame(minHeight: 100)
            .pullRequestCompletions(text: $bodyDraft, selection: $selection)
          if let problem = reviewCommentProblem(body: bodyDraft) ?? panel.editError?.message {
            Text(problem).foregroundStyle(.secondary)
          }
          HStack {
            Button("Cancel") { editing = nil }
            Button("Save changes") {
              Task {
                if await panel.editPublishedComment(original, id: id, body: bodyDraft) {
                  editing = nil
                }
              }
            }.disabled(
              bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || reviewCommentProblem(body: bodyDraft) != nil || panel.pendingEdit != nil
                || panel.hasUnconfirmedPullRequestWrite)
          }
        }.padding().frame(minWidth: 340)
      }
    }
    .alert(
      "Delete this comment?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { chosen in
      Button("Cancel", role: .cancel) {}
      Button("Delete comment", role: .destructive) {
        Task { await panel.deletePublishedComment(chosen, id: id) }
      }
    } message: { _ in
      Text("This removes the published comment from the pull request.")
    }
  }
}
