#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Drags arriving at the sidebar through AppKit's destination protocol, with no real drag.
  @Suite("Sidebar drops, delivered", .serialized)
  @MainActor
  struct SidebarDropGapsTests {
    private func bitmapData(_ screen: OffscreenWindow<NSView>) throws -> Data {
      let bitmap = try #require(screen.host.bitmapImageRepForCachingDisplay(in: screen.host.bounds))
      screen.host.cacheDisplay(in: screen.host.bounds, to: bitmap)
      return try #require(bitmap.tiffRepresentation)
    }

    @Test("A session's drag reaches the target with its id, outlining it while over")
    func deliversSession() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let point = try screen.center(ofRow: SidebarFixture.pinnedRow)
      let empty = try bitmapData(screen)
      let arrival = try screen.dragEnters(SidebarDragItem.session("beta").payload, at: point)
      let cell = try #require(arrival.0 as? MacSidebarSessionCell)
      #expect(cell.face.dropTarget != nil)
      #expect(try bitmapData(screen) != empty, "outlined while the drag is over it")
      try await screen.dragDrops(arrival)
      #expect(spy.calls == ["drop beta pin(slotOf: Optional(\"pinned\"))"])
      #expect(cell.face.dropTarget == nil)
      #expect(try bitmapData(screen) == empty, "the outline leaves with the drop")
    }

    @Test("A drag from outside the app is not a sidebar item")
    func ignoresOutsiders() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let point = try screen.center(ofRow: SidebarFixture.pinnedRow)
      let arrival = try screen.dragEnters("https://example.test", at: point)
      let cell = try #require(arrival.0 as? MacSidebarSessionCell)
      #expect(cell.face.dropTarget == nil)
      try await screen.dragDrops(arrival)
      #expect(spy.calls.isEmpty)
    }

    @Test("Dropping a session on the Pinned header pins it")
    func ontoPinnedHeader() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try await screen.drop(
        SidebarDragItem.session("beta").payload, at: try screen.center(ofRow: 5))
      #expect(spy.calls == ["drop beta pin(slotOf: nil)"])
    }

    @Test("Dropping on a pinned row takes its slot; on the Sessions list unpins")
    func ontoRows() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      try await screen.drop(
        SidebarDragItem.session("beta").payload,
        at: try screen.center(ofRow: SidebarFixture.pinnedRow))
      try await screen.drop(
        SidebarDragItem.session("pinned").payload,
        at: try screen.center(ofRow: SidebarFixture.gammaRow))
      #expect(spy.calls == ["drop beta pin(slotOf: Optional(\"pinned\"))", "drop pinned unpin"])
    }

    /// What the sidebar asked for, without the open folder's page read.
    private func asked(_ spy: SidebarSpy) -> [String] {
      spy.calls.filter { !$0.hasPrefix("load project") }
    }

    @Test("A loose session dropped on a folder, or on a row inside one, is filed in that project")
    func ontoProjects() async throws {
      let spy = GroupSortFixture.openSpy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 900)
      defer { screen.close() }
      let loose = SidebarDragItem.session("loose").payload
      // Home is the closed folder under Work's three rows.
      let homeFolder = GroupSortFixture.firstWorkRow + 3
      try await screen.drop(loose, at: try screen.center(ofRow: homeFolder))
      try await screen.drop(loose, at: try screen.center(ofRow: GroupSortFixture.firstWorkRow))
      #expect(
        asked(spy) == [
          "drop loose \(SidebarDropAction.move(to: GroupSortFixture.home, unpin: false))",
          "drop loose \(SidebarDropAction.move(to: GroupSortFixture.work, unpin: false))",
        ])
    }

    @Test(
      "A filed session dropped on a Sessions row, or on the Sessions header, leaves its project")
    func outOfAProject() async throws {
      let spy = GroupSortFixture.openSpy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 900)
      defer { screen.close() }
      try await screen.drop(
        SidebarDragItem.session("w1").payload,
        at: try screen.center(ofRow: GroupSortFixture.looseRow))
      try await screen.drop(
        SidebarDragItem.session("w2").payload,
        at: try screen.center(ofRow: GroupSortFixture.looseRow - 1))
      let ungrouped = SidebarDropAction.ungroup(unpin: false)
      #expect(asked(spy) == ["drop w1 \(ungrouped)", "drop w2 \(ungrouped)"])
    }

    @Test("A folder dropped on another folder takes its place; dropped on itself nothing moves")
    func reordersProjects() async throws {
      let spy = GroupSortFixture.openSpy()
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 320, height: 900)
      defer { screen.close() }
      let work = SidebarDragItem.project("work").payload
      try await screen.drop(work, at: try screen.center(ofRow: GroupSortFixture.workFolder))
      #expect(asked(spy).isEmpty)
      try await screen.drop(work, at: try screen.center(ofRow: GroupSortFixture.firstWorkRow + 3))
      #expect(asked(spy) == ["reorder home,work"])
    }

    @Test("While selecting sessions, a drop does nothing")
    func whileSelecting() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 340, height: 800)
      defer { screen.close() }
      let drag = SidebarDragItem.session("beta").payload
      let arrival = try screen.dragEnters(drag, at: screen.center(ofRow: 5))
      #expect(arrival.0 is MacSidebarHeadingCell)
      try screen.clickListElement("toggle-selection-mode")
      #expect(try screen.dropDestinations(at: screen.center(ofRow: 5)).isEmpty)
      try await screen.dragDrops(arrival)
      try await screen.drop(drag, at: screen.center(ofRow: SidebarFixture.pinnedRow))
      #expect(spy.calls.isEmpty)
    }

    @Test("Delete archives the selected session, and does nothing without one")
    func deleteCommand() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let list = try #require(screen.list as? MacSidebarListView)
      #expect(screen.window.makeFirstResponder(list))
      try screen.press(keyCode: 51, characters: "\u{7F}")
      #expect(spy.calls.isEmpty)
      spy.selection = .session("beta")
      #expect(await screen.waitUntil { list.selectedRow == SidebarFixture.betaRow })
      try screen.press(keyCode: 51, characters: "\u{7F}")
      #expect(spy.calls == ["archive beta true"])
    }
  }
#endif
