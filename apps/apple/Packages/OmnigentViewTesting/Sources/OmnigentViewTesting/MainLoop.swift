#if os(macOS)
  public import AppKit

  /// Waits that end as soon as the main thread is at rest instead of after a fixed sleep.
  @MainActor public enum MainLoop {
    /// Runs the main run loop until it is at rest, or until `limit` passes.
    public static func settle(limit: TimeInterval = 0.1, windows: [NSWindow] = []) {
      let (deadline, idleTurns) = (CFAbsoluteTimeGetCurrent() + limit, 3)
      var idle = 0
      while idle < idleTurns, CFAbsoluteTimeGetCurrent() < deadline {
        idle =
          runTurn(until: deadline, windows: windows)
            || PauseTracker.hasPause(endingBefore: deadline)
          ? 0 : idle + 1
      }
    }
    /// Settles the main run loop while suspending between turns so ready main actor tasks run.
    public static func settleTasks(limit: Duration = .milliseconds(100), windows: [NSWindow] = [])
      async
    {
      let deadline = CFAbsoluteTimeGetCurrent() + limit.seconds
      var idle = 0
      while idle < 3, CFAbsoluteTimeGetCurrent() < deadline {
        let busy = runTurn(until: deadline, windows: windows)
        await Task.yield()
        idle = busy || PauseTracker.hasPause(endingBefore: deadline) ? 0 : idle + 1
      }
    }
    /// Runs the loop and suspends until `condition` holds or `timeout` expires.
    public static func waitUntil(
      timeout: Duration = .seconds(10), windows: [NSWindow] = [], idleRecheck: Duration? = nil,
      _ condition: () throws -> Bool
    ) async rethrows -> Bool {
      let start = CFAbsoluteTimeGetCurrent()
      let deadline = start + timeout.seconds
      var (checkedAt, isDue) = (start, true)
      while CFAbsoluteTimeGetCurrent() < deadline {
        if isDue {
          if try condition() { return true }
          checkedAt = CFAbsoluteTimeGetCurrent()
        }
        let busy = runTurn(until: deadline, windows: windows)
        await Task.yield()
        isDue =
          idleRecheck.map { busy || CFAbsoluteTimeGetCurrent() - checkedAt >= $0.seconds } ?? true
      }
      return try condition()
    }
    /// Runs the loop until `condition` holds, without suspending.
    public static func settle(until condition: () throws -> Bool, timeout: TimeInterval = 10)
      rethrows -> Bool
    {
      let deadline = CFAbsoluteTimeGetCurrent() + timeout
      while CFAbsoluteTimeGetCurrent() < deadline {
        if try condition() { return true }
        _ = runTurn(until: deadline, windows: [])
      }
      return try condition()
    }
    /// Runs the loop for all of `seconds`.
    public static func run(for seconds: TimeInterval) {
      _ = poll(until: CFAbsoluteTimeGetCurrent() + seconds)
    }
    private static func runTurn(until deadline: CFAbsoluteTime, windows: [NSWindow]) -> Bool {
      let (start, watched) = (CFAbsoluteTimeGetCurrent(), withSheetsAndChildren(windows))
      let drawingBefore = watched.map { $0.isVisible && $0.viewsNeedDisplay }
      var busy = poll(until: min(start + 0.002, deadline))
      for (win, needed) in zip(watched, drawingBefore) {
        if needed, !win.viewsNeedDisplay { busy = true }
        if let root = unsafe win.contentView?.superview ?? win.contentView,
          finishPendingLayout(root)
        {
          busy = true
        }
      }
      return busy
    }
    private static func poll(until end: CFAbsoluteTime) -> Bool {
      var handled = false
      repeat {
        if runPass(until: end) { handled = true }
        sched_yield()
      } while CFAbsoluteTimeGetCurrent() < end
      return handled
    }
    private static func runPass(until end: CFAbsoluteTime) -> Bool {
      let main = CFRunLoopGetMain()
      let obs = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
      ) { _, _ in _ = (CFRunLoopStop(main), CFRunLoopWakeUp(main)) }
      CFRunLoopAddObserver(main, obs, .defaultMode)
      defer { CFRunLoopObserverInvalidate(obs) }
      var handled = false
      while true {
        guard CFRunLoopRunInMode(.defaultMode, 1, true) == .handledSource else { return handled }
        handled = true
        guard CFRunLoopObserverIsValid(obs), CFAbsoluteTimeGetCurrent() < end else {
          return handled
        }
      }
    }
    private static func withSheetsAndChildren(_ windows: [NSWindow]) -> [NSWindow] {
      var (found, pending): ([NSWindow], [NSWindow]) = ([], windows.reversed())
      while let win = pending.popLast() {
        guard !found.contains(where: { $0 === win }) else { continue }
        found.append(win)
        pending.append(contentsOf: (win.childWindows ?? []).reversed())
        if let sheet = win.attachedSheet { pending.append(sheet) }
      }
      return found
    }
    private static func finishPendingLayout(_ root: NSView) -> Bool {
      var pending = [root]
      while let view = pending.popLast() {
        if view.isHidden { continue }
        if view.needsLayout || view.needsUpdateConstraints {
          _ = (root.updateConstraintsForSubtreeIfNeeded(), root.layoutSubtreeIfNeeded())
          return true
        }
        pending.append(contentsOf: view.subviews)
      }
      return false
    }
  }
  extension Duration {
    var seconds: TimeInterval {
      TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
  }
#endif
