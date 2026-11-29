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

extension ServerSession {
  /// Asks the server whether it offers remote tabs, then reads the remote browser profiles of a
  /// session's machine for the new-tab menus.
  /// - Parameter sessionID: The session, or `nil` for none.
  func loadRemoteBrowserProfiles(_ sessionID: String?) async {
    guard let remoteBrowsers else { return }
    if !remoteBrowsersForced, let core = connection.core {
      do {
        let offered = try await core.remoteBrowsersOffered()
        guard !Task.isCancelled else { return }
        remoteBrowsers.offered = offered
        remoteBrowserUnavailable = !offered
      } catch {
        // Keep the last answer: a failed read says nothing about the feature.
        Logger(subsystem: "ai.omnigent.remote-browser", category: "tabs")
          .error(
            "Reading remote browser availability failed: \(String(describing: error), privacy: .public)"
          )
      }
    }
    guard let sessionID, remoteBrowsers.offered else { return }
    await remoteBrowsers.loadProfiles(sessionID: sessionID)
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
      } else if session.remoteBrowsers?.offered != true {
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
