public import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentUIComponents
import SwiftUI
import os

/// Which remote browser connector this build uses, and whether the new-tab menus offer remote
/// tabs. The server offers them (`/v1/info.remote_browser`, on with its `agent_browser_devtools`
/// feature); a session's runner installs the browser on first use. Two user defaults (also launch
/// arguments such as `-OmnigentRemoteBrowser YES`) remain for development:
/// - `OmnigentRemoteBrowser`: offer remote tabs whatever the server says.
/// - `OmnigentRemoteBrowserFixture`: the in-process fixture host that plays recorded video, for
///   development, screenshots and UI tests.
public enum RemoteBrowserAvailability {
  /// The user default that offers remote browser tabs whatever the server says.
  public static let enabledDefault = "OmnigentRemoteBrowser"
  /// The user default that turns on the fixture host.
  public static let fixtureDefault = "OmnigentRemoteBrowserFixture"

  /// The connector for a connection: the fixture host when its default is on, else the core's.
  /// - Parameters:
  ///   - core: The connection's core.
  ///   - defaults: Where the switches are read.
  /// - Returns: The connector, or `nil` without a core.
  public static func connector(core: ClientCore?, defaults: UserDefaults = .standard)
    -> (any RemoteBrowserConnecting)?
  {
    if defaults.bool(forKey: fixtureDefault) { return FixtureRemoteBrowser.shared }
    guard let core else { return nil }
    return CoreRemoteBrowserConnector(core: core)
  }

  /// Whether a development default offers remote tabs without asking the server.
  /// - Parameter defaults: Where the switches are read.
  /// - Returns: `true` when either default is on.
  public static func forced(defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: enabledDefault) || defaults.bool(forKey: fixtureDefault)
  }
}

enum RemoteBrowserOffer { case available, disabled, unknown }

extension ServerSession {
  /// Asks the server whether it offers remote tabs, then reads the remote browser profiles of a
  /// session's machine for the new-tab menus.
  /// - Parameter sessionID: The session, or `nil` for none.
  func loadRemoteBrowserProfiles(_ sessionID: String?) async {
    _ = await refreshRemoteBrowserOffer()
    guard !Task.isCancelled, let sessionID, remoteBrowserLaunchIssue == nil else { return }
    await remoteBrowsers?.loadProfiles(sessionID: sessionID)
  }

  /// A failed read leaves the last confirmed capability intact.
  func refreshRemoteBrowserOffer() async -> RemoteBrowserOffer {
    guard let remoteBrowsers else { return .disabled }
    if remoteBrowsersForced { return remoteBrowsers.offered ? .available : .disabled }
    guard let core = connection.core, let server = connection.connectedServer else {
      return .unknown
    }
    do {
      let offered = try await core.remoteBrowsersOffered()
      guard !Task.isCancelled, connection.connectedServer == server else { return .unknown }
      remoteBrowserOfferAccount = server.accountId
      remoteBrowsers.offered = offered
      remoteBrowserUnavailable = !offered
      return offered ? .available : .disabled
    } catch {
      Logger(subsystem: "ai.omnigent.remote-browser", category: "tabs")
        .error(
          "Reading remote browser availability failed: \(String(describing: error), privacy: .public)"
        )
      return .unknown
    }
  }

  var remoteBrowserLaunchIssue: RemoteBrowserLaunchIssue? {
    guard let remoteBrowsers else { return .missingConnector }
    if connection.isOffline || connection.health.visibleDisruption != nil { return .offline }
    if let remoteBrowserOfferAccount,
      remoteBrowserOfferAccount != connection.connectedServer?.accountId
    {
      return .unconfirmed
    }
    if remoteBrowsers.offered { return nil }
    return remoteBrowserUnavailable ? .serverDisabled : .unconfirmed
  }
}

/// A remote browser tab: its live store once the server offers remote tabs and the session's
/// header gives the attach mode and host, or why there is none. An attached tab keeps working
/// whatever the server says later.
struct RemoteBrowserTabContainer: View {
  let session: ServerSession
  let tab: AppTab
  let sessionID: String
  let tabID: String
  /// Opens a new remote tab at a URL in place of this one.
  let reopen: @MainActor (String, RemoteBrowserTabRecord) -> Void
  /// Shows the session list, from the tab's page menu where it hides the navigation bar.
  let showSessions: @MainActor () -> Void
  /// The tab overview button for the tab's own toolbar (iPhone).
  let tabsButton: @MainActor () -> TabSwitcherButton

  @State private var store: RemoteBrowserStore?

  private var header: OmnigentCoreFFI.SessionHeader? {
    session.connection.openConversation(sessionID)?.header
  }

  var body: some View {
    Group {
      if session.remoteBrowsers == nil {
        ContentUnavailableView(
          "Remote Browser Unavailable", systemImage: TabKind.remoteBrowser.systemImage,
          description: Text("Remote browser tabs are turned off in this build."))
      } else if let store {
        RemoteBrowserTabView(
          store: store,
          reopen: { url in reopen(url, RemoteBrowserTabRecord(url: url, profile: store.profile)) },
          showSessions: showSessions, tabsButton: tabsButton)
      } else if session.remoteBrowserUnavailable {
        ContentUnavailableView(
          "Remote Browser Unavailable", systemImage: TabKind.remoteBrowser.systemImage,
          description: Text("This server doesn't offer remote browser tabs."))
      } else {
        LoadingCaption(title: "Opening the remote browser\u{2026}")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    // The header's arrival, not its level: a header may report no level at all.
    .onChange(of: header != nil, initial: true) { attach() }
    .onChange(of: session.remoteBrowsers?.offered == true) { attach() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("remote-browser-tab/\(sessionID)/\(tabID)")
  }

  /// Attaches once the server offers remote tabs and the session's header is known: owners
  /// attach for control, others to view. A store that already exists is reused either way.
  private func attach() {
    guard store == nil, let remote = session.remoteBrowsers else { return }
    if let existing = remote.existingStore(sessionID: sessionID, tabID: tabID) {
      store = existing
      return
    }
    guard remote.offered, let header else { return }
    let store = remote.store(sessionID: sessionID, tabID: tabID, record: Self.record(tab))
    remote.attach(
      store, mode: remoteBrowserMode(permissionLevel: header.permissionLevel),
      hostID: header.settings?.hostId)
    self.store = store
  }

  /// The tab's saved record, when it has a readable one.
  static func record(_ tab: AppTab) -> RemoteBrowserTabRecord? {
    guard let data = tab.browserState else { return nil }
    do {
      return try RemoteBrowserTabRecord(decoding: data)
    } catch {
      // A record from a newer build: show the tab without its last page.
      Logger(subsystem: "ai.omnigent.remote-browser", category: "tabs")
        .error("Unreadable remote tab record: \(String(describing: error), privacy: .public)")
      return nil
    }
  }
}

extension WindowTabs {
  /// A direct launch may add a tab; a UI action requires its original page.
  func openRemoteBrowser(
    in sessionID: String, profile: String, url: String? = nil, replacing requestedID: String?,
    requiring content: AppTabContent? = nil,
    encode: (RemoteBrowserTabRecord) throws -> Data = { try $0.encoded() }
  ) async {
    guard let remote = session.remoteBrowsers else { return }
    let group = groups.group(sessionID)
    let original = requestedID.flatMap(group.tab)
    if let content, original?.content != content { return }
    let id = original?.id
    let launch = UUID()
    guard group.beginRemoteBrowserLaunch(launch, for: id) else { return }
    defer { group.finishRemoteBrowserLaunch(id, matching: launch) }
    func report(_ message: String) {
      reportRemoteBrowserError(message, in: group, pageID: content == .newTab ? id : nil)
    }
    let server = session.connection.connectedServer
    if content == .newTab, let issue = session.remoteBrowserLaunchIssue {
      let error = await remoteBrowserAvailabilityError(issue)
      guard session.connection.connectedServer == server,
        group.ownsRemoteBrowserLaunch(launch, replacing: original)
      else { return }
      if let error {
        report(error)
        return
      }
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

  private func reportRemoteBrowserError(_ message: String, in group: TabStore, pageID: String?) {
    if let pageID {
      group.remoteBrowserLaunchErrors[pageID] = message
    } else {
      fail(message)
    }
  }

  private func remoteBrowserAvailabilityError(_ issue: RemoteBrowserLaunchIssue) async -> String? {
    guard issue == .unconfirmed || issue == .serverDisabled else { return issue.detail }
    switch await session.refreshRemoteBrowserOffer() {
    case .available: return nil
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
