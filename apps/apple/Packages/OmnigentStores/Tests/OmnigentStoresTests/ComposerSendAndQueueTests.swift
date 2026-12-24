import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
@Suite("Composer sending, commands, and queue", .timeLimit(.minutes(1)))
struct ComposerSendAndQueueTests {
  private let uncertainMsg = "It may have been sent. Check the conversation before retrying."
  private func texts(_ comp: ComposerStore) -> [String] { comp.queue.items.map(\.text) }
  private func enqueue(_ comp: ComposerStore, _ values: String...) {
    for value in values {
      comp.text = value
      comp.queueDraft()
    }
  }
  private func firstStableID(in live: LiveComposer) throws -> String {
    let body = try #require(try live.postBodies().first?["data"] as? [String: Any])
    return try #require(body["stable_id"] as? String)
  }

  @Test func sendTypingUncertainAndAttachments() async throws {
    let live = try await LiveComposer()
    live.acceptMessages()
    let comp = live.composer
    #expect(!comp.canSend)
    comp.text = "hello"
    #expect(comp.canSend)
    let firstOutcome = await comp.send()
    #expect(firstOutcome == .handled)
    #expect(comp.text.isEmpty && comp.lastError == nil && !comp.isSending && !comp.isBlocked)
    #expect(live.postedTexts == ["hello"])
    try await live.whileSending("first") {
      #expect(comp.isSending && comp.text.isEmpty && !comp.canSend)
      comp.text = "typed meanwhile"
    }
    #expect(comp.text == "typed meanwhile" && !comp.isSending && comp.lastError == nil)
    live.dropPost()
    comp.text = "maybe"
    await comp.send()
    #expect(comp.lastError?.isDeliveryUncertain == true && comp.isBlocked && !comp.canSend)
    #expect(comp.text == "maybe" && comp.unsentOffers.isEmpty)
    let postsBeforeAck = live.postedTexts.count
    comp.acknowledgeUncertainSend()
    #expect(!comp.isBlocked && comp.lastError == nil && live.postedTexts.count == postsBeforeAck)

    comp.text = ""
    comp.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    let firstID = try #require(comp.attachments.items.first?.id)
    #expect(comp.lastError == nil && comp.canSend)
    await comp.upload(firstID)
    #expect(comp.lastError != nil && comp.attachments.items.count == 1)
    comp.removeAttachment(firstID)
    #expect(comp.attachments.items.isEmpty)
    comp.removeAttachment(firstID)
    #expect(comp.lastError != nil)
    await comp.upload(firstID)
    #expect(comp.lastError != nil)
    let filesPath = "\(sessionPath)/resources/files"
    live.server.route(
      filesPath, method: "POST", .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    let gate = live.server.hold(filesPath, method: "POST")
    defer { gate.release() }
    let srv = live.server
    comp.uploadHTTP = FakeHttpTransport { req throws(TransportError) in
      do {
        return try await withTaskCancellationHandler {
          try await srv.answer(req)
        } onCancel: {
          gate.release()
        }
      } catch { throw error as? TransportError ?? .Other(message: String(describing: error)) }
    }
    comp.addAttachment(filename: "b.txt", mediaType: nil, data: Data("hello".utf8))
    let secondID = try #require(comp.attachments.items.first?.id)
    let uploading = Task { await comp.upload(secondID) }
    try await eventually("upload") {
      guard case .uploading = comp.attachments.items.first?.status else { return false }
      return gate.arrivals == 1
    }
    comp.removeAttachment(secondID)
    try await eventually("cancelled") { comp.attachments.items.isEmpty }
    await uploading.value
    #expect(comp.attachments.items.isEmpty && comp.lastError == nil)
    #expect(srv.requests(to: filesPath, method: "POST").count == 1)
  }

  @Test(arguments: [false, true])
  func lateReceipt(edited: Bool) async throws {
    let live = try await LiveComposer()
    live.dropPost()
    let comp = live.composer
    comp.text = "hello"
    await comp.send()
    try #require(comp.isBlocked)
    if edited { comp.text = "new draft" }
    let sid = try firstStableID(in: live)
    let event =
      #"{"type":"session.input.consumed","data":{"type":"message","item_id":"\#(sid)","data":{"role":"user","content":"hello"}}}"#
    live.stream.chunk(bytes: sseEvent("session.input.consumed", event))
    try await eventually("receipt") { !comp.isBlocked }
    #expect(
      comp.lastError == nil && comp.text == (edited ? "new draft" : "")
        && live.postedTexts == ["hello"])
  }

  @Test func reopenOfflineHostAndSlashCommands() async throws {
    let streams = FakeEventStreamTransport()
    let reopenLive = try await LiveComposer(streams: streams)
    reopenLive.dropPost()
    try await reopenLive.whileSending("first") { reopenLive.store.closeConversation("conv_a") }
    try #require(reopenLive.composer.isBlocked)
    let sid = try firstStableID(in: reopenLive)
    let item = #"{"id":"\#(sid)","type":"message","data":{"role":"user","content":"first"}}"#
    reopenLive.server.route("\(sessionPath)/items", .json(#"{"data":[\#(item)],"has_more":false}"#))
    let reopened = try #require(reopenLive.store.conversation("conv_a"))
    reopened.composer.text = "next thought"
    hydrate((await streams.waitForOpenedStream()).sink)
    try await eventually("receipt") { reopened.isHydrated && !reopened.composer.isBlocked }
    #expect(reopened.composer.lastError == nil && reopened.composer.text == "next thought")
    #expect(reopenLive.postedTexts == ["first"])

    let claudeSrv = RouteServer()
    claudeSrv.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
    )
    let claude = try await LiveComposer(server: claudeSrv, fields: claudeFields("default"))
    let comp = claude.composer
    claude.hostIsOffline()
    comp.text = "hello"
    await comp.send()
    #expect(comp.text.isEmpty && comp.lastError == nil && comp.hostRecheck != nil)
    #expect(comp.commandNotice == "The host is offline." && texts(comp) == ["hello"])
    #expect(comp.queue.items.first?.state == .waitingForHost && comp.queue.isHoldingForHost)
    claude.acceptMessages()
    await comp.releaseHeldMessages()
    #expect(comp.hostRecheck == nil)
    await Task.yield()
    #expect(comp.queue.items.isEmpty && claude.postedTexts.count { $0 == "hello" } == 2)
    claude.hostIsOffline()
    comp.text = "again"
    await comp.send()
    claude.acceptMessages()
    comp.hostCameOnline()
    try await eventually("drains") { comp.queue.items.isEmpty }
    #expect(claude.postedTexts.last == "again")
    let posts = claude.postedTexts.count
    comp.hostCameOnline()
    await comp.releaseHeldMessages()
    #expect(claude.postedTexts.count == posts)

    await comp.loadConfiguration()
    await comp.loadSkills()
    #expect(!comp.forksSideChat("/side why?", extras: MessageQueue.Extras()))
    claude.failPost()
    comp.text = "/clear"
    await comp.send()
    #expect(comp.text == "/clear" && comp.lastError != nil)
    claude.acceptMessages()
    let sendsBeforeClear = claude.conversation.sendCount
    await comp.send()
    let claudeBodies = try claude.postBodies()
    #expect(comp.text.isEmpty && claudeBodies.last?["type"] as? String == "clear")
    #expect(claude.conversation.sendCount == sendsBeforeClear)
    claude.failPost()
    comp.addMention("src/a.swift")
    comp.text = "look"
    await comp.send()
    #expect(comp.mentions == ["src/a.swift"] && comp.text == "look")
  }

  @Test func compactSideChatDraftSyncAndEditSent() async throws {
    let live = try await LiveComposer(fields: codexFields)
    let comp = live.composer
    live.failPost()
    await comp.loadConfiguration()
    comp.text = "/compact"
    await comp.send()
    #expect(comp.text == "/compact" && comp.lastError != nil)
    try await live.whileSending {
      #expect(comp.text.isEmpty)
      comp.text = "newer"
    }
    let bodies = try live.postBodies()
    #expect(comp.text == "newer" && comp.unsentOffers.map(\.draft.text) == ["/compact"])
    #expect(bodies.last?["type"] as? String != "message")
    live.acceptMessages()
    let before = try live.postBodies().count
    try await live.whileSending("first") {
      comp.text = "/compact"
      await comp.send()
      #expect(comp.text == "/compact" && comp.queue.isEmpty)
      #expect(comp.lastError?.message == "Wait for the current send to finish.")
      comp.text = ""
    }
    let after = try live.postBodies().count
    #expect(after == before + 1 && live.conversation.sendCount == 1)

    comp.text = "typed"
    comp.quotes = [ReplyQuote(before: "", text: "said")]
    comp.streamReady()
    #expect(comp.lastError == nil && comp.text == "typed" && comp.quotes.count == 1)
    comp.setText(fromCore: "from the core")
    #expect(comp.text == "from the core" && comp.quotes.isEmpty)
    comp.text = ""
    final class Log { var events: [String] = [] }
    let log = Log()
    let baseCount = live.postedTexts.count
    comp.awaitSideChatFork = {
      log.events.append("await after \(live.postedTexts.count - baseCount)")
      return { log.events.append("withdraw") }
    }
    enqueue(comp, "/side why?", "and then")
    #expect(log.events.isEmpty)
    await comp.drainQueue(isRunning: false)
    #expect(live.postedTexts.last == "/side why?" && log.events == ["await after 0"])
    await comp.drainQueue(isRunning: false)
    #expect(
      live.postedTexts.suffix(2) == ["/side why?", "and then"] && log.events == ["await after 0"])
    live.server.route(eventsPath, method: "POST", .json(#"{"queued":false}"#, status: 400))
    comp.text = "/side how?"
    await comp.send()
    #expect(comp.lastError != nil && log.events == ["await after 0", "await after 2", "withdraw"])
    let plain = MessageQueue.Extras()
    for text in ["/side", "/side   ", "/sidebar now", "why /side this"] {
      #expect(!comp.forksSideChat(text, extras: plain), "\(text)")
    }
    #expect(comp.forksSideChat("  /side why?", extras: plain))
    #expect(!comp.forksSideChat("/side why?", extras: .init(mentions: ["notes.md"])))
    comp.text = ""
    comp.editSentMessage("[Attached: src/a.rs]\n\nFix the parser")
    #expect(comp.text == "Fix the parser" && comp.mentions == ["src/a.rs"])
    #expect(comp.editLoads == 1 && comp.pendingEdit == nil)
    comp.text = "my draft"
    comp.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    comp.editSentMessage("Second try")
    #expect(comp.pendingEdit == "Second try" && comp.text == "my draft")
    comp.keepDraftOverEdit()
    #expect(comp.pendingEdit == nil && comp.text == "my draft")
    comp.editSentMessage("Second try")
    comp.replaceDraftWithEdit()
    let coreText = try comp.core.composerText(sessionId: "conv_a")
    #expect(comp.text == "Second try" && comp.mentions.isEmpty && comp.attachments.items.isEmpty)
    #expect(comp.editLoads == 2 && coreText == "Second try")
    comp.editSentMessage("  ")
    #expect(comp.pendingEdit == nil)
  }

  @Test func queueLifecycleEditsFilesDrainAndFailures() async throws {
    let live = try await LiveComposer()
    let comp = live.composer
    #expect(comp.takeLastQueued() == nil)
    comp.queueDraft()
    #expect(comp.lastError?.message == "Type a message to queue." && comp.queue.isEmpty)
    comp.addMention("src/a.swift")
    try await live.attachUploadedFile()
    try #require(comp.lastError == nil)
    enqueue(comp, "one")
    #expect(comp.text.isEmpty && comp.mentions.isEmpty && comp.attachments.items.isEmpty)
    #expect(comp.queue.items.first?.extras.files.map(\.name) == ["a.txt"])
    #expect(comp.takeLastQueued() == "one" && comp.mentions == ["src/a.swift"])
    #expect(comp.attachments.items.count == 1 && comp.queue.isEmpty)
    enqueue(comp, "with-file")
    comp.removeQueued(try #require(comp.queue.items.first?.id))
    #expect(comp.attachments.items.isEmpty && comp.lastError == nil)
    enqueue(comp, "one", "two")
    let firstID = try #require(comp.queue.items.first?.id)
    comp.editQueued(firstID, text: "uno")
    #expect(texts(comp) == ["uno", "two"])
    comp.moveQueued(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    #expect(texts(comp) == ["two", "uno"])
    comp.removeQueued(firstID)
    #expect(texts(comp) == ["two"])
    let staleMsg = "That message is no longer queued."
    let staleOps: [() async -> Void] = [
      { comp.removeQueued(firstID) }, { comp.editQueued(firstID, text: "gone") },
      { await comp.sendQueuedNow(firstID) },
    ]
    for action in staleOps {
      await action()
      #expect(comp.lastError?.message == staleMsg)
    }
    enqueue(comp, "three", "four")
    live.acceptMessages()
    await comp.drainQueue(isRunning: true)
    #expect(live.postedTexts.isEmpty)
    let twoID = try #require(comp.queue.items.first?.id)
    try await whileHeld(live.server, path: eventsPath, method: "POST") {
      await comp.sendQueuedNow(twoID)
    } during: {
      #expect(comp.takeLastQueued() == nil)
      await comp.sendQueuedNow(twoID)
      #expect(comp.lastError?.message == "Wait for the current send to finish.")
    }
    #expect(live.postedTexts == ["two"] && texts(comp) == ["three", "four"])
    await comp.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["two", "three"] && texts(comp) == ["four"])
    enqueue(comp, "five")
    live.failPost()
    await comp.sendAllQueuedNow()
    #expect(live.postedTexts == ["two", "three", "four"] && texts(comp) == ["four", "five"])
    guard case .failed = comp.queue.items.first?.state else {
      Issue.record("state: \(String(describing: comp.queue.items.first?.state))")
      return
    }
    #expect(comp.lastError != nil)
    live.acceptMessages()
    await comp.sendAllQueuedNow()
    #expect(texts(comp) == ["four"] && live.postedTexts.last == "five")
    comp.removeQueued(try #require(comp.queue.items.first?.id))
    enqueue(comp, "six")
    live.dropPost()
    await comp.sendQueuedNow(try #require(comp.queue.items.first?.id))
    #expect(comp.queue.items.first?.state == .failed(uncertainMsg) && comp.isBlocked)
    let countBefore = live.postedTexts.count
    await comp.drainQueue(isRunning: false)
    #expect(live.postedTexts.count == countBefore)
  }

  @Test(arguments: ["codex", "claude"])
  func nativeTiming(harness: String) async throws {
    let fields = harness == "codex" ? codexFields : claudeFields("default")
    let live = try await LiveComposer(fields: fields)
    let modesPath = "\(sessionPath)/native_submission_modes"
    live.server.route(modesPath, .json(#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#))
    live.server.route(
      eventsPath, method: "POST", .json(#"{"queued":true,"acknowledged_by":"harness"}"#))
    let comp = live.composer
    await comp.loadConfiguration()
    let modeRead = live.server.hold(modesPath, method: "GET")
    comp.nativeSubmissionModes = nil
    let refresh = Task { try await comp.loadNativeSubmissionModes() }
    try await eventually("mode read") { modeRead.arrivals == 1 }
    comp.configuration?.effort = "medium"
    modeRead.release()
    try await refresh.value
    #expect(comp.supportsBusyQueue && comp.supportsSteering)
    let gate = live.holdPost()
    comp.text = "wait"
    #expect(comp.submitDraftToHarness(queueAfterTurn: true) == true && comp.text.isEmpty)
    try await eventually("harness post") { gate.arrivals == 1 }
    comp.text = "now"
    #expect(comp.submitDraftToHarness(queueAfterTurn: false) == true && comp.text == "now")
    #expect(comp.queue.items.isEmpty)
    gate.release()
    try await eventually("first ack") { !comp.isSending }
    #expect(comp.text == "now" && comp.submitDraftToHarness(queueAfterTurn: false) == true)
    try await eventually("both acked") { !comp.isSending }
    let kinds = try live.postBodies().map { $0["type"] as? String }
    #expect(kinds == ["queue_message", "steer_message"])
    await comp.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["wait", "now"])
    comp.text = "/help"
    #expect(comp.submitDraftToHarness(queueAfterTurn: false) == false && comp.text == "/help")
    comp.nativeSubmissionModes = nil
    comp.text = "local"
    #expect(comp.submitDraftToHarness(queueAfterTurn: true) == true && comp.queue.items.isEmpty)
    #expect(comp.text == "local")
  }

  @Test func unconfirmedQueueStartAndStateMachine() async throws {
    let live = try await LiveComposer(fields: claudeFields("default"))
    let comp = live.composer
    let srv = live.server
    let queuePath = "\(sessionPath)/native_queue"
    let action = String(repeating: "a", count: 64)
    let startPath = "\(queuePath)/\(action)"
    let item = #"{"id":"one","text":"follow up","action":"\#(action)"}"#
    let waiting = #"{"acknowledged_by":"harness","scope":"all","items":[\#(item)]}"#
    let startCount = { srv.requests(to: startPath, method: "POST").count }
    srv.route(queuePath, method: "GET", .json(waiting))
    srv.fail(startPath, method: "POST", status: 409)
    await comp.loadConfiguration()
    await comp.refreshNativeQueue()
    try await whileHeld(srv, path: queuePath, method: "GET") {
      await comp.startNativeQueue(action)
    } during: {
      #expect(comp.commandNotice == nil && comp.queueStartNotice == nil)
      srv.fail(queuePath, method: "GET", status: 409)
    }
    #expect(comp.nativeQueueIsStale && comp.queueStartNotice == nil)
    #expect(comp.nativeQueue?.items.first?.text == "follow up")
    srv.route(queuePath, method: "GET", .json(waiting))
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice != nil && startCount() == 1)
    comp.dismissCommandNotice()
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice == nil)
    await comp.startNativeQueue(action)
    #expect(comp.queueStartNotice != nil)
    comp.commandNotice = "Other command output"
    srv.route(
      queuePath, method: "GET", .json(#"{"acknowledged_by":"harness","scope":"all","items":[]}"#))
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice == nil && comp.commandNotice == "Other command output")
    #expect(startCount() == 2 && live.postedTexts.isEmpty)

    var queue = MessageQueue()
    let first = try queue.enqueue("  first  ")
    let second = try queue.enqueue("second")
    #expect(first.text == "first" && queue.next(isRunning: true, isBlocked: false) == nil)
    #expect(queue.next(isRunning: false, isBlocked: true) == nil)
    #expect(queue.next(isRunning: false, isBlocked: false)?.id == first.id)
    let startedFirst = try queue.begin(first.id)
    #expect(
      startedFirst.text == "first" && queue.isSending
        && queue.next(isRunning: false, isBlocked: false) == nil)
    queue.finish(first.id, failure: "The host is offline.")
    #expect(queue.items.first?.state == .failed("The host is offline."))
    #expect(queue.next(isRunning: false, isBlocked: false) == nil)
    let retried = try queue.begin(first.id)
    #expect(retried.text == "first")
    queue.finish(first.id, failure: nil)
    #expect(queue.items.map(\.id) == [second.id])
    try queue.edit(second.id, text: "edited")
    #expect(queue.items.first?.text == "edited")
    #expect(throws: MessageQueue.Refusal.empty) { try queue.edit(second.id, text: "  ") }
    _ = try queue.begin(second.id)
    #expect(throws: MessageQueue.Refusal.sending) { try queue.edit(second.id, text: "x") }
    #expect(throws: MessageQueue.Refusal.sending) { try queue.remove(second.id) }
    #expect(throws: MessageQueue.Refusal.sending) { try queue.begin(second.id) }
    queue.finish(second.id, failure: "Refused")
    try queue.edit(second.id, text: "fixed")
    #expect(queue.items.first?.state == .queued)
    try queue.remove(second.id)
    #expect(queue.isEmpty)
    #expect(throws: MessageQueue.Refusal.missing) { try queue.remove(second.id) }
    #expect(throws: MessageQueue.Refusal.empty) { try queue.enqueue("\n") }
    let queued = try queue.enqueue("queued")
    queue.hold("held first")
    queue.hold(" held second ")
    #expect(queue.items.map(\.text) == ["held first", "held second", "queued"])
    #expect(queue.isHoldingForHost && queue.next(isRunning: false, isBlocked: false) == nil)
    try queue.edit(try #require(queue.items.first).id, text: "edited")
    #expect(queue.items.first?.state == .waitingForHost)
    queue.releaseHeld()
    #expect(
      !queue.isHoldingForHost && queue.next(isRunning: false, isBlocked: false)?.text == "edited")
    _ = try queue.begin(queued.id)
    queue.waitForHost(queued.id)
    #expect(queue.items.last?.state == .waitingForHost)
  }

  @Test func refusalUnsentOffersFollowUpsAndQuitRecovery() async throws {
    let live = try await LiveComposer()
    live.failPost()
    let comp = live.composer
    try await live.attachUploadedFile()
    comp.text = "Look:"
    comp.quote("a line")
    comp.text = "reply"
    comp.addMention("src/")
    try await live.whileSending { #expect(comp.attachments.items.isEmpty && comp.text.isEmpty) }
    #expect(comp.text == "reply" && comp.mentions == ["src/"] && !comp.isBlocked && comp.canSend)
    #expect(comp.quotes == [ReplyQuote(before: "Look:", text: "a line")])
    #expect(comp.attachments.items.map(\.filename) == ["a.txt"] && comp.unsentOffers.isEmpty)
    #expect(comp.lastError != nil && live.conversation.rows.isEmpty)
    comp.quotes = []
    comp.mentions = []
    if let fileID = comp.attachments.items.first?.id { comp.removeAttachment(fileID) }
    try await live.whileSending("hello") { comp.text = "newer" }
    let failure = try #require(comp.lastError)
    #expect(comp.text == "newer" && comp.unsentOffers.map(\.draft) == [SavedDraft(text: "hello")])
    #expect(comp.unsentOffers.first?.failure == failure.message)
    let postsBeforeRestore = live.postedTexts.count
    comp.restoreUnsent()
    #expect(comp.text == "newer\n\nhello" && comp.unsentOffers.isEmpty)
    #expect(comp.lastError == failure && live.postedTexts.count == postsBeforeRestore)
    let postsBeforeFollowUp = live.postedTexts.count
    try await live.whileSending("first") {
      comp.text = "second"
      await comp.send()
      #expect(comp.text.isEmpty && texts(comp) == ["second"])
      #expect(live.postedTexts.count == postsBeforeFollowUp + 1)
      await comp.send()
      #expect(comp.lastError != nil)
    }
    #expect(comp.text == "first" && comp.queue.items.map(\.state) == [.queued])
    live.acceptMessages()
    await comp.send()
    #expect(live.postedTexts.suffix(3) == ["first", "first", "second"])
    #expect(comp.queue.isEmpty && comp.followUps.isEmpty)
    let folder = makeTempDir("quit-draft")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "drafts.json")
    let archive = ComposerDraftArchive(fileURL: file)
    live.store.draftArchive = archive
    let acct = try #require(live.store.connectedServer?.accountId)
    let saved = { archive.draft(account: acct, session: "conv_a") }
    try await live.whileSending("hello") {
      #expect(comp.text.isEmpty && saved() == SavedDraft(text: "hello"))
      comp.text = "newer"
      #expect(saved() == SavedDraft(text: "newer\n\nhello"))
      comp.text = ""
      archive.flush()
      let relaunched = try await connectedStore(RouteServer())
      relaunched.draftArchive = ComposerDraftArchive(fileURL: file)
      let restored = try #require(relaunched.conversation("conv_a"))
      #expect(restored.composer.text == "hello" && restored.composer.queue.isEmpty)
      relaunched.closeConversation("conv_a")
    }
    #expect(saved() == nil)
    live.dropPost()
    try await live.whileSending("dropped") { comp.text = "fresh" }
    #expect(comp.lastError?.isDeliveryUncertain == true && comp.isBlocked && comp.text == "fresh")
    #expect(comp.unsentOffers.first?.failure == uncertainMsg)
    let postsBeforeAck = live.postedTexts.count
    comp.acknowledgeUncertainSend()
    #expect(
      !comp.isBlocked && comp.unsentOffers.count == 1 && live.postedTexts.count == postsBeforeAck)
  }
}
