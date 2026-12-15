import AppKit

/// Associates loading content with a window before that content can receive routes.
final class ServerWindowAttachment: NSView {
  var onWindow: ((NSWindow) -> Void)? {
    didSet { attach() }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    attach()
  }

  private func attach() {
    guard let window = unsafe self.window else { return }
    onWindow?(window)
  }

  static func autosave(_ name: String) -> ServerWindowAttachment {
    let view = ServerWindowAttachment(frame: .zero)
    view.onWindow = { window in
      guard window.frameAutosaveName != name, window.setFrameAutosaveName(name) else { return }
      _ = window.setFrameUsingName(name)
    }
    return view
  }
}
