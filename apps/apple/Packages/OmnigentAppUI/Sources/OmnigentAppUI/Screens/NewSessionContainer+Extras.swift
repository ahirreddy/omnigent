public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Connects this Mac as a host for a server ("Use this machine"). The app sets it where the
/// edition can run the CLI; it returns a status line for the Connect a Host sheet.
public struct UseThisMachineAction: Sendable {
  private let run: @MainActor @Sendable (URL) async -> String?

  /// Creates the action.
  /// - Parameter run: Starts hosting for the server URL; returns a status line.
  public init(_ run: @escaping @MainActor @Sendable (URL) async -> String?) {
    self.run = run
  }

  /// Starts hosting for `serverURL`.
  @MainActor public func callAsFunction(_ serverURL: URL) async -> String? {
    await run(serverURL)
  }
}

extension NativeViewContext {
  /// Connects this Mac as a host; unavailable where the edition cannot.
  public var useThisMachine: UseThisMachineAction? {
    get { self[LocalHostKey.self] }
    set { self[LocalHostKey.self] = newValue }
  }

  private enum LocalHostKey: NativeContextKey {
    static let defaultValue: UseThisMachineAction? = nil
  }
}

extension NewSessionContainer {
  /// "Import your recent sessions" while the server has none: the Settings window's Import pane
  /// for this server, or the server's web import page where there is no Settings window.
  func importSessions(
    _ openURL: @escaping @MainActor (URL) -> Void, _ openSettingsAt: OpenSettingsDestinationAction?
  )
    -> (@MainActor () -> Void)?
  {
    let list = connection.sessionList
    guard list.isLoaded, list.sessionsByID.isEmpty else { return nil }
    if let openSettingsAt {
      let server = connection.supervisedServerURL ?? serverURLText
      return { openSettingsAt(.server(url: server, pane: .importSessions)) }
    }
    guard let url = URL(string: serverURLText)?.appending(path: "settings/import") else {
      return nil
    }
    return { openURL(url) }
  }

  func connectHostSheet(
    _ form: NewSessionForm, _ creation: CreationStore,
    _ local: (@MainActor () async -> String?)?, close: @escaping @MainActor () -> Void
  ) -> ConnectHostSheet {
    ConnectHostSheet(
      serverURL: serverURLText, useThisMachine: local,
      sshConnected: { id in
        Task {
          await form.reloadCatalog(creation)
          guard
            creation.catalog.value?.hosts.contains(where: { $0.hostId == id && $0.isAvailable })
              == true
          else { return }
          form.chooseHost(id, creation)
          close()
        }
      }, close: close)
  }

  /// The server URL a new host connects to.
  var serverURLText: String {
    connection.connectedServer?.baseUrl ?? ""
  }
}

extension NewSessionContainer {
  func presentSetup(_ creation: CreationStore) {
    guard let harness = form.setupHarness(creation),
      let store = local.harnessSetup ?? connection.harnessSetup()
    else { return }
    local.harnessSetup = store
    Task { await store.load() }
    let target = HarnessSetupTarget(harness: harness, hostID: form.selection.hostId)
    let screen = HarnessSetupContainer(store: store, target: target) { local.page?.dismissSheet() }
    local.page?.present(
      screen, id: target, title: "Set Up Harness", size: CGSize(width: 640, height: 560)
    ) { Task { await form.reloadCatalog(creation) } }
  }

  func presentAgent(_ creation: CreationStore) {
    guard let store = local.customAgents else { return }
    let screen = CreateAgentContainer(
      store: store, allowsImport: creation.catalog.value?.agentInstall == true,
      created: agentCreated(creation),
      drafted: { draft in
        local.page?.dismissSheet()
        form.adoptPendingAgent(draft)
      }, cancel: { local.page?.dismissSheet() })
    local.page?.present(
      screen, id: "create-agent", title: "Create Custom Agent",
      size: CGSize(width: 600, height: 600), onDismiss: {})
  }

  func importBundleFile(_ creation: CreationStore) {
    guard let context = local.page?.context else { return }
    importAgentBundle(in: context, store: local.customAgents) { agent in
      Task { await form.agentInstalled(agent, creation) }
    }
  }

  func presentHost(_ creation: CreationStore) {
    guard let context = local.page?.context else { return }
    var useThisMachine: (@MainActor () async -> String?)?
    if let use = context.useThisMachine, let url = URL(string: serverURLText) {
      useThisMachine = { await use(url) }
    }
    let sheet = connectHostSheet(form, creation, useThisMachine) { [weak local] in
      local?.hostSheet?.dismiss()
    }
    local.hostSheet = context.presentSheet(
      "Connect a Host", size: CGSize(width: 600, height: 540), showsDone: false,
      onDismiss: { [weak local, form] in
        local?.hostSheet = nil
        Task { await form.reloadCatalog(creation) }
      }, content: { sheet.makeView(in: $0) })
  }
}
