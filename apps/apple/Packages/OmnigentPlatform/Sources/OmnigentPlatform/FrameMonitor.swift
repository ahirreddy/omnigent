public import Foundation
public import os

#if DEBUG
  import Dispatch
  import MetricKit
  import OSLog
  import QuartzCore
  import notify
  #if os(macOS)
    public import AppKit
  #else
    public import UIKit
  #endif
#endif

/// Signposts around hot paths shared by macOS and iOS.
public enum PerformanceSignposts {
  /// Signpost subsystem identifier.
  public static let subsystem = "ai.omnigent.performance"
  /// Signposter for transcript layout and markdown hot paths.
  public static let transcript = OSSignposter(subsystem: subsystem, category: "transcript")
  /// Runs `body` inside a signposted interval.
  public static func measure<Result>(
    _ signposter: OSSignposter, _ name: StaticString, _ body: () throws -> Result
  ) rethrows -> Result {
    let state = signposter.beginInterval(name)
    defer { signposter.endInterval(name, state) }
    return try body()
  }
}

/// Frame pacing statistics over a run of display refreshes.
nonisolated public struct FrameStats: Sendable, Equatable {
  /// Number of frames recorded.
  public private(set) var frames = 0
  /// Total elapsed seconds across recorded frames.
  public private(set) var duration: TimeInterval = 0
  /// Accumulated hitch seconds beyond expected refresh intervals.
  public private(set) var hitchTime: TimeInterval = 0
  /// Estimated number of dropped display refreshes.
  public private(set) var dropped = 0
  /// Frames exceeding 8.3 ms.
  public private(set) var over8ms = 0
  /// Frames exceeding 16.7 ms.
  public private(set) var over16ms = 0
  /// Frames exceeding 33.3 ms.
  public private(set) var over33ms = 0
  /// Longest recorded frame interval in seconds.
  public private(set) var worst: TimeInterval = 0
  /// Shortest expected refresh interval seen, in seconds.
  public private(set) var refresh: TimeInterval = 0
  static let tolerance: TimeInterval = 0.001
  /// Creates empty frame statistics.
  public init() {}
  /// Records one display frame interval against its expected refresh duration.
  public mutating func record(interval: TimeInterval, expected: TimeInterval) {
    guard interval > 0, expected > 0 else { return }
    frames += 1
    duration += interval
    worst = max(worst, interval)
    refresh = refresh == 0 ? expected : min(refresh, expected)
    if interval > 1.0 / 120 + Self.tolerance { over8ms += 1 }
    if interval > 1.0 / 60 + Self.tolerance { over16ms += 1 }
    if interval > 1.0 / 30 + Self.tolerance { over33ms += 1 }
    if interval > expected * 1.5 {
      hitchTime += interval - expected
      let refreshes = Int(exactly: (interval / expected).rounded()) ?? .max
      let (total, overflowed) = dropped.addingReportingOverflow(max(refreshes - 1, 1))
      dropped = overflowed ? .max : total
    }
  }
  /// Average frames per second.
  public var framesPerSecond: Double { duration > 0 ? Double(frames) / duration : 0 }
  /// Hitch milliseconds per second.
  public var hitchRatio: Double { duration > 0 ? hitchTime * 1000 / duration : 0 }
  /// Single-line log summary.
  public var summary: String {
    "fps=\(Self.tenths(framesPerSecond)) frames=\(frames) hitch=\(Self.tenths(hitchRatio))ms/s"
      + " dropped=\(dropped) >8.3ms=\(over8ms) >16.7ms=\(over16ms) >33ms=\(over33ms)"
      + " worst=\(Self.tenths(worst * 1000))ms refresh=\(Self.tenths(refresh * 1000))ms"
  }
  private static func tenths(_ value: Double) -> Double { (value * 10).rounded() / 10 }
}

/// Duration statistics for main-thread run-loop passes.
nonisolated public struct RunLoopPassStats: Sendable, Equatable {
  /// Number of passes recorded.
  public private(set) var passes = 0
  /// Total busy time across passes, in seconds.
  public private(set) var busy: TimeInterval = 0
  /// Passes exceeding 8.3 ms.
  public private(set) var over8ms = 0
  /// Passes exceeding 16.7 ms.
  public private(set) var over16ms = 0
  /// Longest pass duration in seconds.
  public private(set) var worst: TimeInterval = 0
  private var durations: [TimeInterval] = []
  /// Creates empty pass statistics.
  public init() {}
  /// Records one run-loop pass duration in seconds.
  public mutating func record(_ duration: TimeInterval) {
    guard duration >= 0 else { return }
    passes += 1
    busy += duration
    worst = max(worst, duration)
    if duration > 1.0 / 120 { over8ms += 1 }
    if duration > 1.0 / 60 { over16ms += 1 }
    durations.append(duration)
  }
  /// Returns the duration at `fraction` percentile, in seconds.
  public func percentile(_ fraction: Double) -> TimeInterval {
    guard !durations.isEmpty else { return 0 }
    let sorted = durations.sorted()
    let rank = Int((fraction * Double(sorted.count)).rounded(.up)) - 1
    return sorted[min(max(rank, 0), sorted.count - 1)]
  }
  /// Single-line log summary.
  public var summary: String {
    "loop.passes=\(passes) loop.busy=\(Self.milliseconds(busy))ms"
      + " loop.p50=\(Self.milliseconds(percentile(0.5)))ms"
      + " loop.p95=\(Self.milliseconds(percentile(0.95)))ms"
      + " loop.p99=\(Self.milliseconds(percentile(0.99)))ms"
      + " loop.>8.3ms=\(over8ms) loop.>16.7ms=\(over16ms)"
      + " loop.worst=\(Self.milliseconds(worst))ms"
  }
  private static func milliseconds(_ seconds: TimeInterval) -> Double {
    (seconds * 10_000).rounded() / 10
  }
}

#if DEBUG
  /// Observes Darwin notifications posted by external tooling.
  @MainActor
  public enum DarwinNotifications {
    /// Registers `handler` on the main queue for Darwin notification `name`.
    @discardableResult
    public static func observe(_ name: String, _ handler: @escaping @MainActor () -> Void) -> Int32
    {
      var token: Int32 = 0
      let status = unsafe notify_register_dispatch(name, &token, .main) { _ in
        MainActor.assumeIsolated { handler() }
      }
      precondition(
        status == NOTIFY_STATUS_OK, "notify_register_dispatch(\(name)) failed: \(status)")
      return token
    }
    /// Cancels a registration returned by ``observe(_:_:)``.
    public static func cancel(_ token: Int32) { notify_cancel(token) }
  }

  /// Non-interactive view forwarding named performance Darwin notifications while mounted.
  @MainActor public final class PerformanceHooks: NativeView {
    private let names: [String]
    private let action: @MainActor (String) -> Void
    private var tokens: [Int32] = []
    /// Observes `names` under `ai.omnigent.perf.` while attached to a window.
    public init(_ names: [String], action: @escaping @MainActor (String) -> Void) {
      (self.names, self.action) = (names, action)
      super.init(frame: .zero)
      setInteractionEnabled(false)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    isolated deinit { cancel() }
    #if os(macOS)
      public override func hitTest(_ point: NSPoint) -> NSView? { nil }
      public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        update(attached: unsafe window != nil)
      }
    #else
      public override func didMoveToWindow() {
        super.didMoveToWindow()
        update(attached: window != nil)
      }
    #endif
    private func update(attached: Bool) {
      cancel()
      guard attached else { return }
      tokens = names.map { name in
        DarwinNotifications.observe("ai.omnigent.perf.\(name)") { [weak self] in
          self?.action(name)
        }
      }
    }
    private func cancel() {
      for token in tokens { DarwinNotifications.cancel(token) }
      tokens.removeAll()
    }
  }

  @MainActor
  final class PerfCommandFile {
    private static let logger = Logger(subsystem: FrameMonitor.subsystem, category: "commands")
    private let file = FileManager.default.temporaryDirectory.appending(path: "perf-command")
    private var lastSequence: Int?
    private var timer: Timer?
    func start() {
      timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.check() }
      }
    }
    private func check() {
      let text: String
      do {
        text = try String(contentsOf: file, encoding: .utf8)
      } catch CocoaError.fileReadNoSuchFile {
        return
      } catch {
        Self.logger.error(
          "Reading the command file: \(error.localizedDescription, privacy: .public)")
        return
      }
      let commands = Self.commands(in: text)
      guard let newest = commands.map(\.sequence).max() else { return }
      defer { lastSequence = newest }
      if lastSequence == nil, let modified = Self.modified(file),
        modified < Date().addingTimeInterval(-2)
      {
        return
      }
      for command in commands where command.sequence > (lastSequence ?? 0) {
        unsafe notify_post("ai.omnigent.perf.\(command.name)")
      }
    }
    static func commands(in text: String) -> [(sequence: Int, name: String)] {
      text.split(whereSeparator: \.isNewline).compactMap { line in
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let sequence = Int(parts[0]) else { return nil }
        let name = String(parts[1]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (sequence, name)
      }
    }
    static func modified(_ file: URL) -> Date? {
      do {
        return try file.resourceValues(forKeys: [.contentModificationDateKey])
          .contentModificationDate
      } catch {
        logger.error(
          "Reading the command file's date: \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  final class MetricKitLog: NSObject, MXMetricManagerSubscriber {
    private static let logger = Logger(subsystem: FrameMonitor.subsystem, category: "metrickit")
    func didReceive(_ payloads: [MXMetricPayload]) {
      for payload in payloads { Self.log("metrics", payload.jsonRepresentation()) }
    }
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
      for payload in payloads { Self.log("diagnostics", payload.jsonRepresentation()) }
    }
    private static func log(_ kind: String, _ json: Data) {
      guard let line = logLine(kind, json) else {
        logger.error("\(kind, privacy: .public): a payload that is not UTF-8 JSON")
        return
      }
      logger.notice("\(line, privacy: .public)")
    }
    static func logLine(_ kind: String, _ json: Data) -> String? {
      String(bytes: json, encoding: .utf8).map { "\(kind) \($0)" }
    }
  }

  /// Logs main-thread frame pacing and run-loop pass stats in debug builds.
  @MainActor
  public final class FrameMonitor: NSObject {
    /// Launch argument (`UserDefaults` key) enabling the monitor.
    public static let launchArgument = "OmnigentFrameMonitor"
    /// Unified logging subsystem identifier.
    nonisolated public static let subsystem = "ai.omnigent.perf"
    private static var shared: FrameMonitor?
    private static let logger = Logger(subsystem: subsystem, category: "frames")
    private(set) var link: CADisplayLink?
    private var previous: (timestamp: CFTimeInterval, expected: CFTimeInterval)?
    private(set) var second = FrameStats()
    private var secondPasses = RunLoopPassStats()
    private var secondCounts: [String: Int] = [:]
    private struct Interval {
      let name: String
      var stats = FrameStats()
      var passes = RunLoopPassStats()
      var counts: [String: Int] = [:]
      let startCPU = FrameMonitor.mainThreadCPU()
    }
    private var interval: Interval?
    private var observers: [Int32] = []
    private var runLoopObservers: [CFRunLoopObserver] = []
    private var passStart: CFTimeInterval?
    private var activation: (any NSObjectProtocol)?
    private let metrics = MetricKitLog()
    private let commands = PerfCommandFile()
    /// Starts monitoring when ``launchArgument`` is set in `defaults`.
    public static func startIfRequested(defaults: UserDefaults = .standard) {
      guard shared == nil, defaults.bool(forKey: launchArgument) else { return }
      let monitor = FrameMonitor()
      shared = monitor
      monitor.start(with: monitor.makeDisplayLink())
      MXMetricManager.shared.add(monitor.metrics)
    }
    /// Counts one render of `name` in the current second and interval.
    public static func count(_ name: String) {
      guard let shared else { return }
      shared.secondCounts[name, default: 0] += 1
      shared.interval?.counts[name, default: 0] += 1
    }
    /// Starts a named measurement interval, replacing any open interval.
    public static func begin(_ name: String) {
      shared?.interval = Interval(name: name)
      logger.notice("begin \(name, privacy: .public)")
    }
    /// Ends the active measurement interval and logs its metrics.
    public static func end() {
      guard let shared, let interval = shared.interval else { return }
      shared.interval = nil
      let cpu = Int(((mainThreadCPU() - interval.startCPU) * 1000).rounded())
      logger.notice(
        "interval \(interval.name, privacy: .public): \(interval.stats.summary, privacy: .public) cpu=\(cpu)ms \(interval.passes.summary, privacy: .public)\(Self.describe(interval.counts), privacy: .public)"
      )
    }
    nonisolated private static func mainThreadCPU() -> TimeInterval {
      var info = thread_basic_info()
      var count = mach_msg_type_number_t(
        MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
      let thread = mach_thread_self()
      defer { unsafe mach_port_deallocate(mach_task_self_, thread) }
      let status = withUnsafeMutablePointer(to: &info) { pointer in
        unsafe pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
          unsafe thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
        }
      }
      guard status == KERN_SUCCESS else { return 0 }
      func seconds(_ value: time_value_t) -> TimeInterval {
        TimeInterval(value.seconds) + TimeInterval(value.microseconds) / 1e6
      }
      return seconds(info.user_time) + seconds(info.system_time)
    }
    private func makeDisplayLink() -> CADisplayLink? {
      #if os(iOS)
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        return link
      #elseif os(macOS)
        return NSScreen.main?.displayLink(target: self, selector: #selector(tick(_:)))
      #endif
    }
    func start(with link: CADisplayLink?) {
      guard let link else {
        Self.logger.error("No screen to measure frames on")
        return
      }
      link.add(to: .main, forMode: .common)
      self.link = link
      observers = [
        DarwinNotifications.observe("ai.omnigent.perf.begin") { Self.begin("marked") },
        DarwinNotifications.observe("ai.omnigent.perf.end") { Self.end() },
      ]
      commands.start()
      observeRunLoopPasses()
      activation = NotificationCenter.default.addObserver(
        forName: NativeApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.previous = nil } }
      Self.logger.notice("frame monitor started")
    }
    @objc func tick(_ link: CADisplayLink) {
      recordFrame(timestamp: link.timestamp, expected: link.targetTimestamp - link.timestamp)
    }
    func recordFrame(timestamp: CFTimeInterval, expected: CFTimeInterval) {
      defer { previous = (timestamp, expected) }
      guard let previous else { return }
      let elapsed = timestamp - previous.timestamp
      second.record(interval: elapsed, expected: previous.expected)
      interval?.stats.record(interval: elapsed, expected: previous.expected)
      guard second.duration >= 1 else { return }
      Self.logger.notice(
        "second: \(self.second.summary, privacy: .public) \(self.secondPasses.summary, privacy: .public)\(Self.describe(self.secondCounts), privacy: .public)"
      )
      (second, secondPasses, secondCounts) = (FrameStats(), RunLoopPassStats(), [:])
    }
    private func observeRunLoopPasses() {
      let woke = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min
      ) { [weak self] _, _ in MainActor.assumeIsolated { self?.passStart = CACurrentMediaTime() } }
      let waits = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max
      ) { [weak self] _, _ in
        MainActor.assumeIsolated { self?.passEnded(at: CACurrentMediaTime()) }
      }
      for observer in [woke, waits].compactMap({ $0 }) {
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        runLoopObservers.append(observer)
      }
    }
    func passEnded(at now: CFTimeInterval) {
      guard let start = passStart else { return }
      passStart = nil
      secondPasses.record(now - start)
      interval?.passes.record(now - start)
    }
    private static func describe(_ counts: [String: Int]) -> String {
      counts.isEmpty
        ? ""
        : " renders="
          + counts.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
    }
  }
#endif
