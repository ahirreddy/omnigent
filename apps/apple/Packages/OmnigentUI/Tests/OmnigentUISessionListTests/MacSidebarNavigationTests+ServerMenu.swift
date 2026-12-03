#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import SwiftUI
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  extension MacSidebarNavigationTests {
    func checkServerMenu<Content: View>(
      _ menu: NSMenu, server: NSButton, screen: OffscreenWindow<Content>, managed: ServerChoice,
      recent: ServerChoice
    ) throws {
      menu.update()
      let rightToLeft = server.userInterfaceLayoutDirection == .rightToLeft
      #expect(type(of: menu) == NSMenu.self)
      let keyboardOrAXMenu: NSMenu?
      if rightToLeft {
        keyboardOrAXMenu = try screen.withAccessibilityTree {
          let accessible = try #require(screen.accessibilityElement("server-switcher") as? NSButton)
          return screen.menuOpened { _ = accessible.accessibilityPerformPress() }
        }
      } else {
        #expect(screen.window.makeFirstResponder(server))
        keyboardOrAXMenu = try screen.menuOpened { try screen.press(keyCode: 49, characters: " ") }
      }
      #expect(try #require(keyboardOrAXMenu).item(withTitle: recent.name)?.isEnabled == true)
      let current = try #require(menu.items.dropFirst().first { $0.title == managed.name })
      #expect(!current.isEnabled && current.state == .on)
      let headers = menu.items.filter(\.isSectionHeader).map(\.title)
      #expect(headers == ["Provided by your organization", "Recents"])
      let signOut = try #require(
        menu.items.first { $0.accessibilityIdentifier() == "sidebar-sign-out" })
      let locale = Locale(identifier: rightToLeft ? "ar" : "fr")
      #expect(signOut.title == String(localized: "Sign Out of \(managed.name)", locale: locale))
    }

    @Test("Open server menus revalidate destinations and callbacks when their header is rebound")
    func rebindServerMenu() throws {
      let first = ServerChoice(id: "one", name: "Team", url: "https://team.example.com")
      let second = ServerChoice(id: "two", name: "Project", url: "https://project.example.com")
      let removed = ServerChoice(id: "three", name: "Retired", url: "https://retired.example.com")
      let renamed = ServerChoice(id: "two", name: "Renamed", url: "https://new.example.com")
      var state = SidebarFixture.state
      state.servers = [first, second, removed]
      state.currentServerID = first.id
      var calls: [String] = []
      var actions = SidebarActions(sessions: SessionListActions())
      actions.switchServer = { _ in calls.append("old switch") }
      actions.signOut = { calls.append("old sign out") }
      actions.addServer = { calls.append("old connect") }
      let appearance = AppearanceSettingsPresenter()
      appearance.open = { calls.append("appearance") }
      let settings = SettingsScreenPresenter()
      settings.open = { calls.append("settings") }
      var fullSettings: OpenSettingsScreenAction?
      func header() -> some View {
        SidebarHeader(state: state, actions: actions)
          .environment(\.usesAppKitSidebarRows, true)
          .environment(
            \.openAppearanceSettings, OpenAppearanceSettingsAction(presenter: appearance)
          )
          .environment(\.openSettingsScreen, fullSettings)
      }
      let screen = OffscreenWindow(header(), width: 280, height: 60)
      defer { screen.close() }
      let button = try control("server-switcher", in: screen)
      let menu = try screen.openMenu(button)
      state.servers = [first, renamed]
      actions.switchServer = { calls.append($0.name) }
      actions.addServer = { calls.append("new connect") }
      fullSettings = OpenSettingsScreenAction(presenter: settings)
      screen.host.rootView = header()
      screen.settle()
      try screen.choose(second.name, in: menu)
      try screen.choose(removed.name, in: menu)
      try screen.choose("Connect to New Server…", in: menu)
      try screen.choose("Appearance…", in: menu)
      state.currentServerID = second.id
      screen.host.rootView = header()
      screen.settle()
      try screen.choose(second.name, in: menu)
      try screen.choose("Sign Out of Team", in: menu)
      #expect(calls == ["Renamed", "new connect"])
      let reopened = try screen.openMenu(button)
      #expect(reopened.item(withTitle: "Appearance…") == nil)
      #expect(reopened.items.dropFirst().first { $0.title == renamed.name }?.state == .on)
      try screen.choose("Settings…", in: reopened)
      #expect(calls.last == "settings")
    }

  }
#endif
