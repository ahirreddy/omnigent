import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension WindowTabs {
  func pullRequestLauncher(replacing id: String? = nil) -> (@MainActor () -> Void)? {
    guard let current = groups.currentSessionID,
      session.panel(of: current)?.usesHostPullRequests == true
    else { return nil }
    return { openPullRequest(in: current, url: nil, replacing: id) }
  }

  /// Reuses the session's existing list or detail tab, including after restoring a window.
  func openPullRequest(
    in sessionID: String, url: String?, commit: String? = nil, replacing id: String? = nil
  ) {
    let content = AppTabContent.pullRequest(sessionID: sessionID, url: url, commit: commit)
    let group = groups.group(sessionID)
    if let existing = group.tabs.first(where: { $0.content == content }) {
      if let id, group.tab(id)?.content == .newTab { group.close(id) }
      groups.show(.session(sessionID))
      groups.select(existing.id)
    } else {
      show(content, in: sessionID, replacing: id)
    }
  }
}

/// Each tab keeps its own selected PR, diff, and polling state.
struct PullRequestTabPage: PageAdapter {
  let session: ServerSession
  let sessionID: String
  let url: String?
  let commit: String?
  let opener: ExternalURLOpener
  let open: @MainActor (String?) -> Void
  let openCommit: @MainActor (String) -> Void
  var local = Local()

  final class Local {
    let panel = NativeValue<SessionPanelStore?>.local(nil)
    var openedCommit = false
  }

  private struct Selection: Hashable {
    let owner: ObjectIdentifier
    let sessionID: String
    let url: String?
    let commit: String?
  }

  var identity: AnyHashable {
    Selection(owner: ObjectIdentifier(session), sessionID: sessionID, url: url, commit: commit)
  }

  func render(in page: PageAdapterContent<Self>) {
    page.identify("pull-request-tab")
    page.load("panel", key: identity) {
      let next = local.panel.value ?? session.connection.makePanelStore(sessionID)
      if local.panel.value == nil { local.panel.value = next }
      if let url, next?.openPullRequest != url { await next?.showPullRequest(url) }
    }
    guard let panel = local.panel.value else {
      page.show(LoadingCaptionView(title: "Loading pull requests…"))
      return
    }
    if !local.openedCommit, panel.commitsSupported, let commit {
      local.openedCommit = true
      panel.showPullRequestCommit(commit)
    }
    page.show(
      PullRequestsPanel(
        state: PullRequestAdapter.state(panel), extras: extras(panel, in: page.context),
        open: { address in Task { _ = await opener.open(address) } },
        refresh: { Task { await panel.reloadPullRequests() } }, autoSelectSingle: false))
  }

  private func extras(_ panel: SessionPanelStore, in context: NativeViewContext)
    -> PullRequestPanelExtras
  {
    let canEdit = session.connection.conversation(sessionID)?.header?.readOnly == false
    var extras = PullRequestPanelSlots.extras(
      panel, canEdit: canEdit, openCommitInTab: openCommit, openStackMember: { open($0) },
      in: context)
    extras.actions.select = { open($0) }
    extras.actions.showList = { open(nil) }
    return extras
  }
}

extension PullRequestsPanel: PageContent {}
