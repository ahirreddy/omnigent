import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTerminalUI
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores
@testable import OmnigentTerminalStores

/// What the conversation shows once its agent, sharing and terminal have answered.
extension ConversationWiringTests {
  private func terminalRow() -> TerminalRow {
    TerminalRow(
      terminal: TerminalResource(
        id: "terminal_agent", sessionId: "conv_a", terminalName: "agent", sessionKey: "1",
        running: true, environment: nil, directAttachUrl: nil, isAgentTerminal: true,
        displayLabel: "Agent"),
      status: .idle)
  }

  /// `conv_a`'s page showing its terminal over `store`.
  private func terminalPage(
    _ store: ConversationStore, terminals: TerminalStore, route: ConversationModeRoute = .init()
  ) -> ConversationContainer {
    route.mode = .terminal
    return ConversationContainer(
      conversation: store, summary: nil, terminals: terminals, workspace: nil, panel: nil,
      changedFilesRevision: { 0 }, navigation: SessionCommandActions(),
      opener: ExternalURLOpener { _ in true }, openSession: { _ in }, retry: {},
      modeRoute: route, failureList: ConversationFailures(), forkFlow: ForkFlow(),
      livenessSheets: SessionLivenessSheets())
  }

  @Test("Only an empty Claude prompt with a matching queue can advance the legacy terminal")
  func legacyQueueHint() {
    let rows = [HarnessQueueItem(id: "receipt", text: "follow up", action: nil)]
    let pending =
      "❯ first\n\n❯ follow up\n  ctrl+x ctrl+s to send now\n\n───\n❯ \u{1b}[2mPress up to edit queued messages\u{1b}[0m\n───\n"
    #expect(ClaudeTerminalQueue(screen: pending, pending: rows).canSubmit)
    for input in [
      "Press up to edit queued messages", "Press up …",
      "\u{1b}[38;2;1;2;3mPress up …", "\u{1b}[2mPress up\u{1b}[22m …",
    ] {
      let draft = pending.replacingOccurrences(
        of: "\u{1b}[2mPress up to edit queued messages", with: input)
      let queue = ClaudeTerminalQueue(screen: draft, pending: rows)
      #expect(queue.ids == ["receipt"] && !queue.canSubmit)
    }
    #expect(
      !ClaudeTerminalQueue(
        screen: pending.replacingOccurrences(
          of: "Press up to edit queued messages", with: "my draft"), pending: rows
      ).canSubmit)
    #expect(
      !ClaudeTerminalQueue(
        screen: pending.replacingOccurrences(of: "follow up", with: "different"), pending: rows
      ).canSubmit)
    #expect(
      !ClaudeTerminalQueue(
        screen: pending.replacingOccurrences(of: "ctrl+x ctrl+s", with: "ctrl+g"), pending: rows
      ).canSubmit)
  }

  @Test("A narrow Claude terminal can wrap a queued filename inside a word")
  func wrappedLegacyQueue() {
    let path = "docs/QuarterlyForecastReview.swift"
    let rows = [
      HarnessQueueItem(id: "first", text: "review", action: nil),
      HarnessQueueItem(id: "second", text: "please open \(path) before review", action: nil),
    ]
    let screen = """
      ❯ review
      ❯ please open
        docs/QuarterlyForecast
        Review.swift before review
        ctrl+x ctrl+s to send now

      ────────────────────────────
      ❯ \u{1b}[7mP\u{1b}[0m\u{1b}[2mress up to edit queued
        messages\u{1b}[0m
      ────────────────────────────
      """
    let queue = ClaudeTerminalQueue(screen: screen, pending: rows)
    #expect(queue.ids == ["first", "second"] && queue.canSubmit)
    let wrappedHint = screen.replacingOccurrences(of: "to send now", with: "to send\n  now")
    #expect(ClaudeTerminalQueue(screen: wrappedHint, pending: rows) == queue)
    let threeLines = screen.replacingOccurrences(
      of: "ctrl+x ctrl+s to send now", with: "ctrl+x\n  ctrl+s to\n  send now\n\n✶ Working…")
    #expect(ClaudeTerminalQueue(screen: threeLines, pending: rows) == queue)
    let stale = screen.replacingOccurrences(
      of: "send now", with: "send now\n❯ a later prompt")
    let staleQueue = ClaudeTerminalQueue(screen: stale, pending: rows)
    #expect(staleQueue.ids.isEmpty && !staleQueue.canSubmit)
    let clippedEditor = wrappedHint.replacingOccurrences(
      of: "queued\n  messages", with: "queu…")
    let clipped = ClaudeTerminalQueue(screen: clippedEditor, pending: rows)
    #expect(clipped == queue)
    for other in ["Review.swift before reviews", "Review.swift beforereview"] {
      let different = screen.replacingOccurrences(of: "Review.swift before review", with: other)
      #expect(!ClaudeTerminalQueue(screen: different, pending: rows).canSubmit)
    }
    for suffix in ["─", "──", "────", "────\n────"] {
      let border = String(repeating: "─", count: 28)
      let wrapped = screen.replacingOccurrences(of: border, with: border + "\n" + suffix)
      #expect(ClaudeTerminalQueue(screen: wrapped, pending: rows) == queue)
      let draft = wrapped.replacingOccurrences(of: "  messages", with: "  messages and my draft")
      #expect(!ClaudeTerminalQueue(screen: draft, pending: rows).canSubmit)
      let partial = wrapped + "\n────"
      #expect(!ClaudeTerminalQueue(screen: partial, pending: rows).canSubmit)
    }
    let occupied = screen.replacingOccurrences(of: "  messages", with: "  messages and my draft")
    #expect(!ClaudeTerminalQueue(screen: occupied, pending: rows).canSubmit)
  }

  @Test("An open composer discovers native timing when a turn starts and follows later changes")
  func runningSubmissionModes() async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a/native_submission_modes"
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"session_event_types":["queue_message","steer_message"]}"#
      ))
    server.route(path, .json(#"{"acknowledged_by":"harness","modes":[]}"#))
    let wired = try await wired(server)
    let screen = OffscreenWindow(wired.container.makeView(in: .init()), width: 900, height: 650)
    defer { screen.close() }
    let composer = wired.store.composer
    try await settle(screen, until: "the idle capability read") {
      composer.nativeSubmissionModes != nil
    }
    #expect(!composer.supportsBusyQueue)
    let idleReads = server.requests("GET", path).count
    server.route(path, .json(#"{"acknowledged_by":"harness","modes":["queue","steer"]}"#))
    var header = try #require(wired.store.header)
    header.status = .running
    wired.store.apply(
      revision: 2, change: TranscriptChange(rows: [], header: header, sections: nil))
    try await settle(screen, until: "native queue and steer on the same mounted composer") {
      composer.supportsBusyQueue && composer.supportsSteering
    }
    #expect(server.requests("GET", path).count > idleReads)
    server.route(path, .json(#"{"acknowledged_by":"harness","modes":["queue"]}"#))
    try await settle(screen, until: "the native queue changed", timeout: .seconds(10)) {
      composer.supportsBusyQueue && !composer.supportsSteering
    }
  }

  @Test("An idle chat recovers its queued input when the connection returns")
  func idleQueueAfterReconnect() async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a/native_queue"
    server.route(path, .json("{}", status: 503))
    let wired = try await wired(
      server, settings: ConversationFixtures.settings(harness: "claude-native"))
    let health = ConnectionHealth()
    var chat = wired.container
    chat.connectionHealth = health
    let screen = OffscreenWindow(chat.makeView(), width: 520, height: 650)
    defer { screen.close() }
    try await settle(screen, until: "the failed queue read") {
      wired.store.composer.nativeQueueIsStale
    }
    _ = health.observe(server: "https://example.com", signal: .disrupted(.offline))
    server.route(
      path,
      .json(
        #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"one","text":"follow up"}]}"#))
    _ = health.observe(server: "https://example.com", signal: .reachable)
    try await settle(screen, until: "the recovered queue", timeout: .seconds(3)) {
      wired.store.composer.nativeQueue?.items.first?.id == "one"
    }
    #expect(!wired.store.isRunning)
    try await settle(screen, untilShowing: "follow up")
  }

  @Test(
    "Returning to Chat discovers input queued while the chat was hidden", arguments: [false, true])
  func queueOnReturn(toHiddenTab: Bool) async throws {
    let server = threeSessionServer()
    let path = "/v1/sessions/conv_a/native_queue"
    server.route(path, .json(#"{"acknowledged_by":"harness","scope":"all","items":[]}"#))
    let wired = try await wired(
      server, settings: ConversationFixtures.settings(harness: "claude-native"))
    let terminals = TerminalStore(
      terminals: SessionTerminalsStore(sessionID: "conv_a", core: wired.store.core))
    terminals.terminals.apply(terminals: [], harness: .startingUp)
    let route = ConversationModeRoute()
    let chat = terminalPage(wired.store, terminals: terminals, route: route)
    route.mode = .chat
    var context = NativeViewContext()
    let mounted = chat.makeView(in: context)
    let screen = OffscreenWindow(mounted, width: 520, height: 650)
    defer { screen.close() }
    try await settle(screen, until: "the initial queue read") {
      wired.store.composer.nativeQueue != nil
    }
    let initialReads = server.requests("GET", path).count
    if toHiddenTab {
      context.isTabContentHidden = true
      chat.update(mounted, in: context)
    } else {
      route.mode = .terminal
    }
    try await pause(screen)
    server.route(
      path,
      .json(
        #"{"acknowledged_by":"harness","scope":"all","items":[{"id":"two","text":"from the terminal"}]}"#
      ))
    #expect(server.requests("GET", path).count == initialReads)
    if toHiddenTab {
      context.isTabContentHidden = false
      chat.update(mounted, in: context)
    } else {
      route.mode = .chat
    }
    try await settle(screen, untilShowing: "from the terminal", timeout: .seconds(2))
  }

  @Test("The agent's name, tools and policies reach the page once read")
  func agentDetails() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/agents/ag_claude", .json(#"{"name":"Helper","mcp_servers":[{"name":"docs"}]}"#))
    server.route("/v1/sessions/conv_a/policies", .json(#"{"data":[{"name":"no-rm"}]}"#))
    let wired = try await wired(server)
    #expect(wired.container.state.agentInfo == nil)
    await wired.store.loadAgentInfo(agentID: "ag_claude")
    let info = try #require(wired.container.state.agentInfo)
    #expect(info.name == "Helper")
    #expect(info.tools == ["docs"])
    #expect(info.policies == ["no-rm"])
  }

  @Test("A form's answers are checked by the core: a title over its limit says so and isn't sent")
  func formAnswersAreValidated() async throws {
    let server = formRequestServer()
    let connection = try await storeWithFormRequest(server)
    let page = ConversationContainer(
      conversation: try #require(connection.conversations["conv_a"]),
      summary: connection.sessionList.session("conv_a"), terminals: nil, workspace: nil,
      panel: nil, changedFilesRevision: { 0 }, navigation: SessionCommandActions(),
      opener: ExternalURLOpener { _ in true }, openSession: { _ in }, retry: {},
      server: connection.connectedServer, failureList: ConversationFailures(),
      forkFlow: ForkFlow(), livenessSheets: SessionLivenessSheets())
    let screen = OffscreenWindow(page.makeView(in: .init()), width: 1000, height: 700)
    defer { screen.close() }
    // The request shows in the transcript's last row.
    try await answerFormRequest(
      on: screen, server: server, submitID: "decision-form-submit-req")
  }

  @Test("A save panel that couldn't write the transcript says why; a saved file says nothing")
  func savingFinishes() async throws {
    struct DiskFull: LocalizedError {
      var errorDescription: String? { "The disk is full." }
    }
    let wired = try await wired()
    let file = FileManager.default.temporaryDirectory.appending(path: "t.jsonl")
    wired.container.exportFinished(.success(file))
    #expect(wired.container.failures.isEmpty)
    wired.container.exportFinished(.failure(DiskFull()))
    #expect(wired.container.failures == ["Could not save the transcript: The disk is full."])
  }

  @Test("A session's terminal shows the agent's surface once it's ready")
  func harnessReady() async throws {
    let session = try await signedInSession(threeSessionServer())
    session.open("conv_a")
    let store = try #require(session.connection.conversations["conv_a"])
    store.apply(
      revision: 1,
      change: TranscriptChange(rows: [], header: ConversationFixtures.header(), sections: []))
    let terminals = try #require(session.terminalStores["conv_a"])
    let row = terminalRow()
    terminals.terminals.apply(terminals: [row], harness: .ready(terminal: row.terminal))

    let page = OffscreenWindow(
      terminalPage(store, terminals: terminals).makeView(in: .init()), width: 900, height: 600)
    defer { page.close() }
    try await settle(page, until: "the surface") { showsSurface(page) }
  }

  @Test("Share offers the session's link once it has a store, unless it's turned off")
  func sharing() async throws {
    let wired = try await wired()
    #expect(wired.container.share(over: nil) == nil)
    let store = ShareStore(core: wired.store.core, sessionID: "conv_a")
    #expect(
      wired.container.share(over: store)?.state.link?.absoluteString.contains("conv_a") == true)
    var hidden = wired.container
    hidden.offersShare = false
    #expect(hidden.share(over: store) == nil)
  }

  @Test("A terminal that can't start says why")
  func harnessFailed() throws {
    let screen = OffscreenWindow(
      ConversationHarnessTerminal(surface: nil, harness: nil, error: .surfaceCreationFailed)
        .makeView(in: .init()), width: 500, height: 400)
    defer { screen.close() }
    #expect(try screen.shows(String(describing: GhosttyError.surfaceCreationFailed)))
  }

  private func showsSurface<Content>(_ screen: OffscreenWindow<Content>) -> Bool {
    screen.allViews.contains { String(describing: type(of: $0)).contains("Surface") }
  }
}
