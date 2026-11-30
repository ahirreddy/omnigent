import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentWorkspaceUI
import Testing

@testable import OmnigentStores

extension WorkspaceStoreWriteTests {
  @Test("Workspace availability survives runner blips and recovers from a confirmed absence")
  func panelEnvironment() async throws {
    let server = RouteServer()
    let available = HttpResponse.json(try recorded("workspace/recorded-environment-default.json"))
    let noRoot = HttpResponse.json(
      #"{"id":"default","type":"environment","name":"workspace","metadata":{}}"#)
    let transient = HttpResponse.json(#"{"error":{"code":"runner_unavailable"}}"#, status: 503)
    let gitFailure = HttpResponse.json(#"{"error":{"code":"git_status_failed"}}"#, status: 500)
    server.route(
      base, method: "GET",
      replies: [
        transient, available, gitFailure, noRoot, transient, available, .json("{}", status: 404),
        available,
      ])
    let connection = try await connectedStore(server)
    let workspace = try #require(connection.workspace("conv_a"))
    await workspace.checkPanelEnvironment(reconnections: 0)
    #expect(!workspace.environmentIsAbsent && workspace.lastError != nil)
    await workspace.checkPanelEnvironment(reconnections: 0)
    await workspace.checkPanelEnvironment(reconnections: 0)
    #expect(server.requests(to: base).count == 2)
    await workspace.checkPanelEnvironment(reconnections: 1)
    #expect(!workspace.environmentIsAbsent && workspace.environment?.root != nil)
    await workspace.checkPanelEnvironment(reconnections: 1)
    #expect(workspace.environmentIsAbsent)
    await workspace.loadEnvironment()
    #expect(workspace.environmentIsAbsent)
    await workspace.loadEnvironment()
    #expect(!workspace.environmentIsAbsent)
    await workspace.loadEnvironment()
    #expect(workspace.environmentIsAbsent && workspace.environment == nil)
    await workspace.loadEnvironment()
    #expect(!workspace.environmentIsAbsent)
  }

  @Test("host folders preserve their base and a viewer cannot request them")
  func ownerFolder() async throws {
    let server = RouteServer()
    let dir = "\(base)/filesystem/outer"
    let file = dir + "/note.txt"
    server.route(dir, .json(#"{"object":"list","data":[{"path":"note.txt","type":"file"}]}"#))
    server.route(file, .json(#"{"object":"file_content","encoding":"utf-8","content":"hello"}"#))
    server.route(file, method: "PUT", .json(#"{"created":false}"#))
    let row =
      #"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2,"workspace":"/work/repo"}"#
    server.route("/v1/sessions", .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    let connection = try await connectedStore(server)
    try await eventually("session granted to the viewer") {
      connection.sessionList.session("conv_a") != nil
    }
    let store = try #require(connection.workspace("conv_a"))
    #expect(!store.canBrowseHost && store.workingFolder == "/work/repo")
    #expect(
      await failure { _ = try await store.listDirectory("/outer", after: nil) }?.kind == .forbidden)
    #expect(server.requests(to: dir).isEmpty)
    var owner = try #require(connection.sessionList.session("conv_a"))
    owner.permissionLevel = 4
    connection.sessionList.apply(.upsert(sessions: [owner]))
    let page = try await store.listDirectory("/outer", after: nil)
    #expect(page.entries.map(\.path) == ["/outer/note.txt"])
    let bytes = try await store.fileContents("/outer/note.txt")
    #expect(
      bytes.path == "/outer/note.txt" && String(data: bytes.data, encoding: .utf8) == "hello")
    #expect(
      try await store.save("/outer/note.txt", text: "new", base: "changed")
        == .conflict(latest: "hello"))
    #expect(server.requests(to: file, method: "PUT").isEmpty)
    #expect(try await store.save("/outer/note.txt", text: "new", base: "hello") == .saved)
    #expect(
      (server.requests(to: dir) + server.requests(to: file)).allSatisfy {
        $0.url.contains("base=host")
      })
    #expect(store.absoluteLocation(of: "/outer/note.txt") == "/outer/note.txt")
    server.route(dir, .json(#"{"error":{"message":"Outside the environment"}}"#, status: 403))
    #expect(
      await failure { _ = try await store.listDirectory("/outer", after: nil) }?.kind == .forbidden)
    let previous = try store.core.workspaceBrowseLocation(
      sessionId: "conv_a", environmentId: "default", path: "/outer/note.txt", allowHost: true)
    let sent = server.requests(to: file).count
    try await store.core.signOut()
    await #expect(throws: CoreError.self) { try await previous.bytes() }
    #expect(server.requests(to: file).count == sent)
  }
}
