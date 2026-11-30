import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentStores

@MainActor
@Suite("Archived project discovery and paging")
struct ArchivedProjectTests {
  private func settings(_ server: RouteServer) async throws -> ServerSettingsStore {
    let core = try #require(try disconnectedStore(server).core)
    _ = try await core.connect(serverUrl: "http://127.0.0.1:6767", expectedUserId: nil)
    return ServerSettingsStore(core: core)
  }

  private func page(_ rows: [String], next: String? = nil) -> HttpResponse {
    let cursor = next.map { #","last_id":"\#($0)""# } ?? ""
    return .json(
      #"{"data":[\#(rows.joined(separator: ","))],"has_more":\#(next != nil)\#(cursor)}"#)
  }

  private func row(_ id: String, fields: String, archived: Bool = true) -> String {
    #"{"id":"\#(id)","title":"\#(id)","status":"idle","created_at":1,"updated_at":1,"archived":\#(archived),\#(fields)}"#
  }

  @Test(
    "A late archived-only project is offered, deduplicated, and paged separately from the visible list"
  )
  func laterProject() async throws {
    let server = RouteServer()
    let store = try await settings(server)
    let visible = row("first", fields: #""labels":{"omni_project":"Early"}"#)
    server.route("/v1/sessions", page([visible], next: "first"))
    await store.loadArchived()
    let linked = row("filed", fields: #""project_id":"pid""#)
    let legacy = row("legacy", fields: #""labels":{"omni_project":"Late"}"#)
    let deleted = row("deleted", fields: #""project_id":"missing""#)
    let live = row("live", fields: #""project_id":"active""#, archived: false)
    server.route(
      "/v1/sessions", method: "GET",
      replies: [
        page([visible], next: "first"), page([linked, legacy, deleted, live]),
      ])
    server.route(
      "/v1/sessions/projects",
      .json(#"[{"id":"pid","name":"Late"},{"id":"active","name":"Active"}]"#))
    await store.discoverArchivedProjects()
    #expect(store.archived.value?.map(\.id) == ["first"])
    #expect(store.archiveProjects.choices.value?.map(\.name) == ["Early", "Late"])
    let project = try #require(store.archiveProjects.choices.value?.last)
    #expect(project.id == "pid")
    let reads = server.requests(to: "/v1/sessions").count
    await store.discoverArchivedProjects()
    #expect(server.requests(to: "/v1/sessions").count == reads)

    server.route(
      "/v1/sessions", method: "GET",
      replies: [
        page([live], next: "live"), page([linked, legacy]),
      ])
    await store.selectArchiveProject(project)
    #expect(store.archived.value?.isEmpty == true)
    #expect(store.hasMoreArchived)
    await store.loadMoreArchived()
    #expect(store.archived.value?.map(\.id) == ["filed", "legacy"])
    let last = try #require(server.requests(to: "/v1/sessions").last)
    let query = URLComponents(string: last.url)?.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "project", value: "Late")))
    #expect(query.contains(URLQueryItem(name: "after", value: "live")))
    #expect(server.requests(to: "/v1/sessions/projects").count == 1)
  }

  @Test(
    "Cancelling a held scan stops subsequent pages; a failed rescan and retry keep display independent"
  )
  func cancelledScanAndRetry() async throws {
    let server = RouteServer()
    let store = try await settings(server)
    let saved = row("old", fields: #""labels":{"omni_project":"Old"}"#)
    server.route("/v1/sessions", page([saved], next: "old"))
    let gate = server.hold("/v1/sessions")
    let scan = Task { await store.discoverArchivedProjects() }
    try await eventually("the held archive scan") { gate.arrivals == 1 }
    scan.cancel()
    gate.release()
    await scan.value
    #expect(store.archiveProjects.choices.value == nil && store.archiveProjects.error == nil)
    #expect(gate.arrivals == 1)

    server.fail("/v1/sessions")
    await store.discoverArchivedProjects()
    #expect(store.archiveProjects.error != nil)
    server.route("/v1/sessions", page([saved]))
    await store.discoverArchivedProjects()
    let old = try #require(store.archiveProjects.choices.value?.first)
    await store.selectArchiveProject(old)
    #expect(store.archived.value?.map(\.id) == ["old"])
    store.archiveProjects.invalidate()
    server.route("/v1/sessions", page([]))
    await store.discoverArchivedProjects()
    #expect(store.archivedProject == nil)
    #expect(store.archiveProjects.choices.value?.isEmpty == true)
    #expect(store.archived.value?.isEmpty == true)
  }

  @Test("A held continuation cannot restore an archived row that was just deleted")
  func deletingDuringPageRead() async throws {
    let server = RouteServer()
    let store = try await settings(server)
    let saved = row("old", fields: #""permission_level":4"#)
    server.route("/v1/sessions", page([saved], next: "old"))
    await store.loadArchived()
    let held = server.hold("/v1/sessions")
    let more = Task { await store.loadMoreArchived() }
    try await eventually("the next archive page") { held.arrivals == 1 }
    server.route("/v1/sessions/old", method: "DELETE", .json("", status: 204))
    await store.delete(["old"])
    server.route("/v1/sessions", page([saved]))
    held.release()
    await more.value
    #expect(store.archiveProjects.revision == 1)
    #expect(store.archived.value?.isEmpty == true)
    #expect(store.hasMoreArchived)
  }

  @Test("A delayed read for the previous filter cannot overwrite the selected project's rows")
  func lateRead() async throws {
    let server = RouteServer()
    let store = try await settings(server)
    let old = server.hold("/v1/sessions")
    let original = Task { await store.loadArchived() }
    try await eventually("the unfiltered request") { old.arrivals == 1 }
    let current = server.hold("/v1/sessions")
    current.release()
    let row = row("selected", fields: #""labels":{"omni_project":"Chosen"}"#)
    server.route("/v1/sessions", page([row]))
    await store.selectArchiveProject(ProjectSummary(id: nil, name: "Chosen", icon: nil))
    server.route("/v1/sessions", page([]))
    old.release()
    await original.value
    #expect(store.archivedProject?.name == "Chosen")
    #expect(store.archived.value?.map(\.id) == ["selected"])
  }
}
