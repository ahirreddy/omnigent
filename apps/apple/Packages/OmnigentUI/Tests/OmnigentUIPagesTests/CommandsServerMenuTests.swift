#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Commands: the File, View and Server menus", .serialized)
  @MainActor
  struct CommandsServerMenuTests {
    private func allActions(_ log: MenuLog) -> ServerCommandActions {
      var actions = ServerCommandActions(
        reconnect: log.log("reconnect"), changeServer: log.log("change"),
        signOut: log.log("sign out"))
      actions.newSession = log.log("new session")
      actions.newWindow = log.log("new window")
      return actions
    }

    @Test("New Session and New Window")
    func file() throws {
      let log = MenuLog()
      let screen = window(
        .newSession, context: { NativeViewContext().setting(\.serverCommands, allActions(log)) })
      defer { screen.close() }
      try screen.expect("New Session", AppShortcuts.newSession, runs: "new session", log: log)
      try screen.expect("New Window", AppShortcuts.newWindow, runs: "new window", log: log)
    }

    @Test("Reconnect")
    func reconnect() throws {
      let log = MenuLog()
      let screen = window(
        .reconnect, context: { NativeViewContext().setting(\.serverCommands, allActions(log)) })
      defer { screen.close() }
      try screen.expect("Reconnect", AppShortcuts.reconnect, runs: "reconnect", log: log)
    }

    @Test("Change Server and Sign Out")
    func server() throws {
      let log = MenuLog()
      let screen = window(
        .server, context: { NativeViewContext().setting(\.serverCommands, allActions(log)) })
      defer { screen.close() }
      try screen.expect("Change Server\u{2026}", nil, runs: "change", log: log)
      try screen.expect("Sign Out of Server", nil, runs: "sign out", log: log)
    }

    @Test("Settings opens the settings screen")
    func settings() throws {
      let log = MenuLog()
      let presenter = SettingsScreenPresenter()
      presenter.open = log.log("settings")
      let action = OpenSettingsScreenAction(presenter: presenter)
      let screen = window(
        .settings, context: { NativeViewContext().setting(\.openSettingsScreen, action) })
      defer { screen.close() }
      try screen.expect("Settings\u{2026}", AppShortcuts.settings, runs: "settings", log: log)
    }

    @Test("Without a signed-in window everything is disabled")
    func disabled() throws {
      let screen = window(
        .newSession, .reconnect, .server, .settings,
        context: {
          NativeViewContext().setting(\.serverCommands, ServerCommandActions())
        })
      defer { screen.close() }
      let items = try screen.items
      let enabled = items.items.filter(\.isEnabled)
      #expect(items.item(withTitle: "Sign Out of Server") != nil)
      #expect(enabled.isEmpty)
    }
  }
#endif
