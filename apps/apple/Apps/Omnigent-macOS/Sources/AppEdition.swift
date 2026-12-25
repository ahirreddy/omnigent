import AppKit
import Foundation
import OmnigentAppUI
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentDesktop
import OmnigentPlatform
import OmnigentTerminalUI
import OmnigentUIComponents

#if OMNIGENT_CHROMIUM
  import OmnigentBrowserChromium
#endif

enum AppEdition: Sendable {
  case developerID
  case appStore
  var displayName: String { self == .developerID ? "Developer ID" : "Mac App Store" }
  var localServerCapability: LocalServerCapability {
    self == .developerID ? .available : .unavailable(.appSandbox)
  }
  #if OMNIGENT_CHROMIUM
    static var current: Self { .developerID }
    static func makeBrowserProvider(
      browserDirectory: URL = BrowserEnvironment.standardDirectory
    ) -> DefaultBrowserEngineProvider {
      .withChromium(
        configuration: ChromiumConfiguration.standard().withAgentDevTools()
          .withExtensions(from: browserDirectory))
    }
    static func extensionStore(browserDirectory: URL) -> BrowserExtensionStore? {
      BrowserExtensionStore(directory: browserDirectory)
    }
    static func agentDevToolsGate(_ provider: any BrowserEngineProvider)
      throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
    { try provider.engine(for: .chromium) as? any BrowserAgentDevToolsGate }
  #else
    static var current: Self { .appStore }
    static func makeBrowserProvider(
      browserDirectory: URL = BrowserEnvironment.standardDirectory
    ) -> DefaultBrowserEngineProvider { DefaultBrowserEngineProvider() }
    static func extensionStore(browserDirectory: URL) -> BrowserExtensionStore? { nil }
    static func agentDevToolsGate(_ provider: any BrowserEngineProvider)
      throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
    { nil }
  #endif
}

extension LocalServerManager {
  var useThisMachine: UseThisMachineAction? {
    guard capability.isAvailable else { return nil }
    return UseThisMachineAction { url in
      await self.startHost(serverURL: url)
      return self.host.summary
    }
  }
}

extension NativeViewContext {
  mutating func remoteHostLaunching(available: Bool, browser: BrowserEnvironment) {
    guard available else {
      (remoteHostProviderSource, sshHostConnector) = (nil, nil)
      return
    }
    remoteHostProviderSource = RemoteHostProviderSource {
      guard let launcher = try RemoteHostLauncher.load() else { return nil }
      let known = try launcher.knownInstanceMap(
        allowingFailure: launcher.management?.inventory?.aliasDiscovery != nil)
      return RemoteHostProvider(
        name: launcher.name, instanceTypes: launcher.instanceTypes, knownInstances: known,
        supportsNames: launcher.instanceNaming != nil,
        canRestart: launcher.management?.stopArguments.isEmpty == false,
        extensionModes: launcher.management?.extensionModes ?? [], live: launcher.liveInventory
      ) { operation, name, server, event in
        let surface = try TerminalSurfaceController(
          localScript: try launcher.script(for: operation, name: name, server: server)
        ) { update in
          switch update {
          case .title(let title):
            if let host = RemoteHostLauncher.hostname(fromTerminalTitle: title) {
              event(.hostname(host))
            }
          case .exited(let code): event(.exited(code))
          }
        }
        return HostOperationTerminal(surface: surface, browser: browser)
      }
    }
    sshHostConnector = SSHHostConnector(
      management: { TrustedSSHHostsView(hosts: .shared, browser: browser, server: $0).makeView() },
      connect: { name, server, completion in
        let connection = try SSHHostConnection(
          destination: name, server: server,
          installer: Bundle.main.url(forResource: "install_oss", withExtension: "sh"))
        let finish: @MainActor () -> Void = { Task { await connection.finish() } }
        do {
          let surface = try TerminalSurfaceController(
            localScript: try connection.terminalCommand()
          ) { event in
            guard case .exited(let code) = event else { return }
            if code == 0 {
              let host = connection.confirmedHost()
              if let host {
                TrustedSSHHosts.shared.record(
                  server: server, hostID: host, destination: connection.destination)
              }
              completion(.connected(host))
            } else {
              completion(
                .failure(
                  "SSH setup ended before the host was confirmed. See the terminal for details."))
            }
            finish()
          }
          return SSHHostTerminal(
            content: HostOperationTerminal(surface: surface, browser: browser, ssh: connection),
            cancel: finish)
        } catch {
          finish()
          throw error
        }
      })
  }
}

private final class HostOperationTerminal: NativeLayoutView {
  private let (terminal, browser, ssh):
    (
      SessionTerminalView, BrowserEnvironment, SSHHostConnection?
    )
  private var page: BrowserTabController?
  init(
    surface: TerminalSurfaceController, browser: BrowserEnvironment, ssh: SSHHostConnection? = nil
  ) {
    (self.browser, self.ssh, terminal) = (browser, ssh, SessionTerminalView(controller: surface))
    super.init(frame: .zero)
    addSubview(terminal)
    terminal.openTerminalURL = TerminalLinkOpener { [weak self] url in
      guard let self else { return false }
      let inApp = InterfacePreferences.openLinksInApp()
      let opener = ExternalURLOpener.system.preferringInApp(inApp) { [weak self] in self?.open($0) }
      do {
        try await ssh?.prepareSignIn(url)
        return await opener.open(url)
      } catch {
        if let window = unsafe self.window {
          await NSAlert.make("Sign-in link couldn’t open", message: error.localizedDescription)
            .beginSheetModal(for: window)
        }
        return false
      }
    }
    terminal.updateFocus(isShown: true, isActive: true)
  }
  private func open(_ url: URL) {
    let model = browser.makeTab(url: url)
    let controller = BrowserTabController(model: model, environment: browser)
    guard
      NativeViewContext(view: self).presentSheet(
        "Sign In", size: CGSize(width: 640, height: 420),
        onDismiss: { [weak self] in
          model.close()
          self?.page = nil
          self?.terminal.updateFocus(isShown: true, isActive: true)
        }, content: { _ in controller.view }) != nil
    else {
      model.close()
      return
    }
    page = controller
    terminal.updateFocus(isShown: true, isActive: false)
  }
}

extension RemoteHostLauncher {
  fileprivate nonisolated func knownInstanceMap(allowingFailure: Bool = false) throws
    -> [String: String]
  {
    let known =
      allowingFailure
      ? ((try? instanceNaming?.knownInstances()) ?? [])
      : (try instanceNaming?.knownInstances() ?? [])
    return Dictionary(uniqueKeysWithValues: known.map { ($0.name, $0.hostname) })
  }
  fileprivate func script(for operation: RemoteHostOperation, name: String, server: URL) throws
    -> String
  {
    switch operation {
    case .forward(let local, let remote, let reverse):
      try forwardScript(instanceName: name, local: local, remote: remote, reverse: reverse)
    case .powerOn(let size): try startScript(instanceName: name, instanceType: size)
    case .connect:
      try terminalScript(instanceType: nil, server: server, instanceName: name, connectOnly: true)
    case .start(let size):
      try terminalScript(instanceType: size, server: server, instanceName: name)
    case .launch(let size):
      try terminalScript(instanceType: size, server: server, instanceName: name)
    case .stop: try stopScript(instanceName: name)
    case .tool(let identifier, _): try toolScript(instanceName: name, toolID: identifier)
    case .restart(let size):
      try terminalScript(instanceType: size, server: server, instanceName: name, restarting: true)
    case .extend(let mode): try extendScript(instanceName: name, mode: mode)
    }
  }
  fileprivate var liveInventory: RemoteHostInventory? {
    guard let inv = management?.inventory else { return nil }
    let readRes: (@Sendable (String) async throws -> [RemoteHostInventory.Resource])? =
      inv.linuxResources
      ? { @Sendable name in
        try await resources(instanceName: name).map {
          .init(name: $0.name, used: $0.used, total: $0.total)
        }
      } : nil
    let readPorts: (@Sendable (String) async throws -> [RemoteHostInventory.PortMapping])? =
      inv.portHistory.map { history in
        { @Sendable name in
          try await history.mappings(for: name).map { .init(local: $0.local, remote: $0.remote) }
        }
      }
    return RemoteHostInventory(
      tools: inv.tools.map { .init(id: $0.id, title: $0.title, confirmation: $0.confirmation) },
      preferences: inv.preferences.map { opts in
        .init(fields: opts.fields) { try await preference($0, setting: $1) }
      },
      aliases: inv.aliasDiscovery.map { src in
        RemoteHostInventory.AliasDiscovery(
          configured: {
            try await src.configuredAliases { doc in
              guard let keys = configuredHostAliases(document: doc) else {
                throw CocoaError(.fileReadCorruptFile)
              }
              return keys
            }
          }, sshFiles: { try await src.sshAliases() })
      },
      portHistory: readPorts, resources: readRes, discover: { try knownInstanceMap() },
      status: { name in
        let rep = try await status(instanceName: name)
        return .init(
          state: rep.status, hostname: rep.sshHostName, region: rep.region,
          type: rep.instance?.instanceType, launched: rep.instance?.launchTime,
          shutdown: rep.instance?.shutdownTime)
      })
  }
}
