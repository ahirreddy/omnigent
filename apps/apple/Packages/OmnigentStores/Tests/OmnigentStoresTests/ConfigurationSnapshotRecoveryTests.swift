import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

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

  @Test("A failed read is reported once and a later explicit read can recover")
  func refusedRead() async throws {
    let live = try await LiveComposer(fields: claudeFields("plan"))
    offerHarnesses(live.server)
    let before = live.server.requests(to: path, method: "GET").count
    live.server.fail(path, method: "GET", status: 403)
    await live.composer.loadConfiguration()
    #expect(live.composer.configurationError != nil)
    #expect(live.composer.approvalModeMenu == nil)
    #expect(live.server.requests(to: path, method: "GET").count == before + 1)
    live.server.route(path, method: "GET", snapshot(claudeFields("plan")))
    await live.composer.loadConfiguration()
    #expect(live.composer.configurationError == nil)
    #expect(live.composer.approvalModeMenu?.selected == "plan")
  }

  @Test(
    "Replacing the selected store cancels the obsolete reader even at the same harness revision")
  func replacement() async throws {
    let first = try await LiveComposer(fields: claudeFields("plan"))
    let second = try await LiveComposer(fields: claudeFields("default"))
    offerHarnesses(second.server)
    #expect(first.composer.configurationLoadID != second.composer.configurationLoadID)
    let gate = first.server.hold(path, method: "GET")
    let loading = Task { await first.composer.loadConfiguration() }
    try await eventually("the former session to enter its GET") { gate.arrivals > 0 }
    try await crossRead(first, update: 0)
    loading.cancel()
    gate.release()
    await second.composer.loadConfiguration()
    await loading.value
    #expect(first.composer.configurationError == nil)
    #expect(first.composer.approvalModeMenu == nil)
    #expect(second.composer.approvalModeMenu?.selected == "default")
  }
}
