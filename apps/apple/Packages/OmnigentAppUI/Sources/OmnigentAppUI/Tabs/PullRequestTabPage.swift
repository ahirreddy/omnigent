import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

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
struct PullRequestTabPage: View {
  let session: ServerSession
  let sessionID: String
  let url: String?
  let commit: String?
  let opener: ExternalURLOpener
  let open: @MainActor (String?) -> Void
  let openCommit: @MainActor (String) -> Void
  @State private var panel: SessionPanelStore?
  @State private var openedCommit = false

  var body: some View {
    Group {
      if let panel {
        PullRequestsPanel(
          state: PullRequestAdapter.state(panel), extras: extras(panel),
          open: { address in Task { _ = await opener.open(address) } },
          refresh: { Task { await panel.reloadPullRequests() } }, autoSelectSingle: false)
      } else {
        ProgressView()
      }
    }
    .task(id: sessionID) {
      let next = session.connection.makePanelStore(sessionID)
      panel = next
      if let url { await next?.showPullRequest(url) }
    }
    .onChange(of: panel?.commitsSupported, initial: true) {
      guard !openedCommit, let panel, panel.commitsSupported, let commit else { return }
      openedCommit = true
      panel.showPullRequestCommit(commit)
    }
    .accessibilityIdentifier("pull-request-tab")
  }

  private func extras(_ panel: SessionPanelStore) -> PullRequestPanelExtras {
    let canEdit = session.connection.conversation(sessionID)?.header?.readOnly == false
    var extras = PullRequestPanelSlots.extras(
      panel, canEdit: canEdit, openCommitInTab: openCommit, openStackMember: { open($0) })
    extras.actions.select = { open($0) }
    extras.actions.showList = { open(nil) }
    return extras
  }
}
