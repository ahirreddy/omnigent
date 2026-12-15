#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension OffscreenWindow {
    var sidebarTitleField: MacSidebarTitleField? {
      allViews.compactMap { $0 as? MacSidebarTitleField }.first
    }

    func beginSidebarRename(at index: Int) async throws -> MacSidebarTitleField {
      let point = try center(ofRow: index)
      try click(point, clickCount: 1)
      try click(point, clickCount: 2)
      #expect(await waitUntil { sidebarTitleField?.currentEditor() != nil })
      return try #require(sidebarTitleField)
    }
  }

  /// What a pointer, the keyboard and VoiceOver do to the rows of the whole sidebar.
  @Suite("Sidebar: rows driven by events", .serialized)
  @MainActor
  struct SidebarRowEventTests {
    @Test("An in-place rename saves when a click on another row takes the focus from its field")
    func renameCommitsOnFocusLoss() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let field = try await screen.beginSidebarRename(at: SidebarFixture.betaRow)
      field.currentEditor()?.moveToEndOfDocument(nil)
      try screen.type(" two")
      #expect(spy.calls.isEmpty, "nothing is saved while the field has the focus")
      try screen.clickRow(SidebarFixture.gammaRow)
      #expect(spy.calls == ["rename beta Beta two"])
      #expect(await screen.waitUntil { screen.sidebarTitleField == nil })
    }

    @Test("Escape in the in-place field abandons the rename")
    func renameCancelsOnEscape() async throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      _ = try await screen.beginSidebarRename(at: SidebarFixture.betaRow)
      try screen.type(" two")
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(await screen.waitUntil { screen.sidebarTitleField == nil })
      #expect(spy.calls.isEmpty)
    }

    @Test("VoiceOver's New session in project action on a folder starts a session there")
    func folderAccessibilityAction() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let home = GroupSortFixture.home
      spy.state.projects = [home]
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let folder = try #require(
        screen.allViews.compactMap { $0 as? MacSidebarProjectCell }.first {
          $0.accessibilityIdentifier() == "sidebar-project-home"
        })
      let action = try #require(
        folder.accessibilityCustomActions()?.first {
          $0.name == "New session in project"
        })
      #expect(action.handler?() == true)
      screen.settle()
      #expect(spy.calls == ["new in home"])
    }
  }
#endif
