#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// What a pointer, the keyboard and VoiceOver do to the rows of the whole sidebar.
  @Suite("Sidebar: rows driven by events", .serialized)
  @MainActor
  struct SidebarRowEventTests {
    /// The title field of the row being renamed in place; the search field is not it.
    private func renameField(_ screen: OffscreenWindow<NSView>) -> NSTextField? {
      screen.allViews.compactMap { $0 as? NSTextField }
        .first { $0.isEditable && !($0 is NSSearchField) }
    }

    private func beginRename(_ screen: OffscreenWindow<NSView>) throws -> NSTextField {
      let point = try screen.center(ofRow: SidebarFixture.betaRow)
      try screen.click(point, clickCount: 1)
      try screen.click(point, clickCount: 2)
      screen.settle(0.2)
      let field = try #require(renameField(screen))
      try screen.click(field)
      return field
    }

    @Test("An in-place rename saves when a click on another row takes the focus from its field")
    func renameCommitsOnFocusLoss() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      let field = try beginRename(screen)
      field.currentEditor()?.moveToEndOfDocument(nil)
      try screen.type(" two")
      #expect(spy.calls.isEmpty, "nothing is saved while the field has the focus")
      try screen.clickRow(SidebarFixture.gammaRow)
      #expect(spy.calls == ["rename beta Beta two"])
      #expect(renameField(screen) == nil)
    }

    @Test("Escape in the in-place field abandons the rename")
    func renameCancelsOnEscape() throws {
      let spy = SidebarSpy(SidebarFixture.state)
      let screen = OffscreenWindow(SidebarHarness(spy: spy), width: 300, height: 800)
      defer { screen.close() }
      _ = try beginRename(screen)
      try screen.type(" two")
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(renameField(screen) == nil)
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
