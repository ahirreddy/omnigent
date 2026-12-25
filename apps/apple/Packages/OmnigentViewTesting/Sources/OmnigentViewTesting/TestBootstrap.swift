#if os(macOS)
  import Darwin
  import Foundation
  import OmnigentViewTestingBootstrap
  import os

  @_cdecl("omnigent_view_testing_track_pauses") func trackPauses() { PauseTracker.install() }
  @_cdecl("omnigent_view_testing_install_runner_loop_shield") func installRunnerLoopShield() {
    RunnerLoopShield.install()
  }
  @_cdecl("omnigent_view_testing_clear_earlier_settings") func clearEarlierSettings() {
    TestRunnerSettings.clearEarlierRun()
  }
  @_cdecl("omnigent_view_testing_apply_environment_defaults") func applyEnvironmentDefaults() {
    TestRunnerSettings.applyEnvironmentDefaults()
  }
  @_cdecl("omnigent_view_testing_overlay_scroll_bars") func overlayScrollBars() {
    TestRunnerSettings.overlayScrollBars()
  }
  @_cdecl("omnigent_view_testing_quiet_motion") func quietMotion() {
    TestRunnerSettings.quietMotion()
  }

  enum MenuTrackingLockError: Error, Equatable { case unavailable(Int32) }
  enum MenuTrackingLock {
    static let path = "/tmp/omnigent-offscreen-menu-tracking.lock"
    static func holding<Out>(at file: String = path, _ body: () throws -> Out) throws -> Out {
      let desc = unsafe open(file, O_CREAT | O_RDWR | O_CLOEXEC, 0o666)
      guard desc >= 0, flock(desc, LOCK_EX) == 0 else {
        let err = errno
        if desc >= 0 { close(desc) }
        throw MenuTrackingLockError.unavailable(err)
      }
      defer { close(desc) }
      return try body()
    }
  }
  enum PauseTracker {
    private static let ends = OSAllocatedUnfairLock(initialState: [CFAbsoluteTime]())
    private static let installed = OSAllocatedUnfairLock(initialState: false)
    static func install() {
      guard
        installed.withLock({ flag in
          defer { flag = true }
          return !flag
        })
      else { return }
      NotificationCenter.default.addObserver(
        forName: Notification.Name("OmnigentPauseBegan"), object: nil, queue: nil
      ) { note in
        if let secs = note.userInfo?["seconds"] as? Double, secs > 0 {
          let now = CFAbsoluteTimeGetCurrent()
          ends.withLock {
            $0.removeAll { $0 <= now }
            $0.append(now + secs + 0.05)
          }
        }
      }
    }
    static func hasPause(endingBefore deadline: CFAbsoluteTime) -> Bool {
      let now = CFAbsoluteTimeGetCurrent()
      return ends.withLock { $0.contains { $0 > now && $0 < deadline } }
    }
  }
  enum RunnerLoopShield {
    static var isRequested: Bool { omnigent_view_testing_shield_requested() == 1 }
    static func install() {
      let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent(), 0, 0, 0) { _ in
        guard isDirectlyOnRunnerLoop(callStack: Thread.callStackSymbols) else {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { install() }
          return
        }
        while CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false) != .finished {}
      }
      CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .defaultMode)
    }
    static func isDirectlyOnRunnerLoop(callStack: [String]) -> Bool {
      callStack.contains { $0.contains("swift_task_asyncMainDrainQueue") }
        && !callStack.contains { $0.contains("SERVICING_THE_MAIN_DISPATCH_QUEUE") }
    }
  }
  enum TestRunnerSettings {
    static func domainToClear(processName: String) -> String? {
      ["swiftpm-testing-helper", "xctest"].contains {
        processName == $0 || (processName.hasPrefix("\($0)-") && processName.count > $0.count + 1)
      } ? processName : nil
    }
    static func clearEarlierRun() {
      if let dom = domainToClear(processName: ProcessInfo.processInfo.processName) {
        UserDefaults.standard.removePersistentDomain(forName: dom)
      }
    }
    private static func merge(_ entries: [String: Any]) {
      let defs = UserDefaults.standard
      var args = defs.volatileDomain(forName: UserDefaults.argumentDomain)
      args.merge(entries) { _, next in next }
      defs.setVolatileDomain(args, forName: UserDefaults.argumentDomain)
    }
    static func overlayScrollBars() { merge(["AppleShowScrollBars": "WhenScrolling"]) }
    static func environmentDefaults(_ value: String) -> [String: String] {
      value.split(separator: ";").reduce(into: [:]) { map, pair in
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let key = parts[0].trimmingCharacters(in: .whitespaces)
        if parts.count == 2, !key.isEmpty {
          map[key] = parts[1].trimmingCharacters(in: .whitespaces)
        }
      }
    }
    static func applyEnvironmentDefaults() {
      if let val = ProcessInfo.processInfo.environment["OMNIGENT_TEST_DEFAULTS"] {
        merge(environmentDefaults(val))
      }
    }
    static func quietMotion() {
      merge([
        "OmnigentDisableAnimations": true, "OmnigentReportsPauses": true,
        "NSWindowResizeTime": 0.001, "NSAutomaticWindowAnimationsEnabled": false,
        "NSScrollAnimationEnabled": false,
      ])
    }
  }
#endif
