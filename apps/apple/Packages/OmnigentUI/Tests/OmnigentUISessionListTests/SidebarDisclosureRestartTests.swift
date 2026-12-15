import Foundation
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
#endif

@MainActor
@Suite("Saved sidebar disclosures", .serialized)
struct SidebarDisclosureRestartTests {
  @Test("A collapsed family stays closed as its status and date group change")
  func groupedDisclosure() throws {
    var state = FamilyFixture.state()
    state.display.groupBy = .status
    state.list.unreadIds = ["impl"]
    let layouts = SidebarSectionLayouts()
    func toggle(_ key: String, _ collapse: Bool) {
      if collapse {
        state.collapsedFamilies.insert(key)
      } else {
        state.collapsedFamilies.remove(key)
      }
    }
    func family() throws -> SidebarFamilyLayout {
      let section = try #require(
        SidebarSections.sections(state).first {
          $0.sessions.contains(FamilyFixture.coordinator)
        })
      layouts.update(state, setCollapsed: toggle)
      return layouts.layout(section, state: state)
    }
    let initial = try family()
    guard case .head(_, let collapse) = initial.family(of: FamilyFixture.coordinator) else {
      Issue.record("Missing family disclosure")
      return
    }
    collapse()
    state.list.unreadIds = []
    for grouping in [SessionGrouping.status, .updated, .created, .harness, .default] {
      state.display.groupBy = grouping
      #expect(try !family().visible.contains(FamilyFixture.implementation))
      let order = SidebarNavigationOrder.sessionIDs(state, collapsed: [], expandedProjects: [])
      #expect(order.contains("coord") && !order.contains("impl") && !order.contains("review"))
    }
    let moved = try family()
    guard case .head(_, let expand) = moved.family(of: FamilyFixture.coordinator) else {
      Issue.record("Missing collapsed head")
      return
    }
    expand()
    state.display.groupBy = .status
    state.list.unreadIds = ["impl"]
    #expect(try family().visible.contains(FamilyFixture.implementation))
  }

  #if os(macOS)
    private func window(_ spy: SidebarSpy, defaults: UserDefaults) -> OffscreenWindow<NSView> {
      var context = NativeViewContext()
      context.settingsDefaults = defaults
      return OffscreenWindow(
        SidebarHarness(spy: spy, in: context),
        width: 320, height: 850)
    }

    private func toggle(_ id: String, in window: OffscreenWindow<NSView>) async throws {
      let button = try #require(
        window.allViews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == id
        })
      button.performClick(nil)
      await window.settleTasks()
    }

    @Test("A fresh native sidebar restores disclosures before and after listing sessions")
    func restart() async throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      let account = "https://example.test\nviewer"
      var state = SidebarFixture.state
      state.disclosureAccount = account
      state.grids = [SidebarGrid(id: "grid", title: "Grid")]
      var automation = SessionProject(id: "runs", name: "Automation", sessionIds: ["beta"])
      automation.isPlaceholder = true
      state.projects = [automation]

      let first = window(SidebarSpy(state), defaults: defaults)
      let firstTable = try #require(first.list?.delegate as? MacSidebarTable.Coordinator)
      #expect(!firstTable.outline.destinations.contains(.session("beta")))
      for id in [
        "sidebar-project-toggle-runs", "sidebar-disclosure-Pinned", "sidebar-disclosure-Grids",
      ] {
        try await toggle(id, in: first)
      }
      #expect(firstTable.outline.destinations.contains(.session("beta")))
      first.close()

      var empty = SidebarViewState(list: SessionListViewState(sessions: []))
      empty.disclosureAccount = account
      let spy = SidebarSpy(empty)
      let restored = window(spy, defaults: defaults)
      defer { restored.close() }
      let table = try #require(restored.list?.delegate as? MacSidebarTable.Coordinator)
      var cached = state
      cached.savedListNotice = .refreshing("Updating saved sessions")
      cached.list.sessions[0].isPinned = false
      spy.state = cached
      await restored.settleTasks()
      spy.state = state
      await restored.settleTasks()
      #expect(table.outline.destinations.contains(.session("beta")))
      #expect(!table.outline.destinations.contains(.session("pinned")))
      #expect(!table.outline.destinations.contains(.grid("grid")))
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults).isEmpty)

      try await toggle("sidebar-project-toggle-runs", in: restored)
      #expect(!table.outline.destinations.contains(.session("beta")))
      let closed = window(SidebarSpy(state), defaults: defaults)
      defer { closed.close() }
      let reopened = try #require(closed.list?.delegate as? MacSidebarTable.Coordinator)
      #expect(!reopened.outline.destinations.contains(.session("beta")))

      spy.state.disclosureAccount = "https://example.test\nother-viewer"
      await restored.settleTasks()
      #expect(!table.outline.destinations.contains(.session("beta")))
      #expect(table.outline.destinations.contains(.session("pinned")))
      #expect(table.outline.destinations.contains(.grid("grid")))
    }

    @Test("Older sidebar preferences follow one account, including Show All and nested reveal")
    func legacy() throws {
      let suite = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: suite))
      defer { defaults.removePersistentDomain(forName: suite) }
      defaults.set("Pinned\nProjects", forKey: SidebarNavigationOrder.collapsedSectionsKey)
      defaults.set("one", forKey: SidebarNavigationOrder.expandedProjectsKey)
      ProjectShowAll.set("one", true, in: defaults)
      for account in ["a", "b", "a"] {
        SidebarNavigationOrder.adoptLegacyDisclosures(for: account, defaults: defaults)
      }
      var state = SidebarFixture.state
      state.disclosureAccount = "a"
      #expect(SidebarNavigationOrder.expandedProjects(account: "a", defaults: defaults) == ["one"])
      #expect(ProjectShowAll.shows("one", account: "a", in: defaults))
      #expect(!ProjectShowAll.shows("one", account: "b", in: defaults))
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults).isEmpty)
      state.projects = [SessionProject(id: "two", name: "Work", sessionIds: ["beta"])]
      _ = SidebarNavigationOrder.reveal("beta", in: state, defaults: defaults)
      #expect(SidebarNavigationOrder.sessionIDs(state, defaults: defaults).contains("beta"))
      state.disclosureAccount = "b"
      #expect(SidebarNavigationOrder.expandedProjects(account: "b", defaults: defaults).isEmpty)
      #expect(SidebarNavigationOrder.pinnedIDs(state, defaults: defaults) == ["pinned"])
    }
  #endif
}
