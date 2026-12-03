import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// The live workspace belonging to one server window across content-host replacements.
@Observable
final class ServerWindowWorkspace {
  let composerFocus = MacWorkspaceComposerFocus()
  var session: ServerSession?
  var selection: SidebarDestination?
  let settings = SettingsNavigator()
  var showsCoreDebug = false
}

extension ServerWindowRoot {
  /// The sidebar's server switcher: known servers, switching this window in place, connecting
  /// another server (the server picker) and Settings.
  /// - Parameters:
  ///   - session: The window's session.
  ///   - openSettingsAt: Opens Settings at a server's pane.
  /// - Returns: The switcher's contents and actions.
  func serverSwitching(
    _ session: ServerSession, openSettingsAt: OpenSettingsDestinationAction
  ) -> ServerSwitching {
    ServerSwitching(
      servers: services.knownServers(), organizationServers: services.organizationServers(),
      switchTo: { url in
        guard !Self.sameServer(id.serverURL, url) else { return }
        session.connection.disconnect()
        selection = nil
        id = id.rebound(to: url)
      },
      addServer: {
        session.connection.disconnect()
        selection = nil
        id = id.rebound(to: nil)
      },
      openSettings: {
        // This window's server, not the first signed-in one.
        openSettingsAt(.server(url: session.connection.supervisedServerURL, pane: nil))
      })
  }

  /// The server's display name ("This Mac" for a loopback server, never `127.0.0.1`).
  static func title(_ session: ServerSession, boundTo serverURL: URL?) -> String {
    if let server = session.connection.connectedServer {
      return ExecutionContext.serverDisplayName(name: server.serverName, baseURL: server.baseUrl)
    }
    guard let url = serverURL else { return "Omnigent" }
    return ExecutionContext.serverDisplayName(name: nil, baseURL: url.absoluteString)
  }

  var settings: SettingsNavigator { workspace.settings }

  var selection: SidebarDestination? {
    get { workspace.selection }
    nonmutating set { workspace.selection = newValue }
  }
}
