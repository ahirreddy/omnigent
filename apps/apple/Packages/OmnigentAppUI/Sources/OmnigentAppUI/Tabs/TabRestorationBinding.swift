import Foundation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
public import OmnigentUIComponents

/// Restores one window's tabs when its authenticated account changes.
struct TabRestorationBinding {
  let session: ServerSession
  let context: TabWindowContext
  let restored: @MainActor (SidebarDestination?) -> Void

  struct Scope: Equatable {
    var server: String
    var viewerID: String
    var confirmedSingleUser: Bool
  }

  /// The connected server, or the one whose saved sessions show offline.
  var scope: Scope? {
    let connection = session.connection
    if let server = connection.connectedServer {
      return Scope(
        server: server.baseUrl, viewerID: server.userId,
        confirmedSingleUser: server.mode == .localSingleUser)
    }
    guard let server = connection.savedListServerURL, server == connection.shownServerURL,
      let viewer = connection.savedListViewerID
    else { return nil }
    return Scope(server: server, viewerID: viewer, confirmedSingleUser: false)
  }

  func bind(_ bound: inout Scope?) {
    // Offline and then connected to the same server keeps its tabs.
    guard let scope else {
      if session.connection.showsSessions {
        unbind()
        bound = nil
      }
      return
    }
    guard scope != bound else { return }
    let server = scope.server
    let viewer = scope.viewerID
    let tabs = session.tabs
    let browser = context.browser
    let window = context.window
    let persistence = context.persistence
    let remoteBrowsers = session.remoteBrowsers
    let adopted = persistence?.adoptSingleUserHistory(
      server: server, viewerID: viewer, confirmed: scope.confirmedSingleUser)
    if let old = bound, old.server == server, old.viewerID == viewer {
      if adopted == true { tabs.restoreUntouchedGroups() }
      bound = scope
      return
    }
    if let old = tabs.savedTabAccount, old.server != server || old.viewer != viewer {
      unbind()
    }
    tabs.savedTabAccount = (server, viewer)
    tabs.willClose = { tab in
      TabRestoration.closeRemoteTab(
        TabRestoration.closePage(of: tab, in: browser, persistence: persistence),
        in: remoteBrowsers, persistence: persistence)
    }
    tabs.pageInUse = { [weak browser] id in browser?.isPageShown(id, outside: window) ?? false }
    browser?.attach(window: window, tabs: tabs)
    browser?.attachDesignRequests(window: window, outbox: session.designOutbox)
    bound = scope
    restored(persistence.flatMap { register($0, for: scope) })
  }

  private func unbind() {
    let tabs = session.tabs
    guard let old = tabs.savedTabAccount else { return }
    tabs.onChange = nil
    tabs.shareTabs = nil
    tabs.loadSaved = nil
    tabs.onUnavailable = nil
    tabs.onListed = nil
    tabs.onRemove = nil
    context.persistence?.unregister(
      window: context.window, server: old.server, keepRecord: true, viewerID: old.viewer)
    tabs.reset()
    tabs.savedTabAccount = nil
  }

  private func register(_ persistence: TabPersistence, for scope: Scope) -> SidebarDestination? {
    let server = scope.server
    let viewer = scope.viewerID
    let tabs = session.tabs
    let browser = context.browser
    let window = context.window
    let remoteBrowsers = session.remoteBrowsers
    let saved = persistence.claim(window: window, server: server, viewerID: viewer)
    let connection = session.connection
    if let connected = connection.connectedServer, connected.baseUrl == server,
      connected.userId == viewer,
      connection.sessionList.isLoaded, !connection.isShowingSavedList, !connection.isOffline
    {
      persistence.reconcileUnavailable(
        connection.sessionList.sessionsByID.mapValues(\.isArchived), server: server,
        viewerID: viewer)
    }
    tabs.loadSaved = {
      persistence.savedTabs(session: $0, server: server, for: window, viewerID: viewer)
    }
    tabs.onUnavailable = {
      persistence.suspendSessions($0, window: window, server: server, viewerID: viewer)
    }
    tabs.onListed = { persistence.reconcileUnavailable($0, server: server, viewerID: viewer) }
    tabs.onRemove = { persistence.removeSessions($0, server: server, viewerID: viewer) }
    let session = session
    persistence.register(
      window: window, server: server, viewerID: viewer,
      snapshot: { try TabRestoration.state(tabs, session: session, browser: browser) },
      group: { sessionID in
        TabRestoration.groupState(sessionID, of: tabs, session: session, browser: browser)
      })
    let release: @MainActor (AppTab) -> Void = { [weak persistence] tab in
      if case .remoteBrowser(let sessionID, let tabID) = tab.content {
        remoteBrowsers?.detach(sessionID: sessionID, tabID: tabID)
      } else {
        _ = TabRestoration.closePage(of: tab, in: browser, persistence: persistence)
      }
    }
    persistence.connectTabs(
      tabs, window: window, server: server, viewerID: viewer, release: release)
    tabs.restoreUntouchedGroups()
    return saved
  }

}

extension ServerSession {
  /// Restores the saved tab page when navigation hasn't already selected a destination.
  public func restoreTabPage(
    _ saved: SidebarDestination?, current: SidebarDestination?, select: (SidebarDestination) -> Void
  ) {
    if current == nil, let saved { select(saved) }
    tabs.show(current ?? saved)
  }
}
