public import Foundation
public import OmnigentCoreFFI
import OmnigentPlatform
public import OmnigentRemoteBrowser
import OmnigentStores
import OmnigentUIComponents
import os

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Which remote browser connector this build uses, and whether the new-tab menus offer remote
/// tabs. The server advertises a session Chrome stream or per-tab host in `/v1/info`.
/// Two user defaults (also launch arguments such as `-OmnigentRemoteBrowser YES`) remain for development:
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
  ///   - sandbox: Private viewer access through the paired or local Mac.
  ///   - defaults: Where the switches are read.
  /// - Returns: The connector, or `nil` without a core.
  public static func connector(
    core: ClientCore?, sandbox: (any SandboxChromeTransport)? = nil,
    defaults: UserDefaults = .standard
  )
    -> (any RemoteBrowserConnecting)?
  {
    if defaults.bool(forKey: fixtureDefault) { return FixtureRemoteBrowser.shared }
    guard let core else { return nil }
    return CoreRemoteBrowserConnector(core: core, sandbox: sandbox)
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
    guard !Task.isCancelled, let sessionID, remoteBrowsers?.backend == .hostedTab,
      remoteBrowserLaunchIssue == nil
    else { return }
    await remoteBrowsers?.loadProfiles(sessionID: sessionID)
  }

  /// A failed read leaves the last confirmed capability intact.
  func refreshRemoteBrowserOffer() async -> RemoteBrowserOffer {
    guard let remoteBrowsers else { return .disabled }
    if remoteBrowsersForced { return remoteBrowsers.offered ? .available : .disabled }
    guard let core = connection.core, let server = connection.connectedServer else {
      return .unknown
    }
    let generation = connection.signedInGeneration
    do {
      let backend = try await core.remoteBrowserBackend()
      guard !Task.isCancelled, connection.connectedServer == server,
        connection.signedInGeneration == generation
      else { return .unknown }
      let hosts: Set<String>
      if backend == nil, let sandboxChromeProvider {
        hosts = Set(try await core.sandboxChromeHostIds(provider: sandboxChromeProvider))
      } else {
        hosts = []
      }
      guard !Task.isCancelled, connection.connectedServer == server,
        connection.signedInGeneration == generation
      else { return .unknown }
      sandboxChromeHosts = hosts
      remoteBrowserOfferAccount = server.accountId
      remoteBrowsers.backend = backend
      remoteBrowserUnavailable = backend == nil
      return backend == nil && hosts.isEmpty ? .disabled : .available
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
    if remoteBrowsers.offered || (sandboxChromeProvider != nil && !sandboxChromeHosts.isEmpty) {
      return nil
    }
    return remoteBrowserUnavailable ? .serverDisabled : .unconfirmed
  }

  /// Prefer the workspace protocol. A direct sandbox session has its own local tab identity.
  func chromeTabID(in sessionID: String) -> String? {
    if remoteBrowsers?.backend == .chrome { return RemoteBrowserTabs.chromeTabID }
    guard remoteBrowsers?.backend == nil, sandboxChromeProvider != nil,
      remoteBrowserOfferAccount == connection.connectedServer?.accountId,
      let target = remoteBrowserTarget(in: sessionID, chrome: true), target.mode == .control,
      let hostID = target.hostID, sandboxChromeHosts.contains(hostID)
    else { return nil }
    return RemoteBrowserTabs.sandboxTabID
  }

  func remoteBrowserLaunchIssue(in sessionID: String) -> RemoteBrowserLaunchIssue? {
    if let issue = remoteBrowserLaunchIssue { return issue }
    if remoteBrowsers?.backend == nil && chromeTabID(in: sessionID) == nil {
      return .sandboxUnavailable
    }
    return nil
  }

  /// A restored Chrome tab may be visible before its conversation has opened.
  func remoteBrowserTarget(in sessionID: String, chrome: Bool) -> (
    mode: RemoteBrowserMode, hostID: String?
  )? {
    if let header = connection.openConversation(sessionID)?.header {
      let hostID =
        header.settings?.hostId
        ?? connection.sessionList.sessionWithoutActivity(sessionID)?.configuration?.hostId
      return (remoteBrowserMode(permissionLevel: header.permissionLevel), hostID)
    }
    guard chrome else { return nil }
    let summary = connection.sessionList.sessionWithoutActivity(sessionID)
    return (
      remoteBrowserMode(permissionLevel: summary?.permissionLevel), summary?.configuration?.hostId
    )
  }
}

/// A remote browser tab: its live store once the server offers remote tabs and the session's
/// header gives the attach mode and host, or why there is none. An attached tab keeps working
/// whatever the server says later.
struct RemoteBrowserTabContainer: PageAdapter {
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

  var local = AttachedBrowser()
  var identity: AnyHashable { TabPageOwner(session, sessionID, tabID) }

  final class AttachedBrowser {
    weak var view: BoundControl<RemoteTabContent>?
    var store: RemoteBrowserStore?
  }

  func render(in page: PageAdapterContent<Self>) {
    page.identify("remote-browser-tab/\(sessionID)/\(tabID)")
    if page.isVisible { attach() }
    if session.remoteBrowsers == nil {
      page.unavailable(
        "Remote Browser Unavailable", symbol: TabKind.remoteBrowser.systemImage,
        message: "Remote browser tabs are turned off in this build.")
    } else if let store = local.store {
      let screen = RemoteTabContent(
        store: store, reopen: reopen, showSessions: showSessions, switcher: tabsButton())
      if let view = local.view {
        view.apply(screen, in: page.context)
      } else {
        let view = screen.makeView(in: page.context)
        local.view = view
        page.show(view)
      }
    } else if RemoteBrowserTabs.isChromeTab(tabID),
      session.remoteBrowserTarget(in: sessionID, chrome: true)?.mode == .view
    {
      page.unavailable(
        "Chrome Unavailable", symbol: TabKind.remoteBrowser.systemImage,
        message: "Only the session owner can open Chrome.")
    } else if tabID == RemoteBrowserTabs.chromeTabID, session.remoteBrowsers?.backend == .hostedTab
    {
      page.unavailable(
        "Chrome Unavailable", symbol: TabKind.remoteBrowser.systemImage,
        message: "This server no longer offers session Chrome. Open a new Remote Browser tab.")
    } else if tabID == RemoteBrowserTabs.sandboxTabID, session.remoteBrowserOfferAccount != nil {
      page.unavailable(
        "Sandbox Chrome Unavailable", symbol: TabKind.remoteBrowser.systemImage,
        message:
          "Check that your sandbox is running and its CLI is installed on the Mac, then reopen Remote Chrome."
      )
    } else if session.remoteBrowserUnavailable {
      page.unavailable(
        "Remote Browser Unavailable", symbol: TabKind.remoteBrowser.systemImage,
        message: "This server doesn't offer remote browser tabs.")
    } else {
      page.show(LoadingCaptionView(title: "Opening the remote browser\u{2026}"))
    }
  }

  func stop() { local.view?.control.isTabVisible = false }

  /// Owners can control the remote tab. Others attach in view-only mode.
  private func attach() {
    guard local.store == nil, let remote = session.remoteBrowsers else { return }
    if let existing = remote.existingStore(sessionID: sessionID, tabID: tabID) {
      local.store = existing
      return
    }
    let chrome = RemoteBrowserTabs.isChromeTab(tabID)
    guard chrome ? session.chromeTabID(in: sessionID) == tabID : remote.offered,
      let target = session.remoteBrowserTarget(in: sessionID, chrome: chrome),
      !chrome || target.mode == .control
    else { return }
    let store = remote.store(sessionID: sessionID, tabID: tabID, record: Self.record(tab))
    remote.attach(store, mode: target.mode, hostID: target.hostID)
    local.store = store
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

struct RemoteTabContent: NativeControlConfiguration {
  typealias Control = RemoteBrowserTabController
  typealias Coordinator = Navigation
  let store: RemoteBrowserStore
  let reopen: @MainActor (String, RemoteBrowserTabRecord) -> Void
  let showSessions: @MainActor () -> Void
  let switcher: TabSwitcherButton

  final class Navigation {
    weak var tabs: NativeView?
    var reopen: (@MainActor (String, RemoteBrowserTabRecord) -> Void)?
    var showSessions: (@MainActor () -> Void)?
  }

  func makeCoordinator() -> Navigation { Navigation() }

  func makeControl(context: Context) -> RemoteBrowserTabController {
    let navigation = context.coordinator
    let button = switcher.makeView(in: context.environment)
    navigation.tabs = button
    return RemoteBrowserTabController(
      store: store,
      reopen: { [store] url in
        navigation.reopen?(url, RemoteBrowserTabRecord(url: url, profile: store.profile))
      },
      showSessions: { navigation.showSessions?() }, tabsButton: button)
  }

  func refresh(_ control: RemoteBrowserTabController, context: Context) {
    control.isTabVisible = !context.environment.isTabContentHidden
    let navigation = context.coordinator
    navigation.reopen = reopen
    navigation.showSessions = showSessions
    if let button = navigation.tabs { switcher.update(button, in: context.environment) }
  }
}
