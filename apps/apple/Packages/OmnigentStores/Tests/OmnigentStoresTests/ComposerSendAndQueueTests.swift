import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@Suite("Composer sending, commands, and queue", .timeLimit(.minutes(1)))
struct ComposerSendAndQueueTests {
  private let uncertain = "It may have been sent. Check the conversation before retrying."
  private func stableID(_ live: Live) throws -> String {
    let body = try #require(try live.postBodies().first?["data"] as? [String: Any])
    return try #require(body["stable_id"] as? String)
  }
  @Test func sendTypingUncertainAndAttachments() async throws {
    let live = try await Live()
    live.accept()
    let comp = live.comp
    #expect(!comp.canSend)
    comp.text = "hello"
    #expect(comp.canSend)
    let sentRes = await comp.send()
    #expect(sentRes == .handled && live.sent == ["hello"])
    #expect(comp.text.isEmpty && comp.lastError == nil && !comp.isSending && !comp.isBlocked)
    try await live.whileSending("first") {
      #expect(comp.isSending && comp.text.isEmpty && !comp.canSend)
      comp.text = "typed meanwhile"
    }
    #expect(comp.text == "typed meanwhile" && !comp.isSending && comp.lastError == nil)
    live.dropPost()
    await comp.sendText("maybe")
    #expect(comp.lastError?.isDeliveryUncertain == true && comp.isBlocked && !comp.canSend)
    #expect(comp.text == "maybe" && comp.unsentOffers.isEmpty)
    let before = live.sent.count
    comp.acknowledgeUncertainSend()
    #expect(!comp.isBlocked && comp.lastError == nil && live.sent.count == before)
    comp.text = ""
    comp.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    let firstID = try #require(comp.fileID)
    #expect(comp.lastError == nil && comp.canSend)
    await comp.upload(firstID)
    #expect(comp.lastError != nil && comp.attachments.items.count == 1)
    comp.removeAttachment(firstID)
    #expect(comp.attachments.items.isEmpty)
    comp.removeAttachment(firstID)
    #expect(comp.lastError != nil)
    await comp.upload(firstID)
    #expect(comp.lastError != nil)
    let (filesPath, srv) = ("\(convA)/resources/files", live.srv)
    live.allowUpload()
    let gate = srv.hold(filesPath, "POST")
    defer { gate.release() }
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
    let secID = try #require(comp.fileID)
    let task = Task { await comp.upload(secID) }
    try await waitFor {
      guard case .uploading = comp.attachments.items.first?.status else { return false }
      return gate.arrivals == 1
    }
    comp.removeAttachment(secID)
    try await waitFor { comp.attachments.items.isEmpty }
    await task.value
    #expect(
      comp.attachments.items.isEmpty && comp.lastError == nil && srv.hits(filesPath, "POST") == 1)
  }
  @Test func lateReceiptAndReopen() async throws {
    for edited in [false, true] {
      let live = try await Live()
      live.dropPost()
      await live.comp.sendText("hello")
      try #require(live.comp.isBlocked)
      if edited { live.comp.text = "new draft" }
      let evt =
        #"{"type":"session.input.consumed","data":{"type":"message","item_id":"\#(try stableID(live))","#
        + #""data":{"role":"user","content":"hello"}}}"#
      live.stream.chunk(bytes: sseEvent("session.input.consumed", evt))
      try await waitFor { !live.comp.isBlocked }
      #expect(live.comp.lastError == nil && live.comp.text == (edited ? "new draft" : ""))
      #expect(live.sent == ["hello"])
    }
    let streams = FakeEventStreamTransport()
    let live = try await Live(streams: streams)
    live.dropPost()
    try await live.whileSending("first") { live.store.closeConversation("conv_a") }
    try #require(live.comp.isBlocked)
    let item =
      #"{"id":"\#(try stableID(live))","type":"message","data":{"role":"user","content":"first"}}"#
    live.srv.list("\(convA)/items", item)
    let reopened = try live.store.conv()
    reopened.composer.text = "next thought"
    hydrate((await streams.waitForOpenedStream()).sink)
    try await waitFor { reopened.isHydrated && !reopened.composer.isBlocked }
    #expect(reopened.composer.lastError == nil && reopened.composer.text == "next thought")
    #expect(live.sent == ["first"])
  }
  @Test func offlineHostSlashCompactSideChatAndEditSent() async throws {
    let cSrv = Server()
    cSrv.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#)
    )
    let claude = try await Live(srv: cSrv, fields: claudeFields())
    let cComp = claude.comp
    let setOffline = {
      cSrv.post(
        evPath,
        .json(#"{"error":{"code":"host_offline","message":"The host is offline."}}"#, status: 503))
    }
    setOffline()
    await cComp.sendText("hello")
    #expect(cComp.text.isEmpty && cComp.lastError == nil && cComp.hostRecheck != nil)
    #expect(cComp.commandNotice == "The host is offline." && cComp.qTexts == ["hello"])
    #expect(cComp.qItems.first?.state == .waitingForHost && cComp.queue.isHoldingForHost)
    claude.accept()
    await cComp.releaseHeldMessages()
    await Task.yield()
    #expect(
      cComp.hostRecheck == nil && cComp.qItems.isEmpty && claude.sent.count { $0 == "hello" } == 2)
    setOffline()
    await cComp.sendText("again")
    claude.accept()
    cComp.hostCameOnline()
    try await waitFor { cComp.qItems.isEmpty }
    let posts = claude.sent.count
    cComp.hostCameOnline()
    await cComp.releaseHeldMessages()
    #expect(claude.sent.last == "again" && claude.sent.count == posts)
    await cComp.loadConfiguration()
    await cComp.loadSkills()
    #expect(!cComp.forksSideChat("/side why?", extras: MessageQueue.Extras()))
    claude.failPost()
    await cComp.sendText("/clear")
    #expect(cComp.text == "/clear" && cComp.lastError != nil)
    claude.accept()
    let sends = claude.conv.sendCount
    await cComp.send()
    #expect(try claude.postBodies().last?["type"] as? String == "clear")
    #expect(cComp.text.isEmpty && claude.conv.sendCount == sends)
    claude.failPost()
    cComp.addMention("src/a.swift")
    await cComp.sendText("look")
    #expect(cComp.mentions == ["src/a.swift"] && cComp.text == "look")
  }
  @Test func compactSideChatAndEditSent() async throws {
    let live = try await Live(fields: codexFields())
    let comp = live.comp
    live.failPost()
    await comp.loadConfiguration()
    await comp.sendText("/compact")
    #expect(comp.text == "/compact" && comp.lastError != nil)
    try await live.whileSending {
      #expect(comp.text.isEmpty)
      comp.text = "newer"
    }
    #expect(try live.postBodies().last?["type"] as? String != "message")
    #expect(comp.text == "newer" && comp.unsentOffers.map(\.draft.text) == ["/compact"])
    live.accept()
    let before = live.srv.hits(evPath, "POST")
    try await live.whileSending("first") {
      await comp.sendText("/compact")
      #expect(comp.text == "/compact" && comp.queue.isEmpty)
      #expect(comp.lastError?.message == "Wait for the current send to finish.")
      comp.text = ""
    }
    #expect(live.srv.hits(evPath, "POST") == before + 1 && live.conv.sendCount == 1)
    (comp.text, comp.quotes) = ("typed", [.init(before: "", text: "said")])
    comp.streamReady()
    #expect(comp.lastError == nil && comp.text == "typed" && comp.quotes.count == 1)
    comp.setText(fromCore: "from the core")
    #expect(comp.text == "from the core" && comp.quotes.isEmpty)
    comp.text = ""
    final class Log { var events: [String] = [] }
    let (log, base) = (Log(), live.sent.count)
    comp.awaitSideChatFork = {
      log.events.append("await after \(live.sent.count - base)")
      return { log.events.append("withdraw") }
    }
    comp.enqueue("/side why?", "and then")
    #expect(log.events.isEmpty)
    await comp.drainQueue(isRunning: false)
    #expect(live.sent.last == "/side why?" && log.events == ["await after 0"])
    await comp.drainQueue(isRunning: false)
    #expect(live.sent.suffix(2) == ["/side why?", "and then"] && log.events == ["await after 0"])
    live.srv.post(evPath, .json(#"{"queued":false}"#, status: 400))
    await comp.sendText("/side how?")
    #expect(comp.lastError != nil && log.events == ["await after 0", "await after 2", "withdraw"])
    for (txt, extras, exp) in [
      ("/side", MessageQueue.Extras(), false), ("/side   ", .init(), false),
      ("/sidebar now", .init(), false), ("why /side this", .init(), false),
      ("  /side why?", .init(), true), ("/side why?", .init(mentions: ["notes.md"]), false),
    ] { #expect(comp.forksSideChat(txt, extras: extras) == exp, "\(txt)") }
    comp.text = ""
    comp.editSentMessage("[Attached: src/a.rs]\n\nFix the parser")
    #expect(comp.text == "Fix the parser" && comp.mentions == ["src/a.rs"] && comp.editLoads == 1)
    #expect(comp.pendingEdit == nil)
    comp.text = "my draft"
    comp.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    comp.editSentMessage("Second try")
    #expect(comp.pendingEdit == "Second try" && comp.text == "my draft")
    comp.keepDraftOverEdit()
    #expect(comp.pendingEdit == nil && comp.text == "my draft")
    comp.editSentMessage("Second try")
    comp.replaceDraftWithEdit()
    #expect(try comp.core.composerText(sessionId: "conv_a") == "Second try")
    #expect(comp.text == "Second try" && comp.mentions.isEmpty && comp.attachments.items.isEmpty)
    comp.editSentMessage("  ")
    #expect(comp.editLoads == 2 && comp.pendingEdit == nil)
  }
  @Test func queueLifecycleEditsFilesDrainAndFailures() async throws {
    let live = try await Live()
    let (comp, qID) = (live.comp, { try #require(live.comp.qItems.first?.id) })
    #expect(comp.takeLastQueued() == nil)
    comp.queueDraft()
    #expect(comp.lastError?.message == "Type a message to queue." && comp.queue.isEmpty)
    comp.addMention("src/a.swift")
    try await live.attachFile()
    try #require(comp.lastError == nil)
    comp.enqueue("one")
    #expect(comp.text.isEmpty && comp.mentions.isEmpty && comp.attachments.items.isEmpty)
    #expect(comp.qItems.first?.extras.files.map(\.name) == ["a.txt"])
    #expect(comp.takeLastQueued() == "one" && comp.mentions == ["src/a.swift"])
    #expect(comp.attachments.items.count == 1 && comp.queue.isEmpty)
    comp.enqueue("with-file")
    comp.removeQueued(try qID())
    #expect(comp.attachments.items.isEmpty && comp.lastError == nil)
    comp.enqueue("one", "two")
    let firstID = try qID()
    comp.editQueued(firstID, text: "uno")
    #expect(comp.qTexts == ["uno", "two"])
    comp.moveQueued(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    #expect(comp.qTexts == ["two", "uno"])
    comp.removeQueued(firstID)
    #expect(comp.qTexts == ["two"])
    for act: () async -> Void in [
      { comp.removeQueued(firstID) }, { comp.editQueued(firstID, text: "gone") },
      { await comp.sendQueuedNow(firstID) },
    ] {
      await act()
      #expect(comp.lastError?.message == "That message is no longer queued.")
    }
    comp.enqueue("three", "four")
    live.accept()
    await comp.drainQueue(isRunning: true)
    #expect(live.sent.isEmpty)
    let twoID = try qID()
    try await held(
      live.srv, evPath, "POST", { await comp.sendQueuedNow(twoID) },
      {
        #expect(comp.takeLastQueued() == nil)
        await comp.sendQueuedNow(twoID)
        #expect(comp.lastError?.message == "Wait for the current send to finish.")
      })
    #expect(live.sent == ["two"] && comp.qTexts == ["three", "four"])
    await comp.drainQueue(isRunning: false)
    #expect(live.sent == ["two", "three"] && comp.qTexts == ["four"])
    comp.enqueue("five")
    live.failPost()
    await comp.sendAllQueuedNow()
    #expect(
      live.sent == ["two", "three", "four"] && comp.qTexts == ["four", "five"]
        && comp.lastError != nil)
    if case .failed = comp.qItems.first?.state {} else { Issue.record("expected failed") }
    live.accept()
    await comp.sendAllQueuedNow()
    #expect(comp.qTexts == ["four"] && live.sent.last == "five")
    comp.removeQueued(try qID())
    comp.enqueue("six")
    live.dropPost()
    await comp.sendQueuedNow(try qID())
    #expect(comp.qItems.first?.state == .failed(uncertain) && comp.isBlocked)
    let count = live.sent.count
    await comp.drainQueue(isRunning: false)
    #expect(live.sent.count == count)
  }
  @Test func nativeTiming() async throws {
    for fields in [codexFields(), claudeFields()] {
      let live = try await Live(fields: fields)
      let (modesPath, comp) = ("\(convA)/native_submission_modes", live.comp)
      live.srv.route(modesPath, .json(#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#))
      live.srv.post(evPath, .json(#"{"queued":true,"acknowledged_by":"harness"}"#))
      await comp.loadConfiguration()
      let read = live.srv.hold(modesPath, "GET")
      comp.nativeSubmissionModes = nil
      let refresh = Task { try await comp.loadNativeSubmissionModes() }
      try await waitFor { read.arrivals == 1 }
      comp.configuration?.effort = "medium"
      read.release()
      try await refresh.value
      #expect(comp.supportsBusyQueue && comp.supportsSteering)
      let gate = live.srv.hold(evPath, "POST")
      comp.text = "wait"
      #expect(comp.submitDraftToHarness(queueAfterTurn: true) && comp.text.isEmpty)
      try await waitFor { gate.arrivals == 1 }
      comp.text = "now"
      #expect(
        comp.submitDraftToHarness(queueAfterTurn: false) && comp.text == "now"
          && comp.qItems.isEmpty)
      gate.release()
      try await waitFor { !comp.isSending }
      #expect(comp.text == "now" && comp.submitDraftToHarness(queueAfterTurn: false))
      try await waitFor { !comp.isSending }
      let kinds = try live.postBodies().map { $0["type"] as? String }
      await comp.drainQueue(isRunning: false)
      #expect(kinds == ["queue_message", "steer_message"] && live.sent == ["wait", "now"])
      comp.text = "/help"
      #expect(!comp.submitDraftToHarness(queueAfterTurn: false) && comp.text == "/help")
      (comp.nativeSubmissionModes, comp.text) = (nil, "local")
      #expect(
        comp.submitDraftToHarness(queueAfterTurn: true) && comp.qItems.isEmpty
          && comp.text == "local")
    }
  }
  @Test func unconfirmedQueueStartAndStateMachine() async throws {
    let live = try await Live(fields: claudeFields())
    let (comp, srv, qPath) = (live.comp, live.srv, "\(convA)/native_queue")
    let action = String(repeating: "a", count: 64)
    let startPath = "\(qPath)/\(action)"
    let waitJSON =
      #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"one","text":"follow up","action":"\#(action)"}]}"#
    srv.get(qPath, .json(waitJSON))
    srv.fail(startPath, "POST", status: 409)
    await comp.loadConfiguration()
    await comp.refreshNativeQueue()
    try await held(
      srv, qPath, "GET", { await comp.startNativeQueue(action) },
      {
        #expect(comp.commandNotice == nil && comp.queueStartNotice == nil)
        srv.fail(qPath, "GET", status: 409)
      })
    #expect(
      comp.nativeQueueIsStale && comp.queueStartNotice == nil
        && comp.nativeQueue?.items.first?.text == "follow up")
    srv.get(qPath, .json(waitJSON))
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice != nil && srv.hits(startPath, "POST") == 1)
    comp.dismissCommandNotice()
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice == nil)
    await comp.startNativeQueue(action)
    #expect(comp.queueStartNotice != nil)
    comp.commandNotice = "Other command output"
    srv.get(qPath, .json(#"{"acknowledged_by":"harness","scope":"all","items":[]}"#))
    await comp.refreshNativeQueue()
    #expect(comp.queueStartNotice == nil && comp.commandNotice == "Other command output")
    #expect(srv.hits(startPath, "POST") == 2 && live.sent.isEmpty)
    var queue = MessageQueue()
    let (first, sec) = (try queue.enqueue("  first  "), try queue.enqueue("second"))
    let next: (Bool, Bool) -> MessageQueue.Item? = { queue.next(isRunning: $0, isBlocked: $1) }
    #expect(first.text == "first" && next(true, false) == nil && next(false, true) == nil)
    #expect(next(false, false)?.id == first.id)
    #expect(try queue.begin(first.id).text == "first")
    #expect(queue.isSending && next(false, false) == nil)
    queue.finish(first.id, failure: "The host is offline.")
    #expect(
      queue.items.first?.state == .failed("The host is offline.") && next(false, false) == nil)
    #expect(try queue.begin(first.id).text == "first")
    queue.finish(first.id, failure: nil)
    #expect(queue.items.map(\.id) == [sec.id])
    try queue.edit(sec.id, text: "edited")
    #expect(queue.items.first?.text == "edited")
    #expect(throws: MessageQueue.Refusal.empty) { try queue.edit(sec.id, text: "  ") }
    _ = try queue.begin(sec.id)
    for act: () throws -> Void in [
      { try queue.edit(sec.id, text: "x") }, { try queue.remove(sec.id) },
      { _ = try queue.begin(sec.id) },
    ] { #expect(throws: MessageQueue.Refusal.sending) { try act() } }
    queue.finish(sec.id, failure: "Refused")
    try queue.edit(sec.id, text: "fixed")
    #expect(queue.items.first?.state == .queued)
    try queue.remove(sec.id)
    #expect(queue.isEmpty)
    #expect(throws: MessageQueue.Refusal.missing) { try queue.remove(sec.id) }
    #expect(throws: MessageQueue.Refusal.empty) { _ = try queue.enqueue("\n") }
    let queued = try queue.enqueue("queued")
    for txt in ["held first", " held second "] { queue.hold(txt) }
    #expect(queue.items.map(\.text) == ["held first", "held second", "queued"])
    #expect(queue.isHoldingForHost && next(false, false) == nil)
    try queue.edit(try #require(queue.items.first).id, text: "edited")
    #expect(queue.items.first?.state == .waitingForHost)
    queue.releaseHeld()
    #expect(!queue.isHoldingForHost && next(false, false)?.text == "edited")
    _ = try queue.begin(queued.id)
    queue.waitForHost(queued.id)
    #expect(queue.items.last?.state == .waitingForHost)
  }
  @Test func refusalUnsentOffersFollowUpsAndQuitRecovery() async throws {
    let live = try await Live()
    live.failPost()
    let comp = live.comp
    try await live.attachFile()
    comp.text = "Look:"
    comp.quote("a line")
    comp.text = "reply"
    comp.addMention("src/")
    try await live.whileSending { #expect(comp.attachments.items.isEmpty && comp.text.isEmpty) }
    #expect(comp.text == "reply" && comp.mentions == ["src/"] && !comp.isBlocked && comp.canSend)
    #expect(comp.quotes == [.init(before: "Look:", text: "a line")])
    #expect(comp.attachments.items.map(\.filename) == ["a.txt"] && comp.unsentOffers.isEmpty)
    #expect(comp.lastError != nil && live.conv.rows.isEmpty)
    (comp.quotes, comp.mentions) = ([], [])
    if let fid = comp.fileID { comp.removeAttachment(fid) }
    try await live.whileSending("hello") { comp.text = "newer" }
    let err = try #require(comp.lastError)
    #expect(comp.text == "newer" && comp.unsentOffers.map(\.draft) == [SavedDraft(text: "hello")])
    #expect(comp.unsentOffers.first?.failure == err.message)
    let before = live.sent.count
    comp.restoreUnsent()
    #expect(comp.text == "newer\n\nhello" && comp.unsentOffers.isEmpty && comp.lastError == err)
    #expect(live.sent.count == before)
    let fBefore = live.sent.count
    try await live.whileSending("first") {
      await comp.sendText("second")
      #expect(comp.text.isEmpty && comp.qTexts == ["second"] && live.sent.count == fBefore + 1)
      await comp.send()
      #expect(comp.lastError != nil)
    }
    #expect(comp.text == "first" && comp.qItems.map(\.state) == [.queued])
    live.accept()
    await comp.send()
    #expect(
      live.sent.suffix(3) == ["first", "first", "second"] && comp.queue.isEmpty
        && comp.followUps.isEmpty)
    let dir = makeTempDir("quit-draft")
    defer { rmDir(dir) }
    let file = dir.appending(path: "drafts.json")
    let arch = ComposerDraftArchive(fileURL: file)
    live.store.draftArchive = arch
    let acct = try #require(live.store.connectedServer?.accountId)
    let saved = { arch.draft(account: acct, session: "conv_a") }
    try await live.whileSending("hello") {
      #expect(comp.text.isEmpty && saved() == SavedDraft(text: "hello"))
      comp.text = "newer"
      #expect(saved() == SavedDraft(text: "newer\n\nhello"))
      comp.text = ""
      arch.flush()
      let rel = try await liveStore(Server())
      rel.draftArchive = ComposerDraftArchive(fileURL: file)
      let res = try rel.conv()
      #expect(res.composer.text == "hello" && res.composer.queue.isEmpty)
      rel.closeConversation("conv_a")
    }
    #expect(saved() == nil)
    live.dropPost()
    try await live.whileSending("dropped") { comp.text = "fresh" }
    #expect(comp.lastError?.isDeliveryUncertain == true && comp.isBlocked && comp.text == "fresh")
    #expect(comp.unsentOffers.first?.failure == uncertain)
    let ackBefore = live.sent.count
    comp.acknowledgeUncertainSend()
    #expect(!comp.isBlocked && comp.unsentOffers.count == 1 && live.sent.count == ackBefore)
  }
}
