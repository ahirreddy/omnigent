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

  @Test("Text typed while the offline refusal comes back stays in the field")
  func typingDuringOfflineRefusal() async throws {
    let live = try await LiveComposer()
    live.hostIsOffline()
    let gate = live.server.hold("/v1/sessions/conv_a/events", method: "POST")
    let composer = live.composer
    composer.text = "hello"
    let sending = Task { _ = await composer.send() }
    try await eventually("the post") { gate.arrivals == 1 }
    composer.text = "newer"
    gate.release()
    await sending.value
    #expect(composer.text == "newer")
    #expect(composer.queue.items.map(\.text) == ["hello"])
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

  @Test("Held messages wait for a running turn to end")
  func heldDuringATurn() async throws {
    let live = try await LiveComposer()
    live.hostIsOffline()
    let composer = live.composer
    composer.conversationFacts = {
      ConversationFacts(
        tokensUsed: nil, contextWindow: nil, items: 0,
        isRunning: true, hostOnline: true)
    }
    composer.text = "hello"
    await composer.send()
    #expect(composer.hostRecheck != nil, "the host reads online, so a timer tries again")

    live.acceptMessages()
    await composer.releaseHeldMessages()
    #expect(composer.hostRecheck == nil)
    #expect(composer.queue.items.map(\.state) == [.queued])
    #expect(live.postedTexts.count == 1)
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

  @Test("A draft for another session shows when that session opens")
  func seedsOtherSessions() async throws {
    let live = try await LiveComposer()
    live.composer.seedDraft("question", forSession: "conv_b")
    #expect(live.composer.lastError == nil)
    let other = try #require(live.store.conversation("conv_b"))
    other.composer.streamReady()
    #expect(other.composer.text == "question")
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
