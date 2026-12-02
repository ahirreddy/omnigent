import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

@MainActor
@Suite("Incremental conversation transcript")
struct ConversationRowsProjectionTests {
  @Test("coalesced edits and header-only changes convert only affected rows")
  func longStreamingTranscript() async throws {
    let history = (0..<8_000).map { ConversationFixtures.userRow("r\($0)", text: "row \($0)") }
    let store = try await ConversationFixtures.store(rows: history)
    var converted = 0
    let projection = ConversationRowsProjection {
      converted += 1
      return OmnigentUIComponents.Row($0)
    }
    let reader = ConversationAdapter.liveRows(store, projection: projection)
    #expect(reader.read().rows.count == history.count)
    #expect(converted == 8_000)
    var baselineConversions = 0
    for tick in 1...12 {
      let head = ConversationFixtures.userRow("r0", text: "edit \(tick)")
      let tail = ConversationFixtures.userRow("r7999", text: "stream \(tick)", role: .assistant)
      patch(store, [.update(index: 0, row: head)])
      patch(store, [.update(index: 7_999, row: tail)])
      patch(store, [])
      let baseline = store.displayRows.map { row in
        baselineConversions += 1
        return OmnigentUIComponents.Row(row)
      }
      #expect(reader.read().rows == baseline)
      #expect(reader.read().rows.last?.text == tail.text)
    }
    #expect(baselineConversions == 96_000)
    #expect(converted - history.count == 24)
  }

  @Test(
    "both projections mark follow-ups unread until the running native harness echoes them",
    arguments: [
      ("claude-native", "", true, true), ("codex-native", "", true, true),
      ("claude-sdk", "native-claude", true, true), ("claude-native", "", false, false),
      ("claude-sdk", "", true, false),
    ])
  func unreadFollowUp(harness: String, wrapper: String, running: Bool, unread: Bool) async throws {
    let settings = ConversationFixtures.settings(
      harness: harness, wrapper: wrapper.isEmpty ? nil : wrapper)
    let header = ConversationFixtures.header(settings: settings, status: running ? .running : .idle)
    let store = try await ConversationFixtures.store(header: header)
    let reader = ConversationAdapter.liveRows(store)
    _ = reader.read()
    _ = store.showSending("follow up")
    let initial = try #require(reader.read().rows.last)
    #expect((initial.awaitingAgentSince != nil) == unread)
    #expect(ConversationAdapter.state(store, summary: nil).rows == [initial])
    patch(
      store,
      [.insert(index: 0, row: ConversationFixtures.userRow("other", text: "another follow up"))])
    #expect(reader.read().rows.last == initial)
    patch(
      store, [.insert(index: 1, row: ConversationFixtures.userRow("accepted", text: "follow up"))])
    let settled = reader.read().rows
    #expect(settled.map(\.id) == ["other", "accepted"])
    #expect(settled.allSatisfy { $0.awaitingAgentSince == nil })
    #expect(ConversationAdapter.state(store, summary: nil).rows == settled)
  }

  @Test("a prepend, historical edit, and echo retain their order across skipped revisions")
  func prependAndEcho() async throws {
    let last = ConversationFixtures.userRow("b", text: "before")
    let store = try await ConversationFixtures.store(rows: [last])
    let reader = ConversationAdapter.liveRows(store)
    _ = reader.read()
    _ = store.showSending("sent")
    #expect(reader.read().rows.map(\.text) == ["before", "sent"])
    let first = ConversationFixtures.userRow("a", text: "earlier")
    let edit = ConversationFixtures.userRow("b", text: "edited")
    let echo = ConversationFixtures.userRow("echo", text: "sent")
    patch(store, [.insert(index: 0, row: first), .update(index: 1, row: edit)])
    patch(store, [.insert(index: 2, row: echo)])
    patch(store, [.remove(id: "a")])
    #expect(reader.read().rows == store.displayRows.map(OmnigentUIComponents.Row.init))
    #expect(reader.read().rows.map(\.id) == ["b", "echo"])
  }

  @Test("a long-hidden reader, same-revision reset, or new store always reads authoritative rows")
  func resetAndResume() async throws {
    let original = ConversationFixtures.userRow("r", text: "before")
    let store = try await ConversationFixtures.store(rows: [original])
    let projection = ConversationRowsProjection()
    let reader = ConversationAdapter.liveRows(store, projection: projection)
    _ = reader.read()
    let updated = ConversationFixtures.userRow("r", text: "after")
    patch(store, Array(repeating: .update(index: 0, row: updated), count: 600))
    let resumed = reader.read()
    #expect(resumed.rows.map(\.text) == ["after"])
    store.reset(
      revision: store.revision, rows: [original], header: nil, sections: [], decisions: [])
    let reset = reader.read()
    #expect(reset.rows.map(\.text) == ["before"])
    #expect(reset.revision != resumed.revision)
    let other = try await ConversationFixtures.store(rows: [updated])
    let rebound = ConversationAdapter.liveRows(other, projection: projection).read()
    #expect(rebound.rows.map(\.text) == ["after"])
    #expect(rebound.revision != reset.revision)
  }

  @Test("an unopened transcript and its released reader leave no change listeners")
  func readerLifetime() async throws {
    let store = try await ConversationFixtures.store()
    autoreleasepool {
      let source = ConversationAdapter.liveRows(store)
      #expect(store.rowChangeReaders.allObjects.isEmpty)
      _ = source.read()
      #expect(store.rowChangeReaders.allObjects.count == 1)
      autoreleasepool {
        let other = ConversationAdapter.liveRows(store)
        _ = other.read()
        let row = ConversationFixtures.userRow("r", text: "first")
        patch(store, [.insert(index: 0, row: row)])
        #expect(other.read().rows.first?.text == "first")
        let edited = ConversationFixtures.userRow("r", text: "edited")
        patch(store, [.update(index: 0, row: edited)])
        #expect(source.read().rows == other.read().rows)
      }
      withExtendedLifetime(source) { #expect(store.rowChangeReaders.allObjects.count == 1) }
    }
    #expect(store.rowChangeReaders.allObjects.isEmpty)
  }

  @Test(
    "Loading and completing history updates the transcript while the conversation shell stays still"
  )
  func liveHistoryPaging() async throws {
    let store = try await ConversationFixtures.store(rows: [
      ConversationFixtures.userRow("latest", text: "latest message")
    ])
    let reader = ConversationAdapter.liveRows(store)
    let screen = ConversationAdapter.screenState(store, summary: nil)
    let shellChanged = observationNotifies(
      { _ = ConversationAdapter.screenState(store, summary: nil) },
      when: { store.historyPagingChanged(hasOlder: true, isLoading: true) })
    #expect(!shellChanged)
    let loading = reader.applyingHistory(to: screen)
    #expect(loading.hasMoreHistory && loading.isLoadingHistory)
    let transcriptChanged = observationNotifies(
      { _ = reader.applyingHistory(to: screen) },
      when: { store.historyPagingChanged(hasOlder: false, isLoading: false) })
    #expect(transcriptChanged)
    let completed = reader.applyingHistory(to: screen)
    #expect(!completed.hasMoreHistory && !completed.isLoadingHistory)
    #expect(completed.historyReads == loading.historyReads + 1)
    #expect(completed.historyReads == ConversationAdapter.state(store, summary: nil).historyReads)

    let snapshot = LiveTranscriptRows(read: reader.read)
    #expect(snapshot.applyingHistory(to: loading) == loading)
  }

  private func patch(_ store: ConversationStore, _ operations: [RowOp]) {
    store.apply(
      revision: store.revision + 1,
      change: TranscriptChange(rows: operations, header: nil, sections: nil))
  }
}
