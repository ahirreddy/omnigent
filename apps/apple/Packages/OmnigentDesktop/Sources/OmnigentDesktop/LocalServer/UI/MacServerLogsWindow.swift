public import AppKit

/// The singleton logs window, loaded only when requested.
public final class LocalServerLogsWindow: NSWindowController, NSWindowDelegate {
  /// The window identifier and key for saving its frame.
  public static let id = "omnigent.local-server.logs"
  private let manager: LocalServerManager

  /// Creates a logs controller for the local server and optionally connects window routing.
  public init(
    manager: LocalServerManager, router: DesktopRouter? = nil,
    openServerWindow: ((ServerWindowID) -> Void)? = nil
  ) {
    self.manager = manager
    if let openServerWindow { router?.attachWindowOpener(openServerWindow) }
    super.init(window: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  public override func loadWindow() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
      styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.tabbingMode = .disallowed
    window.identifier = NSUserInterfaceItemIdentifier(Self.id)
    window.title = String(localized: "Server Logs")
    window.contentView = LocalServerLogsView(manager: manager)
    window.contentMinSize = NSSize(width: 520, height: 280)
    window.center()
    if window.setFrameAutosaveName(Self.id) {
      _ = window.setFrameUsingName(Self.id)
    }
    self.window = window
    window.delegate = self
  }

  /// Opens the logs window or brings it and its sheets forward.
  public func present() {
    if window == nil { loadWindow() }
    window?.presentWithSheets()
  }

  /// Releases the closed logs window so the next presentation loads fresh content.
  public func windowWillClose(_ notification: Notification) {
    if notification.object as? NSWindow === window { window = nil }
  }
}
