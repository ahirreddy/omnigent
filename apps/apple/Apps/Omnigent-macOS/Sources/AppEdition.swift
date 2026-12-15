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

/// What differs between the two macOS builds. Everything else is shared source.
///
/// - `OmnigentMac` (Developer ID, notarized, no App Sandbox) compiles with `OMNIGENT_CHROMIUM`,
///   links `OmnigentBrowserChromium` and embeds CEF with its helpers.
/// - `OmnigentMacAppStore` (App Sandbox) does not define it, never links CEF, and offers only
///   the system engine.
enum AppEdition: Sendable {
  /// Distributed outside the Mac App Store.
  case developerID
  /// Distributed through the Mac App Store.
  case appStore

  /// The edition this binary was built as.
  static var current: Self {
    #if OMNIGENT_CHROMIUM
      .developerID
    #else
      .appStore
    #endif
  }

  /// A short name for logs and diagnostics.
  var displayName: String {
    switch self {
    case .developerID: "Developer ID"
    case .appStore: "Mac App Store"
    }
  }

  /// The browser engines this edition ships. Chromium gets agents' DevTools pipe; nothing
  /// listens for agents until one of the owner's sessions asks. It loads the Chrome extensions
  /// kept in `browserDirectory` when it starts.
  /// - Parameter browserDirectory: The browser's folder.
  /// - Returns: A provider offering Chromium and WebKit, or WebKit only.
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

  /// The Chrome extensions, in the edition whose browser runs them; nil in the App Store one.
  /// - Parameter browserDirectory: The browser's folder.
  /// - Returns: The store.
  static func extensionStore(browserDirectory: URL) -> BrowserExtensionStore? {
    #if OMNIGENT_CHROMIUM
      BrowserExtensionStore(directory: browserDirectory)
    #else
      nil
    #endif
  }

  /// The engine agents' DevTools proxies reach, starting it if needed; `nil` in the App Store
  /// edition, which has no Chromium.
  /// - Parameter provider: The edition's engines.
  /// - Returns: The gate.
  /// - Throws: When Chromium cannot start.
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

extension AppEdition {
  /// Whether this edition may run the `omnigent` CLI as a local server: the Developer ID edition
  /// can, the App Store edition runs in App Sandbox and cannot.
  var localServerCapability: LocalServerCapability {
    switch self {
    case .developerID: .available
    case .appStore: .unavailable(.appSandbox)
    }
  }
}

extension NativeViewContext {
  mutating func remoteHostLaunching(available: Bool, browser: BrowserEnvironment) {
    remoteHostProviderSource =
      available
      ? RemoteHostProviderSource {
        guard let launcher = try RemoteHostLauncher.load() else { return nil }
        let known: [(name: String, hostname: String)]
        if launcher.management?.inventory?.aliasDiscovery != nil {
          // Alias sources can still be available when the selector cache cannot be read.
          known = (try? launcher.instanceNaming?.knownInstances()) ?? []
        } else {
          known = try launcher.instanceNaming?.knownInstances() ?? []
        }
        return RemoteHostProvider(
          name: launcher.name, instanceTypes: launcher.instanceTypes,
          knownInstances: Dictionary(uniqueKeysWithValues: known.map { ($0.name, $0.hostname) }),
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
      management: { server in
        TrustedSSHHostsView(hosts: .shared, browser: browser, server: server).makeView()
      },
      connect: { name, server, completion in
        let connection = try SSHHostConnection(
          destination: name, server: server,
          installer: Bundle.main.url(forResource: "install_oss", withExtension: "sh"))
        do {
          let command = try connection.terminalCommand()
          let surface = try TerminalSurfaceController(localScript: command) { event in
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
            Task { await connection.finish() }
          }
          return SSHHostTerminal(
            content: HostOperationTerminal(surface: surface, browser: browser, ssh: connection)
          ) {
            Task { await connection.finish() }
          }
        } catch {
          Task { await connection.finish() }
          throw error
        }
      })
  }
}

/// The host manager has no session tab strip, so its browser opens over the running terminal.
private final class HostOperationTerminal: NativeLayoutView {
  private let terminal: SessionTerminalView
  private let browser: BrowserEnvironment
  private let ssh: SSHHostConnection?
  private var page: BrowserTabController?

  init(
    surface: TerminalSurfaceController, browser: BrowserEnvironment, ssh: SSHHostConnection? = nil
  ) {
    self.browser = browser
    self.ssh = ssh
    terminal = SessionTerminalView(controller: surface)
    super.init(frame: .zero)
    addSubview(terminal)
    terminal.openTerminalURL = TerminalLinkOpener { [weak self] url in
      guard let self else { return false }
      let inApp = UserDefaults.standard.bool(forKey: InterfacePreferences.openLinksInAppKey)
      let opener = ExternalURLOpener.system.preferringInApp(inApp) { [weak self] url in
        self?.open(url)
      }
      do {
        try await ssh?.prepareSignIn(url)
        return await opener.open(url)
      } catch {
        if let window = unsafe self.window {
          let alert = NSAlert()
          alert.messageText = "Sign-in link couldn’t open"
          alert.informativeText = error.localizedDescription
          await alert.beginSheetModal(for: window)
        }
        return false
      }
    }
    terminal.updateFocus(isShown: true, isActive: true)
  }

  private func open(_ url: URL) {
    let context = NativeViewContext(view: self)
    let model = browser.makeTab(url: url)
    let controller = BrowserTabController(model: model, environment: browser)
    let sheet = context.presentSheet(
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
  fileprivate func script(for operation: RemoteHostOperation, name: String, server: URL) throws
    -> String
  {
    switch operation {
    case .forward(let local, let remote, let reverse):
      try forwardScript(
        instanceName: name, local: local, remote: remote, reverse: reverse)
    case .powerOn(let size):
      try startScript(instanceName: name, instanceType: size)
    case .connect:
      try terminalScript(
        instanceType: nil, server: server, instanceName: name, connectOnly: true)
    case .start(let size):
      try terminalScript(
        instanceType: size, server: server, instanceName: name)
    case .stop:
      try stopScript(instanceName: name)
    case .tool(let identifier, _):
      try toolScript(instanceName: name, toolID: identifier)
    case .launch(let size):
      try terminalScript(
        instanceType: size, server: server, instanceName: name)
    case .restart(let size):
      try terminalScript(
        instanceType: size, server: server, instanceName: name, restarting: true)
    case .extend(let mode):
      try extendScript(instanceName: name, mode: mode)
    }
  }

  fileprivate var liveInventory: RemoteHostInventory? {
    guard let inventory = management?.inventory else { return nil }
    let readResources: (@Sendable (String) async throws -> [RemoteHostInventory.Resource])?
    if inventory.linuxResources {
      readResources = { name in
        try await resources(instanceName: name).map {
          .init(name: $0.name, used: $0.used, total: $0.total)
        }
      }
    } else {
      readResources = nil
    }
    let readPorts: (@Sendable (String) async throws -> [RemoteHostInventory.PortMapping])?
    if let history = inventory.portHistory {
      readPorts = { name in
        try await history.mappings(for: name).map { .init(local: $0.local, remote: $0.remote) }
      }
    } else {
      readPorts = nil
    }
    return RemoteHostInventory(
      tools: inventory.tools.map {
        .init(id: $0.id, title: $0.title, confirmation: $0.confirmation)
      },
      preferences: inventory.preferences.map { options in
        .init(fields: options.fields) { key, value in try await preference(key, setting: value) }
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
      portHistory: readPorts, resources: readResources,
      discover: {
        let known = try instanceNaming?.knownInstances() ?? []
        return Dictionary(uniqueKeysWithValues: known.map { ($0.name, $0.hostname) })
      },
      status: { name in
        let report = try await status(instanceName: name)
        return .init(
          state: report.status, hostname: report.sshHostName, region: report.region,
          type: report.instance?.instanceType, launched: report.instance?.launchTime,
          shutdown: report.instance?.shutdownTime)
      })
  }
}
