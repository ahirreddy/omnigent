#if os(macOS)
  import Foundation
  import Testing
  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite(.timeLimit(.minutes(1)))
  @MainActor
  struct PullRequestImageCacheTests {
    @Test func countAndByteLimitsEvictTheLeastRecentlyUsedImage() async throws {
      for cache in [
        ScopedImageCache(maxImages: 2, maxBytes: 32),
        ScopedImageCache(maxImages: 10, maxBytes: 4),
      ] {
        let page = cache.retain(["viewer"])
        var reads: [String] = []
        func load(_ name: String, count: Int = 2) async throws {
          _ = try await cache.image(name, on: page) {
            reads.append(name)
            return Data(repeating: 1, count: count)
          }
        }
        for name in ["first", "second", "first", "third", "first", "second"] {
          try await load(name)
        }
        #expect(reads == ["first", "second", "third", "second"])
        cache.forget("first", on: page)
        try await load("first")
        try await load("large", count: 33)
        try await load("large", count: 33)
        #expect(reads.suffix(3) == ["first", "large", "large"])
        cache.release(page)
      }
    }

    @Test func matchingReadersShareWorkAndOnlyTwoImageReadsRunAtOnce() async throws {
      let cache = ScopedImageCache()
      let page = cache.retain(["viewer"])
      let started = AsyncGate()
      let release = AsyncGate()
      var active = 0
      var peak = 0
      var reads = 0
      var tasks: [Task<Data, any Error>] = []
      for name in ["a", "a", "b", "c"] {
        let task = Task {
          try await cache.image(name, on: page) {
            reads += 1
            active += 1
            peak = max(peak, active)
            if active == 2 { started.open() }
            await release.wait()
            active -= 1
            return Data(name.utf8)
          }
        }
        tasks.append(task)
      }
      await started.wait()
      release.open()
      var results: [Data] = []
      for task in tasks { results.append(try await task.value) }
      #expect(results == ["a", "a", "b", "c"].map { Data($0.utf8) })
      #expect(peak == 2 && reads == 3)
      cache.release(page)
    }

    @Test func scrollingAwayRemovesQueuedReadsWithoutCancellingOtherViewers() async throws {
      let cache = ScopedImageCache()
      let page = cache.retain(["chat"])
      let bothStarted = AsyncGate()
      let done = AsyncGate()
      var started: [String] = []
      func read(_ key: String) async throws -> Data {
        try await cache.image(key, on: page) {
          started.append(key)
          if started.count == 2 { bothStarted.open() }
          await done.wait()
          return Data(key.utf8)
        }
      }
      let first = Task { try await read("a") }
      let second = Task { try await read("b") }
      await bothStarted.wait()
      let third = Task { try await read("c") }
      let overlapping = Task { try await read("a") }
      await Task.yield()
      third.cancel()
      overlapping.cancel()
      await #expect(throws: CancellationError.self) { try await third.value }
      await #expect(throws: CancellationError.self) { try await overlapping.value }
      done.open()
      #expect(try await first.value == Data("a".utf8))
      #expect(try await second.value == Data("b".utf8))
      #expect(Set(started) == ["a", "b"])
      cache.release(page)
    }

    @Test func aReleasedScopeCannotRepopulateItsReopenedPage() async throws {
      let cache = ScopedImageCache()
      let oldPage = cache.retain(["viewer"])
      let started = AsyncGate()
      let release = AsyncGate()
      let stale = Task {
        try await cache.image("asset", on: oldPage) {
          started.open()
          await release.wait()
          return Data([1])
        }
      }
      await started.wait()
      cache.release(oldPage)
      let nextPage = cache.retain(["viewer"])
      #expect(nextPage != oldPage)
      release.open()
      await #expect(throws: CancellationError.self) { try await stale.value }
      #expect(try await cache.image("asset", on: nextPage) { Data([2]) } == Data([2]))
      await #expect(throws: CancellationError.self) {
        try await cache.image("asset", on: oldPage) { Data([3]) }
      }
      cache.release(nextPage)
    }
  }
#endif
