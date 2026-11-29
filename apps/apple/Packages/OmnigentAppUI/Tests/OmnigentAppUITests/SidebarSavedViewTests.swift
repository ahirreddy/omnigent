import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI

@MainActor
@Suite("Saved sidebar views")
struct SidebarSavedViewTests {
  @Test("Recent visits persist per account, stay bounded and precede the actual sidebar order")
  func recentVisits() async throws {
    let defaults = try scratchDefaults()
    for index in 0..<60 {
      RecentSessionVisits.record(String(index), account: "one", defaults: defaults)
    }
    for id in ["conv_b", "conv_a", "conv_b"] {
      RecentSessionVisits.record(id, account: "one", defaults: defaults)
    }
    let history = RecentSessionVisits.read(account: "one", defaults: defaults)
    #expect(Array(history.prefix(2)) == ["conv_b", "conv_a"])
    #expect(history.count == 50)
    #expect(RecentSessionVisits.read(account: "two", defaults: defaults).isEmpty)
    let session = try await signedInSession(threeSessionServer())
    let listed = RecentSessionsSwitching.rows(
      session.connection.sessionList, visited: history,
      sidebar: ["conv_c", "conv_a", "conv_b"])
    #expect(listed.map(\.id) == ["conv_b", "conv_a", "conv_c"])
  }

  @Test("A named view restores its settings for its account and deletion can be undone")
  func saveApplyDelete() throws {
    let defaults = try scratchDefaults()
    let store = SidebarSavedViewStore(defaults: defaults)
    var filters = SidebarSessionFilters()
    filters.pullRequest = .draft
    filters.project = "tools"
    let display = SessionDisplayOptions(
      show: .mine, groupBy: .status, sortBy: .created, details: [.branch])
    let view = SidebarSavedView(
      id: "drafts", name: "  Review  ", display: display, filters: filters)
    #expect(store.save(view, in: "one"))
    #expect(!store.save(view, in: "one"))
    #expect(store.problem("review", in: "one") != nil)
    store.choose(filters, in: "one")
    let restored = SidebarSavedViewStore(defaults: defaults)
    #expect(restored.views("two").isEmpty)
    #expect(restored.filters("two") == SidebarSessionFilters())
    let saved = try #require(restored.views("one").first)
    #expect(saved.name == "Review")
    #expect(saved.display == display && saved.filters == filters)
    #expect(restored.filters("one") == filters)
    let index = try #require(restored.delete(saved.id, in: "one"))
    #expect(restored.views("one").isEmpty)
    #expect(restored.save(saved, in: "one", at: index))
    #expect(restored.views("one") == [saved])
  }

  @Test(
    "Filters combine and preserve the open session; an incomplete import is distinct from no PR")
  func filterRows() {
    var draft = SessionRowInfo(harness: "custom")
    draft.pullRequest = SessionRowPullRequest(number: 1, status: "Draft", checkedAt: nil)
    var synced = SessionRowInfo()
    synced.pullRequestsSynced = true
    let state = SidebarViewState(
      list: SessionListViewState(sessions: [
        OmnigentUIComponents.SessionSummary(id: "active", title: "Active"),
        OmnigentUIComponents.SessionSummary(id: "review", title: "Review", status: .running),
        OmnigentUIComponents.SessionSummary(id: "empty", title: "No PR"),
      ]), rowInfo: ["review": draft, "empty": synced],
      projects: [
        SessionProject(id: "tools", name: "Tools", sessionIds: ["review"])
      ])
    var filters = SidebarSessionFilters()
    filters.pullRequest = .none
    #expect(filters.matching(state).map(\.id) == ["empty"])
    filters.pullRequest = .open
    filters.harness = "custom"
    filters.status = "Working"
    filters.project = "tools"
    #expect(filters.matching(state, keeping: "active").map(\.id) == ["active", "review"])
    filters.pullRequest = .closed
    #expect(filters.matching(state).isEmpty)
  }

  @Test(
    "Empty palette reads archive-inclusive recents after a restart without changing the loaded sidebar"
  )
  func archiveInclusivePalette() async throws {
    let server = threeSessionServer()
    let session = try await signedInSession(server)
    let selection = WindowSelection()
    let adapter = PaletteAdapter(session: session, selection: selection.binding)
    #expect(adapter.state.sessions.count == 3)
    server.route(
      "/v1/sessions", method: "GET",
      .json(
        #"{"data":[{"id":"previous","title":"Recovered session","status":"idle","created_at":1,"updated_at":40,"archived":true}],"has_more":false}"#
      ))
    let recent = await adapter.recentSessions(limit: 5)
    let row = try #require(recent?.titles.first)
    #expect(row.target == .session("previous"))
    #expect(row.detail.hasPrefix("Archived"))
    #expect(adapter.state.sessions.count == 3)
    let read = try #require(server.requests("GET", "/v1/sessions").last)
    let parameters = URLComponents(string: read.url)?.queryItems ?? []
    #expect(parameters.contains(URLQueryItem(name: "include_archived", value: "true")))
    #expect(parameters.contains(URLQueryItem(name: "limit", value: "5")))
    #expect(!parameters.contains { $0.name == "search_query" })
  }
}

#if os(macOS)
  extension ConnectedWindowFlowTests {
    @Test(
      "Saved sidebar views follow the server flag, apply filters and undo a deletion in the connected window"
    )
    func manageSavedSidebarViews() async throws {
      let server = threeSessionServer()
      let previousDisplay = SidebarDisplayDefaults.load()
      defer { SidebarDisplayDefaults.save(previousDisplay) }
      let disabled = try await mounted(server)
      #expect(disabled.view.sidebarActions.savedViews == nil)
      disabled.screen.close()
      server.route(
        "/v1/info",
        .json(
          #"{"single_user":true,"accounts_enabled":false,"features":{"sidebar_saved_views":true}}"#)
      )
      let mounted = try await mounted(server, page: .inbox)
      defer { mounted.screen.close() }
      try await settle(mounted.screen, until: "saved view actions") {
        mounted.view.savedViewActions != nil
      }
      let model = mounted.view.sidebarModel
      model.savedViews = SidebarSavedViewStore(defaults: try scratchDefaults())
      let actions = try #require(mounted.view.sidebarActions.savedViews)
      let account = try #require(mounted.view.savedViewAccount)
      let named = SidebarSavedView(
        name: "Merged work", display: SessionDisplayOptions(groupBy: .status),
        filters: {
          var choice = SidebarSessionFilters()
          choice.pullRequest = .closed
          return choice
        }())
      #expect(model.savedViews.save(named, in: account))
      actions.apply(named.id)
      try await settle(mounted.screen, untilShowing: "No sessions match these filters")
      #expect(mounted.view.sidebarState.display.groupBy == .status)
      actions.delete(named.id)
      let undo = try #require(mounted.view.sidebarState.undo)
      mounted.view.sidebarActions.undo?(undo)
      #expect(model.savedViews.views(account) == [named])
      actions.save()
      try await settle(mounted.screen, until: "naming a view") { model.namingViewFor == account }
    }
  }
#endif
