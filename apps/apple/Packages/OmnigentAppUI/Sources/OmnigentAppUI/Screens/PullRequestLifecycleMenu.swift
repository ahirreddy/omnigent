import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The actions this session host offers for the currently displayed PR.
struct PullRequestLifecycleMenu {
  let panel: SessionPanelStore
  let canEdit: Bool
  let open: @MainActor (String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let bar = NativeStack(.horizontal, spacing: 6)
    var environment = context
    environment.presentationAnchor = bar
    if canEdit, !panel.offeredLifecycleChanges.isEmpty,
      let pullRequest = panel.detail.value?.pullRequest
    {
      let button = contentMenu("Pull request actions", symbol: "ellipsis.circle", in: environment) {
        panel.offeredLifecycleChanges.map { change in
          .action(
            .init(title: Self.title(change), symbol: change == .close ? "xmark" : nil) {
              environment.confirm(
                "Change pull request #\(pullRequest.number)?", message: Self.explanation(change),
                accept: Self.title(change), destructive: change == .close
              ) {
                Task { await panel.changeLifecycle(change, on: pullRequest.url) }
              }
            })
        }
      }
      button.isEnabled =
        context.isEnabled && panel.pendingEdit == nil && !panel.hasUnconfirmedPullRequestWrite
      bar.append(button)
    }
    if panel.offersPullRequestStack {
      let stack = contentMenu("Pull request stack", symbol: "square.stack.3d.up", in: context) {
        stackContents
      }
      bar.append(stack)
    }
    let commands = panel.stackDiffBasis.map { basis in
      PullRequestTabCommands.stack(
        StackDiffMenuCommand(panel: panel, basis: basis, selected: panel.stackDiffChoice))
    }
    let anchor = ReviewMenuAnchor(bar, menu: commands, in: context)
    if panel.offersPullRequestStack {
      anchor.onAttach = {
        let revision = panel.detail.value?.pullRequest
        let key = [panel.stackScope, revision?.headSha, revision?.baseSha, revision?.body]
        if let registry = context.reviewMenuSources, let tab = context.reviewTabID {
          guard registry.needsStack(tab: tab, revision: key) else { return }
        } else if panel.pullRequestStack != .idle {
          return
        }
        Task { await panel.refreshPullRequestStack() }
      }
    }
    return anchor
  }

  private var stackContents: [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    func note(_ text: String) {
      entries.append(.action(.init(title: text, enabled: false) {}))
    }
    switch panel.pullRequestStack {
    case .idle, .loading: note("Loading stack…")
    case .failed(let error): note(error.message)
    case .loaded(let stack):
      if let stack, stack.members.count > 1 || stack.partial {
        if stack.partial { note("Some stack members are unavailable.") }
        for member in stack.members {
          let current = member.url == panel.openPullRequest
          entries.append(
            .action(
              .init(
                title: "#\(member.number) \(member.title)",
                symbol: current ? "checkmark" : nil, enabled: !current
              ) { if !current { open(member.url) } }))
        }
      } else {
        note("No linked stack members")
      }
    }
    entries.append(.divider)
    entries.append(
      .action(
        .init(title: "Refresh stack", symbol: "arrow.clockwise") {
          Task { await panel.refreshPullRequestStack() }
        }))
    return entries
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
