import AppKit
import SwiftUI

/// Associates the scene's stable identity with the AppKit window that actually hosts it.
struct ServerWindowAttachment: NSViewRepresentable {
  let onWindow: (NSWindow) -> Void

  func makeNSView(context: Context) -> Attachment { Attachment(frame: .zero) }

  func updateNSView(_ view: Attachment, context: Context) {
    view.onWindow = onWindow
  }

  final class Attachment: NSView {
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
  }
}
