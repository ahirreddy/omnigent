import AppKit

/// Tracks one server window and its sheets independently of mounted workspace views.
final class AppKitServerWindow: NSObject {
  weak var window: NSWindow?
  let instance: UUID
  private weak var registry: ServerWindowRegistry?
  private weak var keyMember: NSWindow?
  private var frameName: String?
  private var pendingRestore = false
  private var savedFrame: NSRect?

  init(_ window: NSWindow, instance: UUID, registry: ServerWindowRegistry) {
    self.window = window
    self.instance = instance
    self.registry = registry
    super.init()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(keyChanged), name: NSWindow.didBecomeKeyNotification, object: nil)
    center.addObserver(
      self, selector: #selector(keyChanged), name: NSWindow.didResignKeyNotification, object: nil)
    center.addObserver(
      self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
  }

  func reportFocus() {
    if let key = NSApp.keyWindow, window?.containsSheet(key) == true {
      keyMember = key
    } else if window?.isKeyWindow == true {
      keyMember = window
    }
    if keyMember != nil { registry?.setKey(instance, isKey: true) }
  }

  func present() -> Bool {
    guard let window else { return false }
    window.presentWithSheets()
    return true
  }

  func beginFrameSaving(named name: String, restoring: Bool) {
    guard let window else { return }
    frameName = name
    pendingRestore = restoring
    savedFrame = window.frame
    let center = NotificationCenter.default
    if restoring {
      DispatchQueue.main.async { [weak self] in self?.restoreFrame() }
    }
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didMoveNotification, object: window)
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didResizeNotification, object: window)
    center.addObserver(
      self, selector: #selector(frameChanged), name: NSWindow.didEndLiveResizeNotification,
      object: window)
  }

  func endFrameSaving() {
    guard let window, frameName != nil else { return }
    frameChanged()
    let center = NotificationCenter.default
    center.removeObserver(self, name: NSWindow.didResizeNotification, object: window)
    center.removeObserver(self, name: NSWindow.didMoveNotification, object: window)
    center.removeObserver(self, name: NSWindow.didEndLiveResizeNotification, object: window)
    frameName = nil
  }

  private func restoreFrame() {
    guard let window, let frameName, pendingRestore else { return }
    pendingRestore = false
    _ = window.setFrameUsingName(frameName)
    savedFrame = window.frame
  }

  @objc private func frameChanged() {
    guard !pendingRestore, let window, let frameName, !window.styleMask.contains(.fullScreen),
      !window.inLiveResize, window.frame != savedFrame
    else { return }
    savedFrame = window.frame
    window.saveFrame(usingName: frameName)
  }

  @objc private func keyChanged(_ notification: Notification) {
    guard let member = notification.object as? NSWindow, window?.containsSheet(member) == true
    else { return }
    if notification.name == NSWindow.didBecomeKeyNotification {
      keyMember = member
      registry?.setKey(instance, isKey: true)
    } else if member === keyMember {
      keyMember = nil
      registry?.setKey(instance, isKey: false)
    }
  }

  @objc private func closed(_: Notification) {
    registry?.closed(self, instance: instance)
  }
}

extension NSWindow {
  func presentWithSheets() {
    if isMiniaturized { deminiaturize(nil) }
    if !NSApp.isActive { NSApp.activate() }
    var target: NSWindow = self
    while let sheet = target.attachedSheet { target = sheet }
    if !target.isKeyWindow {
      if let modal = NSApp.modalWindow, !containsSheet(modal) {
        orderFront(nil)
        modal.makeKeyAndOrderFront(nil)
      } else {
        target.makeKeyAndOrderFront(nil)
      }
    }
  }

  func containsSheet(_ candidate: NSWindow) -> Bool {
    var member: NSWindow? = candidate
    while let current = member {
      if current === self { return true }
      member = current.sheetParent
    }
    return false
  }
}
