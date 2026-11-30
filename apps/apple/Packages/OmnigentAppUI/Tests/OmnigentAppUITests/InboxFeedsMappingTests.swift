import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

/// The Inbox rows and badge of the server's feeds: agent-posted items and automation failures,
/// shown only where `/v1/info` offers them.
@MainActor
@Suite("Inbox feeds mapping")
struct InboxFeedsMappingTests {
  private typealias Fixtures = ConversationFixtures

  private static let itemID = "0123456789abcdef0123456789abcdef"
  private static let item =
    #"{"id":"\#(itemID)","user_id":"local","source_session_id":"s1","agent_id":"a","#
    + #""kind":"reminder","title":"Renew the certificate","body_md":"> It expires Friday","#
    + #""links":[{"type":"session","ref":"s1"},{"type":"url","ref":"https://example.com/c"}],"#
    + #""actions":[{"label":"Renew","prompt":"Renew the certificate"}],"#
    + #""media":[{"type":"chart","chart":{"version":1,"type":"line","title":"Days","#
    + #""x":["a","b"],"series":[{"name":"left","values":[2,1]}],"#
    + #""highlight":{"from":"a","to":"b"},"markers":[{"x":"b","label":"now"}]}}],"#
    + #""primary_link":null,"topic":"t","dedupe_key":"v1:x","status":"unread","#
    + #""resolution":"none","feedback_text":null,"created_at":10,"resolved_at":null,"#
    + #""expires_at":null,"resolution_action":null}"#

  private func connection(offered: Bool) async throws -> ConnectionStore {
    let info =
      offered
      ? #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"scheduled_task_inbox":true}"#
      : #"{"single_user":true,"accounts_enabled":false}"#
    let connection = try await Fixtures.connection(routes: [
      "/v1/info": .json(info),
      "/v1/inbox/items": .json(
        #"{"data":[\#(Self.item)],"next_cursor":null,"unread_count":4,"unread_count_capped":true}"#
      ),
      "/v1/scheduled-tasks/inbox": .json(
        #"{"data":[{"task_id":"t1","task_name":"Nightly","run_id":"r1","scheduled_at":5,"#
          + #""finished_at":20,"error_code":"host_offline"}],"next_cursor":"5:t1"}"#),
    ])
    connection.sessionList.apply(
      .reset(sessions: [Fixtures.summary("s1", updatedAt: 1, title: "Cert rotation")]))
    connection.sessionList.unreadIDs = []
    let pages = try #require(connection.pages)
    await pages.loadOffered()
    await pages.refreshInboxFeeds()
    return connection
  }

  @Test("agent items and failures become rows with their details")
  func rows() async throws {
    let connection = try await connection(offered: true)
    let state = InboxTriageMapping.state(connection: connection, readRevisions: [:])
    let suggestion = try #require(state.items.first { $0.kind == .suggestion })
    #expect(suggestion.id == "suggestion-\(Self.itemID)")
    #expect(suggestion.preview == "It expires Friday")
    #expect(suggestion.isUnread)
    let details = try #require(suggestion.suggestion)
    #expect(details.kindLabel == "Reminder")
    #expect(details.actions == ["Renew"])
    #expect(details.links.map(\.title) == ["Open session", "https://example.com/c"])
    #expect(details.links.first?.sessionID == "s1")
    #expect(details.sourceTitle == "Cert rotation")
    #expect(details.dismissChoices.map(\.title).first == "Already done")
    let chart = try #require(details.charts.first)
    #expect(chart.highlight == 0...1)
    #expect(chart.markers == [1: "now"])

    let failure = try #require(state.items.first { $0.kind == .automationFailure })
    #expect(failure.automationFailure?.automationID == "t1")
    #expect(failure.preview == "Host \u{00B7} The host was offline.")
    #expect(failure.date == Date(timeIntervalSince1970: 20))
    #expect(state.hasMoreAutomations && !state.hasMoreSuggestions)
    #expect(state.unreadSuggestionCount == 4 && state.unreadSuggestionsCapped)
  }

  @Test("Omni Advisor's items are marked and named for it, and its tab follows its settings")
  func advisor() async throws {
    let settings =
      #"{"workspace_enabled":true,"user_enabled":true,"enabled":true,"#
      + #""can_manage_workspace":false,"agent_id":"a"}"#
    let connection = try await Fixtures.connection(routes: [
      "/v1/info": .json(
        #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"#
          + #""proactive_agent_available":true}"#),
      "/v1/inbox/items": .json(
        #"{"data":[\#(Self.item)],"next_cursor":null,"unread_count":1,"unread_count_capped":false}"#
      ),
      "/v1/proactive-agent/settings": .json(settings),
    ])
    let pages = try #require(connection.pages)
    #expect(
      InboxTriageMapping.state(connection: connection, readRevisions: [:]).advisorTab == .loading,
      "the tab waits for the advisor's settings")
    await pages.refreshInboxFeeds()
    let state = InboxTriageMapping.state(connection: connection, readRevisions: [:])
    #expect(state.advisorTab == .shown && !state.advisorSettingsFailed)
    let details = try #require(state.items.first { $0.kind == .suggestion }?.suggestion)
    #expect(details.isAdvisor)
    #expect(details.kindLabel == "Omni Advisor \u{00B7} Reminder")

    #expect(InboxFeedsMapping.advisorTab(.failed(.InvalidState(message: "x"))) == .hidden)
    #expect(InboxFeedsMapping.advisorTab(.loading) == .loading)
  }

  @Test("a server that offers neither feed lists neither, and they are never read")
  func notOffered() async throws {
    let connection = try await connection(offered: false)
    let state = InboxTriageMapping.state(connection: connection, readRevisions: [:])
    #expect(!state.items.contains { $0.kind == .suggestion || $0.kind == .automationFailure })
  }

  @Test("the badge adds unread agent items and failures, and says when there may be more")
  func badge() async throws {
    let connection = try await connection(offered: true)
    let list = connection.sessionList
    let counts = SidebarAdapter.counts(list.attentionTotals, list: list, pages: connection.pages)
    // One failure and four unread items, capped: "5+".
    #expect(counts.inbox == 5)
    #expect(counts.inboxIsAtLeast)
    #expect(counts.inboxBadge == "5+")

    connection.pages?.feeds.markFailureRead("r1")
    let read = SidebarAdapter.counts(list.attentionTotals, list: list, pages: connection.pages)
    #expect(read.inbox == 4)

    let none = try await self.connection(offered: false)
    let plain = SidebarAdapter.counts(
      none.sessionList.attentionTotals, list: none.sessionList, pages: none.pages)
    #expect(plain.inbox == 0 && plain.inboxBadge == nil)
  }

  @Test("unread sessions count once each; one needing you counts as its approvals")
  func sessionCounts() async throws {
    let connection = try await Fixtures.connection()
    connection.sessionList.apply(
      .reset(sessions: [
        Fixtures.summary("idle", updatedAt: 1),
        Fixtures.summary("waiting", status: .needsResponse, updatedAt: 2, pendingRequests: 2),
      ]))
    connection.sessionList.unreadIDs = ["idle", "waiting"]
    let list = connection.sessionList
    let counts = SidebarAdapter.counts(list.attentionTotals, list: list, pages: nil)
    #expect(SidebarAdapter.approvals(list.attentionTotals) == 2)
    #expect(counts.inbox == 3, "the waiting session's two approvals and the unread idle one")
  }
}

extension InboxFeedsMappingTests {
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

  @Test("Whole filters use the advertised batch route; search and older servers mark exact matches")
  func bulkSuggestionScope() async throws {
    let path = "/v1/inbox/items"
    let secondID = "fedcba9876543210fedcba9876543210"
    let second = Self.item.replacingOccurrences(of: Self.itemID, with: secondID)
    for bulk in [true, false] {
      let server = AppServer()
      server.route(
        "/v1/info",
        .json(
          #"{"single_user":true,"accounts_enabled":false,"inbox_items_available":true,"inbox_mark_all_read":\#(bulk)}"#
        ))
      server.route(
        path,
        .json(
          #"{"data":[\#(Self.item),\#(second)],"unread_count":2,"next_cursor":null}"#))
      server.route(
        path + "/mark-read", method: "POST",
        .json(
          #"{"marked_ids":["\#(Self.itemID)"],"unread_count":1,"unread_count_capped":false,"next_cursor":null}"#
        ))
      for (id, item) in [(Self.itemID, Self.item), (secondID, second)] {
        let read = item.replacingOccurrences(
          of: #""status":"unread""#, with: #""status":"read","unread_count":1"#)
        server.route(path + "/" + id, method: "PATCH", .json(read))
      }
      let connection = try await signedInStore(server)
      let pages = try #require(connection.pages)
      await pages.refreshInboxFeeds()
      let visible = InboxFeedsMapping.items(connection)
      #expect(visible.count == 2)
      let mark = try #require(
        InboxTriageAdapter(connection: connection, open: { _ in }).actions.markAllRead)
      let first = Array(visible.prefix(1))
      await mark(first, .awaiting, true)
      await mark(first, .advisor, true)
      #expect(server.requests("POST", path + "/mark-read").isEmpty)
      await mark(first, .all, false)
      #expect(server.requests("PATCH", path + "/" + Self.itemID).count == 1)
      #expect(server.requests("PATCH", path + "/" + secondID).isEmpty)
      await pages.feeds.refreshItems()
      await mark(visible, .unread, true)
      let bodies = try server.posted(path + "/mark-read")
      #expect(bodies.count == (bulk ? 1 : 0))
      #expect(bodies.allSatisfy { $0.isEmpty })
      #expect(server.requests("PATCH", path + "/" + Self.itemID).count == (bulk ? 1 : 2))
      #expect(server.requests("PATCH", path + "/" + secondID).count == (bulk ? 0 : 1))
      #expect(pages.feeds.items.filter { $0.isUnread }.map(\.id) == (bulk ? [secondID] : []))
    }
  }
}
