import Foundation
import OmnigentBrowser
import OmnigentDesktop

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
