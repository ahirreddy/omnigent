import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

/// The Tasks tab's journal: read when the server keeps one, kept current by pushed entries.
@MainActor
@Suite("Session tasks", .timeLimit(.minutes(1)))
struct SessionTasksStoreTests {
  private let path = "/v1/sessions/conv_a/journal"
  private let info = "/v1/info"

  /// A server whose `/v1/info` says it keeps journals, or not.
  private func infoServer(journals: Bool) -> RouteServer {
    let server = RouteServer()
    let features = journals ? #","session_journal":true,"features":{"workflows":true}"# : ""
    server.route(info, .json(#"{"single_user":true,"accounts_enabled":false\#(features)}"#))
    return server
  }

  @Test(
    "The journal and inspector share one successful capabilities read in either order",
    arguments: [false, true])
  func sharedPanelRead(journalFirst: Bool) async throws {
    let server = infoServer(journals: false)
    let connection = try await connectedStore(server)
    try await eventually("the initial page capabilities") { connection.pages?.offered != nil }
    let panel = try #require(connection.makePanelStore("conv_a"))
    let tasks = try #require(connection.tasks("conv_a", sharingFeaturesWith: panel))
    let before = server.requests(to: info).count
    if journalFirst {
      await tasks.load()
      await panel.loadFeatures()
    } else {
      await panel.loadFeatures()
      await tasks.load()
    }
    #expect(tasks.journal == .unsupported)
    #expect(panel.features?.sessionJournal == false)
    #expect(server.requests(to: info).count == before + 1)
    server.route(info, .json(#"{"session_journal":true,"features":{"workflows":true}}"#))
    server.route(path, page([], last: nil))
    await tasks.retry()
    #expect(tasks.entries.isEmpty && tasks.journal == .loaded([]))
    #expect(panel.features?.sessionJournal == true)
    #expect(server.requests(to: info).count == before + 2)
    server.route(info, .json("{}", status: 503))
    await tasks.retry()
    #expect(panel.features?.sessionJournal == true)
    server.route(info, .json(#"{"session_journal":false}"#))
    await panel.loadFeatures()
    #expect(panel.features?.sessionJournal == false)
  }

  @Test("An old journal read and a failed handoff cannot populate an inspector")
  func failedAndExpiredRead() async throws {
    let server = infoServer(journals: false)
    let connection = try await connectedStore(server)
    try await eventually("the initial page capabilities") { connection.pages?.offered != nil }
    let panel = try #require(connection.makePanelStore("conv_a"))
    let tasks = try #require(connection.tasks("conv_a", sharingFeaturesWith: panel))
    await tasks.load()
    panel.featuresReadAt = .now - .seconds(31)
    server.route(info, .json("{}", status: 503))
    await panel.loadFeatures()
    #expect(panel.featuresError != nil)
    #expect(panel.features == nil)
    server.route(info, .json(#"{"session_journal":true,"features":{"workflows":true}}"#))
    await panel.loadFeatures()
    #expect(panel.features?.sessionJournal == true)
    #expect(panel.featuresError == nil)
  }

  @Test("A disconnected viewer drops a pending answer and reconnect reads again")
  func scopedPanelRead() async throws {
    let server = infoServer(journals: true)
    let connection = try await connectedStore(server)
    try await eventually("the initial page capabilities") { connection.pages?.offered != nil }
    let panel = try #require(connection.makePanelStore("conv_a"))
    let tasks = try #require(connection.tasks("conv_a", sharingFeaturesWith: panel))
    let before = server.requests(to: info).count
    let gate = server.hold(info)
    let pending = Task { await tasks.load() }
    try await eventually("the held capability request") {
      server.requests(to: self.info).count > before
    }
    connection.disconnect()
    try await eventually("disconnect") { connection.connectedServer == nil }
    gate.release()
    await pending.value
    #expect(panel.features == nil)
    #expect(tasks.journal == .idle)
    server.route(info, .json(#"{"single_user":true,"accounts_enabled":false}"#))
    await connection.connect(serverURL: "http://127.0.0.1:6767")
    await panel.loadFeatures()
    #expect(panel.features?.sessionJournal == false)
  }

  @Test("Panels cannot supply a different client's journal or an old offer after foreground")
  func isolatedPanelRead() async throws {
    let firstServer = infoServer(journals: false)
    let first = try await connectedStore(firstServer)
    try await eventually("the first server's page capabilities") { first.pages?.offered != nil }
    let firstPanel = try #require(first.makePanelStore("conv_a"))
    await firstPanel.loadFeatures()
    let secondServer = infoServer(journals: true)
    secondServer.route(path, page([], last: nil))
    let second = try await connectedStore(secondServer)
    let secondTasks = try #require(second.tasks("conv_a", sharingFeaturesWith: firstPanel))
    await secondTasks.load()
    #expect(secondTasks.journal == .loaded([]))
    #expect(firstPanel.features?.sessionJournal == false)

    firstServer.route(info, .json(#"{"session_journal":true,"features":{"workflows":true}}"#))
    first.foreground()
    #expect(firstPanel.features?.sessionJournal == false)
    await firstPanel.loadFeatures()
    #expect(firstPanel.features?.sessionJournal == true)
  }

  private func entry(_ id: String, _ position: Int, kind: String, step: String?, content: String)
    -> String
  {
    let step = step.map { "\"\($0)\"" } ?? "null"
    return
      #"{"id":"\#(id)","position":\#(position),"created_at":\#(1_795_080_000 + position),"scheduled_task_run_id":null,"step":\#(step),"author":{"type":"agent"},"kind":"\#(kind)","content":\#(content),"workflow_id":null}"#
  }

  private func page(_ entries: [String], last: String?, more: Bool = false) -> HttpResponse {
    let last = last.map { "\"\($0)\"" } ?? "null"
    return .json(
      #"{"object":"list","data":[\#(entries.joined(separator: ","))],"first_id":null,"last_id":\#(last),"has_more":\#(more)}"#
    )
  }

  private var plan: String {
    entry(
      "p", 0, kind: "plan", step: nil,
      content: #"{"version":1,"name":"Ship","steps":[{"id":"a","name":"A","depends_on":[]}]}"#)
  }

  @Test("A server without journals has none read; one with them has it read once")
  func loadsWhenSupported() async throws {
    let old = infoServer(journals: false)
    old.route(path, page([plan], last: "p"))
    let oldConnection = try await connectedStore(old)
    let unsupported = try #require(oldConnection.tasks("conv_a"))
    await unsupported.load()
    #expect(unsupported.journal == .unsupported)
    #expect(old.requests(to: path).isEmpty)

    let server = infoServer(journals: true)
    server.route(path, page([plan], last: "p"))
    let connection = try await connectedStore(server)
    let tasks = try #require(connection.tasks("conv_a"))
    #expect(connection.tasks("conv_a") === tasks, "one store per session")
    #expect(tasks.journal == .idle)
    await tasks.load()
    #expect(tasks.entries.map(\.id) == ["p"])
    #expect(tasks.entries.first?.steps.map(\.id) == ["a"])
    let reads = server.requests(to: path).count
    await tasks.load()
    #expect(server.requests(to: path).count == reads, "a read journal is not read again")
  }

  @Test("When the server's features do not read, the tab says so, and Retry reads both")
  func featuresFailure() async throws {
    let server = infoServer(journals: true)
    server.route(path, page([plan], last: "p"))
    let connection = try await connectedStore(server)
    let tasks = try #require(connection.tasks("conv_a"))
    server.fail(info, status: 500, detail: "info broke")
    await tasks.load()
    guard case .failed = tasks.journal else {
      Issue.record("not failed: \(tasks.journal)")
      return
    }
    #expect(server.requests(to: path).isEmpty)
    server.route(info, .json(#"{"session_journal":true,"features":{"workflows":true}}"#))
    await tasks.retry()
    #expect(tasks.entries.map(\.id) == ["p"])
  }

  @Test("A pushed entry joins the journal; one the core could not read has the missed read")
  func pushedEntries() async throws {
    let server = infoServer(journals: true)
    server.route(path, page([plan], last: "p"))
    let connection = try await connectedStore(server)
    let tasks = try #require(connection.tasks("conv_a"))
    await tasks.load()
    let pushed = JournalEntry(
      id: "s", position: 1, createdAt: 1_795_080_001, scheduledTaskRunId: nil, step: "a",
      kind: "status", workflowId: nil, status: .started, text: nil, name: nil, steps: [],
      version: nil, graphRevision: nil)
    await tasks.entryAppended(pushed)
    #expect(tasks.entries.map(\.id) == ["p", "s"])
    await tasks.entryAppended(pushed)
    #expect(tasks.entries.map(\.id) == ["p", "s"], "an entry is added once")

    let done = entry("d", 2, kind: "status", step: "a", content: #"{"status":"done"}"#)
    server.route(path, page([done], last: "d"))
    await tasks.entryAppended(nil)
    #expect(tasks.entries.map(\.id) == ["p", "s", "d"])
    let catchUp = try #require(server.requests(to: path).last)
    #expect(catchUp.url.contains("after=s"))
    #expect(catchUp.url.contains("order=asc"))
  }

  @Test("A failed read says why and is read again on Retry")
  func failureAndRetry() async throws {
    let server = infoServer(journals: true)
    server.fail(path, status: 500, detail: "journal broke")
    let connection = try await connectedStore(server)
    let tasks = try #require(connection.tasks("conv_a"))
    await tasks.load()
    guard case .failed = tasks.journal else {
      Issue.record("not failed: \(tasks.journal)")
      return
    }
    #expect(tasks.entries.isEmpty)
    server.route(path, page([plan], last: "p"))
    await tasks.retry()
    #expect(tasks.entries.map(\.id) == ["p"])
    tasks.taskToShow = "a"
    connection.closeConversation("conv_a")
    #expect(connection.tasksStores["conv_a"] == nil, "closing the session drops its journal")
  }
}
