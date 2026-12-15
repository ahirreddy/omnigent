import AppKit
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

  @Test("Pausing a goal asks the server and shows what it answered")
  func pausingAGoal() async throws {
    let server = server()
    server.route(
      "/v1/sessions/conv/codex_goal/status", method: "PATCH",
      .json(goal.replacingOccurrences(of: #""status":"active""#, with: #""status":"paused""#)))
    let store = try await codexStore(server)
    let actions = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: {}, report: { _ in })
    actions.setActive?(false)
    try await eventually("the pause") { store.tools.goal?.status == "paused" }
    #expect(server.requests("PATCH", "/v1/sessions/conv/codex_goal/status").count == 1)
  }

  @Test("A goal that can't be cleared stays open and says why")
  func clearFails() async throws {
    let server = server()
    server.route(
      "/v1/sessions/conv/codex_goal", method: "DELETE", .json(#"{"detail":"no"}"#, status: 500))
    let store = try await codexStore(server)
    final class Dismissed { var count = 0 }
    let dismissed = Dismissed()
    let actions = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: { dismissed.count += 1 }, report: { _ in })
    actions.clear?()
    try await eventually("the failure") { store.tools.lastError != nil }
    #expect(dismissed.count < 1)
  }

  @Test("The goal sheet opens from its presenter")
  func presenter() async throws {
    let store = try await codexStore(server())
    let view = NSView()
    let screen = OffscreenWindow(view, width: 500, height: 400)
    defer { screen.close() }
    let presenter = SessionGoalPresenter(
      conversation: store, summary: nil,
      isPresented: .constant(true), report: { _ in })
    let observation = SessionGoalObservation()
    observation.update(presenter, in: NativeViewContext(view: view))
    defer { observation.stop() }
    try await settle(screen, until: "the goal to be read") { store.tools.isGoalLoaded }
    try await pause(screen)
    #expect(try screen.shownText().contains { $0.localizedCaseInsensitiveContains("goal") })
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

  @Test("A hidden legacy Codex tab reads when it becomes visible and rereads on return")
  func visibleLegacyGoal() async throws {
    let server = server()
    let store = try await codexStore(server)
    let place = Place()
    place.hidden = true
    let screen = OffscreenWindow(GoalHost(store: store, place: place), width: 400, height: 300)
    defer { screen.close() }
    try await pause(screen)
    let path = "/v1/sessions/conv/codex_goal"
    #expect(server.requests("GET", path).isEmpty)
    place.hidden = false
    try await settle(screen, until: "the first visible read") { store.tools.isGoalLoaded }
    place.hidden = true
    try await pause(screen)
    server.route(path, method: "GET", .json(goal))
    place.hidden = false
    try await settle(screen, until: "the native terminal's goal") {
      store.tools.goal?.objective == "Ship it"
    }
    try await settle(screen, untilShowing: "Ship it")
    #expect(server.requests("GET", path).count == 2)
    _ = place.health.observe(server: "https://example.com", signal: .disrupted(.offline))
    try await pause(screen)
    #expect(try screen.shows("Ship it"))
    server.route(path, method: "GET", .json(#"{"available":true,"goal":null}"#))
    _ = place.health.observe(server: "https://example.com", signal: .reachable)
    try await settle(screen, until: "the recovered server's clear") { store.tools.goal == nil }
    try await settle(screen, untilShowing: "No goal")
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
}

extension ChildTabsTests {
  @Test("Claude Clear preserves a draft and sends only the native /goal clear command")
  func clearCommand() async throws {
    let window = try await window(
      labels: #"{"omnigent.wrapper":"claude-code-native-ui"}"#, harness: "claude-native")
    let store = window.conversation
    let server = window.server
    let path = "/v1/sessions/conv_a/events"
    var errors: [String] = []
    let actions = SessionToolsAdapter.goalActions(
      store, summary: nil, dismiss: {}, report: { errors.append($0) })
    let clear = try #require(actions.clear)
    #expect(actions.setActive == nil)
    store.composer.text = "draft"
    clear()
    #expect(store.composer.text == "draft")
    #expect(errors.count == 1)
    #expect(server.requests("POST", path).isEmpty)
    store.composer.text = ""
    clear()
    try await eventually("the clear command") { !server.requests("POST", path).isEmpty }
    let event = try #require(try server.posted(path).first)
    let data = try #require(event["data"] as? [String: Any])
    let content = try #require(data["content"] as? [[String: Any]])
    #expect(content.first?["text"] as? String == "/goal clear")
    #expect(server.requests("DELETE", "/v1/sessions/conv_a/codex_goal").isEmpty)
  }
}

extension GoalAndPlanActionsTests {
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
