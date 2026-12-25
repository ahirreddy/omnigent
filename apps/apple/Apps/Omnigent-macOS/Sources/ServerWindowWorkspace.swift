import Foundation
import Observation
import OmnigentAppUI
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentStores
import OmnigentUIComponents

@Observable
final class ServerWindowWorkspace {
  @ObservationIgnored let tabRestoration = WindowTabRestoration()
  @ObservationIgnored var attached = false
  let composerFocus = MacWorkspaceComposerFocus()
  let sidebarVisibility: WindowSidebarVisibility
  var transcriptStyle = "" { didSet { if transcriptStyle != oldValue { styleDidChange?() } } }
  @ObservationIgnored var styleDidChange: (() -> Void)?
  var session: ServerSession?
  var selection: SidebarDestination? {
    get { tabRestoration.navigation.selection }
    set { tabRestoration.navigation.selection = newValue }
  }
  let settings = SettingsNavigator()
  let generalSettings = MacGeneralSettingsRetention()
  var showsCoreDebug = false
  init(defaults: UserDefaults) { sidebarVisibility = WindowSidebarVisibility(defaults: defaults) }
}

extension ServerWindowRoot {
  func serverSwitching(
    _ session: ServerSession, openSettingsAt: OpenSettingsDestinationAction
  ) -> ServerSwitching {
    ServerSwitching(
      servers: services.knownServers(), organizationServers: services.organizationServers(),
      switchTo: { if !Self.sameServer(id.serverURL, $0) { rebind(session, to: $0) } },
      addServer: { rebind(session, to: nil) },
      openSettings: {
        openSettingsAt(.server(url: session.connection.supervisedServerURL, pane: nil))
      })
  }
  static func title(_ session: ServerSession, boundTo serverURL: URL?) -> String {
    if let server = session.connection.connectedServer {
      return ExecutionContext.serverDisplayName(name: server.serverName, baseURL: server.baseUrl)
    }
    return serverURL.map {
      ExecutionContext.serverDisplayName(name: nil, baseURL: $0.absoluteString)
    } ?? "Omnigent"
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
    desktop.registry.windowDidClose = { [weak self] in self?.windowClosed($0) }
  }
  func restoreTabs(in id: UUID) {
    let owner = workspace(for: id)
    guard owner.attached, let session = owner.session else { return }
    owner.tabRestoration.start(
      session: session, context: tabContext(for: id, settings: owner.settings))
  }
}
