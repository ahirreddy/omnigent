import Foundation
import Observation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

@Suite("Transcript rows paced while a reply streams")
struct TranscriptRowsPacerTests {
  @Observable
  final class Store {
    var rows: [Row] = []
    var revision: UInt64 = 0

    func append(_ text: String) {
      rows.append(Row(id: "r\(rows.count)", role: .assistant, text: text))
      revision += 1
    }
  }

  private static func reader(_ store: Store) -> LiveTranscriptRows {
    LiveTranscriptRows { (store.rows, store.revision) }
  }

  private static func settle() async throws {
    try await Task.sleep(for: .milliseconds(300))
  }

  /// Waits until `pacer` has published `count` updates, so a loaded test run doesn't fail on time.
  /// It counts its own turns rather than the clock: while other suites hold the main actor for
  /// minutes, the pacer's tasks cannot run either.
  private static func waitForPublished(_ pacer: TranscriptRowsPacer, _ count: Int) async throws {
    for _ in 0..<500 where pacer.published < count {
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @Test("A burst of deltas reaches the transcript as one update with the latest rows")
  func coalescesBursts() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    #expect(pacer.rows(from: Self.reader(store)).revision == 0)
    for index in 0..<5 { store.append("delta \(index)") }
    try await Self.waitForPublished(pacer, 1)
    try await Self.settle()
    #expect(pacer.published == 1)
    let shown = pacer.rows(from: Self.reader(store))
    #expect(shown.revision == 5)
    #expect(shown.rows.count == 5)
    store.append("later")
    try await Self.waitForPublished(pacer, 2)
    #expect(pacer.published == 2, "a change after a quiet spell is its own update")
  }

  @Test("A completed prepend is shown immediately while later output and held pages stay paced")
  @MainActor
  func completedHistoryPage() async throws {
    let store = Store()
    let reader = Self.reader(store)
    let pacer = TranscriptRowsPacer(interval: .seconds(60))
    _ = pacer.rows(from: reader)
    store.append("first")
    pacer.showCompletedPage(from: reader)
    #expect(pacer.published == 0, "the first page keeps its preparation")

    let shown = TranscriptRowsPacer(interval: .seconds(60))
    _ = shown.rows(from: reader)
    store.append("later")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 0, "an ordinary append waits for the stream interval")
    store.rows.removeLast()
    func prepend(_ id: String) {
      store.rows.insert(Row(id: id, role: .user, text: id), at: 0)
      store.revision += 1
    }
    prepend("older")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 0, "the table finishes its current update before the page publishes")
    try await Self.waitForPublished(shown, 1)
    #expect(shown.rows(from: reader).rows.first?.id == "older")
    #expect(shown.published == 1)
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 1, "the same page publishes once")

    shown.hold()
    prepend("held")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 1)
    shown.release()
    #expect(shown.rows(from: reader).rows.first?.id == "held")
    shown.setShown(false)
    prepend("hidden")
    shown.showCompletedPage(from: reader)
    #expect(shown.published == 2)
    shown.setShown(true)
    #expect(shown.rows(from: reader).rows.first?.id == "hidden")
  }

  @Test("A hidden transcript keeps its rows and catches up when it shows again")
  func pausesWhileHidden() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    _ = pacer.rows(from: Self.reader(store))
    pacer.setShown(false)
    store.append("while hidden")
    store.append("still hidden")
    try await Self.settle()
    #expect(pacer.published == 0)
    #expect(pacer.rows(from: Self.reader(store)).revision == 0)
    pacer.setShown(true)
    try await Self.waitForPublished(pacer, 1)
    #expect(pacer.published == 1)
    #expect(pacer.rows(from: Self.reader(store)).revision == 2)
  }

  @Test("Held rows stay as they are, and a release shows what changed meanwhile at once")
  func holdsUntilReleased() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    store.append("first")
    #expect(pacer.rows(from: Self.reader(store)).revision == 1)
    pacer.hold()
    store.append("a page")
    store.append("another page")
    try await Self.settle()
    #expect(pacer.published == 0)
    #expect(pacer.rows(from: Self.reader(store)).revision == 1)
    pacer.release()
    #expect(pacer.published == 1, "the release itself publishes, without waiting for a tick")
    #expect(pacer.rows(from: Self.reader(store)).revision == 3)
    // A release with nothing held, or nothing new, publishes nothing.
    pacer.release()
    pacer.hold()
    pacer.release()
    #expect(pacer.published == 1)
  }

  @Test("A transcript that had rows takes what it missed in the turn that shows it again")
  func catchesUpInTheTurnItShows() async throws {
    let store = Store()
    store.append("shown before")
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    #expect(pacer.rows(from: Self.reader(store)).revision == 1)
    pacer.setShown(false)
    store.append("while hidden")
    try await Self.settle()
    #expect(pacer.published == 0)
    pacer.setShown(true)
    // No turn in between: a frame drawn now already has the row.
    #expect(pacer.published == 1)
    #expect(
      pacer.rows(from: Self.reader(store)).rows.map(\.text) == ["shown before", "while hidden"])
    try await Self.settle()
    #expect(pacer.published == 1, "nothing more follows")
  }

  @Test("A change whose notice has not run yet still shows with the tab")
  func catchesUpBeforeTheChangeIsNoticed() async throws {
    let store = Store()
    store.append("shown before")
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    _ = pacer.rows(from: Self.reader(store))
    pacer.setShown(false)
    store.append("just now")
    pacer.setShown(true)
    #expect(pacer.published == 1)
    #expect(pacer.rows(from: Self.reader(store)).revision == 2)
    try await Self.settle()
    #expect(pacer.published <= 2, "the late notice costs one update at most")
    #expect(pacer.rows(from: Self.reader(store)).revision == 2)
  }

  @Test("Reusing a list for another session drops held rows and pending change notices")
  func switchesSessionDuringHeldUpdates() async throws {
    let pacer = TranscriptRowsPacer(interval: .milliseconds(10))
    let old = Store()
    old.append("first conversation")
    var state = ConversationViewState(header: TranscriptFixture.header)
    #expect(
      pacer.state(state, reading: Self.reader(old)).rows.map(\.text) == ["first conversation"])
    pacer.hold()
    old.append("old page")

    let new = Store()
    new.append("second conversation")
    state.header.id = "second"
    #expect(
      pacer.state(state, reading: Self.reader(new)).rows.map(\.text) == ["second conversation"])
    try await Self.settle()
    #expect(pacer.published == 0)
    new.append("new reply")
    try await Self.waitForPublished(pacer, 1)
    #expect(
      pacer.state(state, reading: Self.reader(new)).rows.map(\.text) == [
        "second conversation", "new reply",
      ])
  }

  @Test("Leaving live rows detaches their source even when the session stays the same")
  func resumesFromReplacementReader() async throws {
    let pacer = TranscriptRowsPacer(interval: .milliseconds(10))
    let state = ConversationViewState(header: TranscriptFixture.header)
    let old = Store()
    old.append("old source")
    _ = pacer.state(state, reading: Self.reader(old))
    old.append("pending change")
    #expect(pacer.state(state, reading: nil).rows.isEmpty)
    let replacement = Store()
    replacement.append("current source")
    #expect(
      pacer.state(state, reading: Self.reader(replacement)).rows.map(\.text) == ["current source"])
    try await Self.settle()
    #expect(pacer.published == 0)
  }

  @Test("Shown before it has read any rows, it publishes nothing")
  func shownBeforeReading() {
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    pacer.setShown(true)
    #expect(pacer.published == 0)
  }

  @Test("Hiding and showing a transcript whose rows did not change publishes nothing")
  func showingAgainUnchangedPublishesNothing() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40))
    _ = pacer.rows(from: Self.reader(store))
    pacer.setShown(false)
    pacer.setShown(true)
    try await Self.settle()
    #expect(pacer.published == 0, "a tab switch alone re-renders no rows")
  }

  @Test("A first page of answers shows once their markdown is parsed; later rows do not wait")
  func firstPageWaitsForMarkdown() async throws {
    let store = Store()
    let pacer = TranscriptRowsPacer(interval: .milliseconds(40), preparingLimit: .seconds(10))
    _ = pacer.rows(from: Self.reader(store))
    let texts = (0..<3).map { "First page answer \($0) with `code` \(UUID())" }
    for text in texts { store.append(text) }
    try await Self.waitForPublished(pacer, 1)
    #expect(pacer.published == 1)
    #expect(!pacer.isPreparing)
    for text in texts { #expect(MarkdownCache.shared.contains(text)) }
    #expect(pacer.rows(from: Self.reader(store)).rows.count == 3)
    store.append("A later answer")
    try await Self.waitForPublished(pacer, 2)
    #expect(pacer.published == 2, "only the first page waits")
  }
}
