#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension MacSidebarNavigationTests {
    @Test("Native pinned rows refresh in the mounted sidebar without replacing its table")
    func mountedGadgets() async throws {
      let spy = SidebarSpy(SidebarViewState(list: .init(sessions: [])))
      var opened: [String] = []
      let sidebar = SidebarView(
        state: spy.state, selection: .constant(nil), searchText: .constant(""), actions: spy.actions
      )
      func context(_ account: String, revision: Int) -> NativeViewContext {
        var context = NativeViewContext()
        context.openGadgets = OpenGadgetsAction(
          account: account, revision: revision, open: { _ in },
          openPin: { opened.append(account + $0) }, refresh: {},
          loadPins: { [GadgetPin(id: account, name: "Pinned \(revision)")] })
        return context
      }
      let view = sidebar.makeView(in: context("one", revision: 0))
      let screen = OffscreenWindow(view, width: 320, height: 700)
      defer { screen.close() }
      let table = try #require(screen.list as? MacSidebarListView)
      func pin(_ id: String) -> MacSidebarNavigationButton? {
        screen.allViews.compactMap { $0 as? MacSidebarNavigationButton }
          .first { $0.accessibilityIdentifier() == "sidebar-gadget-" + id }
      }
      #expect(await screen.waitUntil { pin("one")?.accessibilityLabel() == "Pinned 0" })
      sidebar.update(view, in: context("one", revision: 1))
      #expect(await screen.waitUntil { pin("one")?.accessibilityLabel() == "Pinned 1" })
      sidebar.update(view, in: context("two", revision: 0))
      #expect(await screen.waitUntil { pin("two") != nil && pin("one") == nil })
      #expect(screen.list === table)
      #expect(pin("two")?.accessibilityPerformPress() == true)
      #expect(opened == ["twotwo"])
    }

    @Test("Gadget pins follow the viewer, survive refresh failure and open independently")
    func gadgetShelf() async throws {
      let state = SidebarViewState(list: SessionListViewState(sessions: []))
      let actions = SidebarActions(sessions: .init())
      let pin = GadgetPin(id: "results", name: "Results")
      var opened: [String] = []
      var fails = false
      func action(_ account: String) -> OpenGadgetsAction {
        OpenGadgetsAction(
          account: account, revision: 0,
          open: { opened.append($0 ?? "directory") }, openPin: { opened.append($0) },
          refresh: { opened.append("refresh") },
          loadPins: {
            if fails { throw URLError(.timedOut) }
            return [pin]
          })
      }
      let first = action("first")
      let loaded = await SidebarGadgets.Snapshot().refreshed(using: first)
      #expect(loaded.failure == nil && loaded.pins == [pin])
      fails = true
      let stale = await loaded.refreshed(using: first)
      let shelf = SidebarGadgets(first, snapshot: stale)
      #expect(stale.failure != nil && stale.pins == [pin])
      let items = SidebarNavigationItem.rows(state, gadgets: shelf, filters: true)
      let index = try #require(items.firstIndex(of: .gadgets))
      #expect(items.dropFirst(index + 1).first == .gadget(pin))
      let cell = MacSidebarNavigationCell()
      for item in [SidebarNavigationItem.gadgets, .gadget(pin)] {
        let source = try #require(
          SidebarNavigationSource(
            item, state: state, selection: nil, actions: actions, gadgets: shelf))
        cell.show(
          source, environment: .init(), fonts: .init(), select: { opened.append("selected") })
        #expect(cell.button.accessibilityPerformPress())
        if item == .gadgets {
          let menu = try #require(cell.button.gadgetMenu())
          #expect(menu.items.first?.title == stale.failure)
          let refresh = try #require(
            menu.items.firstIndex { $0.title == SidebarGadgets.refreshTitle })
          menu.performActionForItem(at: refresh)
        } else {
          #expect(cell.button.gadgetMenu() == nil)
          #expect(cell.button.toolTip == nil)
        }
      }
      #expect(opened == ["directory", "refresh", pin.id])
      let second = action("second")
      #expect(SidebarGadgets(second, snapshot: stale).snapshot.pins.isEmpty)
      let failed = await stale.refreshed(using: second)
      #expect(failed.failure != nil && failed.pins.isEmpty)
    }
  }
#endif
