import Foundation
import OmnigentCoreFFI
public import OmnigentStores
public import OmnigentUIComponents

/// Scope the result index to the connected account and its live connection.
struct SettingsSearchAccount: Hashable {
  let serverURL: String
  private let accountID: String
  private let connectionID: ObjectIdentifier

  init?(_ connection: ConnectionStore?) {
    guard let connection, let server = connection.connectedServer else { return nil }
    serverURL = server.baseUrl
    accountID = server.accountId
    connectionID = ObjectIdentifier(connection)
  }
}

extension SettingsNavigator {
  func recordServerPanes(_ panes: [ServerSettingsPane], for account: SettingsSearchAccount) {
    settingsServerURL = account.serverURL
    indexedSettingsAccount = account
    recordServerPanes(panes)
  }
}

extension ServerSettingsContainer {
  private static func searchConnection(
    _ choices: [ConnectionStore], navigator: SettingsNavigator
  ) -> ConnectionStore? {
    let signedIn = choices.filter(\.isSignedIn)
    return signedIn.first { $0.connectedServer?.baseUrl == navigator.settingsServerURL }
      ?? signedIn.first
  }

  /// The selected signed-in server a search result opens.
  public static func searchServerURL(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> String? {
    searchConnection(connections, navigator: navigator)?.connectedServer?.baseUrl
  }

  /// The selected account's panes, with universally available panes while its read is pending.
  public static func searchablePanes(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> [ServerSettingsPane] {
    guard let account = SettingsSearchAccount(searchConnection(connections, navigator: navigator))
    else { return [] }
    return account == navigator.indexedSettingsAccount
      ? navigator.serverPanes : ServerSettingsAdapter.panes(nil)
  }

  /// Reads the selected account's capabilities and permissions when a new Settings search begins.
  public static func loadSearchPanes(
    navigator: SettingsNavigator,
    connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) async {
    let selected = searchConnection(connections, navigator: navigator)
    guard let account = SettingsSearchAccount(selected), let store = selected?.serverSettings()
    else { return }
    await store.loadInfo()
    guard !Task.isCancelled, let info = store.info.value,
      SettingsSearchAccount(searchConnection(connections, navigator: navigator)) == account
    else { return }
    navigator.recordServerPanes(ServerSettingsAdapter.panes(info), for: account)
  }
}
