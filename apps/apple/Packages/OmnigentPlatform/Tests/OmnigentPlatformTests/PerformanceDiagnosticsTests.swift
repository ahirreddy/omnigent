import Foundation
import Testing

@testable import OmnigentPlatform

#if DEBUG && os(macOS)
  import AppKit
  import MetricKit
  import notify
#endif

@Suite("Performance diagnostics")
struct PerformanceDiagnosticsTests {
  private static let at60: TimeInterval = 1.0 / 60
  private static let at120: TimeInterval = 1.0 / 120

  private struct SignpostFailure: Error {}

  @Test("FrameStats tracks steady refresh rates, tolerance jitter, and late-frame hitches")
  func frameStatsPacingAndHitches() {
    var steady = FrameStats()
    for _ in 0..<60 { steady.record(interval: Self.at60, expected: Self.at60) }
    #expect(steady.frames == 60)
    #expect(abs(steady.framesPerSecond - 60) < 0.01)
    #expect(steady.hitchTime == 0 && steady.dropped == 0 && steady.over16ms == 0)
    #expect(steady.over8ms == 60)

    var jitter = FrameStats()
    jitter.record(interval: Self.at60 + 0.0005, expected: Self.at60)
    jitter.record(interval: Self.at120 + 0.0005, expected: Self.at120)
    #expect(jitter.over16ms == 0 && jitter.over8ms == 1 && jitter.hitchTime == 0)
    #expect(jitter.refresh == Self.at120)

    var hitched = FrameStats()
    hitched.record(interval: Self.at60, expected: Self.at60)
    hitched.record(interval: Self.at60 * 3, expected: Self.at60)
    #expect(hitched.dropped == 2)
    #expect(abs(hitched.hitchTime - Self.at60 * 2) < 1e-9)
    #expect(hitched.over16ms == 1 && hitched.over33ms == 1)
    #expect(abs(hitched.worst - Self.at60 * 3) < 1e-9)
    #expect(abs(hitched.hitchRatio - 500) < 0.01)

    var summaryStats = FrameStats()
    summaryStats.record(interval: Self.at60, expected: Self.at60)
    summaryStats.record(interval: 0.05, expected: Self.at60)
    #expect(
      summaryStats.summary
        == "fps=30.0 frames=2 hitch=500.0ms/s dropped=2 >8.3ms=2 >16.7ms=1 >33ms=1"
        + " worst=50.0ms refresh=16.7ms")
  }

  @Test("FrameStats rejects non-positive intervals and handles boundary and extreme inputs safely")
  func frameStatsBoundaryAndHostileInputs() {
    var empty = FrameStats()
    for bad in [0, -1, .nan, -.infinity, -.leastNonzeroMagnitude] as [TimeInterval] {
      empty.record(interval: bad, expected: Self.at60)
      empty.record(interval: Self.at60, expected: bad)
    }
    #expect(empty == FrameStats())
    #expect(empty.framesPerSecond == 0 && empty.hitchRatio == 0)

    var extreme = FrameStats()
    extreme.record(interval: 1, expected: .infinity)
    #expect(extreme.frames == 1 && extreme.dropped == 0 && extreme.refresh == .infinity)
    extreme.record(interval: .infinity, expected: Self.at60)
    extreme.record(interval: 1, expected: 1e-300)
    for _ in 0..<3 { extreme.record(interval: 4e18, expected: 1) }
    #expect(extreme.frames == 6)

    var tiny = FrameStats()
    tiny.record(interval: .leastNonzeroMagnitude, expected: .leastNonzeroMagnitude)
    #expect(tiny.frames == 1 && tiny.over8ms == 0 && tiny.framesPerSecond == .infinity)

    let tolerance = FrameStats.tolerance
    var boundary = FrameStats()
    boundary.record(interval: 1.0 / 30 + tolerance, expected: 1)
    #expect(boundary.over33ms == 0)
    boundary.record(interval: 1.0 / 30 + tolerance + 1e-9, expected: 1)
    #expect(boundary.over33ms == 1)

    var hitchEdge = FrameStats()
    hitchEdge.record(interval: 1.5, expected: 1)
    #expect(hitchEdge.hitchTime == 0)
    hitchEdge.record(interval: 1.5000001, expected: 1)
    #expect(hitchEdge.dropped == 1)
  }

  @Test("RunLoopPassStats records durations, percentiles, and formatted summaries")
  func runLoopPassStats() {
    var stats = RunLoopPassStats()
    #expect(stats.percentile(0.5) == 0)
    for duration in [0.002, 0.004, 0.009, 0.020, 0.001, -1.0] { stats.record(duration) }
    #expect(stats.passes == 5 && stats.over8ms == 2 && stats.over16ms == 1)
    #expect(stats.worst == 0.020 && abs(stats.busy - 0.036) < 1e-9)

    var ranked = RunLoopPassStats()
    for index in 1...20 { ranked.record(Double(index) / 1000) }
    #expect(ranked.percentile(0) == 0.001)
    #expect(ranked.percentile(0.5) == 0.010)
    #expect(ranked.percentile(0.95) == 0.019)
    #expect(ranked.percentile(1) == 0.020)

    var summaryStats = RunLoopPassStats()
    summaryStats.record(0.002)
    summaryStats.record(0.010)
    #expect(
      summaryStats.summary
        == "loop.passes=2 loop.busy=12.0ms loop.p50=2.0ms loop.p95=10.0ms loop.p99=10.0ms"
        + " loop.>8.3ms=1 loop.>16.7ms=0 loop.worst=10.0ms")
  }

  @Test("PerformanceSignposts returns nested values and closes intervals on throw")
  func signpostsMeasure() {
    let result = PerformanceSignposts.measure(PerformanceSignposts.transcript, "outer") {
      PerformanceSignposts.measure(PerformanceSignposts.transcript, "inner") { 7 }
    }
    #expect(result == 7 && PerformanceSignposts.subsystem == "ai.omnigent.performance")
    #expect(throws: SignpostFailure.self) {
      try PerformanceSignposts.measure(PerformanceSignposts.transcript, "throws") {
        throw SignpostFailure()
      }
    }
    #expect(PerformanceSignposts.measure(PerformanceSignposts.transcript, "after") { true })
  }
}

#if DEBUG && os(macOS)
  private final class ScriptedMetricPayload: MXMetricPayload {
    var reads = 0
    let json: Data
    init(json: Data) {
      self.json = json
      super.init()
    }
    required init?(coder: NSCoder) { nil }
    override func jsonRepresentation() -> Data {
      reads += 1
      return json
    }
  }

  private final class ScriptedDiagnosticPayload: MXDiagnosticPayload {
    var reads = 0
    override func jsonRepresentation() -> Data {
      reads += 1
      return Data([0xFF])
    }
  }

  @MainActor
  @Suite("Debug performance hooks", .serialized)
  struct DebugPerformanceHooksTests {
    private func spinRunLoop() {
      RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }

    private func spin(seconds: TimeInterval = 1.5, until condition: () -> Bool) async -> Bool {
      let deadline = Date().addingTimeInterval(seconds)
      while Date() < deadline {
        if condition() { return true }
        spinRunLoop()
        do { try await Task.sleep(for: .milliseconds(5)) } catch { return condition() }
      }
      return condition()
    }

    @Test("PerfCommandFile parses valid sequenced lines, ignores malformed lines, and reads mtime")
    func commandFileParsingAndDate() throws {
      let parsed = PerfCommandFile.commands(
        in: "1 begin\r\n2  scroll \n\nbad\n1  \n99999999999999999999 x\n-5 neg\n3 a b\n")
      #expect(parsed.map(\.sequence) == [1, 2, -5, 3])
      #expect(parsed.map(\.name) == ["begin", "scroll", "neg", "a b"])

      let temp = FileManager.default.temporaryDirectory.appending(
        path: "PerfDiag-\(UUID().uuidString)")
      #expect(PerfCommandFile.modified(temp) == nil)
      try Data("1 begin\n".utf8).write(to: temp)
      defer { try? FileManager.default.removeItem(at: temp) }
      let modified = try #require(PerfCommandFile.modified(temp))
      #expect(abs(modified.timeIntervalSinceNow) < 60)
    }

    @Test("FrameMonitor records frames across second rollovers and handles missing screens")
    func frameMonitorSeams() throws {
      let monitor = FrameMonitor()
      monitor.start(with: nil)
      #expect(monitor.link == nil)

      let frame = 1.0 / 60
      monitor.recordFrame(timestamp: 100, expected: frame)
      #expect(monitor.second.duration == 0)
      monitor.recordFrame(timestamp: 100 + frame, expected: frame)
      #expect(monitor.second.duration > 0)
      monitor.recordFrame(timestamp: 100 + frame + 1.1, expected: frame)
      #expect(monitor.second.duration == 0)

      let link = NSView().displayLink(target: monitor, selector: #selector(FrameMonitor.tick(_:)))
      monitor.tick(link)
      link.invalidate()

      let store = try #require(UserDefaults(suiteName: "PerformanceDiagnosticsTests"))
      store.removePersistentDomain(forName: "PerformanceDiagnosticsTests")
      FrameMonitor.startIfRequested(defaults: store)
      FrameMonitor.count("sample")
      FrameMonitor.begin("interval")
      FrameMonitor.end()
      #expect(FrameMonitor.subsystem == "ai.omnigent.perf")
    }

    @Test("MetricKitLog formats UTF-8 JSON and reads every delivered payload")
    func metricKitLog() {
      #expect(MetricKitLog.logLine("metrics", Data("{\"a\":1}".utf8)) == "metrics {\"a\":1}")
      #expect(MetricKitLog.logLine("diagnostics", Data([0xFF, 0xFE])) == nil)

      let log = MetricKitLog()
      let metrics = [
        ScriptedMetricPayload(json: Data("{}".utf8)), ScriptedMetricPayload(json: Data([0xFF])),
      ]
      let diagnostics = [ScriptedDiagnosticPayload()]
      log.didReceive(metrics as [MXMetricPayload])
      log.didReceive(diagnostics as [MXDiagnosticPayload])
      #expect(metrics.map(\.reads) == [1, 1] && diagnostics[0].reads == 1)
    }

    @Test("PerformanceHooks listens while attached to a window and stops on detach")
    func performanceHooksLifecycle() async {
      _ = NSApplication.shared
      let name = "omnigent-hook-\(UUID().uuidString)"
      var heard: [String] = []
      let host = PerformanceHooks([name]) { heard.append($0) }
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      _ = unsafe notify_post("ai.omnigent.perf.\(name)")
      #expect(await spin { heard == [name] })

      window.contentView = nil
      _ = unsafe notify_post("ai.omnigent.perf.\(name)")
      _ = await spin(seconds: 0.1) { false }
      #expect(heard == [name])
    }
  }
#endif
