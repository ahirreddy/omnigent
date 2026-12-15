#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Opens the same View menu that follows the active window's sidebar.
  @MainActor
  func sessionListMenuWindow(_ display: SessionListCommandActions?) -> OffscreenWindow<NSView> {
    var context = NativeViewContext()
    context.sessionListCommands = display
    let host = NSView()
    host.menu = OmnigentCommands(context: { context }).menu("View", groups: [.sessionList])
    return OffscreenWindow(host, width: 200, height: 40)
  }

  extension OffscreenWindow {
    func sessionListItem() throws -> NSMenuItem {
      let menu = try #require(try contextMenu(at: CGPoint(x: 60, y: 20)))
      menu.delegate?.menuNeedsUpdate?(menu)
      menu.update()
      return try #require(menu.item(named: "Session List"))
    }
  }

  /// What the menu bar reads from the window.
  @MainActor
  final class PublishedDisplay {
    var actions: SessionListCommandActions?

    func window(_ state: SidebarViewState, actions: SidebarActions) -> OffscreenWindow<NSView> {
      let shell = AppShell(
        sidebar: state, selection: .constant(nil), searchText: .constant(""), actions: actions
      ) { _, context in
        self.actions = context.sessionListCommands
        return NSView()
      }
      return OffscreenWindow(shell.makeView(in: .init()), width: 900, height: 600)
    }
  }

  /// A sidebar section header is one accessibility element, so the display menu in it is out of
  /// reach of the keyboard and of assistive clients. The menu bar offers the same choices.
  @Suite("Commands: the session list's display options in the View menu", .serialized)
  @MainActor
  struct SessionListCommandsTests {
    @Test("Session List holds the sidebar's display menu, and a choice writes its option")
    func choosesAScope() throws {
      var written: [SessionDisplayOptions] = []
      let options = SessionDisplayOptions()
      let screen = sessionListMenuWindow(
        SessionListCommandActions(options: options, showsShared: false) { written.append($0) })
      defer { screen.close() }
      let list = try screen.sessionListItem()
      #expect(list.isEnabled)
      let menu = try #require(list.submenu)
      #expect(menu.item(named: "Grouping") != nil)
      #expect(menu.item(named: "Ordering") != nil)
      #expect(menu.item(named: "Show") != nil)
      try screen.choose(SessionShowScope.archived.title, in: menu)
      #expect(written.last?.show == .archived)
      #expect(written.last?.groupBy == options.groupBy)
    }

    @Test("Session List is disabled in a window with no session list")
    func disabledWithoutAList() throws {
      let screen = sessionListMenuWindow(nil)
      defer { screen.close() }
      let list = try screen.sessionListItem()
      #expect(!list.isEnabled)
    }

    @Test("One value stays published while the options are the same, and writes with the latest")
    func keepsItsIdentity() throws {
      let relay = FocusedActionsRelay<SessionListCommandActions>()
      var written: [String] = []
      let options = SessionDisplayOptions()
      _ = relay.publish(
        SessionListCommandActions(options: options, showsShared: true) { _ in
          written.append("first")
        })
      let published = try #require(
        relay.publish(
          SessionListCommandActions(options: options, showsShared: true) { _ in
            written.append("second")
          }))
      #expect(relay.publications == 1)
      published.set(options)
      #expect(written == ["second"])

      let archived = try #require(
        relay.publish(
          SessionListCommandActions(
            options: SessionDisplayOptions(show: .archived), showsShared: true
          ) { _ in }))
      #expect(relay.publications == 2, "the menu's checkmark moves")
      #expect(archived.options.show == .archived)
    }

    @Test("The window publishes its sidebar's options, and a write reaches the sidebar's action")
    func shellPublishes() async throws {
      var written: [SessionDisplayOptions] = []
      let published = PublishedDisplay()
      let actions = SidebarActions(
        sessions: SessionListActions(), setDisplay: { written.append($0) })
      let screen = published.window(SidebarFixture.state, actions: actions)
      defer { screen.close() }
      let arrived = await screen.waitUntil { published.actions != nil }
      #expect(arrived)
      let display = try #require(published.actions)
      #expect(display.options == SidebarFixture.state.display)
      #expect(display.showsShared == SidebarFixture.state.showsSharedScope)
      display.set(display.options)
      #expect(written == [display.options])
    }

    @Test("A sidebar that cannot change its display publishes nothing")
    func nothingWithoutAnAction() async throws {
      let published = PublishedDisplay()
      let actions = SidebarActions(sessions: SessionListActions())
      let screen = published.window(SidebarFixture.state, actions: actions)
      defer { screen.close() }
      try await letTasksRun(screen)
      #expect(published.actions == nil)
    }
  }
#endif
