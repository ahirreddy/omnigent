import AppKit
import SwiftUI

/// Associates the scene's stable identity with the AppKit window that actually hosts it.
struct ServerWindowAttachment: NSViewRepresentable {
  let instance: UUID
  let registry: ServerWindowRegistry

  func makeNSView(context: Context) -> Attachment { Attachment(frame: .zero) }

  func updateNSView(_ view: Attachment, context: Context) {
    view.bind(instance, to: registry)
  }

  final class Attachment: NSView {
    private weak var registry: ServerWindowRegistry?
    private var instance: UUID?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attach()
    }

    func bind(_ instance: UUID, to registry: ServerWindowRegistry) {
      self.instance = instance
      self.registry = registry
      attach()
    }

    private func attach() {
      guard let registry, let instance, let window = unsafe self.window else { return }
      registry.attach(window, to: instance)
    }
  }
}
