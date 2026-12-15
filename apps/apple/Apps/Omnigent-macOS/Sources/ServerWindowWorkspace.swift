import Foundation
import Observation
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents

/// The live workspace belonging to one server window across content-host replacements.
@Observable
final class ServerWindowWorkspace {
  @ObservationIgnored let tabRestoration = WindowTabRestoration()
  @ObservationIgnored var attached = false
  let composerFocus = MacWorkspaceComposerFocus()
  let sidebarVisibility: WindowSidebarVisibility
  /// Empty means to follow the device setting.
  var transcriptStyle = "" {
    didSet { if transcriptStyle != oldValue { styleDidChange?() } }
  }
  @ObservationIgnored var styleDidChange: (() -> Void)?
  var session: ServerSession?
  var selection: SidebarDestination? {
    get { tabRestoration.navigation.selection }
    set { tabRestoration.navigation.selection = newValue }
  }
  let settings = SettingsNavigator()
  let generalSettings = MacGeneralSettingsRetention()
  var showsCoreDebug = false

  init(defaults: UserDefaults) {
    sidebarVisibility = WindowSidebarVisibility(defaults: defaults)
  }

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

extension AppServices {
  func observeWorkspaceLifetime() {
    desktop.registry.windowDidAttach = { [weak self] id in
      guard let self else { return }
      workspace(for: id).attached = true
      restoreTabs(in: id)
    }
    desktop.registry.windowDidClose = { [weak self] instance in self?.windowClosed(instance) }
  }

  /// The window and its session may arrive in either order.
  func restoreTabs(in id: UUID) {
    let owner = workspace(for: id)
    guard owner.attached, let session = owner.session else { return }
    let context = tabContext(for: id, settings: owner.settings)
    owner.tabRestoration.start(session: session, context: context)
  }
}
