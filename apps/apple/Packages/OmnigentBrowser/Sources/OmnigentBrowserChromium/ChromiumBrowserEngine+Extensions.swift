#if os(macOS)
  public import Foundation
  public import OmnigentBrowser
  import OmnigentWebLayer

  extension ChromiumConfiguration {
    /// The configuration that loads the extensions `BrowserExtensionStore` keeps in
    /// `directory`, read when the engine starts.
    /// - Parameter directory: The browser's folder (`BrowserEnvironment.directory`).
    /// - Returns: The configuration.
    public func withExtensions(from directory: URL) -> Self {
      var copy = self
      copy.extensionsDirectory = directory
      return copy
    }
  }

  extension ChromiumBrowserEngine: BrowserExtensionEngine {
    /// Applies the store's choices to a session about to start.
    static func applyExtensionSettings(_ configuration: ChromiumConfiguration, to session: Session)
    {
      guard let directory = configuration.extensionsDirectory else { return }
      let settings = BrowserExtensionStore.launchSettings(directory: directory)
      session.extensionDirectories = settings.folders
      session.agentsMayUseExtensions = settings.agentsMayUse
    }

    /// See `BrowserExtensionEngine.loadedExtensionFolders`.
    public var loadedExtensionFolders: [URL] { session.extensionDirectories }

    /// See `BrowserExtensionEngine.restart(loadingExtensions:)`.
    public func restart(loadingExtensions folders: [URL]) {
      session.extensionDirectories = folders
      session.restart()
    }

    /// See `BrowserExtensionEngine.setAgentsMayUseExtensions(_:)`.
    public func setAgentsMayUseExtensions(_ allowed: Bool) {
      session.agentsMayUseExtensions = allowed
    }

    /// See `BrowserExtensionEngine.runExtensionCommand(_:extensionID:in:)`.
    public func runExtensionCommand(
      _ command: String, extensionID: String, in tab: any BrowserTab
    ) async throws(BrowserError) {
      guard let chromiumTab = tab as? ChromiumBrowserTab else {
        throw .featureUnsupported(feature: "extension commands", engine: tab.engineKind)
      }
      do throws(WebLayerError) {
        try await session.dispatchExtensionCommand(
          command, extensionID: extensionID, in: chromiumTab.webView)
      } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }
  }
#endif
