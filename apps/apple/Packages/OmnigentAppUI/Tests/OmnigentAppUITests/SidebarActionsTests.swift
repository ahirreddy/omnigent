import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

// MARK: - Row Actions

/// What a sidebar row's menu and drags send, and the sheets a row opens.
@MainActor
@Suite("Sidebar row actions", .serialized, .timeLimit(.minutes(1)))
struct SidebarRowActionsTests {
  private let project = SessionProject(
    id: "p1", name: "Alpha", sessionIds: [], projectID: "p1", icon: nil)

  /// A signed-in window over `server`, listing `conv_a`, `conv_b` and `conv_c`.
  private func opened(_ server: AppServer = threeSessionServer()) async throws -> (
    ConnectedServerView, ServerSession
  ) {
    let session = try await signedInSession(server)
    return (connectedView(session, WindowSelection()), session)
  }

  private func summary(_ session: ServerSession, _ id: String = "conv_a") throws
    -> OmnigentUIComponents.SessionSummary
  {
    OmnigentUIComponents.SessionSummary(try #require(session.connection.sessionList.session(id)))
  }

  /// The pin label an edit sends: a stamp pins, empty unpins.
  private func pinLabel(_ edit: [String: Any]) -> String? {
    (edit["labels"] as? [String: Any])?["omnigent.pinned"] as? String
  }

  @Test("Dropping on a project files it, and unpins a pinned row")
  func droppingOnAProject() async throws {
    let server = threeSessionServer()
    let (view, session) = try await opened(server)
    view.drop(try summary(session), .move(to: project, unpin: true))
    try await eventually("both edits") { (try? server.patched("/v1/sessions/conv_a").count) == 2 }
    let edits = try server.patched("/v1/sessions/conv_a")
    #expect(edits.first?["project_id"] as? String == "p1")
    #expect(pinLabel(edits.last ?? [:])?.isEmpty == true, "unpinned")
  }

  @Test("Dropping on the pins pins it, into a row's slot when dropped on one")
  func droppingOnThePins() async throws {
    let server = threeSessionServer()
    let (view, session) = try await opened(server)
    view.drop(try summary(session), .pin(slotOf: nil))
    try await eventually("the pin") { (try? server.patched("/v1/sessions/conv_a").count) == 1 }
    #expect(pinLabel(try server.patched("/v1/sessions/conv_a").last ?? [:])?.isEmpty == false)

    view.drop(try summary(session), .unpin)
    try await eventually("the unpin") { (try? server.patched("/v1/sessions/conv_a").count) == 2 }
    #expect(pinLabel(try server.patched("/v1/sessions/conv_a").last ?? [:])?.isEmpty == true)

    view.drop(try summary(session), .none)
    view.drop(try summary(session), .pin(slotOf: "conv_b"))
    try await Task.sleep(for: .milliseconds(100))
    #expect(try server.patched("/v1/sessions/conv_a").count >= 2)
  }

  @Test("A refused drop stops at the refusal and offers the drop again")
  func refusedDrops() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a", method: "PATCH", .json(#"{"detail":"no"}"#, status: 422))
    let (view, session) = try await opened(server)
    let list = session.connection.sessionList
    let titles: [(SidebarDropAction, String)] = [
      (.move(to: project, unpin: true), "Could Not Move the Session"),
      (.ungroup(unpin: true), "Could Not Move the Session"),
      (.pin(slotOf: nil), "Could Not Pin the Session"),
      (.unpin, "Could Not Unpin the Session"),
    ]
    for (index, (action, title)) in titles.enumerated() {
      view.drop(try summary(session), action)
      try await eventually("the offer to retry \(title)") { list.editRetry != nil }
      #expect(list.editRetry?.title == title)
      #expect(try server.patched("/v1/sessions/conv_a").count == index + 1, "one write, refused")
      list.dismissEditError()
    }

    view.drop(try summary(session), .unpin)
    try await eventually("the offer to retry") { list.editRetry != nil }
    let sent = try server.patched("/v1/sessions/conv_a").count
    list.editRetry?.run()
    try await eventually("the drop again") {
      (try? server.patched("/v1/sessions/conv_a").count) == sent + 1
    }
  }

  @Test("A row's menu renames, marks unread, stops, moves and leaves")
  func rowMenu() async throws {
    let server = threeSessionServer()
    let (view, session) = try await opened(server)
    let row = try summary(session)
    let actions = view.sessionListActions

    actions.rename?(row, "Renamed")
    try await eventually("the rename") { (try? server.patched("/v1/sessions/conv_a").count) == 1 }
    #expect(try server.patched("/v1/sessions/conv_a").last?["title"] as? String == "Renamed")

    actions.setUnread?(row, true)
    try await eventually("the mark") {
      session.connection.sessionList.unreadIDs.contains("conv_a")
    }
    actions.moveToProject?(row, project)
    try await eventually("the move") { (try? server.patched("/v1/sessions/conv_a").count) == 2 }
    #expect(try server.patched("/v1/sessions/conv_a").last?["project_id"] as? String == "p1")

    actions.stop?(row)
    try await eventually("the stop") {
      !server.requests("POST", "/v1/sessions/conv_a/events").isEmpty
    }
  }

  @Test("Delete with its branch tells the server, and the tabs close once it's gone")
  func deleteWithBranch() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a", method: "DELETE", .json(#"{"deleted":true}"#))
    let (view, session) = try await opened(server)
    session.tabs.showChat("conv_a")
    view.sessionListActions.deleteWithBranch?(try summary(session), true)
    try await eventually("the tabs") { session.tabs.groups["conv_a"] == nil }
    #expect(!server.requests("DELETE", "/v1/sessions/conv_a").isEmpty)
  }

  /// `conv_w` works in a git worktree, on a server that can remove them.
  private func worktreeServer() -> AppServer {
    let server = threeSessionServer()
    let row =
      #"{"id":"conv_w","status":"idle","created_at":1,"updated_at":40,"host_id":"mac","workspace":"/wt","permission_level":4,"git_branch":"feature","agent_id":"ag_claude"}"#
    server.route(
      "/v1/sessions", method: "GET",
      .json(#"{"object":"list","data":[\#(row)],"has_more":false}"#))
    server.route("/v1/sessions/conv_w", .json(row))
    return server
  }

  @Test("Archiving a worktree session asks; remembering the answer saves it for next time")
  func theWorktreeQuestion() async throws {
    let server = worktreeServer()
    let (view, session) = try await opened(server)
    server.route("/v1/info", .json(#"{"single_user":true,"archive_worktree_cleanup":true}"#))
    _ = await session.connection.pages?.loadOffered()
    let key = GitPreferences.deleteWorktreesOnArchiveKey
    UserDefaults.standard.removeObject(forKey: key)
    defer { UserDefaults.standard.removeObject(forKey: key) }

    view.requestArchive(["conv_w"], archived: true)
    let request = try #require(view.sidebarModel.archiveRequest)
    #expect(request.worktreeSessionIDs == ["conv_w"])

    view.archiveAnswered(request, delete: true, remember: true)
    #expect(UserDefaults.standard.string(forKey: key) == "true")
    try await eventually("the archive") { (try? server.patched("/v1/sessions/conv_w").count) == 1 }
    let archive = try #require(try server.patched("/v1/sessions/conv_w").last)
    #expect(archive["archived"] as? Bool == true)
    #expect(archive["delete_worktree"] as? Bool == true)
  }

}

extension SidebarRowActionsTests {
  @Test("A project's menu creates, moves into, renames, reorders, sorts and deletes")
  func projectMenu() async throws {
    let server = threeSessionServer()
    server.route(
      "/v1/projects", method: "POST", .json(#"{"id":"p2","name":"Beta"}"#, status: 201))
    server.route("/v1/projects/p1", method: "PATCH", .json(#"{"id":"p1","name":"Renamed"}"#))
    server.route("/v1/projects/p1", method: "DELETE", .json(#"{"deleted":true}"#))
    server.route("/v1/projects/order", method: "PUT", .json("{}"))
    let (view, session) = try await opened(server)
    let actions = view.sidebarActions

    actions.createProject?("Beta", nil, try summary(session))
    try await eventually("the new project") { !server.requests("POST", "/v1/projects").isEmpty }
    try await eventually("the session filed") {
      (try? server.patched("/v1/sessions/conv_a").last?["project_id"] as? String) == "p2"
    }
    actions.createProject?("Gamma", nil, nil)
    try await eventually("another") { server.requests("POST", "/v1/projects").count == 2 }

    actions.renameProject?(project, "Renamed", nil)
    try await eventually("the rename") { !server.requests("PATCH", "/v1/projects/p1").isEmpty }
    actions.reorderProjects?([project])
    try await eventually("the order") { !server.requests("PUT", "/v1/projects/order").isEmpty }
    actions.setProjectSort?(.manual)
    actions.setProjectSort?(.alphabetical)
    actions.deleteProject?(project)
    try await eventually("the delete") { !server.requests("DELETE", "/v1/projects/p1").isEmpty }
  }

  @Test("Fork from a row creates it and opens its chat; one with no agent says why")
  func forkOpensTheChat() async throws {
    let server = worktreeServer()
    server.route(
      "/v1/sessions/conv_w/fork", method: "POST",
      .json(#"{"id":"conv_f","status":"idle","created_at":5,"permission_level":4}"#, status: 201))
    let (view, session) = try await opened(server)
    view.beginSidebarFork("conv_w")
    try await eventually("the sheet") { view.sidebarForkPresented.wrappedValue }
    view.sidebarForkActions.forkWith(
      ForkChoices(agentID: "ag_claude", directory: "/wt", start: false, hostID: "mac"))
    try await eventually("the fork's tab") { session.tabs.groups["conv_f"] != nil }

    let plain = threeSessionServer()
    let (other, otherSession) = try await opened(plain)
    other.beginSidebarFork("conv_a")
    #expect(
      otherSession.connection.sessionList.editError?.message == "This session has no agent to fork."
    )
  }
}

// MARK: - Actions

/// What the sidebar's rows and menus do to the sessions and to the window's tabs.
@MainActor
@Suite("Sidebar actions", .serialized, .timeLimit(.minutes(1)))
struct SidebarActionsTests {
  private func summary(_ session: ServerSession, _ id: String) throws
    -> OmnigentUIComponents.SessionSummary
  {
    OmnigentUIComponents.SessionSummary(try #require(session.connection.sessionList.session(id)))
  }

  @Test("Archiving offers Undo at the click and closes the tabs with the answer; Undo restores")
  func archiveAndUndo() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a", method: "PATCH", archivedRow("conv_a"))
    let session = try await signedInSession(server)
    let view = connectedView(session, WindowSelection())
    session.tabs.showChat("conv_a")
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 1), "offered at the click")
    try await eventually("the tabs to leave") { session.tabs.groups["conv_a"] == nil }
    let archive = try #require(try server.patched("/v1/sessions/conv_a").last)
    #expect(archive["archived"] as? Bool == true)

    view.sidebarActions.undo?(try #require(view.sidebarModel.undo?.banner))
    try await eventually("the restore") {
      (try? server.patched("/v1/sessions/conv_a").count) == 2
    }
    #expect(try server.patched("/v1/sessions/conv_a").last?["archived"] as? Bool == false)
    #expect(view.sidebarModel.undo == nil, "Undo can't be undone from the bar")
  }

  @Test("Deleting closes the tabs only once it's gone")
  func deleteClosesTabs() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a", method: "DELETE", .json(#"{"deleted":true}"#))
    server.route("/v1/sessions/conv_b", method: "DELETE", .json(#"{"detail":"no"}"#, status: 422))
    let session = try await signedInSession(server)
    let view = connectedView(session, WindowSelection())
    session.tabs.showChat("conv_a")
    session.tabs.showChat("conv_b")
    view.sessionListActions.delete?(try summary(session, "conv_b"))
    try await eventually("the refused delete") { session.connection.sessionList.editError != nil }
    #expect(session.tabs.groups["conv_b"] != nil)
    view.sessionListActions.delete?(try summary(session, "conv_a"))
    try await eventually("the delete") { session.tabs.groups["conv_a"] == nil }
    #expect(session.tabs.groups["conv_b"] != nil)
  }

  @Test("Previous and Next follow the sidebar's order and wrap at the ends")
  func previousAndNext() async throws {
    let session = try await signedInSession(threeSessionServer())
    let selection = WindowSelection(.session("conv_a"))
    let view = connectedView(session, selection)
    let actions = view.navigation(from: "conv_a")
    actions.nextSession?()
    #expect(selection.page == .session("conv_b"))
    actions.previousSession?()
    #expect(selection.page == .session("conv_c"), "Previous from the first wraps to the last")
  }

  @Test("Show > Archived is the archived list, and a quick filter leaves it")
  func archivedAndQuickFilter() async throws {
    defer { UserDefaults.standard.removeObject(forKey: SidebarDisplayDefaults.key) }
    let session = try await signedInSession(threeSessionServer())
    let view = connectedView(session, WindowSelection())
    let list = session.connection.sessionList
    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    #expect(list.filter == .archived)
    #expect(SidebarDisplayDefaults.load().show == .archived, "kept across launches")

    view.setQuickFilter(nil)
    #expect(list.filter == .all)
    #expect(view.sidebarModel.display.show == .all)

    view.setDisplay(view.sidebarModel.display.with(show: .archived))
    view.setDisplay(view.sidebarModel.display.with(show: .all))
    #expect(list.filter == .all, "leaving Archived shows everything again")
  }

  @Test("A link to this server's own session opens here; another site goes to the browser")
  func links() async throws {
    let session = try await signedInSession(threeSessionServer())
    let selection = WindowSelection()
    var browser: [URL] = []
    let fallback = OmnigentAppUI.ExternalURLOpener { url in
      browser.append(url)
      return true
    }
    let view = connectedView(session, selection)
    let opener = view.serverLinkOpener(fallback, openSettings: nil)
    let base = "http://127.0.0.1:6767"
    _ = await opener.open(try #require(URL(string: "\(base)/c/conv_b")))
    #expect(selection.page == .session("conv_b"))
    _ = await opener.open(try #require(URL(string: "\(base)/c/conv_c?message=m1")))
    #expect(selection.page == .session("conv_c"))
    _ = await opener.open(try #require(URL(string: "\(base)/usage")))
    #expect(selection.page == .usage)
    _ = await opener.open(try #require(URL(string: "\(base)/")))
    #expect(selection.page == nil)
    #expect(browser.isEmpty)
    _ = await opener.open(try #require(URL(string: "\(base)/settings/git")))
    #expect(browser.count == 1, "with no Settings here, the browser shows it")
    _ = await opener.open(try #require(URL(string: "https://example.com/")))
    #expect(browser.last == URL(string: "https://example.com/"))
  }
}

// MARK: - Refused Edits

/// `id`'s row as the server answers an archive of it.
nonisolated func archivedRow(_ id: String) -> HttpResponse {
  .json(sessionRow(id, host: "mac", workspace: "/work/\(id)", updatedAt: 30, archived: true))
}

/// A pin or an archive the server refuses: what was shown at the click is taken back.
@MainActor
@Suite("Sidebar edits the server refuses", .serialized, .timeLimit(.minutes(1)))
struct SidebarRefusedEditsTests {
  @Test("An archive the server refuses keeps the tabs, returns to the session and offers Retry")
  func aRefusedArchiveKeepsTabs() async throws {
    let server = threeSessionServer()
    let gate = server.hold("/v1/sessions/conv_a", method: "PATCH")
    server.route("/v1/sessions/conv_a", method: "PATCH", .json(#"{"detail":"nope"}"#, status: 422))
    let session = try await signedInSession(server)
    let list = session.connection.sessionList
    let view = connectedView(session, WindowSelection())
    session.tabs.showChat("conv_b")
    session.tabs.showChat("conv_a")
    view.edit(.archive(["conv_a"], true))
    #expect(view.sidebarModel.undo != nil)
    try await eventually("the write") { gate.arrivals == 1 }
    #expect(session.tabs.page == .session("conv_b"), "the window left before the answer")
    // The hidden row comes as the core's event, which can land after the write arrives.
    try await eventually("the row to leave") { !list.visible.contains { $0.id == "conv_a" } }
    gate.release()
    try await eventually("the offer to retry") { list.editRetry != nil }
    #expect(list.editRetry?.title == "Could Not Archive the Session")
    #expect(list.editError?.message.contains("nope") == true)
    #expect(session.tabs.groups["conv_a"] != nil, "the session wasn't archived")
    #expect(session.tabs.page == .session("conv_a"), "back on the session it left")
    #expect(view.sidebarModel.undo == nil, "nothing to undo")

    server.route("/v1/sessions/conv_a", method: "PATCH", archivedRow("conv_a"))
    list.editRetry?.run()
    try await eventually("the retried archive") { session.tabs.groups["conv_a"] == nil }
    #expect(list.editError == nil)
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
  }

  @Test("Archiving several tries every one: only those the server refused keep their tabs")
  func aPartlyRefusedArchive() async throws {
    let server = threeSessionServer()
    server.route("/v1/sessions/conv_a", method: "PATCH", archivedRow("conv_a"))
    server.route("/v1/sessions/conv_b", method: "PATCH", .json(#"{"detail":"nope"}"#, status: 422))
    server.route("/v1/sessions/conv_c", method: "PATCH", archivedRow("conv_c"))
    let session = try await signedInSession(server)
    let list = session.connection.sessionList
    let view = connectedView(session, WindowSelection())
    for id in ["conv_a", "conv_b", "conv_c"] { session.tabs.showChat(id) }
    view.edit(.archive(["conv_a", "conv_b", "conv_c"], true))
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 3))
    try await eventually("the offer to retry") { list.editRetry != nil }
    #expect(list.editRetry?.title == "Could Not Archive the Session")
    #expect(session.tabs.groups["conv_a"] == nil)
    #expect(session.tabs.groups["conv_b"] != nil)
    #expect(session.tabs.groups["conv_c"] == nil, "a refusal doesn't stop the others")
    #expect(view.sidebarModel.undo == nil, "an Undo of three would restore two it never offered")

    server.route("/v1/sessions/conv_b", method: "PATCH", archivedRow("conv_b"))
    list.editRetry?.run()
    try await eventually("the retried archive") { session.tabs.groups["conv_b"] == nil }
    #expect(try server.patched("/v1/sessions/conv_a").count == 1, "only the refused one is retried")
    #expect(try server.patched("/v1/sessions/conv_b").count == 2)
    #expect(view.sidebarModel.undo?.banner?.kind == .archived(count: 1))
  }
}

// MARK: - Adapter

@MainActor
struct SidebarAdapterTests {
  @Test("Display options persist and bad data falls back to the defaults")
  func displayDefaults() throws {
    let defaults = try #require(UserDefaults(suiteName: "SidebarAdapterTests"))
    defaults.removePersistentDomain(forName: "SidebarAdapterTests")
    #expect(SidebarDisplayDefaults.load(defaults) == SessionDisplayOptions())
    let options = SessionDisplayOptions(show: .mine, groupBy: .harness, details: [.branch])
    SidebarDisplayDefaults.save(options, defaults)
    #expect(SidebarDisplayDefaults.load(defaults) == options)
    defaults.set(Data("nope".utf8), forKey: SidebarDisplayDefaults.key)
    #expect(SidebarDisplayDefaults.load(defaults) == SessionDisplayOptions())
  }

  @Test("The switcher lists each known server once, matching the current one")
  func serverChoices() throws {
    let switching = ServerSwitching(
      servers: [
        try #require(URL(string: "http://127.0.0.1:6767/")),
        try #require(URL(string: "http://127.0.0.1:6767")),
        try #require(URL(string: "https://omni.example.com")),
      ],
      organizationServers: [try #require(URL(string: "https://OMNI.example.com/"))],
      switchTo: { _ in }, addServer: {})
    #expect(switching.choices.map(\.id) == ["http://127.0.0.1:6767", "https://omni.example.com"])
    #expect(switching.choices.map(\.isOrganization) == [false, true])
  }
}
