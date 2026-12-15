import Foundation
import GhosttyKit

/// Runs libghostty's parser for remote output on a thread of its own.
///
/// Parsing a sequence can post many messages to the app's mailbox, which holds 64. When it is
/// full the parser waits for a drain, and drains happen on the main thread, so parsing on the main
/// thread would hang for good on a program that changes its title or palette many times at once.
@safe nonisolated final class GhosttyParserThread: @unchecked Sendable {
  @unsafe private struct Output {
    let surface: ghostty_surface_t
    let bytes: UnsafePointer<CChar>?
    let count: UInt
  }

  private let started = DispatchSemaphore(value: 0)
  let mailbox = GhosttyParserMailbox()
  /// Only the main actor writes, before signaling the parser or after it reports completion.
  private var output: Output?

  init() {
    let thread = Thread { [self] in
      while true {
        started.wait()
        if let output = unsafe output {
          unsafe ghostty_surface_process_output(output.surface, output.bytes, output.count)
        }
        mailbox.finish()
      }
    }
    thread.name = "ai.omnigent.terminal.parser"
    thread.stackSize = 8 << 20
    // The main thread waits on this one, so it must not run at a lower priority.
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// Parses `bytes`, which stay valid as this returns only once parsing is done, calling `drain`
  /// meanwhile.
  @MainActor func process(
    _ surface: ghostty_surface_t, _ bytes: UnsafeBufferPointer<CChar>, drain: () -> Void
  ) {
    unsafe output = Output(surface: surface, bytes: bytes.baseAddress, count: UInt(bytes.count))
    started.signal()
    mailbox.waitForParser(drain: drain)
    unsafe output = nil
  }
}

/// One tick can drain many wakeups. While the main thread waits for the parser, it
/// must service those wakeups itself because a full mailbox blocks the parser.
nonisolated final class GhosttyParserMailbox: @unchecked Sendable {
  // The condition protects all three flags. Drains run unlocked and can request another tick.
  private let progress = NSCondition()
  private var finished = false
  private var needsTick = false
  private var scheduled = false

  /// Whether the caller needs to enqueue a main-actor tick.
  func requestTick() -> Bool {
    progress.withLock {
      guard !needsTick else { return false }
      needsTick = true
      progress.signal()
      guard !scheduled else { return false }
      scheduled = true
      return true
    }
  }

  /// A synchronous drain may already have handled this notification.
  @MainActor func takeScheduledTick() -> Bool {
    progress.withLock {
      scheduled = false
      defer { needsTick = false }
      return needsTick
    }
  }

  func finish() {
    progress.withLock {
      finished = true
      progress.signal()
    }
  }

  @MainActor func waitForParser(drain: () -> Void) {
    progress.lock()
    defer {
      finished = false
      progress.unlock()
    }
    while !finished {
      if !needsTick {
        // Keep the timeout as a fallback if the parser blocks without a wakeup.
        progress.wait(until: Date(timeIntervalSinceNow: 0.001))
        guard !finished else { break }
      }
      needsTick = false
      progress.unlock()
      drain()
      progress.lock()
    }
  }
}
