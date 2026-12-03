import AppKit
import SwiftUI

/// Associates the scene's stable identity with the AppKit window that actually hosts it.
struct ServerWindowAttachment: NSViewRepresentable {
  struct Reference {
    weak var attachment: Attachment?
  }

  let instance: UUID
  let registry: ServerWindowRegistry

  func makeNSView(context: Context) -> Attachment {
    Attachment(frame: .zero)
  }

  func updateNSView(_ view: Attachment, context: Context) {
    view.bind(instance, to: registry)
  }

  static func dismantleNSView(_ view: Attachment, coordinator: ()) {
    view.unbind()
  }

  final class Attachment: NSView {
    private weak var registry: ServerWindowRegistry?
    private var instance: UUID?
    private weak var hostingWindow: NSWindow?
    private weak var keyMember: NSWindow?

    override init(frame: NSRect) {
      super.init(frame: frame)
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(keyChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
      center.addObserver(
        self, selector: #selector(keyChanged), name: NSWindow.didResignKeyNotification, object: nil)
      center.addObserver(
        self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let instance, let registry { bind(instance, to: registry) }
    }

    func bind(_ instance: UUID, to registry: ServerWindowRegistry) {
      let window = unsafe self.window
      guard self.instance != instance || self.registry !== registry || hostingWindow !== window
      else { return }
      unbind()
      self.instance = instance
      self.registry = registry
      guard let window else { return }
      hostingWindow = window
      registry.attachments[instance] = Reference(attachment: self)
      if let keyWindow = NSApp.keyWindow, owns(keyWindow) {
        keyMember = keyWindow
      } else if window.isKeyWindow {
        keyMember = window
      }
      if keyMember != nil { registry.setKey(instance, isKey: true) }
    }

    func unbind() {
      if let registry, let instance, isCurrent {
        registry.attachments[instance] = nil
        registry.setKey(instance, isKey: false)
      }
      hostingWindow = nil
      keyMember = nil
      instance = nil
      registry = nil
    }

    func present() -> Bool {
      guard let window = hostingWindow else { return false }
      if window.isMiniaturized { window.deminiaturize(nil) }
      if !NSApp.isActive { NSApp.activate() }
      var target = window
      while let sheet = target.attachedSheet { target = sheet }
      if !target.isKeyWindow {
        if let modal = NSApp.modalWindow, !owns(modal) {
          window.orderFront(nil)
          modal.makeKeyAndOrderFront(nil)
        } else {
          target.makeKeyAndOrderFront(nil)
        }
      }
      return true
    }

    private var isCurrent: Bool {
      guard let registry, let instance else { return false }
      return registry.attachments[instance]?.attachment === self
    }

    private func owns(_ candidate: NSWindow?) -> Bool {
      var candidate = candidate
      while let window = candidate {
        if window === hostingWindow { return true }
        candidate = window.sheetParent
      }
      return false
    }

    @objc private func keyChanged(_ notification: Notification) {
      guard let member = notification.object as? NSWindow, owns(member), let instance, isCurrent
      else { return }
      if notification.name == NSWindow.didBecomeKeyNotification {
        keyMember = member
        registry?.setKey(instance, isKey: true)
      } else if member === keyMember {
        keyMember = nil
        registry?.setKey(instance, isKey: false)
      }
    }

    @objc private func closed(_ notification: Notification) {
      guard let window = notification.object as? NSWindow, window === hostingWindow else { return }
      if let instance, isCurrent { registry?.remove(instance) }
      unbind()
    }
  }
}
