import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Joining a queue must refer to the revision shown when the user asked to join it.
struct PullRequestMergeQueueControl {
  let panel: SessionPanelStore
  let canEdit: Bool

  func makeView(in context: NativeViewContext) -> NativeView {
    if panel.providerHandlesStackMerge, let url = panel.openPullRequest.flatMap(URL.init(string:)) {
      switch panel.pullRequestStack {
      case .idle, .loading: return status("Checking how it merges…", in: context)
      default: return ContentAction("Merge on GitHub", in: context) { context.openURL(url) }
      }
    }
    let enabled =
      context.isEnabled && panel.pendingEdit == nil && !panel.hasUnconfirmedPullRequestWrite
    let environment = context.setting(\.isEnabled, enabled)
    switch panel.mergeQueue {
    case .idle, .loading: return status("Checking the merge queue…", in: context)
    case .failed: return retry("The merge queue couldn’t be read.", in: environment)
    case .loaded(let queue):
      if queue.queued == true {
        let line = NativeStack(
          spacing: 6, views: [contentLabel(Self.membership(queue), font: context.font(.body))])
        if canEdit, panel.canLeaveMergeQueue, let url = panel.openPullRequest {
          line.append(
            ContentAction("Remove from Queue", in: environment) {
              Task { await panel.changeMergeQueue(on: url, addingHead: nil) }
            })
        }
        return line
      }
      if queue.enabled == true, queue.queued == false {
        if canEdit, panel.servesPullRequestMethod("EnqueuePullRequest") {
          return enqueue(in: environment)
        }
        return contentLabel("This branch uses a merge queue.", font: context.font(.body))
      }
      return retry("The host couldn’t confirm merge queue membership.", in: environment)
    }
  }

  private func enqueue(in context: NativeViewContext) -> NativeView {
    let add = ContentAction("Add to Merge Queue", in: context) {}
    add.isEnabled = context.isEnabled && panel.enqueueHead != nil
    add.invoke = { [weak add] in
      guard let request = panel.detail.value?.pullRequest, let head = panel.enqueueHead else {
        return
      }
      let base = request.baseRef ?? "the base branch"
      context.setting(\.presentationAnchor, add).confirm(
        "Add pull request #\(request.number) to the merge queue?",
        message: "The queue merges “\(request.title)” into \(base) once its requirements pass.",
        accept: "Add to Merge Queue"
      ) {
        Task { await panel.changeMergeQueue(on: request.url, addingHead: head) }
      }
    }
    return add
  }

  private func status(_ message: String, in context: NativeViewContext) -> NativeView {
    SizedContent(LoadingCaptionView(title: message), height: 60)
  }

  private func retry(_ message: String, in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: 6)
    line.append(contentLabel(message, font: context.font(.body)), share: 1)
    line.append(
      ContentAction("Check again", in: context) { Task { await panel.refreshMergeQueue() } })
    return line
  }

  static func membership(_ queue: PullRequestMergeQueue) -> String {
    let position = queue.position.map { "Position \($0)" }
    let state = queue.state?.replacingOccurrences(of: "_", with: " ").capitalized
    return ["In the merge queue", position, state].compactMap { $0 }.joined(separator: " · ")
  }
}
