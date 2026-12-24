public import Foundation
import OmnigentPlatform
private import os

/// What layout did lately, readable from another thread when the main thread stops returning
/// to its run loop. Every build counts the changes of each probed value, so a stall can name
/// what kept changing. Debug builds also keep the latest ``LoopProbe`` changes and a count of
/// layout passes per name once a host sets ``isEnabled``.
public nonisolated enum HangTrace {
  /// How many changes ``report(since:)`` lists.
  static let keptChanges = 30
  /// How many names ``report(since:)`` and ``busiest(since:)`` list.
  static let reportedPasses = 12
  /// How many probed values are counted before the counts start again.
  static let keptSources = 512

  /// One probed value of one view.
  struct Source: Hashable, Sendable {
    var name: String
    /// Tells apart views probing the same value; 0 for a value there is one of.
    var tag = 0

    var label: String { tag == 0 ? name : "\(name) \(tag)" }
  }

  /// How often each probed value had changed at one moment.
  public struct Tallies: Sendable {
    fileprivate var counts: [Source: Int] = [:]
    /// How many times the counts have started again.
    fileprivate var restarts = 0

    /// How often the value called `name` changed since `earlier`, over every view probing it.
    func count(_ name: String, since earlier: Self) -> Int {
      added(since: earlier).reduce(0) { $1.key.name == name ? $0 + $1.value : $0 }
    }

    /// What each count grew by since `earlier`; all of it when the counts started again since.
    fileprivate func added(since earlier: Self) -> [Source: Int] {
      guard earlier.restarts == restarts else { return counts }
      var added = counts
      for (source, count) in counts { added[source] = count - (earlier.counts[source] ?? 0) }
      return added
    }
  }

  private struct State {
    var isEnabled = false
    var changes: [String] = []
    var passes: [String: Int] = [:]
    var tallies = Tallies()
  }

  private static let state = OSAllocatedUnfairLock(initialState: State())

  /// Whether changes and passes are kept.
  public static var isEnabled: Bool {
    get { state.withLock { $0.isEnabled } }
    set { state.withLock { $0.isEnabled = newValue } }
  }

  /// Counts one change of a probed value. Builds no string, so it is always on.
  static func tally(_ source: Source) {
    state.withLock {
      if $0.tallies.counts.count >= keptSources, $0.tallies.counts[source] == nil {
        $0.tallies.counts.removeAll(keepingCapacity: true)
        $0.tallies.restarts += 1
      }
      $0.tallies.counts[source, default: 0] += 1
    }
  }

  /// The change counts so far, to compare a later moment against.
  public static func tallies() -> Tallies {
    state.withLock { $0.tallies }
  }

  /// The probed values that changed most since `earlier`, most first; "nothing probed" when
  /// none did.
  public static func busiest(since earlier: Tallies) -> String {
    let grown: [(name: String, count: Int)] = tallies().added(since: earlier).compactMap {
      $0.value > 0 ? ($0.key.label, $0.value) : nil
    }
    return grown.isEmpty ? "nothing probed" : top(grown)
  }

  /// Keeps the latest change of a probed value.
  static func change(_ line: @autoclosure () -> String) {
    guard isEnabled else { return }
    let line = line()
    state.withLock {
      $0.changes.append(line)
      if $0.changes.count > keptChanges * 2 { $0.changes.removeFirst(keptChanges) }
    }
  }

  /// Counts one layout pass over `name`.
  static func pass(_ name: @autoclosure () -> String) {
    guard isEnabled else { return }
    let name = name()
    state.withLock { $0.passes[name, default: 0] += 1 }
  }

  /// The pass counts so far, to compare a later report against.
  public static func passCounts() -> [String: Int] {
    state.withLock { $0.passes }
  }

  /// The names with the most passes since `earlier`, and the latest changes.
  public static func report(since earlier: [String: Int]) -> String {
    let current = state.withLock { $0 }
    let grown = current.passes.compactMap { name, count -> (name: String, count: Int)? in
      let added = count - (earlier[name] ?? 0)
      return added > 0 ? (name, added) : nil
    }
    return "passes: \(grown.isEmpty ? "none" : top(grown))\n"
      + "changes: \(current.changes.suffix(keptChanges).joined(separator: " | "))"
  }

  /// The largest counts, most first.
  private static func top(_ counts: [(name: String, count: Int)]) -> String {
    counts.sorted { ($0.count, $1.name) > ($1.count, $0.name) }
      .prefix(reportedPasses).map { "\($0.name) +\($0.count)" }.joined(separator: ", ")
  }

  /// Forgets everything, for tests. The counts start again, as they do when full.
  static func reset() {
    state.withLock { $0 = State(tallies: Tallies(restarts: $0.tallies.restarts + 1)) }
  }
}

/// The unified log's place for loop and stall reports, in every build:
/// `log show --last 30m --predicate 'subsystem == "ai.omnigent.performance" AND category == "hang"'`.
/// Lines hold names, row ids, counts and sizes, never what a conversation says.
nonisolated enum HangLog {
  private static let logger = Logger(subsystem: PerformanceSignposts.subsystem, category: "hang")

  static func write(_ line: String) {
    logger.fault("\(line, privacy: .public)")
  }
}

/// Reports state that layout keeps changing many times a second for seconds on end, the mark
/// of a feedback loop (a dock resizing the view that measures it); a resize changes it as
/// often, but only while the window moves. A report goes to ``sink`` when a host such as the
/// Mac app's chaos driver set one, and to the unified log otherwise.
public enum LoopProbe {
  /// Receives one line per loop found, in place of the unified log.
  public static var sink: ((String) -> Void)?
  /// Changes within a second that make it a busy second.
  static let limit = 30
  /// Busy seconds in a row that make a loop.
  static let busySeconds = 3
  /// Loops reported per name, so one that never ends is not logged on every frame.
  static let reportsPerName = 5
  /// The latest changes a report lists, enough to tell a value flipping from one growing.
  static let reportedChanges = 6

  private struct Window {
    var start: Date
    var changes = 0
    /// Busy seconds just before this one.
    var busyBefore = 0
    var reports = 0
    /// The details of the changes that complete a loop, oldest first.
    var recent: [String] = []

    /// Whether this second completes a loop still worth a report if it turns out busy.
    var mayReport: Bool { busyBefore + 1 >= busySeconds && reports < reportsPerName }
  }

  private static var windows: [HangTrace.Source: Window] = [:]
  /// Until when changes are not counted.
  private static var quietUntil: Date?

  /// Counts nothing for `seconds`: the host is resizing a window itself, which changes
  /// layout every frame. A loop that outlasts it is reported once it has gone on as long.
  public static func quiet(for seconds: TimeInterval, from now: Date = Date()) {
    quietUntil = max(quietUntil ?? now, now.addingTimeInterval(seconds))
  }

  /// Records that `name` changed. `detail` describes its state for the report and is only
  /// read for the changes a report lists, so a change costs a count and no string.
  /// - Parameters:
  ///   - name: The probed value, a literal.
  ///   - tag: Tells apart views probing the same value.
  ///   - now: The time of the change.
  ///   - detail: The state, with nothing private in it.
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
      let wasBusy = window.changes >= limit && elapsed < 2
      window = Window(
        start: now, busyBefore: wasBusy ? window.busyBefore + 1 : 0, reports: window.reports)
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

  /// Forgets every count, for tests.
  static func reset() {
    windows = [:]
    quietUntil = nil
  }
}

/// The main thread's run loop, for work that must wait until that thread is back at it.
nonisolated enum MainRunLoop {
  /// Runs `block` once the main thread is next back at its run loop, in any common mode. A
  /// block on the run loop, not the main queue: a modal loop inside a main-queue job never
  /// drains that queue.
  static func perform(_ block: @escaping @Sendable () -> Void) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, block)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// Runs `block` on the main thread `seconds` from now, in any common mode: a run loop timer,
  /// for the same reason.
  static func perform(after seconds: TimeInterval, _ block: @escaping @Sendable () -> Void) {
    let fires = CFAbsoluteTimeGetCurrent() + seconds
    let timer = CFRunLoopTimerCreateWithHandler(nil, fires, 0, 0, 0) { _ in block() }
    CFRunLoopAddTimer(CFRunLoopGetMain(), timer, .commonModes)
  }

  /// After Core Animation's own observer, which lays out and commits a frame at 2 000 000.
  static let afterDisplayOrder: CFIndex = 2_500_000

  /// Runs `block` back at the run loop once the main thread has laid out and committed its
  /// next frame, which it does before the loop waits or exits.
  static func performAfterDisplay(_ block: @escaping @Sendable () -> Void) {
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, activities, false, afterDisplayOrder
    ) { _, _ in
      perform(block)
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
}

/// Which lines a stall of the main thread is worth: one once it has lasted ``threshold``,
/// one each time it has lasted twice as long again, and one when it ends.
nonisolated struct StallReports {
  /// Lines while one stall lasts, so one that never ends is not logged for ever.
  static let reportsPerStall = 5
  /// Stalls reported per run.
  static let stallsReported = 100

  /// How long the main thread stays away from its run loop before it counts as a stall.
  let threshold: TimeInterval
  private var stalls = 0
  /// The silence the next line waits for, while a reported stall lasts.
  private var nextReport: TimeInterval?
  private var reports = 0
  private var longest: TimeInterval = 0

  init(threshold: TimeInterval) {
    self.threshold = threshold
  }

  /// The line to log now, if any.
  /// - Parameters:
  ///   - silent: How long ago the main thread last answered.
  ///   - busiest: What changed since it did, read only for a line.
  /// - Returns: The line, or `nil` when there is nothing to say.
  mutating func check(silentFor silent: TimeInterval, busiest: () -> String) -> String? {
    guard silent >= threshold else {
      guard nextReport != nil else { return nil }
      nextReport = nil
      return "STALL ended: the main thread was busy for \(Self.seconds(longest))"
    }
    if nextReport == nil {
      guard stalls < Self.stallsReported else { return nil }
      stalls += 1
      reports = 0
      nextReport = threshold
    }
    longest = silent
    guard let due = nextReport, silent >= due, reports < Self.reportsPerStall else { return nil }
    reports += 1
    nextReport = due * 2
    return "STALL main thread busy for \(Self.seconds(silent)); changed meanwhile: \(busiest())"
  }

  private static func seconds(_ interval: TimeInterval) -> String {
    "\((interval * 10).rounded() / 10) s"
  }
}

/// Says in the unified log when the main thread stops returning to its run loop, which no
/// code on that thread can: for how long, and which probed values kept changing meanwhile
/// (``HangTrace``). Its own thread asks the main run loop for a beat twice a second.
public nonisolated final class MainThreadWatch: Sendable {
  /// The app's watch.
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

  /// - Parameters:
  ///   - threshold: How long without a beat counts as a stall.
  ///   - interval: How often to ask for a beat.
  ///   - write: Receives each line.
  ///   - onMain: Runs a block when the main thread is next back at its run loop.
  init(
    threshold: TimeInterval = 1, interval: TimeInterval = 0.5,
    write: @escaping @Sendable (String) -> Void = HangLog.write,
    onMain: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = MainRunLoop.perform
  ) {
    let now = ProcessInfo.processInfo.systemUptime
    state = OSAllocatedUnfairLock(
      initialState: State(
        lastBeat: now, lastCheck: now, reports: StallReports(threshold: threshold)))
    self.interval = interval
    self.write = write
    self.onMain = onMain
  }

  /// Starts watching; a second call does nothing.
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

  /// Stops watching.
  func stop() {
    state.withLock { $0.isRunning = false }
  }

  /// Asks the main thread for a beat and logs what the wait for the last one is worth. Time
  /// is the system's uptime, which a sleeping Mac does not advance.
  func check(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    onMain { [self] in beat() }
    let line = state.withLock { state -> String? in
      // This thread was held up itself (the process napped), so the wait says nothing.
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

  /// The main thread answered.
  func beat(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    let tallies = HangTrace.tallies()
    state.withLock {
      $0.lastBeat = now
      $0.sinceBeat = tallies
    }
  }
}
