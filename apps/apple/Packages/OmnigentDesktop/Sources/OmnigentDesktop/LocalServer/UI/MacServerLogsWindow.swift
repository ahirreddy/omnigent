import AppKit
public import SwiftUI

extension DesktopController {
  /// Shows the local server and host logs, preserving the originating scene's route to server windows.
  /// - Parameter openWindow: The originating scene's window opener.
  public func showServerLogs(using openWindow: OpenWindowAction) {
    showServerLogs { openWindow(value: $0) }
  }

  func showServerLogs(openServerWindow: @escaping (ServerWindowID) -> Void) {
    router.attachWindowOpener(openServerWindow)
    serverLogs.present()
  }
}

/// The developer edition's singleton logs window, loaded only when someone asks for it.
final class MacServerLogsWindow: NSWindowController, NSWindowDelegate {
  private let manager: LocalServerManager

  init(manager: LocalServerManager) {
    self.manager = manager
    super.init(window: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func loadWindow() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.identifier = NSUserInterfaceItemIdentifier(LocalServerLogsWindow.id)
    window.title = String(localized: "Server Logs")
    window.contentView = NSHostingView(rootView: LocalServerLogsView(manager: manager))
    window.contentMinSize = NSSize(width: 520, height: 280)
    window.center()
    if window.setFrameAutosaveName(LocalServerLogsWindow.id) {
      _ = window.setFrameUsingName(LocalServerLogsWindow.id)
    }
    self.window = window
    window.delegate = self
  }

  func present() {
    if window == nil { loadWindow() }
    window?.presentWithSheets()
  }

  func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === window { window = nil }
  }
}
