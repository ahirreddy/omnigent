internal import Foundation

/// A request to open an extension's toolbar popup; `serial` tells repeated requests apart.
nonisolated public struct BrowserExtensionPopupRequest: Equatable, Sendable {
  /// The extension.
  public let extensionID: String
  /// Increases with every request.
  public let serial: Int
}

/// One extension's keyboard command, for the menu bar.
nonisolated public struct BrowserExtensionCommandEntry: Identifiable, Sendable {
  /// The extension.
  public let item: BrowserExtension
  /// The command.
  public let command: BrowserExtensionCommand

  /// Unique across extensions.
  public var id: String { "\(item.id)/\(command.name)" }
}

/// Chrome extensions in this tab's toolbar and keyboard commands.
extension BrowserTabModel {
  /// The extensions with a toolbar popup that the running engine loaded, when this tab runs
  /// in that engine.
  public var toolbarExtensions: [BrowserExtension] {
    guard engineKind == .chromium, let store = environment.extensions,
      let engine = environment.provider.runningExtensionEngine
    else { return [] }
    let loaded = Set(engine.loadedExtensionFolders.map(\.path))
    return store.extensions.filter {
      $0.loads && $0.popupURL != nil && loaded.contains($0.folder.path)
    }
  }

  /// The loaded extensions' commands that have a shortcut, for the Browser menu.
  public var extensionCommands: [BrowserExtensionCommandEntry] {
    guard engineKind == .chromium, let store = environment.extensions,
      let engine = environment.provider.runningExtensionEngine
    else { return [] }
    let loaded = Set(engine.loadedExtensionFolders.map(\.path))
    return store.extensions.filter { $0.loads && loaded.contains($0.folder.path) }
      .flatMap { item in
        (item.manifest?.commands ?? []).filter { $0.shortcut != nil }
          .map { BrowserExtensionCommandEntry(item: item, command: $0) }
      }
  }

  /// Opens `extensionID`'s toolbar popup, as its `_execute_action` shortcut does.
  public func requestExtensionPopup(_ extensionID: String) {
    extensionPopupRequest = BrowserExtensionPopupRequest(
      extensionID: extensionID, serial: (extensionPopupRequest?.serial ?? 0) + 1)
  }

  /// Runs an extension's keyboard command in this tab's profile; a failure shows on the tab.
  public func runExtensionCommand(_ command: BrowserExtensionCommand, of item: BrowserExtension) {
    if command.opensPopup {
      requestExtensionPopup(item.id)
      return
    }
    guard let tab, let engine = environment.provider.runningExtensionEngine else {
      lastError = .extensionFailed("\(item.name) is not loaded in this tab's browser.")
      return
    }
    Task {
      do throws(BrowserError) {
        try await engine.runExtensionCommand(command.name, extensionID: item.id, in: tab)
      } catch {
        lastError = .extensionFailed(
          "\(item.name) could not run “\(command.name)”: \(error.localizedDescription)")
      }
    }
  }

  /// Opens an extension's options page in a new Chromium tab of this tab's profile.
  public func openExtensionOptions(_ item: BrowserExtension) {
    guard let url = item.optionsURL else { return }
    environment.openTab(url: url, profileID: profileID, opener: self, engine: .chromium)
  }
}
