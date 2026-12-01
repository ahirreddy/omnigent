import Foundation
import Observation
import OmnigentPlatform
import os

/// Coalesces streamed changes, pauses hidden lists, and warms the first history page.
@MainActor
@Observable
final class TranscriptRowsPacer {
  typealias Rows = (rows: [Row], revision: UInt64)

  /// The shortest time between two updates: 20 a second.
  static let defaultInterval: Duration = .milliseconds(50)

  /// Counts published updates; the transcript reads it to be told about the next one.
  private(set) var published = 0
  /// A first page of rows waits for its markdown; the transcript still says it is loading.
  private(set) var isPreparing = false
  /// Parses the rows' markdown in the background, ahead of their first render.
  @ObservationIgnored private(set) var warmup = MarkdownWarmup()
  @ObservationIgnored weak var nativeList: (any TranscriptRowsSubscriber)?
  @ObservationIgnored private var hasPrepared = false
  @ObservationIgnored private var latest: Rows = ([], 0)
  @ObservationIgnored private var sessionID: String?
  @ObservationIgnored private var observation = 0
  @ObservationIgnored private var reader: LiveTranscriptRows?
  @ObservationIgnored private(set) var isShown = true
  @ObservationIgnored private var isStale = false
  @ObservationIgnored private var isHeld = false
  @ObservationIgnored private var lastPublished: ContinuousClock.Instant?
  @ObservationIgnored private var pending: Task<Void, Never>?
  @ObservationIgnored private let interval: Duration
  @ObservationIgnored private let preparingLimit: Duration
  @ObservationIgnored private let clock = ContinuousClock()

  /// Creates a pacer.
  /// - Parameters:
  ///   - interval: The shortest time between two updates.
  ///   - preparingLimit: The longest a first page of rows waits for its markdown.
  init(interval: Duration = defaultInterval, preparingLimit: Duration = .milliseconds(400)) {
    self.interval = interval
    self.preparingLimit = preparingLimit
  }

  /// The rows to render. Call it from the transcript's body, which is then told about the next
  /// update.
  /// - Parameters:
  ///   - reader: Reads the rows.
  ///   - trackingPublications: Whether this read observes the next paced publication.
  /// - Returns: The rows as of the last update.
  func rows(from reader: LiveTranscriptRows, trackingPublications: Bool = true) -> Rows {
    self.reader = reader
    if lastPublished == nil {
      latest = track(reader)
      lastPublished = clock.now
    }
    if trackingPublications { _ = published }
    return latest
  }

  /// The state with the live rows, when the transcript reads them itself.
  func state(
    _ state: ConversationViewState, reading liveRows: LiveTranscriptRows?,
    trackingPublications: Bool = true
  )
    -> ConversationViewState
  {
    if sessionID != state.header.id {
      if sessionID != nil { resetRows() }
      sessionID = state.header.id
    }
    guard let liveRows else {
      if reader != nil { resetRows() }
      return state
    }
    var state = state
    let live = rows(from: liveRows, trackingPublications: trackingPublications)
    state.rows = live.rows
    state.revision = live.revision
    if isPreparing { state.isHydrating = true }
    return state
  }

  /// A reused list may switch sessions while an older observation or warmup is still pending.
  private func resetRows() {
    pending?.cancel()
    pending = nil
    observation &+= 1
    reader = nil
    lastPublished = nil
    latest = ([], 0)
    warmup = MarkdownWarmup()
    hasPrepared = false
    if isPreparing { isPreparing = false }
    isHeld = false
    isStale = false
  }

  /// Says whether the transcript is on screen. A hidden one keeps the rows it last showed, and
  /// takes what it missed when it shows again, without its body running for the change itself.
  /// - Parameter isShown: The transcript is on screen.
  func setShown(_ isShown: Bool) {
    self.isShown = isShown
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    // A first page waits for its markdown wherever it starts from.
    guard !latest.rows.isEmpty else {
      schedule(after: .zero)
      return
    }
    // In the pass that shows it: a later turn would draw the rows it hid with for a frame.
    pending?.cancel()
    publish()
  }

  /// Keeps the rows as they are until ``release()``: Jump to top reads the rest of the history
  /// page by page, and the list lays it out once, not once per page above the reader.
  func hold() {
    isHeld = true
  }

  /// Ends ``hold()`` and shows what changed meanwhile, in this pass.
  func release() {
    guard isHeld else { return }
    isHeld = false
    guard isShown, isStale || hasUnreadRevision else { return }
    isStale = false
    pending?.cancel()
    publish()
  }

  /// A completed older page can appear immediately while new output is still being paced.
  func showCompletedPage(from reader: LiveTranscriptRows) {
    guard isShown, !isHeld, let first = latest.rows.first?.id, let lastPublished,
      clock.now - lastPublished < interval
    else { return }
    let page = reader.read()
    let added = page.rows.count - latest.rows.count
    guard page.revision != latest.revision, added > 0, page.rows.first?.id != first,
      page.rows[added].id == first
    else { return }
    self.reader = reader
    schedule(after: .zero)
  }

  /// The rows changed since the last update, whether or not the change's notice has run yet.
  private var hasUnreadRevision: Bool {
    guard let reader else { return false }
    return reader.read().revision != latest.revision
  }

  /// Reads the rows and asks to hear about their next change.
  private func track(_ reader: LiveTranscriptRows) -> Rows {
    observation &+= 1
    let current = observation
    return withObservationTracking {
      reader.read()
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, self.observation == current else { return }
        self.rowsChanged()
      }
    }
  }

  private func rowsChanged() {
    guard isShown, !isHeld else {
      isStale = true
      return
    }
    guard pending == nil else { return }
    let elapsed = lastPublished.map { clock.now - $0 } ?? interval
    schedule(after: max(.zero, interval - elapsed))
  }

  /// Publishes after `delay`, in place of any update already waiting.
  func schedule(after delay: Duration) {
    pending?.cancel()
    pending = Task { [weak self] in
      if delay > .zero {
        do {
          try await Task.sleep(for: Theme.Timing.pause(delay))
        } catch {
          // Cancelled by a newer schedule, which publishes instead.
          return
        }
      }
      if !Task.isCancelled { self?.publish() }
    }
  }

  private func publish() {
    pending = nil
    guard let reader else { return }
    guard isShown, !isHeld else {
      isStale = true
      return
    }
    if latest.rows.isEmpty, !hasPrepared, let ready = warmup.warm(reader.read().rows) {
      hasPrepared = true
      isPreparing = true
      nativeList?.rowsDidChange()
      let limit = preparingLimit
      pending = Task { [weak self] in
        await Self.wait(for: ready, atMost: limit)
        guard let self, !Task.isCancelled else { return }
        isPreparing = false
        publish()
      }
      return
    }
    if isPreparing { isPreparing = false }
    latest = track(reader)
    lastPublished = clock.now
    published += 1
    nativeList?.rowsDidChange()
    PerformanceSignposts.transcript.emitEvent("rows published")
  }

  /// Returns when `task` ends or `limit` passes, whichever comes first.
  private static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let once = ResumeOnce(continuation)
      Task { @MainActor in
        await task.value
        once.resume()
      }
      Task { @MainActor in
        try? await Task.sleep(for: Theme.Timing.pause(limit))
        once.resume()
      }
    }
  }
}

@MainActor
protocol TranscriptRowsSubscriber: AnyObject {
  func flushPendingRows()
  func rowsDidChange()
}

/// Resumes a continuation the first time it is asked to.
@MainActor
private final class ResumeOnce {
  private var continuation: CheckedContinuation<Void, Never>?

  init(_ continuation: CheckedContinuation<Void, Never>) {
    self.continuation = continuation
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}
