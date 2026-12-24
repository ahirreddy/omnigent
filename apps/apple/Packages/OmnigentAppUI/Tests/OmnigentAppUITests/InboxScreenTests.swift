import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

/// The Inbox through its rows: opening, answering, marking read and replying.
@MainActor
@Suite("Inbox page", .serialized, .timeLimit(.minutes(1)))
struct InboxScreenTests {
  private final class Opened {
    var sessions: [String] = []
    var files: [String] = []
  }

  private typealias Screen = OffscreenWindow<NSView>

  private static let refusal = "You have read-only access to this session."

  private func page(
    _ connection: ConnectionStore, defaults: UserDefaults? = nil
  ) throws -> (Screen, Opened) {
    let opened = Opened()
    let storage = try defaults ?? scratchDefaults()
    let adapter = InboxTriageAdapter(
      connection: connection, open: { opened.sessions.append($0) },
      openFile: { path, _, _ in opened.files.append(path) }, defaults: storage)
    // The store keeps seen comments in the process's defaults; each test starts with none.
    UserDefaults.standard.removeObject(forKey: adapter.seenCommentsKey)
    // The page's filter is remembered; test runs share the standard defaults, so keep it apart.
    let root = adapter.makeView(in: .init())
    return (OffscreenWindow(root, width: 1000, height: 800), opened)
  }

  private struct Page {
    let screen: Screen
    let opened: Opened
    let connection: ConnectionStore
  }

  private func demoPage() async throws -> Page {
    let session = try await connectedDemo()
    let connection = session.connection
    let (screen, opened) = try page(connection)
    // Requests list once their conversations have read them; the pinned session then leads.
    try await settle(screen, untilShowing: "Apply the sample design?", contains: true)
    return Page(screen: screen, opened: opened, connection: connection)
  }

  /// A server listing one finished session with unseen output and one with a comment.
  private func inboxServer(hasMore: Bool = false) -> AppServer {
    let server = newSessionServer()
    server.route(
      "/v1/sessions", method: "GET",
      .json(
        #"{"object":"list","data":[{"id":"conv_u","title":"Unread work","status":"idle","created_at":1,"updated_at":50,"permission_level":4,"viewer_read":{"last_seen":10,"unread":false},"viewer_last_seen":10},{"id":"conv_c","title":"Commented","status":"idle","created_at":1,"updated_at":5,"permission_level":4,"comments_count":1,"viewer_last_seen":5}],"has_more":\#(hasMore),"last_id":"conv_c"}"#
      ))
    server.route(
      "/v1/sessions/conv_u/items",
      .json(
        #"{"data":[{"id":"i1","type":"message","role":"assistant","content":[{"type":"output_text","text":"All 24 tests pass."}]}],"has_more":false}"#
      ))
    server.route(
      "/v1/sessions/conv_c/comments",
      .json(
        #"[{"id":"c1","conversation_id":"conv_c","path":"a.rs","start_index":0,"end_index":1,"body":"Why is this here?","status":"draft","created_at":3,"updated_at":3,"created_by":"bob@x"}]"#
      ))
    server.route(
      "/v1/sessions/conv_u/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    server.route("/v1/sessions/conv_u/read-state", method: "PUT", .json("{}", status: 204))
    server.route(
      "/v1/sessions/conv_u",
      .json(
        #"{"id":"conv_u","title":"Unread work","status":"idle","created_at":1,"updated_at":50,"permission_level":4}"#
      ))
    return server
  }

  private func serverPage(_ server: AppServer) async throws -> Page {
    SystemSideEffects.install()
    let connection = try await signedInStore(server)
    try await eventually("the list") { connection.sessionList.isLoaded }
    let (screen, opened) = try page(connection)
    return Page(screen: screen, opened: opened, connection: connection)
  }

  /// Find the native summary controls in reading order, independent of row width and details.
  private func rows(in screen: Screen) -> [NSButton] {
    screen.allViews.compactMap { $0 as? NSButton }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier().hasPrefix("inbox-toggle-")
    }.sorted {
      $0.convert($0.bounds, to: screen.host).minY < $1.convert($1.bounds, to: screen.host).minY
    }
  }

  private func rowMenu(_ index: Int, offering title: String, in screen: Screen) throws -> NSMenu {
    let target = try #require(rows(in: screen).dropFirst(index).first)
    let frame = target.convert(target.bounds, to: screen.host)
    let menu = try #require(try screen.contextMenu(at: CGPoint(x: frame.midX, y: frame.midY)))
    guard menuTitles(menu).contains(title) else {
      throw OffscreenWindowError.notFound("\(title) in \(menuTitles(menu))")
    }
    return menu
  }

  private func clickLink(_ action: String, ofRow row: Int, in screen: Screen) async throws {
    let target = try #require(rows(in: screen).dropFirst(row).first)
    let id = target.accessibilityIdentifier().dropFirst("inbox-toggle-".count)
    try screen.click(target)
    try await pause(screen)
    try click("inbox-\(action)-\(id)", in: screen)
    try await pause(screen)
  }

  private func clickButton(_ prefix: String, in screen: Screen) throws {
    let control = try #require(
      screen.allViews.compactMap { $0 as? NSButton }.first {
        !$0.isHiddenOrHasHiddenAncestor && $0.accessibilityIdentifier().hasPrefix(prefix)
      })
    try screen.click(control)
  }

  private func focusReplyField(in screen: Screen) throws {
    let field = try #require(
      screen.allViews.compactMap { $0 as? NSTextField }.first {
        $0.placeholderString?.hasPrefix("Reply to") == true
      })
    screen.window.makeFirstResponder(field)
  }

  @Test("Open session opens the row's session")
  func opening() async throws {
    let page = try await demoPage()
    let screen = page.screen
    let opened = page.opened
    defer { screen.close() }
    try screen.choose(
      "Open session",
      in: rowMenu(0, offering: "Open session", in: screen))
    #expect(opened.sessions == ["demo-design"])
  }

  @Test("Answering a question in its row answers the session's request")
  func answeringInTheRow() async throws {
    let page = try await demoPage()
    let screen = page.screen
    let connection = page.connection
    defer { screen.close() }
    let conversation = try #require(connection.conversations["demo-question"])
    try await settle(screen, until: "the request") { !conversation.decisions.pending.isEmpty }
    try await pause(screen)
    let question = try #require(rows(in: screen).last)
    try screen.click(question)
    try await settle(screen, untilShowing: "Approvals first")
    try click("Approvals first", in: screen)
    try await settle(screen, until: "the answer") { conversation.decisions.pending.isEmpty }
  }

  @Test("A form answered in its row is checked by the core: a title over its limit isn't sent")
  func validatingAFormInTheRow() async throws {
    let server = formRequestServer()
    let (screen, _) = try page(try await storeWithFormRequest(server))
    defer { screen.close() }
    try await settle(screen, untilShowing: "Name the change", contains: true)
    try clickButton("inbox-decision-review-", in: screen)
    try await answerFormRequest(on: screen, server: server)
  }

  @Test("A session with unseen output previews it; Mark as read tells the server")
  func markingRead() async throws {
    let server = inboxServer()
    let screen = try await serverPage(server).screen
    defer { screen.close() }
    try await settle(screen, untilShowing: "Unread work · ", contains: true)
    try await settle(screen, untilShowing: "All 24 tests pass.", contains: true)
    try screen.choose(
      "Mark as read", in: rowMenu(0, offering: "Mark as read", in: screen))
    try await settle(screen, until: "the read mark") {
      !server.requests("PUT", "/v1/sessions/conv_u/read-state").isEmpty
    }
  }

  @Test("A reply sends what's typed and says so; a refused one says why and editing clears it")
  func replying() async throws {
    let server = inboxServer()
    server.route(
      "/v1/sessions/conv_u/events", method: "POST", .json(#"{"detail":"refused"}"#, status: 403))
    let screen = try await serverPage(server).screen
    defer { screen.close() }
    try await settle(screen, untilShowing: "Unread work · ", contains: true)
    try await settle(screen, untilShowing: "bob@x: Why is this here?")
    try focusReplyField(in: screen)
    try screen.type("ship it")
    try await pause(screen)
    try clickButton("inbox-send-", in: screen)
    try await settle(screen, untilShowing: Self.refusal, contains: true)

    try focusReplyField(in: screen)
    try screen.type("ship it!")
    try await settle(screen, until: "the error to clear") {
      (try? screen.shownText().contains { $0.contains(Self.refusal) }) == false
    }

    server.route(
      "/v1/sessions/conv_u/events", method: "POST", .json(#"{"queued":false}"#, status: 202))
    try clickButton("inbox-send-", in: screen)
    try await settle(screen, untilShowing: "Reply sent to Unread work")
    let bodies = try server.posted("/v1/sessions/conv_u/events")
    #expect("\(bodies.last ?? [:])".contains("ship it!"))
  }

  @Test("Open file shows the comment's file and clears it from the Inbox")
  func openingAComment() async throws {
    let server = inboxServer()
    let page = try await serverPage(server)
    let screen = page.screen
    let opened = page.opened
    let connection = page.connection
    defer { screen.close() }
    try await settle(screen, untilShowing: "bob@x: Why is this here?")
    try await clickLink("open", ofRow: 1, in: screen)
    #expect(opened.files == ["a.rs"])
    #expect(opened.sessions == ["conv_c"])
    #expect(connection.pages?.seenCommentIDs.contains("c1") == true)
  }
}

extension InboxScreenTests {
  @Test("Bulk reading marks the session on the server and its comment on this device")
  func bulkRead() async throws {
    let server = inboxServer()
    let page = try await serverPage(server)
    defer { page.screen.close() }
    try await settle(page.screen, untilShowing: "bob@x: Why is this here?")
    let connection = page.connection
    let adapter = InboxTriageAdapter(connection: connection, open: { _ in })
    let visible = InboxTriageMapping.state(connection: connection, readRevisions: [:]).items
    let mark = try #require(adapter.actions.markAllRead)
    await mark(visible.filter(\.canMarkInBulk), .all, false)
    #expect(!server.requests("PUT", "/v1/sessions/conv_u/read-state").isEmpty)
    #expect(connection.pages?.seenCommentIDs.contains("c1") == true)
  }
}

// MARK: - Feeds Mapping

/// Bulk mark-all-read action wiring for Inbox feeds across scopes and server capabilities.
@MainActor
@Suite("Inbox feeds bulk actions")
struct InboxFeedsMappingTests {
  private static let itemID = "0123456789abcdef0123456789abcdef"
  private static let item =
    #"{"id":"\#(itemID)","user_id":"local","source_session_id":"s1","agent_id":"a","#
    + #""kind":"reminder","title":"Renew the certificate","body_md":"> It expires Friday","#
    + #""links":[],"actions":[{"label":"Renew","prompt":"Renew the certificate"}],"media":[],"#
    + #""primary_link":null,"topic":"t","dedupe_key":"v1:x","status":"unread","#
    + #""resolution":"none","feedback_text":null,"created_at":10,"resolved_at":null,"#
    + #""expires_at":null,"resolution_action":null}"#

  @Test("Advisor passes its configured agent ID without marking another agent's suggestions")
  func bulkAdvisorScope() async throws {
    let server = AppServer()
    let path = "/v1/inbox/items"
    let advisor = "fedcba9876543210fedcba9876543210"
    let item = Self.item.replacingOccurrences(
      of: #""agent_id":"a""#, with: #""agent_id":"\#(advisor)""#)
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"inbox_mark_all_read":true,"proactive_agent_available":true}"#
      ))
    server.route(
      "/v1/proactive-agent/settings",
      .json(
        #"{"workspace_enabled":true,"user_enabled":true,"enabled":true,"can_manage_workspace":true,"agent_id":"\#(advisor)"}"#
      ))
    server.route(path, .json(#"{"data":[\#(item)],"next_cursor":null,"unread_count":20}"#))
    server.route(
      path + "/mark-read",
      .json(
        #"{"marked_ids":["\#(Self.itemID)"],"next_cursor":null,"unread_count":19}"#))
    let connection = try await signedInStore(server)
    let pages = try #require(connection.pages)
    await pages.refreshInboxFeeds()
    let targets = InboxFeedsMapping.items(connection).filter { $0.suggestion?.isAdvisor == true }
    #expect(targets.count == 1)
    let mark = try #require(
      InboxTriageAdapter(connection: connection, open: { _ in }).actions.markAllRead)
    await mark(targets, .advisor, true)
    let bodies = try server.posted(path + "/mark-read")
    #expect(bodies.count == 1 && bodies.first?["agent_id"] as? String == advisor)
    #expect(pages.feeds.unreadCount == 19 && pages.feeds.items.first?.isUnread == false)
  }
}

// MARK: - Triage Requests

/// Live decision answer transitions between the conversation and inbox triage rows.
@MainActor
@Suite("Inbox decision answers")
struct InboxTriageRequestsTests {
  private func card(_ id: String, carrying: String = "s", target: String = "s")
    -> OmnigentCoreFFI.DecisionCard
  {
    OmnigentCoreFFI.DecisionCard(
      id: id, carryingSessionId: carrying, targetSessionId: target, title: "Title",
      detail: "Run it", message: nil, toolInput: nil, kind: .approval,
      permissions: OmnigentCoreFFI.PermissionOptions(
        allowAllEdits: false, allowAutoMode: false, permissionDirectories: [], rememberLabel: nil,
        plan: nil, command: nil, execPolicyAmendment: nil, persistModes: [], antigravity: nil,
        fileChanges: []),
      phase: nil, policyName: nil, acceptsFeedback: false, answered: false)
  }

  private func requests(_ connection: ConnectionStore) -> [InboxItem] {
    InboxTriageMapping.state(connection: connection, readRevisions: [:]).items
      .filter { $0.decision != nil }
  }

  @Test("An answer the server refused stays on its card with the reason")
  func aRefusedAnswer() async throws {
    let connection = try await signedInStore(threeSessionServer())
    let conversation = try #require(connection.conversation("conv_a"))
    let request = card("req", carrying: "conv_a", target: "conv_a")
    conversation.decisions.replace([request])
    await conversation.decisions.resolve(request, with: .approve)
    guard
      case .failed(let message) = ConversationAdapter.decisionPhases(conversation.decisions)["req"]
    else {
      Issue.record("the card lost its failure")
      return
    }
    #expect(!message.isEmpty)
  }

  @Test("An answer shows on its card and its inbox row until the server retires the card")
  func aHeldAnswer() async throws {
    let server = threeSessionServer()
    let resolve = "/v1/sessions/conv_a/elicitations/req/resolve"
    server.route(
      "/v1/sessions/conv_a", method: "GET",
      .json(
        #"""
        {"id":"conv_a","status":"idle","created_at":1,"permission_level":4,
        "pending_elicitations":[{"elicitation_id":"req","params":{"message":"Approve?"}}]}
        """#))
    server.route(resolve, method: "POST", .json("{}"))
    let gate = server.hold(resolve, method: "POST")
    server.route("/v1/sessions/conv_a/items", .json(#"{"data":[],"has_more":false}"#))
    let streams = FakeEventStreamTransport()
    let connection = try await signedInStore(server, streams: streams)
    try await eventually("the list") { connection.sessionList.session("conv_a") != nil }
    let conversation = try #require(connection.conversation("conv_a"))
    let opened = await streams.waitForOpenedStream()
    opened.sink.response(
      status: 200, headers: [HttpHeader(name: "Content-Type", value: "text/event-stream")])
    let heartbeat = #"event: session.heartbeat\#ndata: {"type":"session.heartbeat"}\#n\#n"#
    opened.sink.chunk(bytes: Data(heartbeat.utf8))
    try await eventually("the request") { conversation.decisions.cards.map(\.id) == ["req"] }
    let request = try #require(conversation.decisions.cards.first)
    let approved = DecisionPhase.answered(summary: "Approved")

    let answer = Task { await conversation.decisions.resolve(request, with: .approve) }
    try await eventually("the answer to reach the server") { gate.arrivals == 1 }
    #expect(ConversationAdapter.decisionPhases(conversation.decisions) == ["req": approved])
    #expect(ConversationAdapter.state(conversation, summary: nil).pendingDecisions.isEmpty)
    #expect(requests(connection).map(\.phase) == [approved])
    #expect(requests(connection).first?.isUnresolved == false)

    gate.release()
    await answer.value
    #expect(ConversationAdapter.decisionPhases(conversation.decisions) == ["req": approved])
    #expect(requests(connection).map(\.phase) == [approved])
    #expect(server.requests("POST", resolve).count == 1)
    conversation.decisions.replace([])
    #expect(ConversationAdapter.decisionPhases(conversation.decisions).isEmpty)
    #expect(requests(connection).isEmpty)
  }
}
