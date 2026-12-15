import Foundation
import OmnigentCoreFFI
import OmnigentServices
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentStores

private func userRow(_ id: String, _ text: String) -> Row {
  Row(
    id: id, role: .user, text: text, isStreaming: false, activity: nil, attachments: [],
    callId: nil, responseId: nil, interrupted: false, author: nil, agent: nil, createdAt: 1,
    isEphemeral: false, isActivityOnly: false)
}

@Suite("Messages waiting for their echo")
struct PendingMessagesTests {
  @Test("a draft's file shows under its name with its kind and type, before it has a reference")
  func draftFile() {
    let image = DraftAttachment(
      id: 7, filename: "a.png", mediaType: "image/png", byteCount: 3, isImage: true,
      status: .staged)
    let shown = PendingMessages.attachment(image)
    #expect(shown.id == "7")
    #expect(shown.title == "a.png")
    #expect(shown.kind == .image)
    #expect(shown.mimeType == "image/png")
    #expect(shown.reference == nil)
    #expect(!shown.isEmbedded)
  }

  @Test("a queued file is known by name, and an image stays an image")
  func queuedFile() {
    let file = PendingMessages.attachment(MessageQueue.File(name: "a.txt", isImage: false))
    #expect(file.id == "a.txt")
    #expect(file.title == "a.txt")
    #expect(file.kind == .file)
    #expect(file.mimeType == nil)
    #expect(PendingMessages.attachment(MessageQueue.File(name: "b", isImage: true)).kind == .image)
  }

  @Test(
    "a new session's file is an image only when its type says so",
    arguments: [
      ("image/jpeg", AttachmentKind.image), ("text/plain", .file), (nil, .file),
    ] as [(String?, AttachmentKind)])
  func stagedFile(mediaType: String?, kind: AttachmentKind) {
    let staged = PendingAttachment(filename: "f", mediaType: mediaType, data: Data())
    let shown = PendingMessages.attachment(staged)
    #expect(shown.id == staged.id.uuidString)
    #expect(shown.title == "f")
    #expect(shown.kind == kind)
    #expect(shown.mimeType == mediaType)
  }

  @Test("an echo matches by item id even when the server reworded the text")
  func matchesByItemID() throws {
    var pending = PendingMessages()
    let added = pending.add(text: "hello", attachments: [], transcript: [])
    let rowID = try #require(added)
    pending.acknowledge(rowID, itemID: "item_1")
    let other = userRow("item_2", "hello")
    pending.retireEchoes(in: [other])
    #expect(pending.rows.map(\.id) == [rowID])
    pending.retireEchoes(in: [other, userRow("item_1", "reworded")])
    #expect(pending.rows.isEmpty)
  }

  @Test("a message that reads as a runtime notice is echoed as the notice")
  func matchesANotice() throws {
    var pending = PendingMessages()
    let added = pending.add(text: "[System: timer t1 fired]", attachments: [], transcript: [])
    let rowID = try #require(added)
    pending.acknowledge(rowID, itemID: "item_1")
    let notice = Row(
      id: "item_1", role: .tool, text: "System: Timer t1 fired", isStreaming: false,
      activity: Activity(
        kind: .systemNotice, title: "Timer t1 fired", summary: "", status: "timer_fired",
        details: [], isFailure: false, recovery: nil),
      attachments: [], callId: nil, responseId: nil, interrupted: false, author: nil,
      agent: nil, createdAt: 1, isEphemeral: false, isActivityOnly: false)
    pending.retireEchoes(in: [notice])
    #expect(pending.rows.isEmpty)
  }

  @Test("a stream echo beating the acknowledgement matches by text, past any preamble")
  func matchesByText() {
    for (sent, echoed) in [
      ("hello", "hello"), ("hello\n", "  hello "), ("look", "@src/a.swift\n\nlook"),
      ("日本語 🎉", "日本語 🎉"),
    ] {
      var pending = PendingMessages()
      _ = pending.add(text: sent, attachments: [], transcript: [])
      pending.retireEchoes(in: [userRow("item", echoed)])
      #expect(pending.rows.isEmpty, "\(sent) against \(echoed)")
    }
  }

  @Test("an older row with the same text is no echo, wherever it shows up")
  func olderRowsAreNotEchoes() {
    var pending = PendingMessages()
    let shown = [userRow("old", "yes")]
    _ = pending.add(text: "yes", attachments: [], transcript: shown)
    pending.retireEchoes(in: shown)
    #expect(pending.rows.count == 1)
    // A page of older history arrives above what was shown.
    pending.retireEchoes(in: [userRow("older", "yes")] + shown)
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: [userRow("older", "yes")] + shown + [userRow("new", "yes")])
    #expect(pending.rows.isEmpty)
  }

  @Test("each echo retires one message, so the same text sent twice shows twice")
  func oneEchoPerMessage() {
    var pending = PendingMessages()
    _ = pending.add(text: "again", attachments: [], transcript: [])
    _ = pending.add(text: "again", attachments: [], transcript: [])
    let first = userRow("item_1", "again")
    pending.retireEchoes(in: [first])
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: [first])
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: [first, userRow("item_2", "again")])
    #expect(pending.rows.isEmpty)
  }

  @Test("an assistant row or a preview is never an echo")
  func onlyPersistedUserRowsEcho() {
    var pending = PendingMessages()
    _ = pending.add(text: "hello", attachments: [], transcript: [])
    var assistant = userRow("reply", "hello")
    assistant.role = .assistant
    var preview = userRow("live:other", "hello")
    preview.isEphemeral = true
    pending.retireEchoes(in: [assistant, preview])
    #expect(pending.rows.count == 1)
  }

  @Test("An exact pending receipt wins and duplicate native journal text stays ambiguous")
  func awaitingReceipt() throws {
    var pending = PendingMessages()
    let first = pending.add(
      text: "follow up", attachments: [], transcript: [], awaitingAgentSince: Date())
    let row = try #require(first)
    let input = HarnessQueueItem(id: "first", text: "follow up", action: nil)
    let other = HarnessQueueItem(id: "second", text: "follow up", action: nil)
    let queue = HarnessQueue(scope: "pending", items: [other, input])
    pending.acknowledge(row, itemID: nil, pendingID: "first")
    #expect(pending.input(for: row, in: queue) == input)
    #expect(pending.input(for: row, in: HarnessQueue(scope: "pending", items: [other])) == nil)

    let journal = HarnessQueue(scope: "one", items: [other])
    #expect(pending.input(for: row, in: journal) == other)
    let duplicate = pending.add(
      text: "follow up", attachments: [], transcript: [], awaitingAgentSince: Date())
    let same = try #require(duplicate)
    pending.acknowledge(same, itemID: nil, pendingID: "third")
    #expect(pending.input(for: row, in: journal) == nil)
    #expect(pending.input(for: same, in: queue) == nil)
    #expect(pending.input(for: row, in: queue) == input)
    pending.withdraw(row)
    #expect(pending.input(for: row, in: journal) == nil)
  }

  @Test("a failed startup copy only retires its matching queued input")
  func failedStartupCopy() throws {
    var pending = PendingMessages()
    let first = pending.add(text: "same text", attachments: [], transcript: [])
    let matching = try #require(first)
    _ = pending.add(text: "same text", attachments: [], transcript: [])
    var failed = userRow("pending_1", "same text")
    failed.startupDelivery = .unconfirmed
    pending.retireEchoes(in: [failed])
    #expect(pending.rows.count == 2)
    pending.acknowledge(matching, itemID: nil, pendingID: "pending_1")
    pending.retireEchoes(in: [failed])
    #expect(pending.rows.count == 1)
    pending.retireEchoes(in: [failed, userRow("echo", "same text")])
    #expect(pending.rows.isEmpty)
  }

  @Test(
    "file-only sends survive unrelated user rows and match legacy or named echoes",
    arguments: [false, true])
  func blankAndFileOnlyMessages(legacy: Bool) throws {
    var pending = PendingMessages()
    #expect(pending.add(text: " \n", attachments: [], transcript: []) == nil)
    #expect(pending.generation == 0)
    let file = PendingMessages.attachment(id: "1", name: "a.png", mediaType: nil, isImage: true)
    let added = pending.add(text: "", attachments: [file], transcript: [])
    let rowID = try #require(added)
    #expect(pending.rows.first?.attachments == [file])
    #expect(pending.rows.first?.id == rowID)
    var different = userRow("different", "")
    different.attachments = [
      PendingMessages.attachment(id: "2", name: "b.png", mediaType: nil, isImage: true)
    ]
    let earlier = [userRow("other", "new text"), different]
    pending.retireEchoes(in: earlier)
    #expect(pending.rows.map(\.id) == [rowID])
    var echo = userRow("item", "")
    if !legacy { echo.attachments = [file] }
    pending.retireEchoes(in: earlier + [echo])
    #expect(pending.rows.isEmpty)
  }

  @Test("the rows read as a user's previews, and every change moves the generation")
  func rowShapeAndGeneration() throws {
    var pending = PendingMessages()
    let added = pending.add(text: " hi ", attachments: [], transcript: [])
    let rowID = try #require(added)
    let row = try #require(pending.rows.first)
    #expect(row.role == .user)
    #expect(row.text == "hi")
    #expect(row.isEphemeral)
    #expect(pending.generation == 1)
    pending.withdraw("unknown")
    #expect(pending.generation == 1)
    pending.withdraw(rowID)
    #expect(pending.generation == 2)
    #expect(pending.rows.isEmpty)
  }
}

@MainActor
@Suite("Sending shows the message at once", .serialized)
struct OptimisticSendTests {
  private static let echo = """
    {"object":"list","data":[{"id":"item_1","type":"message","role":"user","status":"completed",\
    "content":[{"type":"input_text","text":"Ship it"}],"created_at":1}],"has_more":false}
    """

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
    #expect(conversation.rows.isEmpty)
    #expect(conversation.sendCount == 1)
    #expect(!conversation.transcriptDigest.isEmpty)
    #expect(conversation.displayRevision != revision)
    // Working shows before the server answers, in the transcript and in the list.
    try await LiveConversationFixture.waitUntil("working") { conversation.isRunning }
    #expect(connection.sessionList.session(liveSessionID)?.status == .running)
    #expect(conversation.turnTimer.startedAt != nil)

    gate.setItems(Self.echo)
    gate.release(.json(#"{"queued":true,"item_id":"item_1"}"#))
    _ = await sending.value
    try await LiveConversationFixture.waitUntil("the echo") { conversation.rows.count == 1 }
    #expect(conversation.displayRows.map(\.id) == ["item_1"])
    // The echo taking the sent row's place is not another send.
    #expect(conversation.sendCount == 1)
    #expect(conversation.composer.lastError == nil)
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
    try await LiveConversationFixture.waitUntil("working") { conversation.isRunning }
    gate.release(.json(#"{"detail":"no"}"#, status: 400))
    _ = await sending.value
    #expect(conversation.displayRows.isEmpty)
    #expect(conversation.sendCount == 1)
    #expect(conversation.composer.lastError != nil)
    #expect(conversation.composer.text == "Ship it")
    // The refusal takes the working state back, in the transcript and in the list.
    try await LiveConversationFixture.waitUntil("idle again") { !conversation.isRunning }
    #expect(connection.sessionList.session(liveSessionID)?.status == .idle)
  }

  @Test("a queued message shows when it goes out, not while it waits")
  func queuedMessageShowsWhenSent() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }

    conversation.composer.text = "Ship it"
    conversation.composer.queueDraft()
    #expect(conversation.displayRows.isEmpty)
    #expect(conversation.sendCount == 0)
    let id = try #require(conversation.composer.queue.items.first?.id)
    let sending = Task { await conversation.composer.sendQueuedNow(id) }
    try await LiveConversationFixture.waitUntil("the POST") { gate.isWaiting }
    #expect(conversation.displayRows.map(\.text) == ["Ship it"])
    #expect(conversation.sendCount == 1)
    gate.release(.json(#"{"detail":"no"}"#, status: 400))
    await sending.value
    #expect(conversation.displayRows.isEmpty)
  }

  @Test("a new session opens with its first message showing, sent or being sent")
  func firstMessageShowsInTheNewSession() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let creation = try #require(connection.creation())

    let creating = Task {
      await creation.createThenSend(firstMessage: "Ship it") { _ in (liveSessionID, nil) }
    }
    try await LiveConversationFixture.waitUntil("the POST") { gate.isWaiting }
    #expect(creation.phase == .created(sessionID: liveSessionID, firstMessageError: nil))
    #expect(conversation.displayRows.map(\.text) == ["Ship it"])
    #expect(conversation.sendCount == 1)

    gate.setItems(Self.echo)
    gate.release(.json(#"{"queued":true,"item_id":"item_1"}"#))
    await creating.value
    try await LiveConversationFixture.waitUntil("the echo") { conversation.rows.count == 1 }
    #expect(conversation.displayRows.map(\.id) == ["item_1"])
  }

  @Test("a first message that failed leaves no row behind")
  func failedFirstMessageLeavesNoRow() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let creation = try #require(connection.creation())

    let creating = Task {
      await creation.createThenSend(firstMessage: "Ship it") { _ in (liveSessionID, nil) }
    }
    try await LiveConversationFixture.waitUntil("the POST") { gate.isWaiting }
    gate.release(.json(#"{"detail":"no"}"#, status: 400))
    await creating.value
    #expect(conversation.displayRows.isEmpty)
    guard case .created(_, .some) = creation.phase else {
      Issue.record("expected a first-message failure, got \(creation.phase)")
      return
    }
  }
}
