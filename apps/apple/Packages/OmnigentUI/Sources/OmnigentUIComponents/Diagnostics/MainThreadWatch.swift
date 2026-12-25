public import Foundation
import OmnigentPlatform
private import os

/// Tracks recent layout probes and passes for main-thread stall diagnostics.
public nonisolated enum HangTrace {
  static let (keptChanges, reportedPasses, keptSources) = (30, 12, 512)
  struct Source: Hashable, Sendable {
    var name: String
    var tag = 0
    var label: String { tag == 0 ? name : "\(name) \(tag)" }
  }
  /// Snapshot of change counts per probed value.
  public struct Tallies: Sendable {
    fileprivate var counts: [Source: Int] = [:]
    fileprivate var restarts = 0
    func count(_ name: String, since earlier: Self) -> Int {
      added(since: earlier).reduce(0) { $1.key.name == name ? $0 + $1.value : $0 }
    }
    fileprivate func added(since earlier: Self) -> [Source: Int] {
      guard earlier.restarts == restarts else { return counts }
      return Dictionary(
        uniqueKeysWithValues: counts.map { ($0.key, $0.value - (earlier.counts[$0.key] ?? 0)) })
    }
  }
  private struct State {
    var isEnabled = false
    var changes: [String] = []
    var passes: [String: Int] = [:]
    var tallies = Tallies()
  }
  private static let state = OSAllocatedUnfairLock(initialState: State())
  /// Whether changes and layout passes are recorded.
  public static var isEnabled: Bool {
    get { state.withLock { $0.isEnabled } }
    set { state.withLock { $0.isEnabled = newValue } }
  }
  static func tally(_ source: Source) {
    state.withLock {
      if $0.tallies.counts.count >= keptSources, $0.tallies.counts[source] == nil {
        $0.tallies.counts.removeAll(keepingCapacity: true)
        $0.tallies.restarts += 1
      }
      $0.tallies.counts[source, default: 0] += 1
    }
  }
  /// Returns current change tallies.
  public static func tallies() -> Tallies { state.withLock { $0.tallies } }
  /// Returns the probed values that changed most since `earlier`.
  public static func busiest(since earlier: Tallies) -> String {
    let grown: [(name: String, count: Int)] = tallies().added(since: earlier).compactMap {
      $0.value > 0 ? ($0.key.label, $0.value) : nil
    }
    return grown.isEmpty ? "nothing probed" : top(grown)
  }
  static func change(_ line: @autoclosure () -> String) {
    guard isEnabled else { return }
    let line = line()
    state.withLock {
      $0.changes.append(line)
      if $0.changes.count > keptChanges * 2 { $0.changes.removeFirst(keptChanges) }
    }
  }
  static func pass(_ name: @autoclosure () -> String) {
    guard isEnabled else { return }
    let name = name()
    state.withLock { $0.passes[name, default: 0] += 1 }
  }
  /// Returns recorded layout pass counts.
  public static func passCounts() -> [String: Int] { state.withLock { $0.passes } }
  /// Summarizes layout passes and recent changes since `earlier`.
  public static func report(since earlier: [String: Int]) -> String {
    let current = state.withLock { $0 }
    let grown = current.passes.compactMap { name, count -> (name: String, count: Int)? in
      let added = count - (earlier[name] ?? 0)
      return added > 0 ? (name, added) : nil
    }
    return "passes: \(grown.isEmpty ? "none" : top(grown))\n"
      + "changes: \(current.changes.suffix(keptChanges).joined(separator: " | "))"
  }
  private static func top(_ counts: [(name: String, count: Int)]) -> String {
    counts.sorted { ($0.count, $1.name) > ($1.count, $0.name) }.prefix(reportedPasses).map {
      "\($0.name) +\($0.count)"
    }.joined(separator: ", ")
  }
  static func reset() {
    state.withLock { $0 = State(tallies: Tallies(restarts: $0.tallies.restarts + 1)) }
  }
}
nonisolated enum HangLog {
  private static let logger = Logger(subsystem: PerformanceSignposts.subsystem, category: "hang")
  static func write(_ line: String) { logger.fault("\(line, privacy: .public)") }
}
/// Detects sustained high-frequency layout feedback loops.
public enum LoopProbe {
  /// Optional override sink for detected loop reports.
  public static var sink: ((String) -> Void)?
  static let (limit, busySeconds, reportsPerName, reportedChanges) = (30, 3, 5, 6)
  private struct Window {
    var start: Date
    var changes = 0
    var busyBefore = 0
    var reports = 0
    var recent: [String] = []
    var mayReport: Bool { busyBefore + 1 >= busySeconds && reports < reportsPerName }
  }
  private static var windows: [HangTrace.Source: Window] = [:]
  private static var quietUntil: Date?
  /// Suppresses loop detection for `seconds` from `now`.
  public static func quiet(for seconds: TimeInterval, from now: Date = Date()) {
    quietUntil = max(quietUntil ?? now, now.addingTimeInterval(seconds))
  }
  /// Records a change to probed value `name` with lazy `detail`.
  public static func record(
    _ name: String, tag: Int = 0, at now: Date = Date(), _ detail: @autoclosure () -> String
  ) {
    let source = HangTrace.Source(name: name, tag: tag)
    HangTrace.tally(source)
    HangTrace.change("\(source.label): \(detail())")
    if let quietUntil, now < quietUntil {
      windows[source] = nil
      return
    }
    if windows.count >= HangTrace.keptSources { windows.removeAll(keepingCapacity: true) }
    var window = windows[source] ?? Window(start: now)
    let elapsed = now.timeIntervalSince(window.start)
    if elapsed > 1 {
      window = Window(
        start: now, busyBefore: window.changes >= limit && elapsed < 2 ? window.busyBefore + 1 : 0,
        reports: window.reports)
    }
    window.changes += 1
    if window.mayReport, window.changes > limit - reportedChanges, window.changes <= limit {
      window.recent.append(detail())
    }
    if window.changes == limit, window.mayReport {
      window.reports += 1
      (sink ?? HangLog.write)(
        "LOOP \(source.label) changed \(limit) times a second for \(busySeconds) seconds: "
          + window.recent.joined(separator: " | "))
    }
    windows[source] = window
  }
  static func reset() { (windows, quietUntil) = ([:], nil) }
}
nonisolated enum MainRunLoop {
  static func perform(_ block: @escaping @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, block)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
  static func onMain(_ block: @escaping @MainActor @Sendable () -> Void) {
    perform { MainActor.assumeIsolated(block) }
  }
  static func onMainAfterDisplay(_ block: @escaping @MainActor @Sendable () -> Void) {
    performAfterDisplay { MainActor.assumeIsolated(block) }
  }
  static func perform(after seconds: TimeInterval, _ block: @escaping @Sendable () -> Void) {
    let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0)
    { _ in block() }
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
  }
  static let afterDisplayOrder: CFIndex = 2_500_000
  static func performAfterDisplay(_ block: @escaping @Sendable () -> Void) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, afterDisplayOrder) {
      _, _ in perform(block)
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
}
nonisolated struct StallReports {
  static let (reportsPerStall, stallsReported) = (5, 100)
  let threshold: TimeInterval
  private var (stalls, reports) = (0, 0)
  private var nextReport: TimeInterval?
  private var longest: TimeInterval = 0
  init(threshold: TimeInterval) { self.threshold = threshold }
  mutating func check(silentFor silent: TimeInterval, busiest: () -> String) -> String? {
    guard silent >= threshold else {
      guard nextReport != nil else { return nil }
      nextReport = nil
      return "STALL ended: the main thread was busy for \((longest * 10).rounded() / 10) s"
    }
    if nextReport == nil {
      guard stalls < Self.stallsReported else { return nil }
      (stalls, reports, nextReport) = (stalls + 1, 0, threshold)
    }
    longest = silent
    guard let due = nextReport, silent >= due, reports < Self.reportsPerStall else { return nil }
    (reports, nextReport) = (reports + 1, due * 2)
    return
      "STALL main thread busy for \((silent * 10).rounded() / 10) s; changed meanwhile: \(busiest())"
  }
}
/// Logs main-thread stalls and the busiest probed layout values from a watchdog thread.
public nonisolated final class MainThreadWatch: Sendable {
  /// Shared process-wide main-thread watchdog.
  public static let shared = MainThreadWatch()
  private struct State {
    var isRunning = false
    var lastBeat: TimeInterval
    var lastCheck: TimeInterval
    var sinceBeat = HangTrace.Tallies()
    var reports: StallReports
  }
  private let state: OSAllocatedUnfairLock<State>
  private let interval: TimeInterval
  private let write: @Sendable (String) -> Void
  private let onMain: @Sendable (@escaping @Sendable () -> Void) -> Void
  init(
    threshold: TimeInterval = 1, interval: TimeInterval = 0.5,
    write: @escaping @Sendable (String) -> Void = HangLog.write,
    onMain: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = MainRunLoop.perform
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    state = OSAllocatedUnfairLock(
      initialState: State(
        lastBeat: now, lastCheck: now, reports: StallReports(threshold: threshold)))
    (self.interval, self.write, self.onMain) = (interval, write, onMain)
  }
  /// Starts watching the main run loop if not already running.
  public func start() {
    let starts = state.withLock { state in
      defer { state.isRunning = true }
      return !state.isRunning
    }
    guard starts else { return }
    Thread.detachNewThread { [self] in
      while state.withLock({ $0.isRunning }) {
        check()
        Thread.sleep(forTimeInterval: interval)
      }
    }
  }
  func stop() { state.withLock { $0.isRunning = false } }
  func check(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    onMain { [self] in beat() }
    let line = state.withLock { state -> String? in
      let wasHeld = now - state.lastCheck > max(1, interval * 4)
      state.lastCheck = now
      if wasHeld {
        state.lastBeat = now
        return nil
      }
      let since = state.sinceBeat
      return state.reports.check(silentFor: now - state.lastBeat) {
        HangTrace.busiest(since: since)
      }
    }
    if let line { write(line) }
  }
  func beat(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    let tallies = HangTrace.tallies()
    state.withLock { ($0.lastBeat, $0.sinceBeat) = (now, tallies) }
  }
}
