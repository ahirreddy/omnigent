public import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Settings > Servers: the server settings of each signed-in server, with a server picker. Each
/// server's ``ServerSettingsStore`` lives while the Mac's Settings page (or the iPhone and iPad
/// Settings screen) shows it. Links and menus pick the server and pane through
/// ``SettingsNavigator``.
public struct ServerSettingsContainer {
  private let connections: @MainActor () -> [ConnectionStore]
  private let opener: ExternalURLOpener
  private let openSession: (@MainActor (URL, String) -> Void)?
  private let navigator: SettingsNavigator
  private let leadingSections: NativeView?
  var pushPane: (@MainActor (ServerSettingsPane) -> Void)?

  @Observable fileprivate final class Fields {
    var selected: String?
    var pane: ServerSettingsPane?
    var openFailure: String?
    var reload = 0
    @ObservationIgnored var stores: [SettingsSearchAccount: ServerSettingsStore] = [:]
  }

  private var fields = Fields()

  /// Creates the settings.
  /// - Parameters:
  ///   - connections: The signed-in connections, read when the settings appear.
  ///   - opener: Opens the server's web settings for browser-only sign-ins.
  ///   - navigator: Where links and menus ask for a server and pane.
  ///   - openSession: Opens a session of a server in a window (after Unarchive).
  ///   - leadingSections: The app's own rows above the server panes (iPhone and iPad).
  public init(
    connections: @escaping @MainActor () -> [ConnectionStore] = {
      SupervisionConnections.shared.connections
    },
    opener: ExternalURLOpener = .system, navigator: SettingsNavigator = SettingsNavigator(),
    openSession: (@MainActor (URL, String) -> Void)? = nil, leadingSections: NativeView? = nil
  ) {
    self.connections = connections
    self.opener = opener
    self.navigator = navigator
    self.openSession = openSession
    self.leadingSections = leadingSections
  }

  /// The selected server and its panes share the same stores while the page is mounted.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = Mounted(frame: .zero)
    update(view, in: context)
    return view
  }

  /// Updates the server panes while preserving edits to the mounted fields.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    guard let view = view as? Mounted else { return }
    var source = self
    source.fields = view.fields
    view.show(source, in: context)
  }

  private final class Mounted: NativeSlot {
    let fields = Fields()
    private let changes = NativeObservation()
    private var account: SettingsSearchAccount?
    #if os(iOS)
      var source: ServerSettingsView?
      weak var detail: NativeView?
      var pane: ServerSettingsPane?
    #endif

    func show(_ container: ServerSettingsContainer, in context: NativeViewContext) {
      changes.observe { [weak self] in
        guard let self else { return }
        let servers = container.connections()
        let connection = container.selectedConnection(servers)
        let account = SettingsSearchAccount(connection)
        let configuration = container.configuration(
          connection: connection, servers: servers, account: account, in: context)
        if let content, self.account == account {
          configuration.update(content, in: context)
        } else {
          self.account = account
          content = configuration.makeView(in: context)
        }
        #if os(iOS)
          self.source = configuration
          if let detail, let pane {
            configuration.updatePane(pane, view: detail, in: context)
          }
        #endif
      }
    }
  }

  #if os(iOS)
    /// A pushed page follows the root's server selection and all updates from the same store.
    static func pushed(
      _ pane: ServerSettingsPane, from root: NativeView, in context: NativeViewContext
    ) -> NativeView? {
      guard let root = root as? Mounted, let source = root.source else { return nil }
      let detail = source.makePane(pane, in: context)
      root.pane = pane
      root.detail = detail
      return detail
    }
  #endif

  private func selectedConnection(_ servers: [ConnectionStore]) -> ConnectionStore? {
    _ = fields.reload
    let ids = servers.compactMap(\.supervisedServerURL)
    if let request = navigator.takeServerRequest() {
      if let match = Self.server(request.url, in: ids), fields.selected != match {
        fields.selected = match
      }
      fields.pane = request.pane
    }
    if fields.selected.map(ids.contains) != true {
      let next = Self.server(navigator.settingsServerURL, in: ids) ?? ids.first
      if fields.selected != next { fields.selected = next }
    }
    let accounts = Set(servers.compactMap(SettingsSearchAccount.init))
    fields.stores = fields.stores.filter { accounts.contains($0.key) }
    return servers.first { $0.supervisedServerURL == fields.selected }
  }

  private struct AgentAccess: Equatable {
    let available: Bool
    let editable: Bool
  }

  private func configuration(
    connection: ConnectionStore?, servers: [ConnectionStore], account: SettingsSearchAccount?,
    in context: NativeViewContext
  ) -> ServerSettingsView {
    if let account {
      if fields.stores[account] == nil { fields.stores[account] = connection?.serverSettings() }
      if navigator.settingsServerURL != account.serverURL {
        navigator.settingsServerURL = account.serverURL
      }
    }
    let store = account.flatMap { fields.stores[$0] }
    if let account, let info = store?.info.value {
      navigator.recordServerPanes(ServerSettingsAdapter.panes(info), for: account)
    }
    var state = ServerSettingsAdapter.state(
      store, servers: servers.map(Self.choice),
      projects: connection?.sessionList.projects ?? [],
      advisor: connection?.pages?.feeds.advisor)
    if let failure = fields.openFailure { state.errorMessage = failure }
    let selected = NativeValue.constant(fields)
    return ServerSettingsView(
      state: state, selectedServer: selected.selected, selectedPane: selected.pane,
      actions: store.map { wiring($0, connection: connection).actions() }
        ?? ServerSettingsActions(),
      leadingSections: leadingSections, pushPane: pushPane,
      hostedPane: { pane in
        guard let connection else { return nil }
        switch pane {
        case .harnesses:
          return HarnessesSettingsView(connection: connection, navigator: navigator).makeView(
            in: context)
        case .customAgents:
          return ObservedContent(
            reading: {
              let info = store?.info.value
              return AgentAccess(
                available: info?.agentDetail == true, editable: info?.agentConfigEdit == true)
            },
            render: { access in
              CustomAgentsSettingsView(
                connection: connection, isSupported: access.available,
                canEdit: access.available && access.editable
              ).makeView(in: context)
            })
        default: return nil
        }
      })
  }

  private static func choice(_ connection: ConnectionStore) -> ServerChoice {
    let url = connection.supervisedServerURL ?? ""
    let name =
      connection.connectedServer?.serverName
      ?? URL(string: url)?.host(percentEncoded: false) ?? url
    return ServerChoice(id: url, name: name, url: url)
  }

  /// The signed-in server `url` names, ignoring case and a trailing slash.
  static func server(_ url: String?, in ids: [String]) -> String? {
    guard let url else { return nil }
    let key = ServerChoice.normalizedID(url)
    return ids.first { ServerChoice.normalizedID($0) == key }
  }

  private func wiring(_ store: ServerSettingsStore, connection: ConnectionStore?)
    -> ServerSettingsWiring
  {
    var open: (@MainActor (String) -> Void)?
    if let openSession, let selected = fields.selected, let url = URL(string: selected) {
      open = { openSession(url, $0) }
    }
    return ServerSettingsWiring(
      store: store, connection: connection, openSession: open,
      openWebSettings: { openWebSettings($0) }, signOut: { signOut($0) })
  }

  /// Signs the server's connection out and forgets its account, as the window's Sign Out does.
  private func signOut(_ connection: ConnectionStore) {
    #if os(iOS)
      if PhoneRelayPairingController.shared.disconnectPairedSession(connection) {
        fields.reload += 1
        return
      }
    #endif
    if let url = connection.supervisedServerURL {
      RememberedAccounts(defaults: .standard).forget(url)
    }
    Task {
      await connection.signOut()
      fields.reload += 1
    }
  }

  /// Opens the server's web settings page for `pane`: OAuth and provider sign-ins finish there,
  /// with the browser's own session.
  private func openWebSettings(_ pane: ServerSettingsPane) {
    let section = pane == .mcp ? "mcp" : "integrations"
    guard let selected = fields.selected, var url = URL(string: selected) else { return }
    url.append(path: "settings/\(section)")
    Task {
      fields.openFailure = await opener.open(url) ? nil : "Could not open \(url.absoluteString)."
    }
  }
}
