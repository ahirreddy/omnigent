import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// Answers the reads behind the harness list, with one built-in agent to switch to.
func offerHarnesses(_ server: RouteServer) {
  server.route(
    "/v1/hosts",
    .json(
      #"{"hosts":[{"host_id":"demo-host","name":"Host","status":"online","configured_harnesses":{"claude-native":true}}]}"#
    ))
  server.route(
    "/v1/agents",
    .json(
      #"{"data":[{"id":"target","name":"Claude","harness":"claude-native","builtin":true}],"has_more":false}"#
    ))
}

/// Composer setting guards, slash-command setting changes, Smart Routing, and harness switching.
@MainActor
@Suite("Composer settings", .timeLimit(.minutes(1)))
struct ComposerConfigurationTests {
  private let path = "/v1/sessions/conv_a"

  private func loaded(_ fields: String = codexFields) async throws -> LiveComposer {
    let live = try await LiveComposer(fields: fields)
    offerHarnesses(live.server)
    await live.composer.loadConfiguration()
    return live
  }

  private func patches(_ live: LiveComposer) throws -> [[String: Any]] {
    try live.server.requests(to: path, method: "PATCH").map { try live.server.body(of: $0) }
  }

  @Test("A pick while Smart Routing is on turns routing off first; a refusal stops the pick")
  func smartRouting() async throws {
    let live = try await loaded()
    let composer = live.composer
    let routed = codexFields + #","cost_control_mode_override":"on""#
    live.server.route(path, method: "PATCH", snapshot(routed))
    await composer.setSmartRouting(true)
    #expect(composer.isSmartRoutingOn)
    live.server.route(path, method: "GET", snapshot(routed))
    try await live.settle()

    live.server.fail(path, method: "PATCH")
    let writes = try patches(live).count
    await composer.selectModel("sample-fast")
    #expect(composer.configurationError != nil)
    #expect(try patches(live).count == writes + 1, "only the routing write was tried")
    try await live.settle()
    await composer.selectEffort("low")
    #expect(try patches(live).count == writes + 2)
    #expect(composer.isSmartRoutingOn)
  }

  @Test("Switching harness keeps the session; a refusal stays on the old one")
  func switchesHarness() async throws {
    let live = try await loaded()
    let composer = live.composer
    await composer.switchHarness(to: "target")
    #expect(composer.configurationError != nil)
    #expect(composer.configuration?.harness == "codex-native")
    try await live.settle()

    let switched = snapshot(
      claudeFields("default").replacingOccurrences(
        of: #""agent_id":"claude""#, with: #""agent_id":"target-clone""#))
    live.server.route("/v1/sessions/conv_a/switch-agent", method: "POST", switched)
    let gate = live.server.hold("/v1/sessions/conv_a/switch-agent", method: "POST")
    let switching = Task { await composer.switchHarness(to: "target") }
    try await eventually("the switch") { gate.arrivals == 1 }
    #expect(composer.isApplyingConfiguration)
    live.server.route(path, method: "GET", switched)
    gate.release()
    await switching.value
    #expect(
      composer.configurationError == nil, "\(String(describing: composer.configurationError))")
    #expect(composer.configuration?.harness == "claude-native")
    #expect(!composer.isApplyingConfiguration)
  }
}

// MARK: - ConfigurationChoiceTests

/// A model, effort or approval mode between the choice and the server's answer.
@MainActor
@Suite("Settings show at once", .timeLimit(.minutes(1)))
struct ConfigurationChoiceTests {
  private let path = "/v1/sessions/conv_a"

  private func loaded(_ fields: String) async throws -> LiveComposer {
    let live = try await LiveComposer(fields: fields)
    offerHarnesses(live.server)
    await live.composer.loadConfiguration()
    return live
  }

  /// The Codex session after choosing `model` and `effort`.
  private func codex(model: String, effort: String) -> String {
    codexFields
      .replacingOccurrences(
        of: #""model_override":"sample-balanced""#, with: #""model_override":"\#(model)""#
      )
      .replacingOccurrences(
        of: #""reasoning_effort":"high""#, with: #""reasoning_effort":"\#(effort)""#)
  }

  @Test("A model and an effort show while the server is asked, and stay when it agrees")
  func shownWhileAsked() async throws {
    let live = try await loaded(codexFields)
    let composer = live.composer
    let fast = codex(model: "sample-fast", effort: "high")
    live.server.route(path, method: "PATCH", snapshot(fast))
    let modelPatch = live.server.hold(path, method: "PATCH")
    let model = Task { await composer.selectModel("sample-fast") }
    try await eventually("the model to reach the server") { modelPatch.arrivals == 1 }
    #expect(composer.configuration?.modelOverride == "sample-fast")
    #expect(composer.configuration?.effort == "high")
    #expect(composer.isApplyingConfiguration)
    modelPatch.release()
    await model.value
    #expect(composer.configuration?.modelOverride == "sample-fast")
    #expect(composer.configurationError == nil)
    live.server.route(path, method: "GET", snapshot(fast))
    try await live.settle()

    live.server.route(path, method: "PATCH", snapshot(codex(model: "sample-fast", effort: "low")))
    let effortPatch = live.server.hold(path, method: "PATCH")
    let effort = Task { await composer.selectEffort("low") }
    try await eventually("the effort to reach the server") { effortPatch.arrivals == 1 }
    #expect(composer.configuration?.effort == "low")
    effortPatch.release()
    await effort.value
    #expect(composer.configuration?.effort == "low")
    #expect(composer.configuration?.modelOverride == "sample-fast")
    #expect(composer.configurationError == nil)
    #expect(!composer.isApplyingConfiguration)
  }

  @Test("A configuration read for the previous terminal cannot restore its picker after a switch")
  func staleReadAfterSwitch() async throws {
    let live = try await loaded(codexFields)
    let gate = live.server.hold(path, method: "GET")
    let refresh = Task { await live.composer.loadConfiguration() }
    try await eventually("the configuration read to start") { gate.arrivals > 0 }
    var switched = try #require(live.conversation.header)
    switched.settings?.harness = "claude-native"
    switched.settings?.wrapper = "claude-code-native-ui"
    live.conversation.apply(revision: 2, change: .init(rows: [], header: switched, sections: nil))
    gate.release()
    await refresh.value
    #expect(live.composer.configuration == nil)
    #expect(live.composer.approvalModeMenu == nil)
    #expect(live.composer.configurationRevision == 1)
  }

  @Test("A refused model goes back to the server's value with the reason, and is sent once")
  func refusedModel() async throws {
    let live = try await loaded(codexFields)
    let composer = live.composer
    live.server.fail(path, method: "PATCH")
    let patch = live.server.hold(path, method: "PATCH")
    let change = Task { await composer.selectModel("sample-fast") }
    try await eventually("the model to reach the server") { patch.arrivals == 1 }
    #expect(composer.configuration?.modelOverride == "sample-fast")
    // What the harness reports meanwhile is not part of the change, so it stays.
    composer.harnessReported(mode: "plan")
    patch.release()
    await change.value
    #expect(composer.configuration?.modelOverride == "sample-balanced")
    #expect(composer.configuration?.effort == "high")
    #expect(composer.configuration?.approvalMode == "plan")
    #expect(composer.configurationError != nil)
    #expect(!composer.isApplyingConfiguration)
    try await live.settle()
    #expect(live.server.requests(to: path, method: "PATCH").count == 1)

    await composer.selectEffort("low")
    #expect(composer.configuration?.effort == "high")
    #expect(composer.configurationError != nil)
  }

  @Test("An approval mode shows while the server is asked; a refusal shows the session's mode")
  func approvalMode() async throws {
    let live = try await loaded(claudeFields("default"))
    let composer = live.composer
    let accepting = snapshot(claudeFields("acceptEdits"))
    live.server.route(path, method: "PATCH", accepting)
    let accepted = live.server.hold(path, method: "PATCH")
    let change = Task { await composer.selectApprovalMode("acceptEdits") }
    try await eventually("the mode to reach the server") { accepted.arrivals == 1 }
    #expect(composer.configuration?.approvalMode == "acceptEdits")
    #expect(composer.approvalModeMenu?.selected == "acceptEdits")
    accepted.release()
    await change.value
    #expect(composer.configuration?.approvalMode == "acceptEdits")
    #expect(composer.configurationError == nil)
    live.server.route(path, method: "GET", accepting)
    try await live.settle()

    live.server.fail(path, method: "PATCH")
    let refused = live.server.hold(path, method: "PATCH")
    let retry = Task { await composer.selectApprovalMode("plan") }
    try await eventually("the mode to reach the server") { refused.arrivals == 1 }
    #expect(composer.approvalModeMenu?.selected == "plan")
    // The mode goes back before the session's own mode has been read again.
    let reread = live.server.hold(path, method: "GET")
    refused.release()
    try await eventually("the mode to go back") {
      composer.configuration?.approvalMode == "acceptEdits"
    }
    #expect(composer.isApplyingConfiguration)
    reread.release()
    await retry.value
    #expect(composer.approvalModeMenu?.selected == "acceptEdits")
    #expect(composer.configurationError != nil)
    #expect(live.server.requests(to: path, method: "PATCH").count == 2)
  }
}

// MARK: - ConfigurationSnapshotRecoveryTests

@MainActor
@Suite("Composer configuration reads", .timeLimit(.minutes(1)))
struct ConfigurationSnapshotRecoveryTests {
  private let path = "/v1/sessions/conv_a"

  private func crossRead(_ live: LiveComposer, update: Int) async throws {
    let title = "List update \(update)"
    let status = update.isMultiple(of: 2) ? "running" : "idle"
    live.server.route(
      "/v1/sessions",
      .json(
        #"""
        {"object":"list","data":[{"id":"conv_a","title":"\#(title)","status":"\#(status)","created_at":1}],"has_more":false}
        """#))
    live.store.refreshSessions()
    try await eventually("the list to advance the configuration epoch") {
      live.store.sessionList.sessionWithoutActivity("conv_a")?.title == title
    }
  }

  @Test("A cold composer retries a snapshot crossed by a session-list update")
  func crossedRead() async throws {
    let live = try await LiveComposer(fields: claudeFields("plan"))
    offerHarnesses(live.server)
    let gate = live.server.hold(path, method: "GET")
    let loading = Task { await live.composer.loadConfiguration() }
    try await eventually("the configuration GET to reach the server") { gate.arrivals > 0 }
    try await crossRead(live, update: 0)
    gate.release()
    await loading.value
    #expect(live.composer.configurationError == nil)
    #expect(live.composer.approvalModeMenu?.selected == "plan")
  }

  @Test(
    "Two readers follow repeated changes through the catalog and share the latest Codex settings")
  func sharedRecovery() async throws {
    let fields = codexFields.replacingOccurrences(
      of: #""omnigent.wrapper":"codex-native-ui""#,
      with:
        #""omnigent.wrapper":"codex-native-ui","omnigent.codex_native.approval_mode":"full-access""#
    )
    let live = try await LiveComposer(fields: fields)
    offerHarnesses(live.server)
    var gate = live.server.hold(path, method: "GET")
    let first = Task { await live.composer.loadConfiguration() }
    let second = Task { await live.composer.loadConfiguration() }
    for update in 0..<4 {
      try await eventually("the next shared GET to arrive") { gate.arrivals > 0 }
      #expect(gate.arrivals == 1)
      // Let the initial snapshot settle, then cross the catalog's own session GET.
      if update != 2 { try await crossRead(live, update: min(update, 2)) }
      let next = live.server.hold(path, method: "GET")
      gate.release()
      gate = next
    }
    gate.release()
    await first.value
    await second.value
    #expect(live.composer.configurationError == nil)
    #expect(live.composer.approvalModeMenu?.selected == "full-access")
    #expect(!live.composer.harnessOptions.isEmpty)
    #expect(live.server.requests(to: path, method: "PATCH").isEmpty)
  }
}

// MARK: - ConfigurationSpinnerTests

/// The configuration menu's spinner follows ``ComposerStore/isApplyingConfiguration``. The small
/// circle beside the approval chip is the context ring, not this spinner.
@MainActor
@Suite("The configuration spinner can't stick", .serialized)
struct ConfigurationSpinnerTests {
  @Test("a change cancelled while in flight ends the spinner too")
  func cancellationEndsTheSpinner() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let composer = conversation.composer
    await composer.loadConfiguration()
    let change = Task { await composer.selectEffort("low") }
    change.cancel()
    await change.value
    #expect(!composer.isApplyingConfiguration)
  }
}

// MARK: - ReportedApprovalModeTests

@MainActor
@Suite("The approval chip follows the mode the harness reports", .serialized)
struct ReportedApprovalModeTests {
  private func section(_ id: String, mode: String) -> EventSection {
    let detail = DetailSection(id: "mode", title: "Mode", text: mode, isCode: false)
    return EventSection(
      id: id, title: id, summary: mode, details: [detail], sessionId: nil)
  }

  private func configuration(mode: String?) -> SessionConfiguration {
    SessionConfiguration(
      agentId: "agent", harness: "codex-native", wrapper: "codex-native-ui", modelOverride: nil,
      baseModel: nil, effort: nil, modelReported: true, effortReported: true, models: [],
      hostId: "host", hostOnline: true, runnerOnline: true, runnerBound: true, hostResumable: nil,
      parentId: nil, routingMode: nil, approvalMode: mode)
  }

  private func change(_ sections: [EventSection]) -> TranscriptChange {
    TranscriptChange(rows: [], header: nil, sections: sections)
  }

  @Test("a session that never switched shows the reported mode once it arrives")
  func reportedModeSelectsTheChip() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let composer = conversation.composer
    composer.configuration = configuration(mode: nil)
    #expect(composer.approvalModeMenu?.selected == nil)

    conversation.apply(revision: 90, change: change([section("approval", mode: "approve-for-me")]))
    #expect(composer.approvalModeMenu?.selected == "approve-for-me")
  }

  @Test("a chip switch isn't undone by an unrelated section update carrying the old report")
  func aStaleReportDoesNotUndoASwitch() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let composer = conversation.composer
    composer.configuration = configuration(mode: nil)
    let reported = section("approval", mode: "approve-for-me")
    conversation.apply(revision: 90, change: change([reported]))

    composer.configuration = configuration(mode: "full-access")
    let other = EventSection(id: "status", title: "S", summary: "s", details: [], sessionId: nil)
    conversation.apply(revision: 91, change: change([reported, other]))
    #expect(composer.approvalModeMenu?.selected == "full-access")
  }

  @Test("a configuration read without a label keeps the mode the stream reported")
  func aLabellessReadKeepsTheReport() async throws {
    let gate = EventsGate()
    let (connection, conversation) = try await LiveConversationFixture.connected(gate)
    defer { connection.closeConversation(liveSessionID) }
    let composer = conversation.composer

    // Reported before the first read, while the composer has no configuration yet.
    conversation.apply(revision: 90, change: change([section("permission", mode: "acceptEdits")]))
    #expect(composer.configuration == nil)
    await composer.loadConfiguration()
    #expect(composer.configuration?.approvalMode == "acceptEdits")
  }
}
