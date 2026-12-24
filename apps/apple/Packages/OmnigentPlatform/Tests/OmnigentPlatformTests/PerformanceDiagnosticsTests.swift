import Foundation
import Testing

@testable import OmnigentPlatform

#if DEBUG
  import notify
#endif
#if DEBUG && os(macOS)
  import AppKit
  import MetricKit
#endif

@Suite struct PerformanceDiagnosticsTests {
  private static let at60: TimeInterval = 1.0 / 60
  private static let at120: TimeInterval = 1.0 / 120
  private struct SignpostFailure: Error {}
  private func stats(_ samples: (TimeInterval, TimeInterval)...) -> FrameStats {
    var out = FrameStats()
    for (ivl, exp) in samples { out.record(interval: ivl, expected: exp) }
    return out
  }
  private func loopStats(_ durs: [TimeInterval]) -> RunLoopPassStats {
    var out = RunLoopPassStats()
    for dur in durs { out.record(dur) }
    return out
  }

  @Test func metricsAndSignposts() {
    var steady = FrameStats()
    for _ in 0..<60 { steady.record(interval: Self.at60, expected: Self.at60) }
    let jit = stats((Self.at60 + 0.0005, Self.at60), (Self.at120 + 0.0005, Self.at120))
    let hit = stats((Self.at60, Self.at60), (0.05, Self.at60))
    let expFrame =
      "fps=30.0 frames=2 hitch=500.0ms/s dropped=2 >8.3ms=2 >16.7ms=1 >33ms=1"
      + " worst=50.0ms refresh=16.7ms"
    #expect(steady.frames == 60 && abs(steady.framesPerSecond - 60) < 0.01 && steady.hitchTime == 0)
    #expect(steady.dropped == 0 && steady.over16ms == 0 && steady.over8ms == 60)
    #expect(
      jit.over16ms == 0 && jit.over8ms == 1 && jit.hitchTime == 0 && jit.refresh == Self.at120)
    #expect(hit.dropped == 2 && abs(hit.hitchTime - Self.at60 * 2) < 1e-9 && hit.over16ms == 1)
    #expect(hit.over33ms == 1 && abs(hit.worst - 0.05) < 1e-9 && hit.summary == expFrame)
    var empty = FrameStats()
    for bad in [0, -1, .nan, -.infinity] as [TimeInterval] {
      empty.record(interval: bad, expected: Self.at60)
      empty.record(interval: Self.at60, expected: bad)
    }
    var edge = stats((1.0 / 30 + FrameStats.tolerance, 1))
    let atBound = edge.over33ms == 0
    edge.record(interval: 1.0 / 30 + FrameStats.tolerance + 1e-9, expected: 1)
    #expect(empty == FrameStats() && empty.framesPerSecond == 0 && empty.hitchRatio == 0)
    #expect(atBound && edge.over33ms == 1 && stats((1.5, 1)).hitchTime == 0)
    #expect(stats((1.5000001, 1)).dropped == 1 && stats((1, .infinity)).dropped == 0)
    let loop = loopStats([0.002, 0.004, 0.009, 0.020, 0.001, -1.0])
    let ranked = loopStats((1...20).map { Double($0) / 1_000 })
    let sum = loopStats([0.002, 0.010])
    let expLoop =
      "loop.passes=2 loop.busy=12.0ms loop.p50=2.0ms loop.p95=10.0ms loop.p99=10.0ms"
      + " loop.>8.3ms=1 loop.>16.7ms=0 loop.worst=10.0ms"
    #expect(RunLoopPassStats().percentile(0.5) == 0 && loop.passes == 5 && loop.over8ms == 2)
    #expect(loop.over16ms == 1 && loop.worst == 0.020 && abs(loop.busy - 0.036) < 1e-9)
    #expect(
      sum.summary == expLoop && ranked.percentile(0) == 0.001 && ranked.percentile(0.5) == 0.010)
    #expect(ranked.percentile(0.95) == 0.019 && ranked.percentile(1) == 0.020)
    let log = PerformanceSignposts.transcript
    let val = PerformanceSignposts.measure(log, "out") {
      PerformanceSignposts.measure(log, "in") { 7 }
    }
    #expect(val == 7 && PerformanceSignposts.subsystem == "ai.omnigent.performance")
    #expect(throws: SignpostFailure.self) {
      try PerformanceSignposts.measure(log, "throws") { throw SignpostFailure() }
    }
    #expect(PerformanceSignposts.measure(log, "after") { true })
  }
}

#if DEBUG
  @MainActor
  private func waitUntil(seconds: TimeInterval = 1.5, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if cond() { return true }
      guard (try? await Task.sleep(for: .milliseconds(5))) != nil else { return cond() }
    }
    return cond()
  }

  @MainActor @Suite struct DarwinNotificationsTests {
    @Test func notificationsAndCommands() async throws {
      let one = "ai.omnigent.tests.\(UUID().uuidString)"
      let two = "ai.omnigent.tests.\(UUID().uuidString)"
      var (hits1, twin, hits2) = (0, 0, 0)
      let tok1 = DarwinNotifications.observe(one) { hits1 += 1 }
      let tok2 = DarwinNotifications.observe(one) { twin += 1 }
      let tok3 = DarwinNotifications.observe(two) { hits2 += 1 }
      defer {
        DarwinNotifications.cancel(tok2)
        DarwinNotifications.cancel(tok3)
      }
      _ = unsafe notify_post(two)
      let hitTwo = await waitUntil { hits2 == 1 }
      _ = unsafe notify_post(one)
      let hitBoth = await waitUntil { hits1 == 1 && twin == 1 }
      for token in [tok1, tok1, -1, .max] { DarwinNotifications.cancel(token) }
      _ = unsafe notify_post(one)
      let hitTwin = await waitUntil { twin == 2 }
      #expect(tok1 != tok3 && hitTwo && hitBoth && hitTwin && hits1 == 1)
      let ovf = String(repeating: "9", count: 40)
      let cmds = PerfCommandFile.commands(in: "1 begin\r\n \n\(ovf) ovf\n-3 neg\nbad\n2  sp \n")
      let temp = FileManager.default.temporaryDirectory.appending(path: "Perf-\(UUID().uuidString)")
      let missingMod = PerfCommandFile.modified(temp) == nil
      try Data("1 begin\n".utf8).write(to: temp)
      defer { try? FileManager.default.removeItem(at: temp) }
      let mod = try #require(PerfCommandFile.modified(temp))
      #expect(cmds.map(\.sequence) == [1, -3, 2] && cmds.map(\.name) == ["begin", "neg", "sp"])
      #expect(PerfCommandFile.commands(in: "").isEmpty && missingMod)
      #expect(abs(mod.timeIntervalSinceNow) < 60)
    }
  }
#endif

#if DEBUG && os(macOS)
  private final class FakeMetricPayload: MXMetricPayload {
    var reads = 0
    override func jsonRepresentation() -> Data {
      reads += 1
      return Data("{}".utf8)
    }
  }

  @MainActor @Suite(.serialized) struct DebugPerformanceHooksTests {
    @Test func monitorsAndHooks() async throws {
      let (mon, frame) = (FrameMonitor(), 1.0 / 60)
      mon.start(with: nil)
      mon.recordFrame(timestamp: 100, expected: frame)
      let zeroDur = mon.second.duration
      mon.recordFrame(timestamp: 100 + frame, expected: frame)
      let posDur = mon.second.duration
      mon.recordFrame(timestamp: 100 + frame + 1.1, expected: frame)
      #expect(mon.link == nil && zeroDur == 0 && posDur > 0 && mon.second.duration == 0)
      #expect(FrameMonitor.subsystem == "ai.omnigent.perf")
      let (log, met) = (MetricKitLog(), FakeMetricPayload())
      log.didReceive([met])
      #expect(met.reads == 1 && MetricKitLog.logLine("m", Data("{\"a\":1}".utf8)) == "m {\"a\":1}")
      #expect(MetricKitLog.logLine("d", Data([0xFF, 0xFE])) == nil)
      _ = NSApplication.shared
      let name = "omnigent-hook-\(UUID().uuidString)"
      var heard: [String] = []
      let host = PerformanceHooks([name]) { heard.append($0) }
      let win = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 20, height: 20), styleMask: [.borderless],
        backing: .buffered, defer: false)
      win.isReleasedWhenClosed = false
      win.contentView = host
      host.layoutSubtreeIfNeeded()
      _ = unsafe notify_post("ai.omnigent.perf.\(name)")
      let gotFirst = await waitUntil { heard == [name] }
      win.contentView = nil
      _ = unsafe notify_post("ai.omnigent.perf.\(name)")
      _ = await waitUntil(seconds: 0.1) { false }
      #expect(gotFirst && heard == [name])
    }
  }
#endif
