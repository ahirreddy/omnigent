import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// Messages held for the end of the running turn: their order, edits and failures.
@MainActor
@Suite("The composer's queue", .timeLimit(.minutes(1)))
struct ComposerQueueTests {
  private func queued(_ texts: String...) async throws -> LiveComposer {
    let live = try await LiveComposer()
    for text in texts {
      live.composer.text = text
      live.composer.queueDraft()
    }
    return live
  }

  private func texts(_ composer: ComposerStore) -> [String] { composer.queue.items.map(\.text) }

  @Test("Queuing clears the draft; an empty draft is refused")
  func queues() async throws {
    let live = try await queued("one")
    let composer = live.composer
    #expect(composer.text.isEmpty)
    #expect(texts(composer) == ["one"])
    composer.queueDraft()
    #expect(composer.lastError?.message == "Type a message to queue.")
    #expect(texts(composer) == ["one"])
  }

  @Test(
    "The live harness owns queued messages and receives each chosen timing once",
    arguments: ["codex", "claude"])
  func nativeTiming(harness: String) async throws {
    let live = try await LiveComposer(
      fields: harness == "codex" ? codexFields : claudeFields("default"))
    let path = "/v1/sessions/conv_a/native_submission_modes"
    live.server.route(path, .json(#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#))
    live.server.route(
      "/v1/sessions/conv_a/events", method: "POST",
      .json(#"{"queued":true,"acknowledged_by":"harness"}"#))
    let composer = live.composer
    await composer.loadConfiguration()
    let modeRead = live.server.hold(path, method: "GET")
    composer.nativeSubmissionModes = nil
    let refresh = Task { try await composer.loadNativeSubmissionModes() }
    try await eventually("the live submission mode read") { modeRead.arrivals == 1 }
    composer.configuration?.effort = "medium"
    modeRead.release()
    try await refresh.value
    #expect(composer.supportsBusyQueue && composer.supportsSteering)
    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    composer.text = "wait"
    #expect(composer.submitDraftToHarness(queueAfterTurn: true))
    #expect(composer.text.isEmpty)
    try await eventually("the harness request") { gate.arrivals == 1 }
    composer.text = "now"
    #expect(composer.submitDraftToHarness(queueAfterTurn: false))
    #expect(composer.text == "now")
    #expect(composer.queue.items.isEmpty)
    gate.release()
    try await eventually("the first acknowledgement") { !composer.isSending }
    #expect(composer.text == "now")
    #expect(composer.submitDraftToHarness(queueAfterTurn: false))
    try await eventually("both native submissions") { !composer.isSending }
    let posts = live.server.requests(to: "/v1/sessions/conv_a/events", method: "POST")
    let kinds = try posts.map { try live.server.body(of: $0)["type"] as? String }
    #expect(kinds == ["queue_message", "steer_message"])
    await composer.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["wait", "now"])
    composer.text = "/help"
    #expect(!composer.submitDraftToHarness(queueAfterTurn: false))
    #expect(composer.text == "/help")
    composer.nativeSubmissionModes = nil
    composer.text = "local"
    #expect(composer.submitDraftToHarness(queueAfterTurn: true))
    #expect(composer.queue.items.isEmpty)
    #expect(composer.text == "local")
  }

  @Test("An unacknowledged Submit now shows a retry only when the harness still offers it")
  func unconfirmedQueueStart() async throws {
    let live = try await LiveComposer(fields: claudeFields("default"))
    let composer = live.composer
    let queue = "/v1/sessions/conv_a/native_queue"
    let action = String(repeating: "a", count: 64)
    let startPath = "\(queue)/\(action)"
    let waiting =
      #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"one","text":"follow up","action":"\#(action)"}]}"#
    let empty = #"{"acknowledged_by":"harness","scope":"all","items":[]}"#
    live.server.route(queue, method: "GET", .json(waiting))
    live.server.fail(startPath, method: "POST", status: 409)
    await composer.loadConfiguration()
    await composer.refreshNativeQueue()

    let read = live.server.hold(queue, method: "GET")
    let start = Task { await composer.startNativeQueue(action) }
    try await eventually("the queue read after the missing acknowledgement") { read.arrivals == 1 }
    #expect(composer.commandNotice == nil && composer.queueStartNotice == nil)
    live.server.fail(queue, method: "GET", status: 409)
    read.release()
    await start.value
    #expect(composer.nativeQueueIsStale && composer.queueStartNotice == nil)
    #expect(composer.nativeQueue?.items.first?.text == "follow up")

    live.server.route(queue, method: "GET", .json(waiting))
    await composer.refreshNativeQueue()
    #expect(composer.queueStartNotice != nil)
    #expect(live.server.requests(to: startPath, method: "POST").count == 1)
    composer.dismissCommandNotice()
    await composer.refreshNativeQueue()
    #expect(composer.queueStartNotice == nil)
    await composer.startNativeQueue(action)
    #expect(composer.queueStartNotice != nil)
    composer.commandNotice = "Other command output"
    live.server.route(queue, method: "GET", .json(empty))
    await composer.refreshNativeQueue()
    #expect(composer.queueStartNotice == nil && composer.commandNotice == "Other command output")
    #expect(live.server.requests(to: startPath, method: "POST").count == 2)
    #expect(live.postedTexts.isEmpty)
  }
}

extension ComposerQueueTests {
  @Test("A queued message can be edited, moved and removed; stale ids say so")
  func edits() async throws {
    let live = try await queued("one", "two")
    let composer = live.composer
    let first = try #require(composer.queue.items.first?.id)
    composer.editQueued(first, text: "uno")
    #expect(texts(composer) == ["uno", "two"])
    composer.moveQueued(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    #expect(texts(composer) == ["two", "uno"])
    composer.removeQueued(first)
    #expect(texts(composer) == ["two"])
    composer.removeQueued(first)
    #expect(composer.lastError?.message == "That message is no longer queued.")
    composer.editQueued(first, text: "gone")
    #expect(composer.lastError?.message == "That message is no longer queued.")
    await composer.sendQueuedNow(first)
    #expect(composer.lastError?.message == "That message is no longer queued.")
  }

  @Test("Up in an empty composer takes the newest message back, with its paths")
  func takesLast() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    #expect(composer.takeLastQueued() == nil)
    composer.addMention("src/a.swift")
    composer.text = "one"
    composer.queueDraft()
    #expect(composer.mentions.isEmpty)
    #expect(composer.takeLastQueued() == "one")
    #expect(composer.mentions == ["src/a.swift"])
    #expect(composer.queue.items.isEmpty)
  }

  @Test("The message being sent can't be taken back or sent twice")
  func sendingStays() async throws {
    let live = try await queued("one")
    live.acceptMessages()
    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    let composer = live.composer
    let id = try #require(composer.queue.items.first?.id)
    let sending = Task { await composer.sendQueuedNow(id) }
    try await eventually("the post") { gate.arrivals == 1 }
    #expect(composer.takeLastQueued() == nil)
    await composer.sendQueuedNow(id)
    #expect(composer.lastError?.message == "Wait for the current send to finish.")
    gate.release()
    await sending.value
    #expect(composer.queue.items.isEmpty)
    #expect(live.postedTexts == ["one"])
  }

  @Test("The turn ending sends only the oldest message")
  func drains() async throws {
    let live = try await queued("one", "two")
    live.acceptMessages()
    let composer = live.composer
    await composer.drainQueue(isRunning: true)
    #expect(live.postedTexts.isEmpty, "a turn is still running")
    await composer.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["one"])
    #expect(texts(composer) == ["two"])
  }

  @Test("Send all keeps order and stops at the first that doesn't go out")
  func sendsAll() async throws {
    let live = try await queued("one", "two")
    live.server.fail("/v1/sessions/conv_a/events", method: "POST", status: 400, detail: "no")
    let composer = live.composer
    await composer.sendAllQueuedNow()
    #expect(live.postedTexts == ["one"])
    #expect(texts(composer) == ["one", "two"])
    guard case .failed = composer.queue.items.first?.state else {
      Issue.record("state: \(String(describing: composer.queue.items.first?.state))")
      return
    }
    #expect(composer.lastError != nil)

    live.acceptMessages()
    await composer.sendAllQueuedNow()
    #expect(texts(composer) == ["one"], "the failed one waits for the user; the rest go")
    #expect(live.postedTexts.last == "two")
  }

  @Test("A queued send that may have arrived warns before a retry and blocks the next")
  func uncertainQueuedSend() async throws {
    let live = try await queued("one")
    live.server.dropConnection("/v1/sessions/conv_a/events", method: "POST")
    let composer = live.composer
    let id = try #require(composer.queue.items.first?.id)
    await composer.sendQueuedNow(id)
    #expect(
      composer.queue.items.first?.state
        == .failed("It may have been sent. Check the conversation before retrying."))
    #expect(composer.isBlocked)
    await composer.drainQueue(isRunning: false)
    #expect(live.postedTexts.count == 1)
  }

  @Test("A queued message keeps its uploaded files and returns them when taken back")
  func queuedFiles() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    composer.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    let item = try #require(composer.attachments.items.first)
    live.server.route(
      "/v1/sessions/conv_a/resources/files", method: "POST",
      .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    await composer.upload(item.id)
    try #require(composer.lastError == nil, "\(String(describing: composer.lastError))")

    composer.text = "one"
    composer.queueDraft()
    #expect(composer.attachments.items.isEmpty)
    #expect(composer.queue.items.first?.extras.files.map(\.name) == ["a.txt"])

    #expect(composer.takeLastQueued() == "one")
    #expect(composer.attachments.items.count == 1)

    composer.text = "two"
    composer.queueDraft()
    let id = try #require(composer.queue.items.first?.id)
    composer.removeQueued(id)
    #expect(composer.attachments.items.isEmpty, "removing the message forgets its files")
    #expect(composer.lastError == nil)
  }
}

// MARK: - ComposerUnsentTests

/// What happens to a message between Send and the server's answer, and after a refusal.
@MainActor
@Suite("Messages that left the composer and were not accepted", .timeLimit(.minutes(1)))
struct ComposerUnsentTests {
  private let eventsPath = "/v1/sessions/conv_a/events"

  /// Sends `text`, types `newer` while the server's answer is held, then lets the answer through.
  private func send(_ text: String, thenType newer: String, in live: LiveComposer) async throws {
    let gate = live.server.hold(eventsPath, method: "POST")
    let composer = live.composer
    composer.text = text
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    composer.text = newer
    gate.release()
    await sending.value
  }

  private func refuseMessages(_ live: LiveComposer) {
    live.server.fail(eventsPath, method: "POST", status: 400, detail: "no")
  }

  @Test("A refused draft returns whole to the empty field: text, quotes and paths")
  func refusalRestoresTheDraft() async throws {
    let live = try await LiveComposer()
    refuseMessages(live)
    let composer = live.composer
    composer.text = "Look:"
    composer.quote("a line")
    composer.text = "reply"
    composer.addMention("src/")

    await composer.send()

    #expect(composer.text == "reply")
    #expect(composer.quotes == [ReplyQuote(before: "Look:", text: "a line")])
    #expect(composer.mentions == ["src/"])
    #expect(composer.unsentOffers.isEmpty)
    #expect(composer.lastError != nil)
    #expect(live.conversation.rows.isEmpty, "the row shown at the send is withdrawn")
  }

  @Test("A refusal never overwrites newer text: the message is offered, and Restore appends it")
  func refusalOffersTheMessage() async throws {
    let live = try await LiveComposer()
    refuseMessages(live)
    let composer = live.composer

    try await send("hello", thenType: "newer", in: live)

    #expect(composer.text == "newer")
    let failure = try #require(composer.lastError)
    #expect(composer.unsentOffers.map(\.draft) == [SavedDraft(text: "hello")])
    #expect(composer.unsentOffers.first?.failure == failure.message)

    composer.restoreUnsent()
    #expect(composer.text == "newer\n\nhello")
    #expect(composer.unsentOffers.isEmpty)
    #expect(composer.lastError == failure, "the failure stays until it is dismissed")
    #expect(live.postedTexts == ["hello"], "never sent again on its own")
  }

  @Test("A second send while the first is out queues, and leaves once the first is accepted")
  func secondSendFollows() async throws {
    let live = try await LiveComposer()
    live.acceptMessages()
    let gate = live.server.hold(eventsPath, method: "POST")
    let composer = live.composer
    composer.text = "first"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }

    composer.text = "second"
    await composer.send()
    #expect(composer.text.isEmpty)
    #expect(composer.queue.items.map(\.text) == ["second"])
    #expect(live.postedTexts == ["first"], "one send in flight per session")
    await composer.send()
    #expect(composer.lastError != nil, "an empty field has nothing to queue")

    gate.release()
    await sending.value
    #expect(live.postedTexts == ["first", "second"])
    #expect(composer.queue.items.isEmpty)
    #expect(composer.followUps.isEmpty)
  }

  @Test("When the first is refused the second stays queued, and goes after the next accepted send")
  func secondSendWaitsOutARefusal() async throws {
    let live = try await LiveComposer()
    refuseMessages(live)
    let gate = live.server.hold(eventsPath, method: "POST")
    let composer = live.composer
    composer.text = "first"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    composer.text = "second"
    await composer.send()
    gate.release()
    await sending.value

    #expect(composer.text == "first", "the field was empty, so the refused text is back")
    #expect(composer.queue.items.map(\.state) == [.queued])
    #expect(live.postedTexts == ["first"], "the second was not sent on its own")

    live.acceptMessages()
    await composer.send()
    #expect(live.postedTexts == ["first", "first", "second"])
    #expect(composer.queue.items.isEmpty)
  }

  @Test("A message that may have arrived is offered after newer text, and the review still blocks")
  func uncertainWithNewerText() async throws {
    let live = try await LiveComposer()
    live.server.dropConnection(eventsPath, method: "POST")
    let composer = live.composer

    try await send("hello", thenType: "newer", in: live)

    #expect(composer.lastError?.isDeliveryUncertain == true)
    #expect(composer.isBlocked)
    #expect(composer.text == "newer")
    #expect(
      composer.unsentOffers.first?.failure
        == "It may have been sent. Check the conversation before retrying.")
    composer.acknowledgeUncertainSend()
    #expect(!composer.isBlocked)
    #expect(composer.unsentOffers.count == 1, "the review does not drop the text")
    #expect(live.postedTexts.count == 1)
  }

  @Test("Uploaded files leave with the send and come back with a refused one")
  func filesLeaveAndReturn() async throws {
    let live = try await LiveComposer()
    refuseMessages(live)
    let composer = live.composer
    try await live.attachUploadedFile()
    let gate = live.server.hold(eventsPath, method: "POST")
    composer.text = "with a file"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    #expect(composer.attachments.items.isEmpty)
    #expect(composer.text.isEmpty)
    gate.release()
    await sending.value

    #expect(composer.text == "with a file")
    #expect(composer.attachments.items.map(\.filename) == ["a.txt"])
    #expect(composer.unsentOffers.isEmpty)
  }

  @Test("The text is in the saved drafts while it is out, so a relaunch gets it back as the draft")
  func survivesAQuit() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "drafts.json")
    let live = try await LiveComposer()
    live.acceptMessages()
    let archive = ComposerDraftArchive(fileURL: file)
    live.store.draftArchive = archive
    let account = try #require(live.store.connectedServer?.accountId)
    let gate = live.server.hold(eventsPath, method: "POST")
    let composer = live.composer
    composer.text = "hello"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    #expect(composer.text.isEmpty)
    #expect(archive.draft(account: account, session: "conv_a") == SavedDraft(text: "hello"))
    composer.text = "newer"
    #expect(
      archive.draft(account: account, session: "conv_a") == SavedDraft(text: "newer\n\nhello"))
    composer.text = ""
    archive.flush()

    // A new core and archive read the same file, as after quitting while the send was out.
    let relaunched = try await connectedStore(RouteServer())
    relaunched.draftArchive = ComposerDraftArchive(fileURL: file)
    let restored = try #require(relaunched.conversation("conv_a"))
    #expect(restored.composer.text == "hello")
    #expect(restored.composer.queue.isEmpty, "it is a draft, not a send")
    relaunched.closeConversation("conv_a")

    gate.release()
    await sending.value
    #expect(archive.draft(account: account, session: "conv_a") == nil, "accepted: forgotten")
  }
}

// MARK: - MessageQueueTests

@Suite("Composer queue state machine")
struct MessageQueueTests {
  @Test("Messages drain oldest first, one at a time, only while nothing runs")
  func drainOrder() throws {
    var queue = MessageQueue()
    let first = try queue.enqueue("  first  ")
    let second = try queue.enqueue("second")
    #expect(first.text == "first")
    #expect(queue.next(isRunning: true, isBlocked: false) == nil)
    #expect(queue.next(isRunning: false, isBlocked: true) == nil)
    #expect(queue.next(isRunning: false, isBlocked: false)?.id == first.id)
    #expect(try queue.begin(first.id).text == "first")
    #expect(queue.isSending)
    #expect(queue.next(isRunning: false, isBlocked: false) == nil, "one send at a time")
    queue.finish(first.id, failure: nil)
    #expect(queue.items.map(\.id) == [second.id])
    #expect(queue.next(isRunning: false, isBlocked: false)?.id == second.id)
  }

  @Test("A failed message keeps its place and holds the queue until retried or removed")
  func failureHoldsOrder() throws {
    var queue = MessageQueue()
    let first = try queue.enqueue("first")
    try queue.enqueue("second")
    _ = try queue.begin(first.id)
    queue.finish(first.id, failure: "The host is offline.")
    #expect(queue.items.first?.state == .failed("The host is offline."))
    #expect(queue.next(isRunning: false, isBlocked: false) == nil)
    #expect(try queue.begin(first.id).text == "first", "Retry is the user's")
    queue.finish(first.id, failure: nil)
    #expect(queue.items.map(\.text) == ["second"])
  }

  @Test("Edit and remove refuse a message in flight; edit requeues a failure")
  func editAndRemove() throws {
    var queue = MessageQueue()
    let item = try queue.enqueue("draft")
    try queue.edit(item.id, text: "edited")
    #expect(queue.items.first?.text == "edited")
    #expect(throws: MessageQueue.Refusal.empty) { try queue.edit(item.id, text: "  ") }
    _ = try queue.begin(item.id)
    #expect(throws: MessageQueue.Refusal.sending) { try queue.edit(item.id, text: "x") }
    #expect(throws: MessageQueue.Refusal.sending) { try queue.remove(item.id) }
    #expect(throws: MessageQueue.Refusal.sending) { try queue.begin(item.id) }
    queue.finish(item.id, failure: "Refused")
    try queue.edit(item.id, text: "fixed")
    #expect(queue.items.first?.state == .queued)
    try queue.remove(item.id)
    #expect(queue.isEmpty)
    #expect(throws: MessageQueue.Refusal.missing) { try queue.remove(item.id) }
    #expect(throws: MessageQueue.Refusal.empty) { try queue.enqueue("\n") }
  }

  @Test("Messages held for an offline host go first and block the queue until released")
  func hostHold() throws {
    var queue = MessageQueue()
    let queued = try queue.enqueue("queued")
    queue.hold("held first")
    queue.hold(" held second ")
    #expect(queue.items.map(\.text) == ["held first", "held second", "queued"])
    #expect(queue.isHoldingForHost)
    #expect(queue.next(isRunning: false, isBlocked: false) == nil)
    let held = try #require(queue.items.first)
    try queue.edit(held.id, text: "edited")
    #expect(queue.items.first?.state == .waitingForHost, "editing keeps it waiting")
    queue.releaseHeld()
    #expect(!queue.isHoldingForHost)
    #expect(queue.next(isRunning: false, isBlocked: false)?.text == "edited")
    _ = try queue.begin(queued.id)
    queue.waitForHost(queued.id)
    #expect(queue.items.last?.state == .waitingForHost)
  }
}
