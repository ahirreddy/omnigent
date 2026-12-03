#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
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
      var fullSettings: OpenSettingsScreenAction?
      func sidebar() -> some View {
        SidebarView(
          state: state, selection: .constant(nil), searchText: .constant(""), actions: actions
        )
        .environment(\.openAppearanceSettings, OpenAppearanceSettingsAction(presenter: appearance))
        .environment(\.openSettingsScreen, fullSettings)
      }

      let host = UIHostingController(rootView: sidebar())
      let screen = try InProcessWindow(controller: host)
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
      fullSettings = OpenSettingsScreenAction(presenter: settings)
      host.rootView = sidebar()
      await screen.settle()
      try choose(
        [recent.name, removed.name, "Connect to New Server…", "Appearance…"], from: items,
        with: button)
      state.currentServerID = recent.id
      host.rootView = sidebar()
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
      func header(_ size: DynamicTypeSize, enabled: Bool) -> some View {
        SidebarHeader(state: state, actions: actions)
          .environment(\.dynamicTypeSize, size)
          .environment(\.layoutDirection, .rightToLeft)
          .disabled(!enabled)
      }
      let host = UIHostingController(rootView: header(.large, enabled: true))
      let screen = try InProcessWindow(controller: host, width: 220, height: 320)
      defer { screen.close() }
      await screen.settle()
      let button = try #require(screen.views(MobileSidebarServerMenu.Button.self).first)
      let compact = button.frame.size
      host.rootView = header(.accessibility3, enabled: false)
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
#endif
