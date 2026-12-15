#if os(iOS)
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("The mobile sidebar server switcher", .serialized)
  @MainActor
  struct MobileSidebarServerMenuTests {
    private let team = ServerChoice(
      id: "team", name: "Team", url: "https://team.example.com", isOrganization: true)
    private let recent = ServerChoice(
      id: "recent", name: "Recent", url: "https://recent.example.com")

    @Test("The mobile header keeps its controls across action updates and wraps the server")
    func headerControls() throws {
      var state = SidebarViewState(list: .init(sessions: []))
      state.servers = [team]
      state.currentServerID = team.id
      let header = MobileSidebarHeaderView()
      var calls: [String] = []
      func show(_ value: String, rightToLeft: Bool) {
        var actions = SidebarActions(sessions: .init())
        actions.sessions.newSession = { calls.append("new " + value) }
        var environment = NativeViewContext()
        environment.layoutDirection = rightToLeft ? .rightToLeft : .leftToRight
        header.show(
          MobileSidebarHeader(
            state: state, actions: actions, brand: "Workspace",
            openSearch: { calls.append("find " + value) }),
          environment: environment)
        header.frame.size = header.frames(width: rightToLeft ? 130 : 480).size
        header.layoutIfNeeded()
      }
      show("first", rightToLeft: false)
      func button(_ id: String) throws -> UIButton {
        try #require(header.subviews.first { $0.accessibilityIdentifier == id } as? UIButton)
      }
      let brand = try button("sidebar-brand")
      let search = try button("sidebar-search")
      let server = try button("server-switcher")
      #expect(brand.currentTitle == "Workspace")
      #expect(brand.frame.maxX < server.frame.minX && server.frame.maxX < search.frame.minX)
      show("next", rightToLeft: true)
      #expect(try button("server-switcher") === server)
      #expect(search.frame.maxX < brand.frame.minX && server.frame.minY >= brand.frame.maxY)
      brand.sendActions(for: .primaryActionTriggered)
      search.sendActions(for: .primaryActionTriggered)
      #expect(calls == ["new next", "find next"])
      header.show(
        .init(
          state: .init(list: .init(sessions: [])), actions: .init(sessions: .init()),
          brand: "Welcome", openSearch: nil), environment: .init())
      #expect(server.isHidden && search.isHidden)
      #expect(brand.accessibilityTraits.contains(.header) && brand.accessibilityIdentifier == nil)
      brand.sendActions(for: .primaryActionTriggered)
      #expect(calls.count == 2)
    }

    @Test("The sidebar exposes a grouped system menu and revalidates open commands")
    func switchAndRebind() async throws {
      var state = SidebarViewState(list: .init(sessions: []))
      let removed = ServerChoice(id: "removed", name: "Removed", url: "https://removed.example.com")
      state.servers = [team, recent, removed]
      state.currentServerID = team.id
      var calls: [String] = []
      var actions = SidebarActions(
        sessions: .init(), switchServer: { _ in calls.append("old switch") },
        addServer: { calls.append("old connect") },
        openServerSettings: { calls.append("old settings") })
      actions.signOut = { calls.append("old sign out") }
      let appearance = AppearanceSettingsPresenter()
      appearance.open = { calls.append("appearance") }
      let settings = SettingsScreenPresenter()
      settings.open = { calls.append("settings") }
      var context = NativeViewContext()
      context.openAppearanceSettings = OpenAppearanceSettingsAction(presenter: appearance)
      func sidebar() -> SidebarView {
        SidebarView(
          state: state, selection: .constant(nil), searchText: .constant(""), actions: actions)
      }
      let host = sidebar().makeView(in: context)
      let screen = try InProcessWindow(view: host)
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileSidebarServerMenu.Button.self).first)
      let items = try await presentedActions(button, in: screen)

      var renamed = recent
      renamed.name = "Renamed"
      renamed.isConnected = false
      state.servers = [team, renamed]
      actions.switchServer = { calls.append($0.name) }
      actions.addServer = { calls.append("new connect") }
      context.openSettingsScreen = OpenSettingsScreenAction(presenter: settings)
      sidebar().update(host, in: context)
      await screen.settle()
      try choose(
        [recent.name, removed.name, "Connect to New Server…", "Appearance…"], from: items,
        with: button)
      state.currentServerID = recent.id
      sidebar().update(host, in: context)
      await screen.settle()
      try choose([recent.name, "Sign Out of Team", "Server Settings…"], from: items, with: button)
      #expect(calls == ["Renamed", "new connect"])
      try openUpdatedSettings(with: button)
      #expect(calls.last == "settings")
    }

    private func choose(_ titles: [String], from items: [UIAction], with button: UIButton) throws {
      for title in titles { button.sendAction(try #require(items.first { $0.title == title })) }
    }

    private func openUpdatedSettings(with button: MobileSidebarServerMenu.Button) throws {
      #expect(button.accessibilityLabel == "Server: Renamed")
      #expect(button.accessibilityValue == "Disconnected")
      let updated = button.sections().flatMap(\.children)
      #expect(!updated.contains { $0.title == "Appearance…" })
      let openSettings = try #require(updated.first { $0.title == "Settings…" } as? UIAction)
      #expect(openSettings.accessibilityIdentifier == "sidebar-settings-screen")
      button.sendAction(openSettings)
    }

    private func presentedActions(
      _ button: MobileSidebarServerMenu.Button, in screen: InProcessWindow
    )
      async throws -> [UIAction]
    {
      #expect(button.showsMenuAsPrimaryAction && button.isPointerInteractionEnabled)
      #expect(button.menu?.children.first is UIDeferredMenuElement)
      let title = try #require(button.titleLabel)
      #expect(abs(button.bounds.width - title.bounds.width - 10) < 1)
      #expect(try screen.element("server-switcher").accessibilityValue == "Connected")
      try await screen.activate("server-switcher")
      await screen.settle(.milliseconds(300))
      #expect(screen.shows(recent.name))
      #expect(screen.shows("sidebar-sign-out"))
      let groups = button.sections()
      #expect(groups.map(\.title) == ["Provided by your organization", "Recents", "", ""])
      let items = groups.flatMap(\.children).compactMap { $0 as? UIAction }
      let selected = try #require(items.first { $0.title == team.name })
      #expect(selected.state == .on && selected.attributes.contains(.disabled))
      button.contextMenuInteraction?.dismissMenu()
      return items
    }

    @Test("A long server name stays in the narrow header at accessibility sizes and in RTL")
    func narrowHeader() async throws {
      var current = team
      current.name = String(repeating: "Long team name ", count: 5)
      var state = SidebarViewState(list: .init(sessions: []))
      state.servers = [current]
      state.currentServerID = current.id
      let actions = SidebarActions(sessions: .init())
      var context = NativeViewContext()
      context.isRightToLeft = true
      let header = SidebarHeader(state: state, actions: actions)
      let host = header.content(in: context).makeView(in: context)
      let screen = try InProcessWindow(view: host, width: 220, height: 320)
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileSidebarServerMenu.Button.self).first)
      let compact = button.frame.size
      context.dynamicTypeSize = .init(.accessibilityExtraLarge)
      context.isEnabled = false
      host.apply(header.content(in: context), in: context)
      await screen.settle()
      let bounds = button.convert(button.bounds, to: screen.window)
      #expect(screen.window.bounds.contains(bounds))
      #expect(bounds.height > compact.height)
      #expect(bounds.width <= Theme.Control.serverNameWidth + 10)
      #expect(button.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      #expect(button.titleLabel?.lineBreakMode == .byTruncatingMiddle)
      #expect(button.accessibilityLabel == "Server: \(current.name)")
      #expect(!button.accessibilityActivate())
    }
  }

  extension MobileSidebarServerMenuTests {
    @Test("Session search keeps the latest binding and keyboard across sidebar refreshes")
    func sessionSearch() async throws {
      var first = "Team"
      var second = first
      func sidebar(_ query: NativeValue<String>) -> SidebarView {
        SidebarView(
          state: SidebarSamples.empty, selection: .constant(nil), searchText: query,
          actions: .init(sessions: .init()))
      }
      let host = sidebar(NativeValue(get: { first }, set: { first = $0 })).makeView()
      let screen = try InProcessWindow(view: host, width: 320, height: 740)
      defer { screen.close() }
      await screen.settle()
      let bar = try #require(screen.views(UISearchBar.self).first)
      let field = bar.searchTextField
      #expect(bar.bounds.height >= Theme.Control.target && bar.bounds.width > 0)
      #expect(field.accessibilityIdentifier == "sidebar-session-search")
      #expect(field.accessibilityLabel == "Search sessions")
      #expect(field.text == first)
      #expect(field.becomeFirstResponder())
      sidebar(NativeValue(get: { second }, set: { second = $0 })).update(host, in: .init())
      await screen.settle()
      #expect(screen.views(UISearchBar.self).first === bar && field.isFirstResponder)
      #expect(bar.showsCancelButton)
      field.selectAll(nil)
      field.insertText("Design")
      await screen.settle()
      #expect(first == "Team" && second == "Design")
      field.insertText("\n")
      await screen.settle()
      #expect(!field.isFirstResponder && second == "Design")
      #expect(field.becomeFirstResponder())
      bar.delegate?.searchBarCancelButtonClicked?(bar)
      await screen.settle()
      #expect(!field.isFirstResponder && second.isEmpty && (field.text ?? "").isEmpty)
    }

    @Test("The command palette and the project directory each supply their own search")
    func singleSearch() async throws {
      let presenter = PalettePresenter()
      var opened: [String] = []
      presenter.open = { opened.append($0) }
      func sidebar(_ page: PhoneSidebarSection) -> SidebarView {
        SidebarView(
          state: SidebarSamples.empty, selection: .constant(nil), searchText: .constant(""),
          actions: .init(sessions: .init())
        )
        .phoneNavigation(.constant(page))
      }
      var context = NativeViewContext()
      context.openCommandPalette = OpenCommandPaletteAction(presenter: presenter)
      let host = sidebar(.home).makeView(in: context)
      let screen = try InProcessWindow(view: host, width: 393, height: 852)
      defer { screen.close() }
      await screen.settle()
      #expect(screen.views(UISearchTextField.self).isEmpty)
      try await screen.activate("sidebar-search")
      #expect(opened == [""])
      sidebar(.projects).update(host, in: .init())
      await screen.settle()
      func identifiers() -> [String] {
        screen.views(UISearchTextField.self).compactMap(\.accessibilityIdentifier)
      }
      #expect(identifiers() == ["phone-project-search"])
      sidebar(.allSessions).update(host, in: .init())
      await screen.settle()
      #expect(identifiers() == ["sidebar-session-search"])
    }
  }
#endif
