import Darwin
import OmnigentPlatform
import OmnigentViewTesting
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit

  /// Main-thread time of scroll steps over a long, seeded-like conversation, offscreen. Run with
  /// `OMNIGENT_BENCH=1 swift test --package-path apps/apple/Packages/OmnigentUI --filter
  /// TranscriptScrollBenchmarks`. Set `OMNIGENT_BENCH_HZ=120` for an 8.33 ms frame budget.
  @Suite("Transcript scroll benchmarks", .serialized)
  @MainActor
  struct TranscriptScrollBenchmarks {
    private static let list =
      TranscriptListKind(rawValue: ProcessInfo.processInfo.environment["OMNIGENT_BENCH_LIST"] ?? "")
      ?? .table
    private static let width: CGFloat = 1200
    private static let height: CGFloat = 800
    private static let step: CGFloat = 60
    private static let interval =
      1.0 / (ProcessInfo.processInfo.environment["OMNIGENT_BENCH_HZ"] == "120" ? 120.0 : 60.0)

    private struct Mounted {
      let window: OffscreenWindow<NSView>
      let scroll: NSScrollView
      let conversation: LiveConversation
      let pane: TranscriptPane
    }

    private func open(
      turns: Int = 150, startingAt first: Int = 1, list: TranscriptListKind = .table,
      streaming: Bool = false, content: TranscriptBenchmarks.Content = .mixed
    )
      async throws -> Mounted
    {
      Theme.Timing.scale = 0.1
      defer { Theme.Timing.scale = 1 }
      var rows = TranscriptBenchmarks.rows(turns: turns, startingAt: first, content: content)
      if streaming { rows[rows.count - 1].isStreaming = true }
      let conversation = LiveConversation(
        TranscriptBenchmarks.conversation(rows, running: streaming))
      let pane = TranscriptPane(width: Self.width, dock: 68)
      let window = transcriptScreen(
        { context in
          DockedTranscriptHost(conversation: conversation, pane: pane, list: list)
            .makeView(in: context)
        },
        width: Self.width, height: Self.height)
      window.settle(0.5)
      try await letOpeningEnd(window)
      let scrollView = try #require(TranscriptScrollDriver(screen: window).scrollView)
      if list == .table {
        _ = try #require(
          (scrollView.documentView as? NSTableView)?.delegate as? TranscriptTableController)
      }
      return Mounted(window: window, scroll: scrollView, conversation: conversation, pane: pane)
    }

    @Test(
      "benchmark: display-paced scrolling over code and linked tables",
      .enabled(if: TranscriptBenchmarks.isEnabled))
    func displayPacing() async throws {
      let mounted = try await open(turns: 500, content: .nativeScroll)
      defer { mounted.window.close() }
      mounted.window.liveScroll(mounted.scroll, began: true)
      defer { mounted.window.liveScroll(mounted.scroll, began: false) }
      let steps = TranscriptDisplaySteps { move(mounted.scroll, by: $0) }
      try await steps.run("Mac")
    }

    @discardableResult private func move(_ scrollView: NSScrollView, by step: CGFloat) -> CGFloat {
      let clip = scrollView.contentView
      let origin = clip.bounds.minY
      clip.scroll(to: NSPoint(x: 0, y: origin + step))
      scrollView.reflectScrolledClipView(clip)
      return clip.bounds.minY - origin
    }

    private func runFrame() {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: Self.interval))
    }

    /// The main thread's CPU milliseconds for each of `steps` moves, with the main actor's
    /// tasks each move started.
    private func timeSteps(_ scrollView: NSScrollView, by step: CGFloat, steps: Int) async
      -> [Double]
    {
      var times: [Double] = []
      for _ in 0..<steps {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        move(scrollView, by: step)
        runFrame()
        await Task.yield()
        times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
      }
      return times
    }

    private func summary(_ name: String, _ times: [Double]) {
      let sorted = times.sorted()
      let median = sorted[sorted.count / 2]
      let slowTenth = sorted[sorted.count * 9 / 10]
      let format = { (value: Double) in value.formatted(.number.precision(.fractionLength(2))) }
      let overBudget = times.count { $0 > Self.interval * 1000 }
      print(
        "BENCH \(name): \(times.count) steps, median \(format(median)) ms, slowest tenth "
          + "\(format(slowTenth)) ms, max \(format(sorted.last ?? 0)) ms, total "
          + "\(format(times.reduce(0, +))) ms; \(overBudget) over budget; first three "
          + times.prefix(3).map(format).joined(separator: ", "))
    }

    @Test(
      "benchmark: scroll steps over built rows, and off the bottom",
      .enabled(if: TranscriptBenchmarks.isEnabled))
    func scrollSteps() async throws {
      try await overTranscriptList(Self.list) { try await measureSteps() }
    }

    @Test(
      "benchmark: streaming while reading a long native table",
      .enabled(if: TranscriptBenchmarks.isEnabled))
    func streamWhileReading() async throws {
      let mounted = try await open(turns: 500, streaming: true)
      let (window, scroll) = (mounted.window, mounted.scroll)
      let conversation = mounted.conversation
      defer { window.close() }
      let table = try #require(scroll.documentView as? NSTableView)
      let controller = try #require(table.delegate as? TranscriptTableController)
      let anchor = try readMiddle(window, scroll: scroll, controller: controller)
      let last = conversation.state.rows.count - 1
      let tail = try #require(controller.model.index(of: conversation.state.rows[last].id))
      var times: [Double] = []
      for step in 1...24 {
        let version = controller.model.version(at: tail)
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        conversation.state.rows[last].text += " word\(step)"
        conversation.state.revision += 1
        runFrame()
        await Task.yield()
        times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
        #expect(controller.model.version(at: tail) == version + 1)
      }
      #expect(controller.readingAnchor() == anchor)
      summary("delta while reading, 500 turns", times)
    }

    private func readMiddle(
      _ window: OffscreenWindow<NSView>, scroll: NSScrollView,
      controller: TranscriptTableController
    ) throws -> TranscriptTableController.ReadingAnchor {
      let driver = TranscriptScrollDriver(screen: window)
      window.liveScroll(scroll, began: true)
      driver.move(to: driver.maximumOffset * 0.5)
      window.liveScroll(scroll, began: false)
      window.settle(0.1)
      return try #require(controller.readingAnchor())
    }

    @Test(
      "benchmark: paging 200 older items ahead of the reader",
      .enabled(if: TranscriptBenchmarks.isEnabled))
    func prependWhileReading() async throws {
      let mounted = try await open(turns: 500, startingAt: 301)
      let (window, scroll) = (mounted.window, mounted.scroll)
      let conversation = mounted.conversation
      defer { window.close() }
      let controller = try #require(TranscriptScrollDriver(screen: window).tableController)
      let anchor = try readMiddle(window, scroll: scroll, controller: controller)
      var times: [Double] = []
      for first in stride(from: 251, through: 1, by: -50) {
        let older = TranscriptBenchmarks.rows(turns: 50, startingAt: first)
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        conversation.state.rows.insert(contentsOf: older, at: 0)
        conversation.state.revision += 1
        conversation.state.historyReads += 1
        runFrame()
        await Task.yield()
        times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
        #expect(controller.model.index(of: older[0].id) == 1)
        let current = controller.readingAnchor()
        #expect(current?.id == anchor.id)
        #expect(abs((current?.offset ?? .infinity) - anchor.offset) < 0.5)
      }
      summary("200-item page ahead of 500+ turns", times)
    }

    @Test(
      "benchmark: resizing the pane in the middle of 500 turns",
      .enabled(if: TranscriptBenchmarks.isEnabled))
    func resizeTranscript() async throws {
      let mounted = try await open(turns: 500)
      let window = mounted.window
      defer { window.close() }
      let controller = try #require(TranscriptScrollDriver(screen: window).tableController)
      _ = try readMiddle(window, scroll: mounted.scroll, controller: controller)
      let anchor = try #require(controller.middleAnchor())
      let widths = Array(stride(from: 890, through: 450, by: -8))
      controller.liveResizeChanged(true)
      var times = [Double]()
      for width in widths + widths.reversed().dropFirst() {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        mounted.pane.width = CGFloat(width)
        runFrame()
        await Task.yield()
        times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6)
      }
      controller.liveResizeChanged(false)
      window.settle(0.1)
      #expect(abs(controller.model.width - 890) < 1)
      #expect(controller.middleAnchor()?.id == anchor.id)
      summary("live pane resize, 500 turns", times)
    }

    private func measureSteps() async throws {
      for round in 1...3 {
        let mounted = try await open(list: Self.list)
        let (window, scrollView) = (mounted.window, mounted.scroll)
        defer { window.close() }
        // A gesture that ends at the bottom follows the newest row again.
        window.liveScroll(scrollView, began: true)
        for _ in 0..<3 {
          let maximum =
            (scrollView.documentView?.frame.height ?? 0) - scrollView.contentView.bounds.height
          scrollView.contentView.scroll(to: NSPoint(x: 0, y: maximum))
          scrollView.reflectScrolledClipView(scrollView.contentView)
          window.settle()
        }
        window.liveScroll(scrollView, began: false)

        window.liveScroll(scrollView, began: true)
        let leaving = await timeSteps(scrollView, by: -Self.step, steps: 20)
        summary("round \(round) off the bottom", leaving)
        _ = await timeSteps(scrollView, by: -Self.step, steps: 40)
        _ = await timeSteps(scrollView, by: Self.step, steps: 40)
        let upward = await timeSteps(scrollView, by: -Self.step, steps: 40)
        let downward = await timeSteps(scrollView, by: Self.step, steps: 40)
        summary("round \(round) over built rows", upward + downward)
        window.liveScroll(scrollView, began: false)
      }
    }
  }
#elseif os(iOS)
  import UIKit

  @Suite("Transcript scroll benchmarks", .serialized)
  @MainActor
  struct TranscriptScrollBenchmarks {
    @Test(
      "benchmark: display-paced scrolling over code and linked tables",
      .enabled(if: TranscriptBenchmarks.isEnabled), arguments: [LayoutWidth.compact, .regular])
    func displayPacing(layout: LayoutWidth) async throws {
      let rows = TranscriptBenchmarks.rows(turns: 500, content: .nativeScroll)
      let conversation = LiveConversation(TranscriptBenchmarks.conversation(rows, running: false))
      let screen = try await collectionScreen(
        conversation,
        size: layout == .regular
          ? CGSize(width: 980, height: 830) : CGSize(width: 393, height: 852),
        layoutWidth: layout, displayScale: layout == .regular ? 2 : 3)
      defer { screen.window.close() }
      // Begin from a settled viewport so idle measuring never races the first scroll step.
      await screen.restUntilMeasured()
      let list = screen.list
      let controller = screen.controller
      controller.scrollViewWillBeginDragging(list)
      defer { controller.scrollViewDidEndDragging(list, willDecelerate: false) }
      let steps = TranscriptDisplaySteps { distance in
        let origin = list.contentOffset.y
        list.contentOffset.y = min(controller.maximumOffset, max(0, origin + distance))
        list.layoutIfNeeded()
        return list.contentOffset.y - origin
      }
      try await steps.run("UIKit \(layout)")
    }
  }
#endif

/// Measures callback intervals through the last scroll step. The offscreen window can't measure presentation.
@MainActor private final class TranscriptDisplaySteps: NSObject {
  private struct Callback {
    let timestamp: TimeInterval
    let expected: TimeInterval
    let cpu: UInt64
  }

  private let move: (CGFloat) -> CGFloat
  private let speeds: [CGFloat] = [-30, -60, -180, -270, 270, 180, 60, 30]
  private let framesPerSpeed = 75
  private var frameCount: Int { framesPerSpeed * speeds.count }
  private var warmup = 24
  private var previous: Callback?
  private var stats = FrameStats()
  private var moveCPU = RunLoopPassStats()
  private var callbackCPU = RunLoopPassStats()
  private var firstInterval: TimeInterval = 0
  private var movingFrames = 0

  init(move: @escaping (CGFloat) -> CGFloat) {
    self.move = move
  }

  func run(_ label: String) async throws {
    #if os(macOS)
      let screen = try #require(NSScreen.main)
      let link = screen.displayLink(target: self, selector: #selector(step(_:)))
    #else
      let link = CADisplayLink(target: self, selector: #selector(step(_:)))
    #endif
    link.preferredFrameRateRange = DisplayCadence.interactive
    link.add(to: .main, forMode: .common)
    defer { link.invalidate() }
    let deadline = ContinuousClock.now + .seconds(45)
    while stats.frames < frameCount && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(stats.frames == frameCount)
    #expect(moveCPU.passes == frameCount)
    #expect(callbackCPU.passes == frameCount)
    #expect(movingFrames >= frameCount * 9 / 10)
    print("benchmark: \(label) scroll callbacks \(stats.summary) moving=\(movingFrames)")
    print("benchmark: \(label) synchronous scroll CPU \(summary(moveCPU))")
    let first = (firstInterval * 100_000).rounded() / 100
    print("benchmark: \(label) main CPU between callbacks \(summary(callbackCPU)) first=\(first)ms")
  }

  private func summary(_ samples: RunLoopPassStats) -> String {
    let milliseconds = { (seconds: Double) in (seconds * 100_000).rounded() / 100 }
    return "p95=\(milliseconds(samples.percentile(0.95)))ms"
      + " p99=\(milliseconds(samples.percentile(0.99)))ms"
      + " worst=\(milliseconds(samples.worst))ms over120Hz=\(samples.over8ms)/\(samples.passes)"
  }

  @objc private func step(_ link: CADisplayLink) {
    if warmup > 0 {
      warmup -= 1
      return
    }
    // Include deferred work such as revealing the jump controls on the first upward scroll.
    let arrival = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    if let previous {
      stats.record(interval: link.timestamp - previous.timestamp, expected: previous.expected)
      let cpu = Double(arrival - previous.cpu) / 1e9
      if callbackCPU.passes == 0 { firstInterval = cpu }
      callbackCPU.record(cpu)
    }
    guard stats.frames < frameCount else {
      link.invalidate()
      return
    }
    previous = Callback(
      timestamp: link.timestamp, expected: link.targetTimestamp - link.timestamp, cpu: arrival)
    let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    if move(speeds[stats.frames / framesPerSpeed]) != 0 { movingFrames += 1 }
    moveCPU.record(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart) / 1e9)
  }
}
