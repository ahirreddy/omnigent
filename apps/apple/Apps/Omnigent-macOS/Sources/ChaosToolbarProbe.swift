#if DEBUG
  import AppKit

  @MainActor final class ChaosToolbarProbe: NSObject {
    private static let observedNotifications: [Notification.Name] = [
      NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification,
      NSWindow.willCloseNotification,
    ]
    private let write: (String) -> Void
    private var depth = 0
    private var observers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    init(write: @escaping (String) -> Void) {
      self.write = write
      super.init()
    }
    func start() {
      for window in NSApp.windows { observe(window) }
      let center = NotificationCenter.default
      for name in Self.observedNotifications.prefix(2) {
        center.addObserver(self, selector: #selector(appeared), name: name, object: nil)
      }
      center.addObserver(
        self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: nil)
    }
    func stop() {
      for name in Self.observedNotifications {
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
      }
      observers.removeAll()
    }
    @objc private func appeared(_ note: Notification) {
      if let window = note.object as? NSWindow { observe(window) }
    }
    @objc private func closed(_ note: Notification) {
      if let window = note.object as? NSWindow {
        observers.removeValue(forKey: ObjectIdentifier(window))
      }
    }
    func observe(_ window: NSWindow) {
      let id = ObjectIdentifier(window)
      guard observers[id] == nil else { return }
      observers[id] = window.observe(\.toolbar, options: [.prior, .old, .new]) {
        [weak self] window, change in
        let prior = change.isPrior
        let old = change.oldValue.flatMap { $0 }
        let new = change.newValue.flatMap { $0 }
        MainActor.assumeIsolated {
          guard let self else { return }
          if prior {
            self.depth += 1
          } else {
            self.record(window, previous: old, current: new)
            self.depth -= 1
          }
        }
      }
    }
    private func record(_ window: NSWindow, previous: NSToolbar?, current: NSToolbar?) {
      let desc = { (bar: NSToolbar?) in
        bar.map { "\($0.identifier) items=\($0.items.count)" } ?? "none"
      }
      var line =
        "TOOLBAR depth=\(depth) window=\"\(window.title)\" sheet=\(window.attachedSheet != nil) "
        + "\(desc(previous)) -> \(desc(current))"
      if depth > 1 { line += "\n" + Thread.callStackSymbols.prefix(60).joined(separator: "\n") }
      write(line)
    }
  }
#endif
