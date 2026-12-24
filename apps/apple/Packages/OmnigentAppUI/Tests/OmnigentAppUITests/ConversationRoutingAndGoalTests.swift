import AppKit
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Synchronization
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

// MARK: - Mode Routes

@MainActor
struct ConversationModeRouteTests {
  @Test func withTabsTheWindowKeepsTheMode() {
    let groups = SessionTabGroups()
    let route = ConversationModeRoute()
    route.remembered = groups.viewChoice("s")
    #expect(route.mode == .chat)
    route.mode = .terminal
    #expect(route.mode == .terminal)
    #expect(groups.viewMode("s") == .terminal)
    #expect(groups.viewMode("other") == .chat)

    // Another view of the same chat (rebuilt after its tab was let go) shows the same mode.
    let rebuilt = ConversationModeRoute()
    rebuilt.remembered = groups.viewChoice("s")
    #expect(rebuilt.mode == .terminal)
    rebuilt.mode = .chat
    #expect(route.mode == .chat)
  }

  @Test func modeBindingUsesTheWindowsChoice() {
    let groups = SessionTabGroups()
    let route = ConversationModeRoute()
    let binding = route.mode(groups.viewChoice("s"), .constant(route))
    binding.value = .terminal
    #expect(binding.value == .terminal)
    #expect(groups.viewMode("s") == .terminal)

    // Without tabs the route keeps the mode itself.
    let alone = ConversationModeRoute()
    let own = alone.mode(nil, .constant(alone))
    own.value = .terminal
    #expect(own.value == .terminal)
  }

  @Test func panelFollowsTheDefaultUntilTheChatChooses() {
    let route = ConversationPanelRoute()
    let shown = route.isShown(default: .open, isSheet: false, .constant(route))
    #expect(shown.value)
    // A sheet (compact width) starts closed.
    #expect(!route.isShown(default: .open, isSheet: true, .constant(route)).value)
    route.isShown = true
    #expect(route.choice == .open)
    #expect(route.isShown(default: .collapsed, isSheet: true, .constant(route)).value)
    route.isShown = false
    #expect(route.choice == .collapsed)
    #expect(!route.isShown(default: .open, isSheet: false, .constant(route)).value)

    // A presentation syncing its binding writes what shows already: no choice is made.
    let untouched = ConversationPanelRoute()
    untouched.isShown = false
    #expect(untouched.choice == nil)
  }

  @Test func panelRestoresVisibilityAndWidthPerSessionAndAccount() throws {
    let defaults = try scratchDefaults()
    func panel(_ id: String, viewer: String = "viewer", server: String = "https://example.com")
      -> ConversationPanelRoute
    {
      let route = ConversationPanelRoute()
      route.remember(
        sessionID: id,
        account: .init(server: server, viewerID: viewer, confirmedSingleUser: false),
        defaults: defaults)
      return route
    }

    let first = panel("first")
    #expect(first.choice == nil)
    first.isShown = true
    first.preferredWidth = 730.5
    let second = panel("second")
    second.isShown = true
    second.preferredWidth = 215
    second.isShown = false

    let reopened = panel("first", server: "https://example.com/")
    #expect(reopened.isShown)
    #expect(reopened.preferredWidth == 730.5)
    let hidden = panel("second")
    hidden.startsShown(true)
    #expect(!hidden.isShown)
    #expect(hidden.preferredWidth == 215)
    #expect(panel("first", viewer: "someone-else").preferredWidth == nil)
    #expect(!panel("first", server: "https://other.example.com").isShown)
  }
}

// MARK: - Rows Projection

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

// MARK: - Goal And Plan Actions

/// Goals and Plan mode from the composer's Add menu.
@MainActor
@Suite("Goal and plan actions", .timeLimit(.minutes(1)))
struct GoalAndPlanActionsTests {
  private typealias Fixtures = ConversationFixtures
  private let goal =
    #"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#

  private func codexStore(
    _ server: AppServer, harness: String = "codex-native", wrapper: String = "codex-native-ui"
  ) async throws -> ConversationStore {
    let connection = try await signedInStore(server)
    let store = ConversationStore(sessionID: "conv", core: try #require(connection.core))
    store.apply(
      revision: 1,
      change: TranscriptChange(
        rows: [],
        header: Fixtures.header(
          settings: Fixtures.settings(harness: harness, wrapper: wrapper)),
        sections: [Fixtures.section("collaboration", summary: "Plan")]))
    store.hydrated()
    return store
  }

  private func server() -> AppServer {
    let server = AppServer()
    server.route(
      "/v1/sessions/conv/codex_goal", method: "GET", .json(#"{"available":true,"goal":null}"#))
    server.route("/v1/sessions/conv/codex_goal", method: "PUT", .json(goal))
    server.route(
      "/v1/sessions/conv/codex_goal", method: "DELETE", .json(#"{"cleared":true}"#))
    server.route(
      "/v1/sessions/conv", method: "PATCH",
      .json(#"{"id":"conv","status":"idle","created_at":1,"labels":{}}"#))
    return server
  }

  @Test("Saving a new goal starts it and closes the sheet; Clear ends it and closes it too")
  func managedGoal() async throws {
    let server = server()
    let store = try await codexStore(server)
    final class Dismissed { var count = 0 }
    let dismissed = Dismissed()
    let actions = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: { dismissed.count += 1 }, report: { _ in })
    actions.submit("Ship it", 40000)
    try await eventually("the save") { dismissed.count == 1 }
    #expect(server.requests("PUT", "/v1/sessions/conv/codex_goal").count == 1)
    #expect(store.tools.goal?.objective == "Ship it")
    actions.clear?()
    try await eventually("the clear") { dismissed.count == 2 }
    #expect(store.tools.goal == nil)
  }

  @Observable final class Place {
    var summary = OmnigentCoreFFI.SessionSummary(
      id: "conv", title: "Conversation", preview: "", status: .idle, isReadOnly: false,
      updatedAt: 0, workspace: "", agentName: "", isPinned: false, isArchived: false,
      permissionLevel: nil, failureMessage: nil, canRename: false, canPin: false, canArchive: false)
    var hidden = false
    var selectedStore: ConversationStore?
    let health = ConnectionHealth()
  }

  private final class GoalHost: NativeSlot {
    private let observation = SessionGoalObservation()
    private let changes = NativeObservation()

    init(store: ConversationStore, place: Place) {
      super.init(frame: .zero)
      attachmentDidChange = { [weak self] attached in
        guard let self else { return }
        guard attached else {
          changes.cancel()
          observation.stop()
          return
        }
        changes.observe { [weak self] in
          guard let self else { return }
          let source = place.selectedStore ?? store
          let presenter = SessionGoalPresenter(
            conversation: source, summary: place.summary,
            isPresented: .constant(false), health: place.health, report: { _ in })
          var context = NativeViewContext(view: self)
          context.isTabContentHidden = place.hidden
          context.windowIsActive = true
          observation.update(presenter, in: context)
          content = NSTextField(labelWithString: source.tools.goal?.objective ?? "No goal")
        }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
  }

}
extension GoalAndPlanActionsTests {
  @Test("A native Claude report reaches the mounted chat and sidebar without Codex requests")
  func reportedGoalLifecycle() async throws {
    let server = server()
    let store = try await codexStore(
      server, harness: "claude-native", wrapper: "claude-code-native-ui")
    let place = Place()
    let screen = OffscreenWindow(GoalHost(store: store, place: place), width: 400, height: 300)
    defer { screen.close() }
    let goal = SessionGoal(
      objective: "Ship the fix", status: "active", tokenBudget: nil, tokensUsed: 0,
      timeUsedSeconds: 0, canPause: false, canResume: false)
    place.summary.goalObservation = OmnigentCoreFFI.SessionGoalObservation(
      source: "claude-native", reportedAt: 1, goal: goal)
    try await settle(screen, until: "the reported goal") { store.tools.goal == goal }
    #expect(try screen.shows("Ship the fix"))
    #expect(SidebarAdapter.rowInfo(place.summary, isOwned: true).goal?.objective == goal.objective)
    let sheet = SessionToolsAdapter.goalSheet(store, summary: place.summary)
    #expect(sheet?.goal?.objective == goal.objective)
    #expect(
      SessionToolsAdapter.goalActions(store, summary: place.summary, dismiss: {}, report: { _ in })
        .clear != nil)
    place.summary.goalObservation = OmnigentCoreFFI.SessionGoalObservation(
      source: "claude-native", reportedAt: 2, goal: nil)
    try await settle(screen, until: "the clear") { store.tools.goal == nil }
    #expect(try screen.shows("No goal"))
    #expect(SidebarAdapter.rowInfo(place.summary, isOwned: true).goal == nil)
    #expect(server.requests("GET", "/v1/sessions/conv/codex_goal").isEmpty)

    place.summary.goalObservation = OmnigentCoreFFI.SessionGoalObservation(
      source: "claude-native", reportedAt: 3, goal: goal)
    try await settle(screen, until: "the first account's goal") { store.tools.goal == goal }
    let other = try await codexStore(
      AppServer(), harness: "claude-native", wrapper: "claude-code-native-ui")
    place.summary.goalObservation = nil
    place.selectedStore = other
    try await pause(screen)
    #expect(!other.tools.isGoalLoaded)
    #expect(try screen.shows("No goal"))
    #expect(try !screen.shows("Ship the fix"))
    place.summary.id = "another-session"
    place.summary.goalObservation = OmnigentCoreFFI.SessionGoalObservation(
      source: "claude-native", reportedAt: 4, goal: goal)
    try await pause(screen)
    #expect(!other.tools.isGoalLoaded)
  }

  @Test("An open goal's local clear wins over an old sidebar snapshot until a newer report arrives")
  func openSidebarGoal() async throws {
    let connection = try await signedInStore(server())
    let list = connection.sessionList
    let place = Place()
    let goal = SessionGoal(
      objective: "Check the index", status: "active", tokenBudget: nil, tokensUsed: 0,
      timeUsedSeconds: 0, canPause: true, canResume: false)
    let first = OmnigentCoreFFI.SessionGoalObservation(
      source: "codex-native", reportedAt: 1, goal: goal)
    place.summary.goalObservation = first
    list.apply(.upsert(sessions: [place.summary]))
    let live = SidebarAdapter.live(list)
    let changed = Mutex(false)
    withObservationTracking {
      _ = live.row(place.summary.id, false)
    } onChange: {
      changed.withLock { $0 = true }
    }
    let store = try #require(connection.conversation(place.summary.id))
    #expect(live.row(store.sessionID, false)?.info.goal?.objective == goal.objective)
    store.tools.observeGoal(first)
    #expect(!changed.withLock { $0 }, "Opening the same goal preserves the rendered row")
    await store.tools.clearGoal()
    #expect(changed.withLock { $0 }, "A local clear invalidates the visible row")
    #expect(live.row(store.sessionID, false)?.info.goal == nil)
    place.summary.goalObservation = OmnigentCoreFFI.SessionGoalObservation(
      source: "codex-native", reportedAt: 2, goal: goal)
    list.apply(.upsert(sessions: [place.summary]))
    #expect(live.row(store.sessionID, false)?.info.goal?.objective == goal.objective)
  }

  @Test("Plan mode turns on from the Add menu; a refusal says which way it failed")
  func planMode() async throws {
    let server = server()
    let store = try await codexStore(server)
    final class Reported { var messages: [String] = [] }
    let reported = Reported()
    let routes = SessionToolsAdapter.Routes(
      openSession: { _ in }, openNewSideChat: nil, showPullRequests: {}, showGoal: {},
      report: { reported.messages.append($0) })
    var extras = ComposerExtraActions()
    SessionToolsAdapter.add(to: &extras, store: store, summary: nil, routes: routes)
    let toggle = try #require(extras.togglePlan)
    #expect(extras.isPlanOn)
    #expect(extras.setGoal != nil)
    toggle()
    try await eventually("the write") { !server.requests("PATCH", "/v1/sessions/conv").isEmpty }
    let body = try #require(try server.patched("/v1/sessions/conv").first)
    #expect(body["collaboration_mode"] as? String == "default")
    try await eventually("the store to settle") { !store.tools.isBusy }

    server.route(
      "/v1/sessions/conv", method: "PATCH", .json(#"{"detail":"no"}"#, status: 500))
    toggle()
    try await eventually("the report") { !reported.messages.isEmpty }
    #expect(reported.messages.first?.hasPrefix("Could not exit Plan mode") == true)
  }

  @Test("A new terminal ignores the prior terminal's goal even if an old sidebar page is replayed")
  func switchedGoalOwner() async throws {
    let store = try await codexStore(server())
    var original = try #require(store.header)
    let goal = SessionGoal(
      objective: "Original terminal", status: "active", tokenBudget: nil,
      tokensUsed: 0, timeUsedSeconds: 0, canPause: true, canResume: false)
    let old = OmnigentCoreFFI.SessionGoalObservation(
      source: "codex-native", reportedAt: 2, goal: goal)
    original.goalObservation = old
    store.apply(revision: 2, change: .init(rows: [], header: original, sections: nil))
    #expect(store.tools.goal == goal)
    var next = original
    next.settings = Fixtures.settings(harness: "claude-native", wrapper: "claude-code-native-ui")
    store.apply(revision: 3, change: .init(rows: [], header: next, sections: nil))
    store.tools.observeGoal(old)
    #expect(store.tools.goal == nil)
    #expect(!store.tools.isGoalLoaded)
    let summary = Fixtures.summary(
      store.sessionID,
      configuration: Fixtures.configuration(
        harness: "claude-native", wrapper: "claude-code-native-ui"))
    var staleList = summary
    staleList.goalObservation = old
    #expect(SidebarAdapter.rowInfo(staleList, isOwned: true).goal == nil)
    next.goalObservation = .init(source: "claude-native", reportedAt: 1, goal: goal)
    store.reset(revision: 4, rows: [], header: next, sections: [], decisions: [])
    #expect(
      SessionToolsAdapter.goalSheet(store, summary: staleList)?.goal?.objective == goal.objective)
    #expect(store.tools.lastGoalObservation?.source == "claude-native")
  }
}
