public import Foundation

/// An engine that runs Chrome extensions (Chromium). It loads them when it starts, so changes
/// take a restart; their toolbar popups are ordinary tabs at the popup's address.
public protocol BrowserExtensionEngine: AnyObject {
  /// The extension folders the engine loaded when it last started.
  var loadedExtensionFolders: [URL] { get }
  /// Restarts the engine with `folders` loaded. Open pages reload.
  func restart(loadingExtensions folders: [URL])
  /// Lets agents reach extensions' pages, frames and content scripts, or keeps them out.
  func setAgentsMayUseExtensions(_ allowed: Bool)
  /// Runs an extension's keyboard command, as its shortcut would in Chrome, in `tab`'s profile.
  /// - Throws: When the extension's worker cannot be reached or its listener throws.
  func runExtensionCommand(_ command: String, extensionID: String, in tab: any BrowserTab)
    async throws(BrowserError)
}

extension BrowserEngineProvider {
  /// The engine running extensions, if it has started; never starts one.
  public var runningExtensionEngine: (any BrowserExtensionEngine)? {
    runningEngine(for: .chromium) as? any BrowserExtensionEngine
  }
}
