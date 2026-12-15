import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Capture the exact revision when the user opens the menu, even if the branch then changes.
struct EnableAutoMergeControl {
  let panel: SessionPanelStore

  func makeView(in context: NativeViewContext) -> NativeView {
    let row = NativeSlot()
    guard let options = panel.mergeOptions.value, let selected = options.defaultMethod,
      options.methods.contains(selected), let pullRequest = panel.detail.value?.pullRequest
    else {
      if panel.mergeOptions == .idle {
        row.attachmentDidChange = { [weak row] attached in
          guard attached else { return }
          row?.attachmentDidChange = nil
          Task { await panel.loadMergeOptions() }
        }
      }
      return row
    }
    var environment = context
    environment.presentationAnchor = row
    let button = contentMenu("Enable auto-merge…", symbol: nil, iconOnly: false, in: environment) {
      PullRequestPanelSlots.mergeMethods(options).map { choice in
        .action(
          .init(title: choice.title) {
            guard let head = pullRequest.headSha,
              let method = PullRequestPanelSlots.mergeMethod(choice.id)
            else { return }
            environment.confirm(
              "Turn on auto-merge for #\(pullRequest.number)?",
              message:
                "GitHub will merge this revision automatically after the branch’s requirements are met.",
              accept: choice.title
            ) {
              Task { await panel.enableAutoMerge(method, on: pullRequest.url, head: head) }
            }
          })
      }
    }
    button.isEnabled =
      context.isEnabled && pullRequest.headSha != nil && panel.pendingEdit == nil
      && !panel.hasUnconfirmedPullRequestWrite
    row.content = button
    return row
  }
}
