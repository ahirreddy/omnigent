import OmnigentBrowser
import OmnigentDesktop
import OmnigentTerminalUI
import OmnigentUIComponents
import SwiftUI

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
  /// listens for agents until one of the owner's sessions asks.
  /// - Returns: A provider offering Chromium and WebKit, or WebKit only.
  static func makeBrowserProvider() -> DefaultBrowserEngineProvider {
    #if OMNIGENT_CHROMIUM
      DefaultBrowserEngineProvider.withChromium(
        configuration: ChromiumConfiguration.standard().withAgentDevTools())
    #else
      DefaultBrowserEngineProvider()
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

extension View {
  func remoteHostLaunching(available: Bool) -> some View {
    environment(
      \.remoteHostProviderSource,
      available
        ? RemoteHostProviderSource {
          guard let launcher = try RemoteHostLauncher.load() else { return nil }
          let known = try launcher.instanceNaming?.knownInstances() ?? []
          return RemoteHostProvider(
            name: launcher.name, instanceTypes: launcher.instanceTypes,
            knownInstances: Dictionary(uniqueKeysWithValues: known.map { ($0.name, $0.hostname) }),
            supportsNames: launcher.instanceNaming != nil,
            canRestart: launcher.management?.stopArguments.isEmpty == false,
            extensionModes: launcher.management?.extensionModes ?? []
          ) { operation, name, server, event in
            let script: String
            switch operation {
            case .launch(let size):
              script = try launcher.terminalScript(
                instanceType: size, server: server, instanceName: name)
            case .restart(let size):
              script = try launcher.terminalScript(
                instanceType: size, server: server, instanceName: name, restarting: true)
            case .extend(let mode):
              script = try launcher.extendScript(instanceName: name, mode: mode)
            }
            let surface = try TerminalSurfaceController(localScript: script) { update in
              switch update {
              case .title(let title):
                if let host = RemoteHostLauncher.hostname(fromTerminalTitle: title) {
                  event(.hostname(host))
                }
              case .exited(let code): event(.exited(code))
              }
            }
            return AnyView(
              SessionTerminalView(controller: surface)
                .terminalKeyboardFocus(surface, isShown: true, isActive: true))
          }
        } : nil)
  }
}
