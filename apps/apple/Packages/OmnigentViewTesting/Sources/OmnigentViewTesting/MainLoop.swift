#if os(macOS)
  public import AppKit

  /// Waits that end as soon as the main thread has nothing left to do, instead of after a fixed
  /// time. A duration passed to them is only a limit, reached when work keeps coming.
  ///
  /// At rest means a few short run loop turns in a row did no work: no source or event was
  /// handled and the given windows had no layout pending and drew nothing. Work still to come at a
  /// later time, a timer or a `Task.sleep`, is not waited for, except that ``settleTasks`` waits
  /// out the views' own timed pauses (`Theme.Timing`): wait for anything else's effect with
  /// ``waitUntil(timeout:windows:idleRecheck:_:)``, or for the time with ``run(for:)``.
  @MainActor
  public enum MainLoop {
    /// One turn: short, so a wait ends within a few milliseconds of the work running out.
    static let turn: TimeInterval = 0.002
    /// Idle turns in a row that count as at rest.
    static let idleTurns = 3

    /// Runs the main run loop until it is at rest, or until `limit` passes.
    public static func settle(limit: TimeInterval = 0.1, windows: [NSWindow] = []) {
      let deadline = CFAbsoluteTimeGetCurrent() + limit
      var idle = 0
      while idle < idleTurns, CFAbsoluteTimeGetCurrent() < deadline {
        var activity = runTurn(until: deadline, windows: windows)
        // Time passes as it did for a fixed wait: a view's pause ending within it ends first.
        if PauseTracker.hasPause(endingBefore: deadline) { activity.insert(.pause) }
        idle = activity.isEmpty ? idle + 1 : 0
      }
    }

    /// Settles as ``settle(limit:windows:)`` does, suspending between turns so ready main actor
    /// tasks run too, and waiting out views' timed pauses (`Theme.Timing`) ending before `limit`.
    public static func settleTasks(
      limit: Duration = .milliseconds(100), windows: [NSWindow] = []
    ) async {
      let deadline = CFAbsoluteTimeGetCurrent() + limit.seconds
      var idle = 0
      while idle < idleTurns, CFAbsoluteTimeGetCurrent() < deadline {
        var activity = runTurn(until: deadline, windows: windows)
        await Task.yield()
        if PauseTracker.hasPause(endingBefore: deadline) { activity.insert(.pause) }
        idle = activity.isEmpty ? idle + 1 : 0
      }
    }

    /// Runs the loop and suspends until `condition` holds, checking after each turn (or on
    /// activity / every `idleRecheck` interval when provided).
    public static func waitUntil(
      timeout: Duration = .seconds(10), windows: [NSWindow] = [], idleRecheck: Duration? = nil,
      _ condition: () throws -> Bool
    ) async rethrows -> Bool {
      let start = CFAbsoluteTimeGetCurrent()
      let deadline = start + timeout.seconds
      var checkedAt = start
      var isDue = true
      while CFAbsoluteTimeGetCurrent() < deadline {
        if isDue {
          if try condition() { return true }
          checkedAt = CFAbsoluteTimeGetCurrent()
        }
        let activity = runTurn(until: deadline, windows: windows)
        await Task.yield()
        isDue =
          idleRecheck.map {
            !activity.isEmpty || CFAbsoluteTimeGetCurrent() - checkedAt >= $0.seconds
          } ?? true
      }
      return try condition()
    }

    /// Runs the loop until `condition` holds, without suspending: main actor tasks don't run.
    public static func settle(
      until condition: () throws -> Bool, timeout: TimeInterval = 10
    ) rethrows -> Bool {
      let deadline = CFAbsoluteTimeGetCurrent() + timeout
      while CFAbsoluteTimeGetCurrent() < deadline {
        if try condition() { return true }
        _ = runTurn(until: deadline, windows: [])
      }
      return try condition()
    }

    /// Runs the loop for all of `seconds`, for what needs real time to pass, such as a timer.
    public static func run(for seconds: TimeInterval) {
      _ = poll(until: CFAbsoluteTimeGetCurrent() + seconds)
    }

    /// What a turn of the loop did; empty when it was idle.
    struct Activity: OptionSet {
      let rawValue: Int
      static let source = Self(rawValue: 1 << 0)
      static let layout = Self(rawValue: 1 << 2)
      static let drawing = Self(rawValue: 1 << 3)
      static let pause = Self(rawValue: 1 << 4)
    }

    /// Runs one short turn of the loop and finishes the windows' pending layout.
    static func runTurn(until deadline: CFAbsoluteTime, windows: [NSWindow]) -> Activity {
      let start = CFAbsoluteTimeGetCurrent()
      let watched = withSheetsAndChildren(windows)
      let drawingBefore = watched.map { $0.isVisible && $0.viewsNeedDisplay }
      var activity: Activity = []
      if poll(until: min(start + turn, deadline)) { activity.insert(.source) }
      for (window, neededDrawing) in zip(watched, drawingBefore) {
        // The loop's own display pass draws a window; a flag that never clears is no work, as
        // with a transparent window off every display.
        if neededDrawing, !window.viewsNeedDisplay { activity.insert(.drawing) }
        if let root = frameView(of: window), finishPendingLayout(root) {
          activity.insert(.layout)
        }
      }
      return activity
    }

    /// Runs whole passes of the loop until `end` without sleeping, avoiding coarse VM timers.
    static func poll(until end: CFAbsoluteTime) -> Bool {
      var handled = false
      repeat {
        if runPass(until: end) { handled = true }
        sched_yield()
      } while CFAbsoluteTimeGetCurrent() < end
      return handled
    }

    /// Runs one pass of the main run loop through its layout/display/commit observers, then stops
    /// it instead of letting it sleep.
    static func runPass(until end: CFAbsoluteTime) -> Bool {
      let main = CFRunLoopGetMain()
      let passEnd = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
      ) { _, _ in
        CFRunLoopStop(main)
        CFRunLoopWakeUp(main)
      }
      CFRunLoopAddObserver(main, passEnd, .defaultMode)
      defer { CFRunLoopObserverInvalidate(passEnd) }
      var handled = false
      while true {
        switch CFRunLoopRunInMode(.defaultMode, 1, true) {
        case .handledSource: handled = true
        case .stopped, .finished, .timedOut: return handled
        @unknown default: return handled
        }
        // A source ended the pass before its wait; run on to the observers.
        guard CFRunLoopObserverIsValid(passEnd), CFAbsoluteTimeGetCurrent() < end else {
          return handled
        }
      }
    }

    static func frameView(of window: NSWindow) -> NSView? {
      unsafe window.contentView?.superview ?? window.contentView
    }

    static func withSheetsAndChildren(_ windows: [NSWindow]) -> [NSWindow] {
      var found: [NSWindow] = []
      var pending = windows.reversed() as [NSWindow]
      while let window = pending.popLast() {
        guard !found.contains(where: { $0 === window }) else { continue }
        found.append(window)
        pending.append(contentsOf: (window.childWindows ?? []).reversed())
        if let sheet = window.attachedSheet { pending.append(sheet) }
      }
      return found
    }

    static func finishPendingLayout(_ content: NSView) -> Bool {
      guard hasPendingLayout(content) else { return false }
      content.updateConstraintsForSubtreeIfNeeded()
      content.layoutSubtreeIfNeeded()
      return true
    }

    static func hasPendingLayout(_ root: NSView) -> Bool {
      firstPendingLayout(under: root) != nil
    }

    static func firstPendingLayout(under root: NSView) -> NSView? {
      var pending: [NSView] = [root]
      while let view = pending.popLast() {
        if view.isHidden { continue }
        if view.needsLayout || view.needsUpdateConstraints { return view }
        pending.append(contentsOf: view.subviews)
      }
      return nil
    }
  }

  extension Duration {
    var seconds: TimeInterval {
      let (seconds, attoseconds) = components
      return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
  }
#endif
