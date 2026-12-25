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
  static var current: Self {
    #if OMNIGENT_CHROMIUM
      .developerID
    #else
      .appStore
    #endif
  }
  var displayName: String { self == .developerID ? "Developer ID" : "Mac App Store" }
  var localServerCapability: LocalServerCapability {
    self == .developerID ? .available : .unavailable(.appSandbox)
  }
  static func makeBrowserProvider(
    browserDirectory: URL = BrowserEnvironment.standardDirectory
  ) -> DefaultBrowserEngineProvider {
    #if OMNIGENT_CHROMIUM
      DefaultBrowserEngineProvider.withChromium(
        configuration: ChromiumConfiguration.standard().withAgentDevTools()
          .withExtensions(from: browserDirectory))
    #else
      DefaultBrowserEngineProvider()
    #endif
  }
  static func extensionStore(browserDirectory: URL) -> BrowserExtensionStore? {
    #if OMNIGENT_CHROMIUM
      BrowserExtensionStore(directory: browserDirectory)
    #else
      nil
    #endif
  }
  static func agentDevToolsGate(_ provider: any BrowserEngineProvider)
    throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
  {
    #if OMNIGENT_CHROMIUM
      try provider.engine(for: .chromium) as? any BrowserAgentDevToolsGate
    #else
      nil
    #endif
  }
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
    remoteHostProviderSource =
      available
      ? RemoteHostProviderSource {
        guard let launcher = try RemoteHostLauncher.load() else { return nil }
        let known = try launcher.knownInstanceMap(
          allowingFailure: launcher.management?.inventory?.aliasDiscovery != nil)
        return RemoteHostProvider(
          name: launcher.name, instanceTypes: launcher.instanceTypes, knownInstances: known,
          supportsNames: launcher.instanceNaming != nil,
          canRestart: launcher.management?.stopArguments.isEmpty == false,
          extensionModes: launcher.management?.extensionModes ?? [], live: launcher.liveInventory
        ) { operation, name, server, event in
          let script = try launcher.script(for: operation, name: name, server: server)
          let surface = try TerminalSurfaceController(localScript: script) { update in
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
      } : nil
    sshHostConnector = available ? Self.sshConnector(browser: browser) : nil
  }

  private static func sshConnector(browser: BrowserEnvironment) -> SSHHostConnector {
    SSHHostConnector(
      management: {
        TrustedSSHHostsView(hosts: .shared, browser: browser, server: $0).makeView()
      },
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
  private let terminal: SessionTerminalView
  private let browser: BrowserEnvironment
  private let ssh: SSHHostConnection?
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
    let sheet = NativeViewContext(view: self).presentSheet(
      "Sign In", size: CGSize(width: 640, height: 420),
      onDismiss: { [weak self] in
        model.close()
        self?.page = nil
        self?.terminal.updateFocus(isShown: true, isActive: true)
      }, content: { _ in controller.view })
    guard sheet != nil else {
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
    guard let inventory = management?.inventory else { return nil }
    var readResources: (@Sendable (String) async throws -> [RemoteHostInventory.Resource])?
    if inventory.linuxResources {
      readResources = {
        try await resources(instanceName: $0).map {
          .init(name: $0.name, used: $0.used, total: $0.total)
        }
      }
    }
    var readPorts: (@Sendable (String) async throws -> [RemoteHostInventory.PortMapping])?
    if let history = inventory.portHistory {
      readPorts = {
        try await history.mappings(for: $0).map { .init(local: $0.local, remote: $0.remote) }
      }
    }
    return RemoteHostInventory(
      tools: inventory.tools.map {
        .init(id: $0.id, title: $0.title, confirmation: $0.confirmation)
      },
      preferences: inventory.preferences.map { options in
        .init(fields: options.fields) { try await preference($0, setting: $1) }
      },
      aliases: inventory.aliasDiscovery.map { source in
        RemoteHostInventory.AliasDiscovery(
          configured: {
            try await source.configuredAliases { document in
              guard let keys = configuredHostAliases(document: document) else {
                throw CocoaError(.fileReadCorruptFile)
              }
              return keys
            }
          }, sshFiles: { try await source.sshAliases() })
      },
      portHistory: readPorts, resources: readResources, discover: { try knownInstanceMap() },
      status: { name in
        let report = try await status(instanceName: name)
        return .init(
          state: report.status, hostname: report.sshHostName, region: report.region,
          type: report.instance?.instanceType, launched: report.instance?.launchTime,
          shutdown: report.instance?.shutdownTime)
      })
  }
}
