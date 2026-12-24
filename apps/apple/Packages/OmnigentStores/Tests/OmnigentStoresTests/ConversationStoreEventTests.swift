import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// A transcript row with only what these tests read.
nonisolated func transcriptRow(
  _ id: String, role: RowRole = .assistant, text: String = "", activityOnly: Bool = false,
  responseID: String? = nil, interrupted: Bool = false, activity: Activity? = nil
) -> Row {
  Row(
    id: id, role: role, text: text, isStreaming: false, activity: activity, attachments: [],
    callId: nil, responseId: responseID, interrupted: interrupted, author: nil, agent: nil,
    createdAt: nil, isEphemeral: false, isActivityOnly: activityOnly)
}

/// A session header with only what these tests read.
func sessionHeader(
  _ id: String = "conv_a", status: TurnStatus = .idle, placeholder: Bool = false
) -> SessionHeader {
  SessionHeader(
    id: id, title: id, status: status, readOnly: false, archived: false, permissionLevel: 4,
    failureMessage: nil, settings: nil, isPlaceholder: placeholder)
}

/// What the conversation does with each event the core sends, in any order.
@MainActor
@Suite("Conversation events", .timeLimit(.minutes(1)))
struct ConversationStoreEventTests {
  private func conversation(
    _ server: RouteServer = RouteServer()
  ) async throws -> (ConnectionStore, ConversationStore) {
    let store = try await connectedStore(server)
    return (store, try #require(store.conversation("conv_a")))
  }

  private func change(_ ops: [RowOp], header: SessionHeader? = nil) -> TranscriptChange {
    TranscriptChange(rows: ops, header: header, sections: nil)
  }

  private func reset(_ conversation: ConversationStore, rows: [Row], revision: UInt64 = 1) {
    conversation.reset(
      revision: revision, rows: rows, header: sessionHeader(), sections: [], decisions: [])
  }

  @Test("A reset replaces everything; the core's stand-in header reads as still loading")
  func resets() async throws {
    let (_, conversation) = try await conversation()
    conversation.reset(
      revision: 3, rows: [transcriptRow("a")], header: sessionHeader(placeholder: true),
      sections: [], decisions: [])
    #expect(conversation.header == nil)
    #expect(conversation.revision == 3)
    reset(conversation, rows: [transcriptRow("b")], revision: 4)
    #expect(conversation.rows.map(\.id) == ["b"])
    #expect(conversation.header?.id == "conv_a")
  }

  @Test("Changes apply in order, and a stand-in header never replaces a real one")
  func appliesChanges() async throws {
    let (_, conversation) = try await conversation()
    reset(conversation, rows: [transcriptRow("a")])
    conversation.apply(
      revision: 2,
      change: change(
        [.insert(index: 1, row: transcriptRow("b")), .remove(id: "a")],
        header: sessionHeader(placeholder: true)))
    #expect(conversation.rows.map(\.id) == ["b"])
    #expect(conversation.revision == 2)
    #expect(conversation.header?.id == "conv_a")
    #expect(conversation.errors.isEmpty)
  }

  // Duplicates and reordering surface here: the core's ops no longer fit the store's rows.
  @Test(
    "An op that doesn't fit is reported and doesn't advance the revision",
    arguments: [
      RowOp.update(index: 0, row: transcriptRow("other")),
      RowOp.update(index: 9, row: transcriptRow("a")),
      RowOp.remove(id: "missing"),
      RowOp.insert(index: 9, row: transcriptRow("late")),
    ])
  func mismatchedOps(misfit: RowOp) async throws {
    let (_, conversation) = try await conversation()
    reset(conversation, rows: [transcriptRow("a")], revision: 5)
    conversation.apply(revision: 6, change: change([misfit]))
    #expect(conversation.revision == 5)
    guard case .RowOps = conversation.errors.last else {
      Issue.record("errors: \(conversation.errors)")
      return
    }
  }

  @Test("A store that diverged from the core is repaired by a full reset")
  func divergenceRecovers() async throws {
    let store = try await PreviewData.connectedDemoStore()
    try await eventually("the sample list") { !store.sessionList.sessionsByID.isEmpty }
    let id = try #require(store.sessionList.sessionsByID.keys.min())
    let conversation = try #require(store.conversation(id))
    try await eventually("the session") { conversation.isHydrated && !conversation.rows.isEmpty }
    let expected = conversation.rows

    conversation.apply(
      revision: conversation.revision + 1, change: change([.remove(id: "not a row")]))
    #expect(conversation.errors.count == 1)
    try await eventually("the reset") { conversation.rows == expected }
    store.closeConversation(id)
  }

  @Test("Losing the link stays quiet until a terminal failure and hydration restores the view")
  func linkLoss() async throws {
    let (_, conversation) = try await conversation()
    conversation.hydrated()
    #expect(conversation.isHydrated)

    let reason = CoreError.InvalidState(message: "dropped")
    conversation.linkChanged(.reconnecting(reason: reason, failures: 1, delayMs: 100))
    #expect(!conversation.isHydrated)
    #expect(conversation.errors.isEmpty)

    conversation.linkChanged(.live)
    #expect(conversation.link == .live)
    #expect(!conversation.isHydrated, "live isn't caught up until hydration says so")
    conversation.hydrated()
    #expect(conversation.isHydrated)

    let fatal = CoreError.InvalidState(message: "gone")
    conversation.linkChanged(.failed(error: fatal))
    #expect(conversation.errors.last == fatal)
    conversation.linkChanged(.connecting)
    #expect(conversation.errors == [fatal], "a plain state change adds no failure")
    conversation.dismissErrors()
    #expect(conversation.errors.isEmpty)
  }

  @Test("A sleeping runner is a panel state, not a session error, until the runner returns")
  func runnerAsleep() async throws {
    let (_, conversation) = try await conversation()
    let asleep = CoreError.Terminal(
      kind: .runnerUnavailable, message: "asleep", requiresSignIn: false)
    conversation.record(asleep)
    conversation.record(asleep)
    #expect(conversation.runnerUnavailable == asleep)
    #expect(conversation.errors.isEmpty)

    reset(conversation, rows: [])
    #expect(conversation.runnerUnavailable == asleep, "an idle header doesn't wake it")
    conversation.apply(revision: 2, change: change([], header: sessionHeader(status: .running)))
    #expect(conversation.runnerUnavailable == nil)
    #expect(conversation.isRunning)
  }

  @Test("Older history is only asked for when there is some and none is loading")
  func olderHistory() async throws {
    let server = RouteServer()
    let (_, conversation) = try await conversation(server)
    let reads = server.requests(to: "/v1/sessions/conv_a/items").count
    conversation.loadOlderHistory()
    conversation.historyPagingChanged(hasOlder: true, isLoading: true)
    #expect(conversation.hasOlderHistory)
    #expect(conversation.isLoadingOlderHistory)
    conversation.loadOlderHistory()
    #expect(server.requests(to: "/v1/sessions/conv_a/items").count == reads)
    #expect(conversation.olderHistoryReads == 0)
    conversation.historyPagingChanged(hasOlder: false, isLoading: false)
    #expect(!conversation.hasOlderHistory)
    // The read ended; a report that changes nothing about loading is not another read.
    #expect(conversation.olderHistoryReads == 1)
    conversation.historyPagingChanged(hasOlder: true, isLoading: false)
    #expect(conversation.olderHistoryReads == 1)
  }

  @Test("Stopping shows idle at once, and a refusal puts the running status back")
  func interruptRollsBack() async throws {
    let server = RouteServer()
    server.fail("/v1/sessions/conv_a/events", method: "POST")
    let (store, conversation) = try await conversation(server)
    try await eventually("the first list") { store.sessionList.isLoaded }
    store.sessionList.apply(
      .reset(sessions: [
        SessionSummary(
          id: "conv_a", title: "a", preview: "", status: .running, pendingRequests: 0,
          isReadOnly: false, updatedAt: 1, workspace: "", agentName: "", isPinned: false,
          isArchived: false, permissionLevel: 4, failureMessage: nil, canRename: true,
          canPin: true, canArchive: true)
      ]))
    await conversation.interrupt()
    #expect(store.sessionList.session("conv_a")?.status == .running)
    #expect(!conversation.errors.isEmpty)
  }

  @Test("The status line's facts ignore activity rows and read the latest tool")
  func digest() {
    let original = transcriptRow("answer", text: "first token")
    let textUpdate = transcriptRow("answer", text: "next token")
    #expect(!TranscriptDigest.isAffected(by: [.update(index: 0, row: textUpdate)], in: [original]))
    #expect(
      TranscriptDigest.isAffected(
        by: [.update(index: 0, row: transcriptRow("answer", interrupted: true))], in: [original]))
    #expect(TranscriptDigest.isAffected(by: [.insert(index: 0, row: original)], in: []))
    #expect(TranscriptDigest(rows: []).isEmpty)
    let hidden = transcriptRow("a", activityOnly: true, interrupted: true)
    #expect(TranscriptDigest(rows: [hidden]).isEmpty)
    #expect(!TranscriptDigest(rows: [hidden]).lastInterrupted)
    let active = transcriptRow("accepted", role: .user, text: "working")
    var queued = transcriptRow("waiting", role: .user, text: "next")
    queued.isEphemeral = true
    #expect(TranscriptDigest(rows: [active, queued, hidden]).lastConsumedPrompt == "working")
    var consumed = queued
    consumed.isEphemeral = false
    #expect(
      TranscriptDigest.isAffected(by: [.update(index: 1, row: consumed)], in: [active, queued]))
    #expect(TranscriptDigest(rows: [active, consumed]).lastConsumedPrompt == "next")
    let digest = TranscriptDigest(rows: [
      transcriptRow("a"), transcriptRow("b", interrupted: true), hidden,
    ])
    #expect(digest.lastInterrupted)
    #expect(digest.activityTitle == nil)
  }
}

// MARK: - OpenConversationObservationTests

/// A view that shows one session's conversation hears of that session opening and closing only.
@MainActor
@Suite("Open conversation observation", .timeLimit(.minutes(1)))
struct OpenConversationObservationTests {
  @Test("a view that read one session's conversation is not told when another opens or closes")
  func oneSessionsReaderIgnoresOtherSessions() async throws {
    let store = try await connectedStore(RouteServer())
    let readsA = { _ = store.openConversation("conv_a") }
    #expect(!observationNotifies(readsA) { _ = store.conversation("conv_b") })
    #expect(!observationNotifies(readsA) { store.closeConversation("conv_b") })
    #expect(store.openConversation("conv_a") == nil)

    // Its own conversation opening and closing reach it, with the store that opened.
    #expect(observationNotifies(readsA) { _ = store.conversation("conv_a") })
    let opened = try #require(store.openConversation("conv_a"))
    #expect(opened === store.conversations["conv_a"])
    #expect(observationNotifies(readsA) { store.closeConversation("conv_a") })
    #expect(store.openConversation("conv_a") == nil)

    // A reader of every open conversation still hears of each.
    let readsAll = { _ = store.conversations }
    #expect(observationNotifies(readsAll) { _ = store.conversation("conv_b") })
    #expect(observationNotifies(readsAll) { store.closeConversation("conv_b") })
  }
}

// MARK: - RowWatchTests

/// Records whether an observed read changed, as a view body depending on it would re-render.
@MainActor
private final class ChangeFlag {
  var changed = false

  init(observing read: () -> Void) {
    withObservationTracking(read) { [weak self] in
      MainActor.assumeIsolated { self?.changed = true }
    }
  }
}

@MainActor
@Suite("Row watches")
struct RowWatchTests {
  private func row(_ id: String, _ text: String = "") -> Row {
    Row(
      id: id, role: .assistant, text: text, isStreaming: false, activity: nil, attachments: [],
      callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil, createdAt: nil,
      isEphemeral: false, isActivityOnly: false)
  }

  private func conversation() throws -> ConversationStore {
    let core = try ClientCore(
      http: FakeHttpTransport(failingWith: .Other(message: "unused")),
      streams: FakeEventStreamTransport(), sockets: FakeWebSocketTransport(), clock: SystemClock(),
      scheduler: TaskScheduler(), secureStore: InMemorySecureStore(),
      entropy: FixedEntropySource(),
      config: HostConfig(urlPolicy: .development, oidcRedirect: .none))
    return ConversationStore(sessionID: "s1", core: core)
  }

  private func change(_ ops: [RowOp]) -> TranscriptChange {
    TranscriptChange(rows: ops, header: nil, sections: nil)
  }

  @Test("a watch follows its row and ignores the others' streamed updates")
  func followsOnlyItsRow() throws {
    let store = try conversation()
    store.reset(revision: 1, rows: [row("q"), row("a")], header: nil, sections: [], decisions: [])
    let watch = store.watchRow("q")
    #expect(watch.row == row("q"))
    #expect(store.watchRow("q") === watch)

    let other = ChangeFlag { _ = watch.row }
    store.apply(revision: 2, change: change([.update(index: 1, row: row("a", "streamed"))]))
    #expect(!other.changed)

    let own = ChangeFlag { _ = watch.row }
    store.apply(revision: 3, change: change([.update(index: 0, row: row("q", "answered"))]))
    #expect(own.changed)
    #expect(watch.row?.text == "answered")
  }

  @Test("a watch reads no rows while observed, and empties when its row goes")
  func doesNotSubscribeToRows() throws {
    let store = try conversation()
    store.reset(revision: 1, rows: [row("a")], header: nil, sections: [], decisions: [])
    let rows = ChangeFlag { _ = store.watchRow("q") }
    store.apply(revision: 2, change: change([.insert(index: 1, row: row("q"))]))
    #expect(!rows.changed)
    #expect(store.watchRow("q").row == row("q"))

    store.apply(revision: 3, change: change([.remove(id: "q")]))
    #expect(store.watchRow("q").row == nil)
    store.reset(revision: 4, rows: [row("q", "back")], header: nil, sections: [], decisions: [])
    #expect(store.watchRow("q").row?.text == "back")
  }
}

// MARK: - MissingSessionTests

@MainActor
@Suite("A session the server no longer has", .serialized)
struct MissingSessionTests {
  private let notFound = CoreError.Link(
    kind: .notFound, message: "HTTP 404", requiresSignIn: false)

  @Test("a saved tab's stream answering 404 flags the session and shows no failure")
  func staleTab() async throws {
    let streams = FakeEventStreamTransport()
    let (connection, _) = try await LiveConversationFixture.connected(
      EventsGate(), streams: streams)
    defer { connection.closeConversation("gone") }
    let stale = try #require(connection.conversation("gone"))
    var opened = await streams.waitForOpen()
    while !opened.0.url.hasSuffix("/v1/sessions/gone/stream") {
      opened = await streams.waitForOpen()
    }
    opened.1.response(status: 404, headers: [])
    try await LiveConversationFixture.waitUntil("the 404") { stale.answeredNotFoundBeforeLoading }
    #expect(stale.errors.isEmpty)
    #expect(!stale.isClosed)
  }

  @Test("a session that loaded and then answers 404 waits for the core to give up")
  func loadedThen404() async throws {
    let (connection, conversation) = try await LiveConversationFixture.connected(EventsGate())
    defer { connection.closeConversation(liveSessionID) }
    conversation.linkChanged(.reconnecting(reason: notFound, failures: 1, delayMs: 1_000))
    #expect(!conversation.answeredNotFoundBeforeLoading)
    #expect(!conversation.isClosed)

    conversation.linkChanged(.failed(error: notFound))
    #expect(conversation.isClosed)
  }
}

// MARK: - PendingMessagesAndOptimisticSendTests

/// Optimistic message echo matching and refusal rollback on ConversationStore.
@MainActor
@Suite("Pending messages and optimistic sends", .serialized)
struct PendingMessagesAndOptimisticSendTests {
  private static let echo = """
    {"object":"list","data":[{"id":"item_1","type":"message","role":"user","status":"completed",\
    "content":[{"type":"input_text","text":"Ship it"}],"created_at":1}],"has_more":false}
    """

  @Test("an echo matches by item id, ignores older rows, and retires one pending copy per echo")
  func echoMatching() throws {
    var pending = PendingMessages()
    let added = pending.add(text: "hello", attachments: [], transcript: [])
    let byID = try #require(added)
    pending.acknowledge(byID, itemID: "item_1")
    pending.retireEchoes(in: [transcriptRow("item_2", role: .user, text: "hello")])
    #expect(pending.rows.map(\.id) == [byID])
    pending.retireEchoes(in: [transcriptRow("item_1", role: .user, text: "reworded")])
    #expect(pending.rows.isEmpty)

    let shown = [transcriptRow("old", role: .user, text: "yes")]
    _ = pending.add(text: "yes", attachments: [], transcript: shown)
    _ = pending.add(text: "yes", attachments: [], transcript: shown)
    pending.retireEchoes(in: [transcriptRow("older", role: .user, text: "yes")] + shown)
    #expect(pending.rows.count == 2)
    let first = transcriptRow("new_1", role: .user, text: "yes")
    pending.retireEchoes(in: shown + [first])
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: shown + [first, transcriptRow("new_2", role: .user, text: "yes")])
    #expect(pending.rows.isEmpty)
  }

  @Test("a follow-up shows before the server answers, and its echo doesn't duplicate it")
  func followUpShowsAtOnce() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let revision = conversation.displayRevision

    conversation.composer.text = "Ship it"
    let sending = Task { await conversation.composer.send() }
    try await LiveConversationFixture.waitUntil("the POST") { gate.isWaiting }
    #expect(conversation.displayRows.map(\.text) == ["Ship it"])
    #expect(conversation.displayRows.first?.isEphemeral == true)
    #expect(conversation.displayRevision != revision)
    try await LiveConversationFixture.waitUntil("working") { conversation.isRunning }

    gate.setItems(Self.echo)
    gate.release(.json(#"{"queued":true,"item_id":"item_1"}"#))
    _ = await sending.value
    try await LiveConversationFixture.waitUntil("the echo") { conversation.rows.count == 1 }
    #expect(conversation.displayRows.map(\.id) == ["item_1"])
    #expect(conversation.sendCount == 1)
    #expect(conversation.composer.text.isEmpty)
  }

  @Test("a refused message leaves the transcript and stays in the draft")
  func refusalWithdrawsTheRow() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }

    conversation.composer.text = "Ship it"
    let sending = Task { await conversation.composer.send() }
    try await LiveConversationFixture.waitUntil("the POST") { gate.isWaiting }
    #expect(conversation.displayRows.count == 1)
    gate.release(.json(#"{"detail":"no"}"#, status: 400))
    _ = await sending.value
    #expect(conversation.displayRows.isEmpty)
    #expect(conversation.composer.lastError != nil)
    #expect(conversation.composer.text == "Ship it")
    try await LiveConversationFixture.waitUntil("idle again") { !conversation.isRunning }
  }
}

// MARK: - CoreDrivenStoreTests

@MainActor
struct RowOpTests {
  private func row(_ id: String, _ text: String = "") -> Row {
    Row(
      id: id, role: .assistant, text: text, isStreaming: false, activity: nil, attachments: [],
      callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil, createdAt: nil,
      isEphemeral: false, isActivityOnly: false)
  }

  @Test func prependedPagePreservesRetainedRowsAndSequentialEdits() throws {
    let retained = (200..<400).map { row("m\($0)") }
    var rows = retained
    var ops = (0..<200).map { RowOp.insert(index: UInt32($0), row: row("m\($0)")) }
    ops.append(.update(index: 201, row: row("m201", "edited")))
    ops.append(.remove(id: "m50"))
    try applyRowOps(ops, to: &rows)
    #expect(rows == (try OmnigentCoreFFI.applyRowOps(rows: retained, ops: ops)))
  }

  @Test func appliesOpsInOrderLikeTheCore() throws {
    let ops: [RowOp] = [
      .insert(index: 0, row: row("a")),
      .insert(index: 1, row: row("b")),
      .update(index: 0, row: row("a", "edited")),
      .remove(id: "b"),
      .insert(index: 0, row: row("c")),
    ]
    var rows: [Row] = []
    try applyRowOps(ops, to: &rows)
    let reference = try OmnigentCoreFFI.applyRowOps(rows: [], ops: ops)
    #expect(rows == reference)
    #expect(rows.map(\.id) == ["c", "a"])
  }

  @Test func rejectsOpsThatDoNotFit() {
    var rows = [row("a")]
    #expect(throws: RowOpMismatch.self) {
      try applyRowOps([.update(index: 0, row: row("z"))], to: &rows)
    }
    #expect(throws: RowOpMismatch.self) {
      try applyRowOps([.remove(id: "missing")], to: &rows)
    }
  }
}

@MainActor
struct SessionListStoreTests {
  private func summary(
    _ id: String, updatedAt: Int64, pinned: Bool = false, status: SessionListStatus = .idle,
    requests: UInt32 = 0, readOnly: Bool = false, archived: Bool = false, failure: String? = nil
  ) -> SessionSummary {
    SessionSummary(
      id: id, title: id, preview: "", status: requests > 0 ? .needsResponse : status,
      pendingRequests: requests, isReadOnly: readOnly, updatedAt: updatedAt, workspace: "",
      agentName: "", isPinned: pinned, isArchived: archived, permissionLevel: readOnly ? 1 : 4,
      failureMessage: failure, canRename: true, canPin: true, canArchive: true)
  }

  @Test func ordersAndFiltersThroughTheCore() {
    let store = SessionListStore()
    store.apply(
      .reset(sessions: [summary("old", updatedAt: 1), summary("new", updatedAt: 3)]))
    store.apply(.upsert(sessions: [summary("pin", updatedAt: 0, pinned: true)]))
    #expect(store.visible.map(\.id) == ["pin", "new", "old"])
    store.apply(.remove(ids: ["new"]))
    #expect(store.visible.map(\.id) == ["pin", "old"])
    store.searchText = "ol"
    #expect(store.visible.map(\.id) == ["old"])
  }

  @Test func anExpectedStatusShowsUntilTheNextServerRow() throws {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1, requests: 2)]))
    #expect(store.needsResponse.map(\.id) == ["a"])
    #expect(store.attention(of: "a") == SessionAttention(state: .needsYou, requests: 2))

    try #require(store.expect(.running, for: "a") != nil)
    #expect(store.session("a")?.status == .running)
    #expect(store.needsResponse.isEmpty)
    // Answering never leaves a running spinner next to a stale request count, or the reverse.
    #expect(store.attention(of: "a") == SessionAttention(state: .working, requests: 0))
    #expect(store.attentionTotals.sessionsNeedingYou == 0)

    // The server's next row wins, whichever status it carries.
    store.apply(.upsert(sessions: [summary("a", updatedAt: 2, requests: 1)]))
    #expect(store.session("a")?.status == .needsResponse)
    #expect(store.attention(of: "a").state == .needsYou)
  }

  @Test func aWithdrawnExpectationRevertsAndUnknownSessionsAreLeftAlone() throws {
    let store = SessionListStore()
    store.apply(.reset(sessions: [summary("a", updatedAt: 1, status: .running)]))
    #expect(store.expect(.idle, for: "missing") == nil)
    #expect(store.session("missing") == nil)

    let first = try #require(store.expect(.idle, for: "a"))
    let second = try #require(store.expect(.idle, for: "a"))
    // An older token no longer owns the expectation.
    store.withdrawExpectation(first, for: "a")
    #expect(store.session("a")?.status == .idle)
    store.withdrawExpectation(second, for: "a")
    #expect(store.session("a")?.status == .running)
  }

  @Test(.timeLimit(.minutes(1))) func anExpectationExpiresWithoutAServerRow() async throws {
    let store = SessionListStore()
    store.expectationLifetime = .milliseconds(20)
    store.apply(.reset(sessions: [summary("a", updatedAt: 1, status: .running)]))
    try #require(store.expect(.idle, for: "a") != nil)
    #expect(store.session("a")?.status == .idle)
    let deadline = ContinuousClock.now + .seconds(10)
    while store.session("a")?.status != .running, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(store.session("a")?.status == .running)
  }

  @Test func everyCountComesFromOneAttentionModel() {
    let store = SessionListStore()
    store.apply(
      .reset(sessions: [
        summary("current", updatedAt: 9, status: .running, requests: 7),
        summary("other", updatedAt: 8, requests: 2),
        summary("archived", updatedAt: 7, requests: 1, archived: true),
        summary("shared", updatedAt: 6, requests: 3, readOnly: true),
        summary("busy", updatedAt: 5, status: .running),
        summary("failed", updatedAt: 4, failure: "Invalid API key"),
        summary("seen", updatedAt: 3),
        summary("fresh", updatedAt: 2),
      ]))
    store.unreadIDs = ["fresh", "other"]

    #expect(store.attention(of: "current") == SessionAttention(state: .needsYou, requests: 7))
    #expect(store.attention(of: "shared") == SessionAttention(state: .working, requests: 0))
    #expect(store.attention(of: "failed").state == .failed)
    #expect(store.attention(of: "busy").state == .working)
    #expect(store.attention(of: "fresh").state == .unread)
    #expect(store.attention(of: "seen").state == .idle)
    #expect(store.attention(of: "unknown").state == .idle)
    #expect(
      store.attentionTotals
        == AttentionTotals(sessionsNeedingYou: 3, requests: 10, working: 2, failed: 1, unread: 1))
    let all = Array(store.sessionsByID.values)
    #expect(store.needsResponse.map(\.id) == ["current", "other", "archived"])
    #expect(
      filterSessions(sessions: all, text: "", filter: .running).map(\.id) == ["shared", "busy"])
  }
}
