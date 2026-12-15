import AppKit

/// The menu bar and Local Server pane use the same process colors.
enum LocalServiceTone {
  case off, busy, good, bad

  var color: NSColor {
    switch self {
    case .off: .secondaryLabelColor.withAlphaComponent(0.5)
    case .busy: .systemOrange
    case .good: .systemGreen
    case .bad: .systemRed
    }
  }
}

extension LocalServerStatus {
  var tone: LocalServiceTone {
    switch self {
    case .unavailable, .stopped: .off
    case .checking, .starting, .stopping: .busy
    case .running: .good
    case .crashed, .failed: .bad
    }
  }
}

extension LocalHostStatus {
  var tone: LocalServiceTone {
    switch self {
    case .unavailable, .stopped: .off
    case .awaitingConfirmation, .connecting, .stopping: .busy
    case .connected: .good
    case .crashed, .failed: .bad
    }
  }
}

/// Actions shared by the Server menu, Settings and the menu bar extra.
@MainActor
enum LocalServerActions {
  static func startServer(_ manager: LocalServerManager) {
    Task { await manager.startServer(trigger: .user) }
  }

  static func stopServer(_ manager: LocalServerManager) {
    Task { await manager.stopServer() }
  }

  /// Hosts for the local server when it runs, else for `fallback` (the key window's server).
  static func startHost(_ manager: LocalServerManager, fallback: URL?) {
    let target = manager.server.endpoint?.url ?? fallback
    Task { await manager.startHost(serverURL: target) }
  }

  static func stopHost(_ manager: LocalServerManager) {
    Task { await manager.stopHost() }
  }

  /// Opens the CLI's log folder in Finder, creating nothing.
  static func revealLogFolder(_ manager: LocalServerManager) -> String? {
    let folder = manager.serverLogDirectory
    guard FileManager.default.fileExists(atPath: folder.path) else {
      return "\(folder.path) does not exist yet. The server creates it when it first starts."
    }
    NSWorkspace.shared.activateFileViewerSelecting([folder])
    return nil
  }
}
