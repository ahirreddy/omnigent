#if os(macOS)
  public import AppKit
  import OmnigentGhosttyKit
  import SwiftUI

  /// A local process in the same terminal view used by session shells.
  public final class LocalTerminalWindow: NSWindowController, NSWindowDelegate {
    private static var windows: [LocalTerminalWindow] = []

    /// Opens an interactive terminal independent of the sheet or session that requested it.
    public static func open(title: String, script: String) throws(GhosttyError) {
      let surface = try TerminalSurfaceController(localScript: script)
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 840, height: 520),
        styleMask: [.titled, .closable, .resizable, .miniaturizable],
        backing: .buffered, defer: false)
      window.title = title
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(
        rootView: SessionTerminalView(controller: surface)
          .terminalKeyboardFocus(surface, isShown: true, isActive: true))
      window.center()
      let controller = LocalTerminalWindow(window: window)
      windows.append(controller)
      window.delegate = controller
      controller.showWindow(nil)
    }

    /// Releases the terminal and its PTY when the window closes.
    public func windowWillClose(_ notification: Notification) {
      window?.contentView = nil
      Self.windows.removeAll { $0 === self }
    }
  }

  extension TerminalSurfaceController {
    /// Runs a shell script on a PTY owned by this surface.
    convenience init(localScript: String) throws(GhosttyError) {
      let command = "/bin/sh -lc '" + localScript.replacingOccurrences(of: "'", with: "'\\''") + "'"
      try unsafe self.init(connection: nil, runtime: nil) { app, config in
        guard var local = unsafe config?.pointee else { return nil }
        return command.withCString { pointer in
          unsafe local.command = pointer
          return unsafe ghostty_surface_new(app, &local)
        }
      }
    }
  }
#endif
