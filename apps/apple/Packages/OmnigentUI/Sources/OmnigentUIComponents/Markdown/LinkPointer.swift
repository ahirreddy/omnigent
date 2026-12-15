#if os(macOS)
  import AppKit

  /// Reassert the pointing hand after the window updates its cursors until the pointer leaves.
  final class LinkHandTurns {
    private var observer: CFRunLoopObserver?
    private let turnEnded: @MainActor () -> Void

    init(_ turnEnded: @escaping @MainActor () -> Void) {
      self.turnEnded = turnEnded
    }

    /// Whether each turn's end is reported.
    var isWatching = false {
      didSet {
        guard isWatching != oldValue else { return }
        if isWatching { start() } else { stop() }
      }
    }

    private func start() {
      let turnEnded = turnEnded
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
      ) { _, _ in
        MainActor.assumeIsolated { turnEnded() }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      self.observer = observer
    }

    /// Reports a turn's end now, as the run loop does before it sleeps; for tests, whose loop
    /// never sleeps.
    func endTurn() {
      guard isWatching else { return }
      turnEnded()
    }

    private func stop() {
      if let observer { CFRunLoopObserverInvalidate(observer) }
      observer = nil
    }

    /// Where the pointer rests in `window` as a turn ends, or `nil` when the hand should be left
    /// alone: a selection drag keeps the text's I-beam, and a window behind another app's sets
    /// nothing. `location` stands in for the real pointer in tests.
    func restingLocation(in window: NSWindow?, given location: (() -> NSPoint)?) -> NSPoint? {
      guard NSEvent.pressedMouseButtons == 0, let window, window.isKeyWindow else { return nil }
      return location?() ?? window.mouseLocationOutsideOfEventStream
    }
  }
#endif
