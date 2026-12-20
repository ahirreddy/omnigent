import Foundation
import OmnigentCoreFFI
import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentUIComponents

extension WindowTabs {
  /// The picker explicitly supplies the owning session, even if another was last on screen.
  func openRemoteBrowserFromPicker(in sessionID: String) {
    groups.show(.session(sessionID))
    let id = groups.group(sessionID).open(.newTab).id
    let actions = newTabActions(replacing: id)
    if let open = actions.openRemoteBrowser {
      open(newTabState.remoteBrowserProfile)
    } else {
      actions.recoverRemoteBrowser?()
    }
  }

  /// A direct launch may add a tab; a UI action requires its original page.
  func openRemoteBrowser(
    in sessionID: String, profile: String, url: String? = nil, replacing requestedID: String?,
    requiring content: AppTabContent? = nil,
    encode: (RemoteBrowserTabRecord) throws -> Data = { try $0.encoded() }
  ) async {
    guard let remote = session.remoteBrowsers else { return }
    let group = groups.group(sessionID)
    let original = requestedID.flatMap(group.tab)
    let id = original?.id
    let launch = UUID()
    guard content == nil || original?.content == content,
      group.beginRemoteBrowserLaunch(launch, for: id)
    else { return }
    defer { group.finishRemoteBrowserLaunch(id, matching: launch) }
    func report(_ message: String) {
      reportRemoteBrowserError(message, in: group, pageID: content == .newTab ? id : nil)
    }
    let server = session.connection.connectedServer
    if content == .newTab, let issue = session.remoteBrowserLaunchIssue(in: sessionID) {
      let error = await remoteBrowserAvailabilityError(issue, in: sessionID)
      guard session.connection.connectedServer == server,
        group.ownsRemoteBrowserLaunch(launch, replacing: original)
      else { return }
      if let error {
        report(error)
        return
      }
    }
    if let chromeID = session.chromeTabID(in: sessionID) {
      openChrome(chromeID, in: sessionID, replacing: id, report: report)
      return
    }
    let opened = await remote.open(sessionID: sessionID, url: url, profile: profile)
    let canShow =
      session.connection.connectedServer == server
      && group.ownsRemoteBrowserLaunch(launch, replacing: original)
    guard let opened else {
      if canShow { report(remote.lastError ?? "The remote browser tab could not be created.") }
      return
    }
    if canShow {
      do {
        let state = try encode(opened.record)
        let content = AppTabContent.remoteBrowser(sessionID: sessionID, tabID: opened.tab.id)
        group.open(content, replacing: id, browserState: state)
        return
      } catch {
        report("The remote browser tab could not be saved: \(error)")
      }
    }
    await discardRemoteBrowser(sessionID: sessionID, tabID: opened.tab.id)
  }

  private func openChrome(
    _ chromeID: String, in sessionID: String, replacing id: String?,
    report: (String) -> Void
  ) {
    guard session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .control else {
      report("Only the session owner can open Chrome.")
      return
    }
    let content = AppTabContent.remoteBrowser(
      sessionID: sessionID, tabID: chromeID)
    groups.group(sessionID).open(content, replacing: id, browserState: nil)
  }

  private func reportRemoteBrowserError(_ message: String, in group: TabStore, pageID: String?) {
    if let pageID {
      group.remoteBrowserLaunchErrors[pageID] = message
    } else {
      fail(message)
    }
  }

  private func remoteBrowserAvailabilityError(
    _ issue: RemoteBrowserLaunchIssue, in sessionID: String
  ) async -> String? {
    guard issue == .unconfirmed || issue == .serverDisabled || issue == .sandboxUnavailable else {
      return issue.detail
    }
    switch await session.refreshRemoteBrowserOffer() {
    case .available: return session.remoteBrowserLaunchIssue(in: sessionID)?.detail
    case .disabled: return RemoteBrowserLaunchIssue.serverDisabled.detail
    case .unknown: return "Couldn’t check remote browser availability. Try Remote Browser again."
    }
  }

  private func discardRemoteBrowser(sessionID: String, tabID: String) async {
    do {
      try await session.remoteBrowsers?.close(sessionID: sessionID, tabID: tabID)
    } catch {
      fail("The unused remote browser tab could not be closed: \(error)")
    }
  }
}

extension TabStore {
  func beginRemoteBrowserLaunch(_ launch: UUID, for id: String?) -> Bool {
    guard let id else { return true }
    guard openingRemoteBrowsers[id] == nil else { return false }
    clearRemoteBrowserLaunchError(id)
    openingRemoteBrowsers[id] = launch
    return true
  }

  func ownsRemoteBrowserLaunch(_ launch: UUID, replacing original: AppTab?) -> Bool {
    guard let original else { return true }
    return openingRemoteBrowsers[original.id] == launch
      && tab(original.id)?.content == original.content
  }

  func finishRemoteBrowserLaunch(_ id: String?, matching launch: UUID? = nil) {
    guard let id, let current = openingRemoteBrowsers[id], launch == nil || launch == current else {
      return
    }
    openingRemoteBrowsers.removeValue(forKey: id)
  }

  func clearRemoteBrowserLaunchError(_ id: String) {
    if remoteBrowserLaunchErrors[id] != nil { remoteBrowserLaunchErrors.removeValue(forKey: id) }
  }
}
