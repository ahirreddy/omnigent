#if DEBUG
  import AppKit

  /// Scoped to a chaos run. Records nested toolbar assignments as well as their callers.
  @MainActor final class ChaosToolbarProbe: NSObject {
    private let write: (String) -> Void
    private var depth = 0
    private var observers: [ObjectIdentifier: NSKeyValueObservation] = [:]

    init(write: @escaping (String) -> Void) {
      self.write = write
      super.init()
    }

    func start() {
      for window in NSApp.windows { observe(window) }
      for name in [NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification] {
        NotificationCenter.default.addObserver(
          self, selector: #selector(appeared), name: name, object: nil)
      }
      NotificationCenter.default.addObserver(
        self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: nil)
    }

    func stop() {
      for name in [
        NSWindow.didBecomeKeyNotification, NSWindow.didUpdateNotification,
        NSWindow.willCloseNotification,
      ] {
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
      }
      observers.removeAll()
    }

    @objc private func appeared(_ note: Notification) {
      if let window = note.object as? NSWindow { observe(window) }
    }

    @objc private func closed(_ note: Notification) {
      guard let window = note.object as? NSWindow else { return }
      observers.removeValue(forKey: ObjectIdentifier(window))
    }

    func observe(_ window: NSWindow) {
      let id = ObjectIdentifier(window)
      guard observers[id] == nil else { return }
      let options: NSKeyValueObservingOptions = [.prior, .old, .new]
      observers[id] = window.observe(\.toolbar, options: options) { [weak self] window, change in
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
      var line =
        "TOOLBAR depth=\(depth) window=\"\(window.title)\" sheet=\(window.attachedSheet != nil) "
        + "\(describe(previous)) -> \(describe(current))"
      if depth > 1 {
        line += "\n" + Thread.callStackSymbols.prefix(60).joined(separator: "\n")
      }
      write(line)
    }

    private func describe(_ toolbar: NSToolbar?) -> String {
      guard let toolbar else { return "none" }
      return "\(toolbar.identifier) items=\(toolbar.items.count)"
    }
  }
#endif
