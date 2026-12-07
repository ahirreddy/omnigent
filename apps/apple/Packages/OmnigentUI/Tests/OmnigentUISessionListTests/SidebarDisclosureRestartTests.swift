#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @MainActor
  @Suite("Saved sidebar disclosures", .serialized)
  struct SidebarDisclosureRestartTests {
    private func window(_ spy: SidebarSpy, defaults: UserDefaults) -> OffscreenWindow<some View> {
      OffscreenWindow(
        SidebarHarness(spy: spy).defaultAppStorage(defaults).environment(
          \.usesAppKitSidebarRows, true),
        width: 320, height: 850)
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
        let button = try #require(
          first.allViews.compactMap { $0 as? NSButton }.first {
            $0.accessibilityIdentifier() == id
          })
        button.performClick(nil)
        await first.settleTasks()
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
  }
#endif
