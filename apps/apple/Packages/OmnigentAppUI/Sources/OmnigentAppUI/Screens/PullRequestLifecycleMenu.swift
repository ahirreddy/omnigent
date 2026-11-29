import OmnigentCoreFFI
import OmnigentStores
import SwiftUI

/// The actions this session host offers for the currently displayed PR.
struct PullRequestLifecycleMenu: View {
  let panel: SessionPanelStore
  let canEdit: Bool
  let open: @MainActor (String) -> Void
  @State private var confirmation: Confirmation?

  private struct Confirmation {
    let change: PullRequestLifecycleChange
    let url: String
    let number: UInt64
  }

  @Environment(\.reviewTabID) private var tabID

  var body: some View {
    if canEdit, !panel.offeredLifecycleChanges.isEmpty,
      let pullRequest = panel.detail.value?.pullRequest
    {
      Menu("Pull request actions", systemImage: "ellipsis.circle") {
        ForEach(panel.offeredLifecycleChanges, id: \.self) { change in
          Button(Self.title(change), role: change == .close ? .destructive : nil) {
            confirmation = Confirmation(
              change: change, url: pullRequest.url, number: pullRequest.number)
          }
        }
      }
      .disabled(panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite)
      .alert(
        "Change pull request #\(confirmation?.number ?? 0)?",
        isPresented: Binding(
          get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
        presenting: confirmation
      ) { action in
        Button("Cancel", role: .cancel) {}
        Button(Self.title(action.change), role: action.change == .close ? .destructive : nil) {
          Task { await panel.changeLifecycle(action.change, on: action.url) }
        }
      } message: { action in
        Text(Self.explanation(action.change))
      }
    }
    if panel.offersPullRequestStack {
      Menu {
        stackContents
        Button("Refresh stack") { Task { await panel.refreshPullRequestStack() } }
      } label: {
        Label("Pull request stack", systemImage: "square.stack.3d.up")
      }
      .task(id: [
        panel.stackScope, panel.detail.value?.pullRequest?.headSha,
        panel.detail.value?.pullRequest?.baseSha, panel.detail.value?.pullRequest?.body,
      ]) { await panel.refreshPullRequestStack() }
      .preference(key: PullRequestTabCommandsPreference.self, value: stackCommands)
    }
  }

  private var stackCommands: [String: PullRequestTabCommands] {
    guard let tabID, let basis = panel.stackDiffBasis else { return [:] }
    return [
      tabID: .stack(
        StackDiffMenuCommand(panel: panel, basis: basis, selected: panel.stackDiffChoice))
    ]
  }

  @ViewBuilder private var stackContents: some View {
    switch panel.pullRequestStack {
    case .idle, .loading: Text("Loading stack…")
    case .failed(let error): Text(error.message)
    case .loaded(let stack):
      if let stack, stack.members.count > 1 || stack.partial {
        if stack.partial { Text("Some stack members are unavailable.") }
        ForEach(stack.members, id: \.url) { member in
          let current = member.url == panel.openPullRequest
          Button {
            if !current { open(member.url) }
          } label: {
            if current {
              Label("#\(member.number) \(member.title)", systemImage: "checkmark")
            } else {
              Text("#\(member.number) \(member.title)")
            }
          }
          .disabled(current)
        }
      } else {
        Text("No linked stack members")
      }
    }
  }

  static func title(_ change: PullRequestLifecycleChange) -> String {
    switch change {
    case .close: "Close pull request"
    case .reopen: "Reopen pull request"
    case .makeDraft: "Convert to draft"
    case .markReady: "Mark ready for review"
    }
  }

  private static func explanation(_ change: PullRequestLifecycleChange) -> String {
    switch change {
    case .close: "The provider will close this pull request without merging it."
    case .reopen: "The provider will reopen this pull request."
    case .makeDraft: "The provider will mark this pull request as a draft."
    case .markReady: "The provider will mark this draft as ready for review."
    }
  }
}
