import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Automatic merging is a separate, explicit change to the provider.
struct EnableAutoMergeControl: View {
  let panel: SessionPanelStore
  private struct Revision {
    let url: String
    let head: String
  }
  @State private var confirmedHead: Revision?

  var body: some View {
    if let options = panel.mergeOptions.value, let selected = options.defaultMethod,
      options.methods.contains(selected), let pullRequest = panel.detail.value?.pullRequest
    {
      Button("Enable auto-merge…") {
        confirmedHead = pullRequest.headSha.map { Revision(url: pullRequest.url, head: $0) }
      }
      .disabled(panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite)
      .confirmationDialog(
        "Turn on auto-merge for #\(pullRequest.number)?",
        isPresented: Binding(
          get: { confirmedHead != nil }, set: { if !$0 { confirmedHead = nil } }),
        titleVisibility: .visible, presenting: confirmedHead
      ) { head in
        ForEach(PullRequestPanelSlots.mergeMethods(options)) { choice in
          Button(choice.title) {
            let method: MergeMethod =
              switch choice.id {
              case "squash": .squash
              case "rebase": .rebase
              default: .merge
              }
            Task { await panel.enableAutoMerge(method, on: head.url, head: head.head) }
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "GitHub will merge this revision automatically after the branch’s requirements are met."
        )
      }
    } else {
      Color.clear.frame(width: 0, height: 0).task { await panel.loadMergeOptions() }
    }
  }
}
