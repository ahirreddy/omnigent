#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentViewTesting

  @MainActor
  private final class Flag {
    var isSet = false
  }

  @MainActor
  @Suite("Waits that end at rest", .serialized)
  struct MainLoopTests {
    private func elapsed(_ body: () async throws -> Void) async rethrows -> TimeInterval {
      let start = CFAbsoluteTimeGetCurrent()
      try await body()
      return CFAbsoluteTimeGetCurrent() - start
    }

    @Test("a repeating timer is ignored by settle")
    func ignoresRepeatingTimers() async {
      let poll = Timer(timeInterval: 0.02, repeats: true) { _ in }
      RunLoop.main.add(poll, forMode: .common)
      defer { poll.invalidate() }
      let seconds = await elapsed { MainLoop.settle(limit: 0.5) }
      #expect(seconds < 0.4, "\(seconds)")
    }

    @Test("a task queued for the main actor runs before async settle returns")
    func runsQueuedTasks() async {
      let done = Flag()
      Task { @MainActor in
        await Task.yield()
        done.isSet = true
      }
      await MainLoop.settleTasks(limit: .seconds(1))
      #expect(done.isSet)
    }

    @Test("waiting for a condition ends when it holds or fails after timeout")
    func waitUntil() async {
      var count = 0
      let held = await MainLoop.waitUntil(timeout: .seconds(5)) {
        count += 1
        return count == 3
      }
      #expect(held)
      #expect(!(await MainLoop.waitUntil(timeout: .milliseconds(50)) { false }))
    }

    @Test("a sync condition wait sees a timer's change")
    func settleUntil() {
      let fired = Flag()
      let timer = Timer(timeInterval: 0.02, repeats: false) { _ in
        MainActor.assumeIsolated { fired.isSet = true }
      }
      RunLoop.main.add(timer, forMode: .common)
      #expect(MainLoop.settle(until: { fired.isSet }, timeout: 5))
    }
  }
#endif
