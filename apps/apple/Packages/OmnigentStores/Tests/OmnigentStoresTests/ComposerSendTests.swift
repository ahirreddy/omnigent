import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// What the user sees when a message goes out, is refused, or may not have arrived.
@MainActor
@Suite("Sending from the composer", .timeLimit(.minutes(1)))
struct ComposerSendTests {
  @Test("A send clears the draft and allows the next one")
  func sends() async throws {
    let live = try await LiveComposer()
    live.acceptMessages()
    let composer = live.composer
    #expect(!composer.canSend, "nothing to send yet")
    composer.text = "hello"
    #expect(composer.canSend)
    #expect(await composer.send() == .handled)
    #expect(composer.text.isEmpty)
    #expect(composer.lastError == nil)
    #expect(!composer.isSending)
    #expect(!composer.isBlocked)
    #expect(live.postedTexts == ["hello"])
  }

  @Test("A refusal returns the draft to the field to fix and try again")
  func refused() async throws {
    let live = try await LiveComposer()
    live.server.fail("/v1/sessions/conv_a/events", method: "POST", status: 400, detail: "no")
    let composer = live.composer
    composer.text = "hello"
    await composer.send()
    #expect(composer.text == "hello")
    #expect(composer.lastError != nil)
    #expect(!composer.isBlocked, "a definite refusal needs no review")
    #expect(composer.canSend)

    live.acceptMessages()
    await composer.send()
    #expect(composer.text.isEmpty)
    #expect(composer.lastError == nil)
  }

  @Test("A send that may have arrived blocks the next until the user reviews it")
  func uncertain() async throws {
    let live = try await LiveComposer()
    live.server.dropConnection("/v1/sessions/conv_a/events", method: "POST")
    let composer = live.composer
    composer.text = "hello"
    await composer.send()
    #expect(composer.lastError?.isDeliveryUncertain == true)
    #expect(composer.isBlocked)
    #expect(!composer.canSend)
    #expect(composer.text == "hello", "the draft is back to send again after the review")
    #expect(composer.unsentOffers.isEmpty)

    composer.acknowledgeUncertainSend()
    #expect(!composer.isBlocked)
    #expect(composer.lastError == nil)
    #expect(live.postedTexts.count == 1, "never retried on its own")
  }

  @Test("A late receipt clears the warning and preserves newer edits", arguments: [false, true])
  func lateReceipt(edited: Bool) async throws {
    let live = try await LiveComposer()
    let path = "/v1/sessions/conv_a/events"
    live.server.dropConnection(path, method: "POST")
    let composer = live.composer
    composer.text = "hello"
    await composer.send()
    try #require(composer.isBlocked)
    if edited { composer.text = "new draft" }
    let request = try #require(live.server.requests(to: path, method: "POST").first)
    let body = try live.server.body(of: request)
    let payload = try #require(body["data"] as? [String: Any])
    let stableID = try #require(payload["stable_id"] as? String)
    let event =
      #"{"type":"session.input.consumed","data":{"type":"message","item_id":"\#(stableID)","data":{"role":"user","content":"hello"}}}"#
    live.stream.chunk(bytes: Data("event: session.input.consumed\ndata: \(event)\n\n".utf8))
    try await eventually("the server receipt to settle the send") { !composer.isBlocked }
    #expect(composer.lastError == nil)
    #expect(composer.text == (edited ? "new draft" : ""))
    #expect(live.postedTexts == ["hello"])
  }

  @Test("The field is empty the moment a send starts, and text typed meanwhile stays")
  func typingDuringSend() async throws {
    let live = try await LiveComposer()
    live.acceptMessages()
    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    let composer = live.composer
    composer.text = "first"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    #expect(composer.isSending)
    #expect(composer.text.isEmpty, "the server has not answered yet")
    #expect(!composer.canSend)
    composer.text = "typed meanwhile"
    gate.release()
    await sending.value
    #expect(composer.text == "typed meanwhile")
    #expect(!composer.isSending)
    #expect(composer.lastError == nil)
    #expect(live.postedTexts == ["first"])
  }

  @Test("A message for an offline host waits in the queue and goes when the host returns")
  func heldForHost() async throws {
    let live = try await LiveComposer()
    live.hostIsOffline()
    let composer = live.composer
    composer.text = "hello"
    await composer.send()
    #expect(composer.text.isEmpty)
    #expect(composer.lastError == nil, "a held message is not a failure")
    #expect(composer.commandNotice == "The host is offline.")
    #expect(composer.queue.items.map(\.text) == ["hello"])
    #expect(composer.queue.items.first?.state == .waitingForHost)
    #expect(composer.queue.isHoldingForHost)

    live.acceptMessages()
    await composer.releaseHeldMessages()
    #expect(composer.queue.items.isEmpty)
    #expect(live.postedTexts.last == "hello")
  }

  @Test("The header reporting the host online releases held messages")
  func hostComesBack() async throws {
    let live = try await LiveComposer()
    live.hostIsOffline()
    let composer = live.composer
    composer.text = "hello"
    await composer.send()

    live.acceptMessages()
    composer.hostCameOnline()
    try await eventually("the held message") { composer.queue.items.isEmpty }
    #expect(live.postedTexts.last == "hello")

    let posts = live.postedTexts.count
    composer.hostCameOnline()
    await composer.releaseHeldMessages()
    #expect(live.postedTexts.count == posts, "nothing is held any more")
  }

  @Test("Attachments stage, and a refused upload leaves the file to retry or remove")
  func attachments() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    composer.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    let item = try #require(composer.attachments.items.first)
    #expect(composer.lastError == nil)
    #expect(composer.canSend, "a file alone can be sent")

    await composer.upload(item.id)
    #expect(composer.lastError != nil)
    #expect(composer.attachments.items.count == 1)

    composer.removeAttachment(item.id)
    #expect(composer.attachments.items.isEmpty)
    composer.removeAttachment(item.id)
    #expect(composer.lastError != nil, "removing it twice says so")
    await composer.upload(item.id)
    #expect(composer.lastError != nil)
  }

  @Test("Cancel removes an in-flight file even when the server has already received it")
  func cancelUpload() async throws {
    let live = try await LiveComposer()
    let path = "/v1/sessions/conv_a/resources/files"
    live.server.route(
      path, method: "POST", .json(#"{"id":"file_1","session_id":"conv_a"}"#, status: 201))
    let gate = live.server.hold(path, method: "POST")
    defer { gate.release() }
    let composer = live.composer
    let server = live.server
    composer.uploadHTTP = FakeHttpTransport { request throws(TransportError) in
      do {
        return try await withTaskCancellationHandler {
          try await server.answer(request)
        } onCancel: {
          gate.release()
        }
      } catch { throw error as? TransportError ?? .Other(message: String(describing: error)) }
    }
    composer.addAttachment(filename: "a.txt", mediaType: nil, data: Data("hello".utf8))
    let id = try #require(composer.attachments.items.first?.id)
    let uploading = Task { await composer.upload(id) }
    try await eventually("the upload to start") {
      guard case .uploading = composer.attachments.items.first?.status else { return false }
      return gate.arrivals == 1
    }
    composer.removeAttachment(id)
    try await eventually("cancelling the transport releases the draft") {
      composer.attachments.items.isEmpty
    }
    await uploading.value
    #expect(composer.attachments.items.isEmpty)
    #expect(composer.lastError == nil)
    #expect(live.server.requests(to: path, method: "POST").count == 1)
  }
}

extension ComposerSendTests {
  @Test("Reopening during a send reconciles its saved receipt without overwriting newer edits")
  func reopenDuringSend() async throws {
    let streams = FakeEventStreamTransport()
    let live = try await LiveComposer(streams: streams)
    let events = "/v1/sessions/conv_a/events"
    live.server.dropConnection(events, method: "POST")
    let gate = live.server.hold(events, method: "POST")
    live.composer.text = "first"
    let sending = Task { await live.composer.send() }
    try await eventually("the active POST") { gate.arrivals == 1 }
    live.store.closeConversation("conv_a")
    gate.release()
    _ = await sending.value
    try #require(live.composer.isBlocked)
    let request = try #require(live.server.requests(to: events, method: "POST").first)
    let payload = try #require(try live.server.body(of: request)["data"] as? [String: Any])
    let id = try #require(payload["stable_id"] as? String)
    let history =
      #"{"data":[{"id":"\#(id)","type":"message","data":{"role":"user","content":"first"}}],"has_more":false}"#
    live.server.route("/v1/sessions/conv_a/items", .json(history))
    let reopened = try #require(live.store.conversation("conv_a"))
    reopened.composer.text = "next thought"
    let stream = await streams.waitForOpenedStream()
    stream.sink.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    stream.sink.chunk(
      bytes: Data("event: session.heartbeat\ndata: {\"type\":\"session.heartbeat\"}\n\n".utf8))
    try await eventually("the reopened history receipt") {
      reopened.isHydrated && !reopened.composer.isBlocked
    }
    #expect(reopened.composer.lastError == nil)
    #expect(reopened.composer.text == "next thought")
    #expect(live.postedTexts == ["first"])
  }
}

// MARK: - ComposerCommandTests

/// Composer command in-flight guards, unsent offers, draft sync, and refusal restoration.
@MainActor
@Suite("Composer commands", .timeLimit(.minutes(1)))
struct ComposerCommandTests {
  private func eventBodies(_ live: LiveComposer) throws -> [[String: Any]] {
    try live.server.requests(to: "/v1/sessions/conv_a/events", method: "POST").map {
      try live.server.body(of: $0)
    }
  }

  @Test("/clear posts the control; a failure puts the command back to retry")
  func clears() async throws {
    let server = RouteServer()
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#
      ))
    let live = try await LiveComposer(server: server, fields: claudeFields("default"))
    let composer = live.composer
    await composer.loadConfiguration()
    await composer.loadSkills()

    composer.text = "/clear"
    await composer.send()
    #expect(composer.text == "/clear")
    #expect(composer.lastError != nil)

    live.acceptMessages()
    await composer.send()
    #expect(composer.text.isEmpty)
    #expect(try eventBodies(live).last?["type"] as? String == "clear")
    #expect(live.conversation.sendCount == 0)
  }

  @Test("A refused /compact returns to the field, and newer text is not overwritten")
  func compactRefused() async throws {
    let live = try await LiveComposer(fields: codexFields)
    live.server.fail("/v1/sessions/conv_a/events", method: "POST", status: 400, detail: "no")
    let composer = live.composer
    await composer.loadConfiguration()
    composer.text = "/compact"
    await composer.send()
    #expect(composer.text == "/compact")
    #expect(composer.lastError != nil)

    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    #expect(composer.text.isEmpty, "the command leaves the field at once")
    composer.text = "newer"
    gate.release()
    await sending.value
    #expect(composer.text == "newer")
    #expect(composer.unsentOffers.map(\.draft.text) == ["/compact"])
    #expect(try eventBodies(live).last?["type"] as? String != "message")
  }

  /// Sends a message, and `command` while the server's answer to it is held.
  private func send(_ command: String, duringASendIn live: LiveComposer) async throws {
    live.acceptMessages()
    let composer = live.composer
    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    composer.text = "first"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }

    composer.text = command
    await composer.send()
    #expect(composer.text == command)
    #expect(composer.lastError?.message == "Wait for the current send to finish.")
    #expect(composer.queue.isEmpty, "a command is not queued as text")

    composer.text = ""
    gate.release()
    await sending.value
    #expect(try eventBodies(live).count == 1)
    #expect(live.conversation.sendCount == 1)
  }

  @Test("/compact waits for the send in flight: it stays in the field with the reason")
  func compactWaitsForTheSend() async throws {
    let live = try await LiveComposer(fields: codexFields)
    await live.composer.loadConfiguration()
    try await send("/compact", duringASendIn: live)
  }

  @Test("A failed core draft write shows, and the stream's text wins once the core has any")
  func draftSync() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    composer.text = "typed"
    composer.quotes = [ReplyQuote(before: "", text: "said")]
    composer.streamReady()
    #expect(composer.lastError == nil)
    #expect(composer.text == "typed")
    #expect(composer.quotes.count == 1, "the core's text is still this draft's own message")

    composer.setText(fromCore: "from the core")
    #expect(composer.text == "from the core")
    #expect(composer.quotes.isEmpty)
  }

  @Test("A refused message keeps its mentions for the retry")
  func refusedMentions() async throws {
    let live = try await LiveComposer(fields: claudeFields("default"))
    live.server.fail("/v1/sessions/conv_a/events", method: "POST", status: 400)
    let composer = live.composer
    await composer.loadConfiguration()
    composer.addMention("src/a.swift")
    composer.text = "look"
    await composer.send()
    #expect(composer.mentions == ["src/a.swift"])
    #expect(composer.text == "look")
  }
}

// MARK: - ComposerGapTests

/// Composer state around quotes, superseded mention searches, held files, rechecks, and side chats.
@MainActor
@Suite("Composer details", .timeLimit(.minutes(1)))
struct ComposerGapTests {
  @Test("A newer @ query replaces the one still waiting, so only it searches")
  func supersededMentionSearch() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    var searched: [String] = []
    composer.searchMentions = { query in
      searched.append(query)
      return ["src/\(query).swift"]
    }
    composer.text = "see @old"
    composer.text = "see @new"
    try await eventually("the search") { composer.mentionCandidates == ["src/new.swift"] }
    #expect(searched == ["new"])
  }

  @Test("A release cancels the wait to recheck the host, so a held message isn't sent twice")
  func recheckCancelled() async throws {
    let live = try await LiveComposer(fields: claudeFields("default"))
    let composer = live.composer
    live.hostIsOffline()
    composer.text = "hello"
    await composer.send()
    #expect(composer.hostRecheck != nil, "the header says online, so the refusal is retried")

    live.acceptMessages()
    await composer.releaseHeldMessages()
    #expect(composer.hostRecheck == nil)
    await Task.yield()
    #expect(composer.queue.items.isEmpty)
    #expect(live.postedTexts.filter { $0 == "hello" }.count == 2, "the refusal, then the send")
  }

  @Test("A /side question awaits its fork as it goes out, typed or queued; a refusal withdraws it")
  func sideChatQuestionAwaitsItsFork() async throws {
    let live = try await LiveComposer(fields: codexFields)
    let composer = live.composer
    final class Log { var events: [String] = [] }
    let log = Log()
    composer.awaitSideChatFork = {
      log.events.append("await after \(live.postedTexts.count)")
      return { log.events.append("withdraw") }
    }
    live.acceptMessages()

    composer.text = "/side why?"
    composer.queueDraft()
    composer.text = "and then"
    composer.queueDraft()
    #expect(log.events.isEmpty)
    await composer.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["/side why?"])
    #expect(log.events == ["await after 0"], "awaited before the question was posted")
    await composer.drainQueue(isRunning: false)
    #expect(live.postedTexts == ["/side why?", "and then"])
    #expect(log.events == ["await after 0"], "an ordinary message awaits nothing")

    live.server.route(
      "/v1/sessions/conv_a/events", method: "POST", .json(#"{"queued":false}"#, status: 400))
    composer.text = "/side how?"
    await composer.send()
    #expect(composer.lastError != nil)
    #expect(log.events == ["await after 0", "await after 2", "withdraw"])

    let plain = MessageQueue.Extras()
    for text in ["/side", "/side   ", "/sidebar now", "why /side this"] {
      #expect(!composer.forksSideChat(text, extras: plain), "\(text)")
    }
    #expect(composer.forksSideChat("  /side why?", extras: plain))
    let tagged = MessageQueue.Extras(mentions: ["notes.md"])
    #expect(!composer.forksSideChat("/side why?", extras: tagged))
    let claude = try await LiveComposer(fields: claudeFields("default"))
    #expect(!claude.composer.forksSideChat("/side why?", extras: plain), "forked on the server")
  }
}

// MARK: - ComposerParityTests

/// Edit-and-resend draft replacement confirmation state machine on the composer store.
@MainActor
@Suite("Composer edit sent message", .timeLimit(.minutes(1)))
struct ComposerParityTests {
  @Test("Edit and resend loads the message and its @ paths, asking before replacing a draft")
  func editSentMessage() async throws {
    let live = try await LiveComposer()
    let composer = live.composer
    composer.editSentMessage("[Attached: src/a.rs]\n\nFix the parser")
    #expect(composer.text == "Fix the parser")
    #expect(composer.mentions == ["src/a.rs"])
    #expect(composer.editLoads == 1)
    #expect(composer.pendingEdit == nil)

    composer.text = "my draft"
    composer.addAttachment(filename: "a.txt", mediaType: "text/plain", data: Data("hi".utf8))
    composer.editSentMessage("Second try")
    #expect(composer.pendingEdit == "Second try")
    #expect(composer.text == "my draft", "the draft stays until the user agrees")
    composer.keepDraftOverEdit()
    #expect(composer.pendingEdit == nil)
    #expect(composer.text == "my draft")

    composer.editSentMessage("Second try")
    composer.replaceDraftWithEdit()
    #expect(composer.text == "Second try")
    #expect(composer.mentions.isEmpty)
    #expect(composer.attachments.items.isEmpty, "the draft's files go with it")
    #expect(composer.editLoads == 2)
    #expect(try composer.core.composerText(sessionId: "conv_a") == "Second try")

    composer.editSentMessage("  ")
    #expect(composer.pendingEdit == nil, "a blank message is nothing to edit")
  }
}
