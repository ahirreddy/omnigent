import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentTerminalUI
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

extension ConversationWiringTests {
  private func queueScreen(_ editor: String) -> String {
    let rule = String(repeating: "─", count: 104)
    return
      "\u{1b}[H\u{1b}[2J❯ follow up\r\n  ctrl+x ctrl+s to send now\r\n\r\n\(rule)\r\n\(editor)\r\n\(rule)"
  }

  @Test("A receipt arriving after the idle queue read enables Submit now in the open chat")
  func lateQueueReceipt() async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a"
    let wired = try await wired(
      server, settings: ConversationFixtures.settings(harness: "claude-native"))
    server.route(path, .json(#"{"pending_inputs":[]}"#))
    let chat = wired.container
    let composer = wired.store.composer
    let connection = EchoTerminalConnection(prompt: queueScreen("❯"))
    chat.harnessSurface = try TerminalSurfaceController(connection: connection)
    let screen = OffscreenWindow(chat.makeView(), width: 600, height: 650)
    defer { screen.close() }
    try await settle(screen, until: "the initial idle read") {
      composer.nativeQueue?.scope == "pending" && connection.state == .attached(readOnly: false)
    }
    #expect(!wired.store.isRunning)
    wired.store.hydrated()
    server.route(
      path, .json(#"{"pending_inputs":[{"pending_id":"receipt","content":"follow up"}]}"#))
    await composer.refreshNativeQueue()
    #expect(composer.nativeQueue?.items.first?.id == "receipt")
    try await settle(screen, until: "the late receipt", timeout: .seconds(2)) {
      chat.local.legacyQueue.visible?.canSubmit == true
    }
    let earlier = try #require(chat.local.legacyQueue.visible)
    let start = try #require(chat.composerActions.extras.startHarnessQueue)
    connection.emit(Array(queueScreen("❯ editing the next message").utf8))
    try await settle(screen, until: "the new terminal draft") {
      chat.legacyClaudeQueue()?.canSubmit == false
    }
    // Keep the button's earlier state even if a periodic read has just caught up.
    chat.local.legacyQueue.visible = earlier
    start("receipt")
    #expect(chat.local.legacyQueue.visible?.canSubmit == false)
    #expect(chat.local.legacyQueue.pressedIDs.isEmpty)
    #expect(connection.received.isEmpty)
  }

  @Test("Submit now in Chat advances Claude's pending receipt once before opening Terminal")
  func inlineTerminalSubmission() async throws {
    let server = threeSessionServer()
    let wired = try await wired(
      server, settings: ConversationFixtures.settings(harness: "claude-native"))
    let chat = wired.container
    let store = wired.store
    var header = try #require(store.header)
    header.status = .running
    store.apply(revision: 2, change: TranscriptChange(rows: [], header: header, sections: nil))
    store.hydrated()
    let id = try #require(store.showSending("follow up"))
    store.messageAccepted(
      id, MessageSent(queued: true, itemId: nil, pendingId: "receipt", draft: ""))
    server.route(
      "/v1/sessions/conv_a",
      .json(#"{"pending_inputs":[{"pending_id":"receipt","content":"follow up"}]}"#))
    await store.composer.refreshNativeQueue()
    #expect(store.composer.nativeQueue?.scope == "pending")
    let resolve = try #require(chat.actions.pendingSubmission)
    #expect(resolve(id)?.isEnabled == false)
    let connection = EchoTerminalConnection(prompt: queueScreen("❯ unfinished draft"))
    chat.harnessSurface = try TerminalSurfaceController(connection: connection)
    let screen = OffscreenWindow(chat.makeView(), width: 790, height: 650)
    defer { screen.close() }
    try await settle(screen, until: "the draft blocking Submit now", timeout: .seconds(3)) {
      screen.submitButton(for: id)?.toolTip == "Waiting for an empty terminal prompt"
    }
    #expect(screen.submitButton(for: id)?.isEnabled == false)
    #expect(try screen.shows("Waiting for an empty terminal prompt"))
    resolve(id)?.submit()
    #expect(connection.received.isEmpty)
    let placeholder = "❯\u{a0}\u{1b}[7mP\u{1b}[0;2mress up to edit queued messages\u{1b}[0m"
    connection.emit(Array(queueScreen(placeholder).utf8))
    try await settle(screen, until: "enabled Submit now", timeout: .seconds(3)) {
      screen.submitButton(for: id)?.isEnabled == true
    }
    let button = try #require(screen.submitButton(for: id))
    #expect(button.toolTip == nil && connection.received.isEmpty)
    #expect(try !screen.shows("Waiting for an empty terminal prompt"))
    let submission = try #require(resolve(id))
    try screen.click(button)
    #expect(connection.received == [0x18, 0x13])
    submission.submit()
    #expect(resolve(id)?.isEnabled == false)
    #expect(connection.received == [0x18, 0x13])
    #expect(connection.sizes.isEmpty)
  }

  @Test(
    "Submit now starts the acknowledged prompt once, without sending a second message",
    arguments: ["all", "first", "one"])
  func inlineSubmission(scope: String) async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a/native_queue"
    let token = String(repeating: "a", count: 64)
    let start = "\(path)/\(token)"
    server.route(
      path,
      .json(
        #"{"acknowledged_by":"harness","scope":"\#(scope)","items":[{"id":"journal","text":"follow up","action":"\#(token)"}]}"#
      ))
    server.route(start, method: "POST", .json(#"{"acknowledged_by":"harness"}"#))
    let harness = scope == "all" ? "claude-native" : "codex-native"
    let wired = try await wired(server, settings: ConversationFixtures.settings(harness: harness))
    let store = wired.store
    var header = try #require(store.header)
    header.status = .running
    store.apply(revision: 2, change: TranscriptChange(rows: [], header: header, sections: nil))
    let id = try #require(store.showSending("follow up"))
    let resolve = try #require(wired.container.actions.pendingSubmission)
    await store.composer.refreshNativeQueue()
    #expect(resolve(id) == nil)
    store.messageAccepted(
      id, MessageSent(queued: true, itemId: nil, pendingId: "receipt", draft: ""))
    #expect(resolve(id)?.isEnabled == false)
    store.hydrated()
    let promotion = try #require(resolve(id))
    #expect(promotion.isEnabled)
    #expect(resolve("another") == nil)
    store.composer.nativeQueueIsStale = true
    #expect(resolve(id)?.isEnabled == false)
    #expect(resolve(id)?.unavailableReason == "Waiting for the queue to reconnect")
    promotion.submit()
    #expect(server.requests("POST", start).isEmpty)
    store.composer.nativeQueueIsStale = false
    store.composer.text = "keep this draft"
    server.route(path, .json(#"{"acknowledged_by":"harness","scope":"\#(scope)","items":[]}"#))
    promotion.submit()
    promotion.submit()
    try await eventually("one promotion and a fresh queue") {
      store.composer.nativeQueue?.items.isEmpty == true
    }
    #expect(resolve(id) == nil)
    promotion.submit()
    #expect(server.requests("POST", start).count == 1)
    #expect(server.requests("POST", "/v1/sessions/conv_a/events").isEmpty)
    #expect(store.composer.text == "keep this draft")
  }
}

extension OffscreenWindow {
  fileprivate func submitButton(for id: String) -> NSButton? {
    allViews.compactMap { $0 as? NSButton }.first {
      !$0.isHiddenOrHasHiddenAncestor
        && $0.accessibilityIdentifier() == "message-submit-now-\(id)"
    }
  }
}
