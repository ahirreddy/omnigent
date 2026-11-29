import OmnigentCoreFFI
import OmnigentStores
import SwiftUI

/// The host's merge queue, including the revision the user chooses to enqueue.
struct PullRequestMergeQueueControl: View {
  let panel: SessionPanelStore
  let canEdit: Bool
  @State private var confirmation: Confirmation?

  private struct Confirmation {
    let url: String
    let head: String
    let number: UInt64
    let title: String
    let base: String
  }

  var body: some View {
    if panel.providerHandlesStackMerge, let url = panel.openPullRequest.flatMap(URL.init(string:)) {
      switch panel.pullRequestStack {
      case .idle, .loading: ProgressView("Checking how it merges…").controlSize(.small)
      default: Link("Merge on GitHub", destination: url)
      }
    } else {
      queueControl
    }
  }

  private var queueControl: some View {
    VStack(alignment: .leading, spacing: 6) {
      switch panel.mergeQueue {
      case .idle, .loading: ProgressView("Checking the merge queue…").controlSize(.small)
      case .failed: retry("The merge queue couldn’t be read.")
      case .loaded(let queue):
        if queue.queued == true {
          Text(Self.membership(queue))
          if canEdit, panel.canLeaveMergeQueue, let url = panel.openPullRequest {
            Button("Remove from Queue") {
              Task { await panel.changeMergeQueue(on: url, addingHead: nil) }
            }
          }
        } else if queue.enabled == true, queue.queued == false {
          if canEdit, panel.servesPullRequestMethod("EnqueuePullRequest") {
            Button("Add to Merge Queue") {
              if let pullRequest = panel.detail.value?.pullRequest, let head = panel.enqueueHead {
                confirmation = Confirmation(
                  url: pullRequest.url, head: head, number: pullRequest.number,
                  title: pullRequest.title,
                  base: pullRequest.baseRef ?? "the base branch")
              }
            }.disabled(panel.enqueueHead == nil)
          } else {
            Text("This branch uses a merge queue.")
          }
        } else {
          retry("The host couldn’t confirm merge queue membership.")
        }
      }
    }
    .disabled(panel.pendingEdit != nil || panel.hasUnconfirmedPullRequestWrite)
    .confirmationDialog(
      "Add pull request #\(confirmation?.number ?? 0) to the merge queue?",
      isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
      titleVisibility: .visible, presenting: confirmation
    ) { chosen in
      Button("Add to Merge Queue") {
        Task { await panel.changeMergeQueue(on: chosen.url, addingHead: chosen.head) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { chosen in
      Text("The queue merges “\(chosen.title)” into \(chosen.base) once its requirements pass.")
    }
  }

  private func retry(_ message: String) -> some View {
    HStack {
      Text(message)
      Button("Check again") { Task { await panel.refreshMergeQueue() } }
    }
  }

  static func membership(_ queue: PullRequestMergeQueue) -> String {
    let position = queue.position.map { "Position \($0)" }
    let state = queue.state?.replacingOccurrences(of: "_", with: " ").capitalized
    return ["In the merge queue", position, state].compactMap { $0 }.joined(separator: " · ")
  }
}
