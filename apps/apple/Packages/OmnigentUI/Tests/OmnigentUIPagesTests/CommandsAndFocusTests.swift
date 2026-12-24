import Foundation
import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents
@testable import OmnigentUITestSupport

#if os(macOS)
  import struct OmnigentCoreFFI.SessionHeader
  import AppKit
  import Observation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

@Suite("Focused menu action relay and sidebar toggle")
@MainActor
struct FocusedActionsRelayTests {
  @Test("Relay forwards to latest closures without republishing and republishes when availability changes")
  func relayForwarding() throws {
    let sessionRelay = FocusedActionsRelay<SessionCommandActions>()
    var calls: [String] = []
    _ = sessionRelay.publish(SessionCommandActions(send: { calls.append("first") }))
    let published = try #require(
      sessionRelay.publish(SessionCommandActions(send: { calls.append("second") })))
    #expect(sessionRelay.publications == 1)
    published.send?()
    #expect(calls == ["second"])

    var owned = SessionCommandActions(send: {})
    owned.approveOwnsCommandReturn = true
    _ = sessionRelay.publish(owned)
    #expect(sessionRelay.publications == 2)
    #expect(sessionRelay.publish(nil) == nil)

    let tabRelay = FocusedActionsRelay<TabCommandActions>()
    func tabActions(count: Int, hasBack: Bool = true) -> TabCommandActions {
      var actions = TabCommandActions(
        newTab: { calls.append("new") }, closeTab: { calls.append("close") },
        selectTab: { calls.append("select \($0)") }, count: count)
      if hasBack { actions.goBack = { calls.append("back") } }
      return actions
    }
    _ = tabRelay.publish(tabActions(count: 2))
    let tabs = try #require(tabRelay.publish(tabActions(count: 2)))
    #expect(tabRelay.publications == 1)
    tabs.selectTab(3)
    tabs.goBack?()
    _ = tabRelay.publish(tabActions(count: 2, hasBack: false))
    _ = tabRelay.publish(tabActions(count: 3, hasBack: false))
    #expect(tabRelay.publications == 3)

    let serverRelay = FocusedActionsRelay<ServerCommandActions>()
    _ = serverRelay.publish(ServerCommandActions(reconnect: { calls.append("old") }))
    let server = try #require(
      serverRelay.publish(ServerCommandActions(reconnect: { calls.append("reconnect") }, signOut: {})))
    #expect(serverRelay.publications == 2 && server.signOut != nil)
    server.reconnect?()
    #expect(calls == ["second", "select 3", "back", "reconnect"])
  }

  @Test("Sidebar toggle alternates visibility and invokes its handler")
  func sidebarToggle() {
    #expect(SidebarToggle.toggled(.all) == .detailOnly)
    #expect(SidebarToggle.toggled(.detailOnly) == .all)
    let toggle = SidebarToggle()
    var toggled = 0
    toggle.toggle = { toggled += 1 }
    toggle()
    #expect(toggled == 1)
  }
}

#if os(macOS)
  @MainActor
  private final class MenuLog {
    var calls: [String] = []
    var tabActions = TabCommandActions()

    func log(_ name: String) -> @MainActor () -> Void {
      { [self] in calls.append(name) }
    }
  }

  @MainActor
  private func menuWindow(
    _ groups: OmnigentCommands.Group..., closeWindow: (@MainActor () -> Void)? = nil,
    context: @escaping @MainActor () -> NativeViewContext? = { nil }
  ) -> OffscreenWindow<NSView> {
    let view = NSView()
    view.menu = OmnigentCommands(context: context, closeWindow: closeWindow).menu(
      "Items", groups: groups)
    return OffscreenWindow(view, width: 200, height: 40)
  }

  private extension OffscreenWindow {
    var menuItems: NSMenu {
      get throws { try #require(try contextMenu(at: CGPoint(x: 90, y: 20))) }
    }

    func expectMenuItem(
      _ title: String, _ shortcut: AppShortcut?, runs call: String, log: MenuLog,
      in menu: NSMenu? = nil
    ) throws {
      let menu = try menu ?? menuItems
      let item = try #require(menu.item(withTitle: title), "\(title)")
      #expect(item.isEnabled, "\(title)")
      let modifiers = shortcut?.modifiers ?? []
      let key = shortcut.map { String($0.key.character) } ?? ""
      #expect(item.keyEquivalent.lowercased() == key.lowercased(), "\(title)")
      #expect(item.keyEquivalentModifierMask == modifiers, "\(title)")
      log.calls = []
      try choose(title, in: menu)
      #expect(log.calls == [call], "\(title)")
    }
  }

  @Suite("Menu bar commands and palette presentation", .serialized)
  @MainActor
  struct CommandsMenuAndPresentationTests {
    @Test("Conversation, Navigate, Tab, Split, File and Server menus bind shortcuts and follow dynamic window state")
    func menuGroups() throws {
      let log = MenuLog()
      var session = SessionCommandActions(
        send: log.log("send"), interrupt: log.log("stop"), jumpToLatest: log.log("latest"),
        focusComposer: log.log("composer"), toggleInspector: log.log("inspector"),
        previousSession: log.log("previous"), nextSession: log.log("next"),
        toggleViewMode: log.log("view mode"), openChanges: log.log("changes"))
      session.rename = log.log("rename")
      session.archive = log.log("archive")

      let conv = menuWindow(
        .conversation, context: { NativeViewContext().setting(\.sessionCommands, session) })
      defer { conv.close() }
      let convMenu = try conv.menuItems
      try conv.expectMenuItem("Send Message", AppShortcuts.send, runs: "send", log: log, in: convMenu)
      try conv.expectMenuItem("Stop Agent", AppShortcuts.stopAgent, runs: "stop", log: log, in: convMenu)
      try conv.expectMenuItem("Archive Session", AppShortcuts.archiveSession, runs: "archive", log: log, in: convMenu)

      var approving = session
      approving.approveOwnsCommandReturn = true
      let yieldScreen = menuWindow(
        .conversation, context: { NativeViewContext().setting(\.sessionCommands, approving) })
      defer { yieldScreen.close() }
      try yieldScreen.expectMenuItem("Send Message", nil, runs: "send", log: log)

      let palette = PaletteCommandActions(
        openPalette: log.log("palette"), openShortcuts: log.log("shortcuts"),
        findSession: log.log("find"))
      let pageNav = menuWindow(
        .navigate,
        context: {
          NativeViewContext()
            .setting(\.paletteCommands, palette)
            .setting(\.pageBack, PageBackAction(log.log("page")))
        })
      defer { pageNav.close() }
      try pageNav.expectMenuItem("Back", AppShortcuts.goBack, runs: "page", log: log)
      try pageNav.expectMenuItem("Command Palette\u{2026}", AppShortcuts.commandPalette, runs: "palette", log: log)

      var tabs = TabCommandActions(
        newTab: log.log("new tab"), closeTab: log.log("close"), reopenClosedTab: log.log("reopen"),
        selectTab: { [log] in log.calls.append("select \($0)") }, selectNextTab: log.log("next"),
        selectPreviousTab: log.log("previous"), count: 2)
      tabs.supportsSplit = true
      tabs.isSplit = true
      tabs.hasNumberedLayout = true
      tabs.toggleSplit = log.log("split")
      tabs.focusPane = { [log] in log.calls.append("focus \($0.rawValue)") }

      let tabScreen = menuWindow(
        .tabs, .split, context: { NativeViewContext().setting(\.tabCommands, tabs) })
      defer { tabScreen.close() }
      let tabMenu = try tabScreen.menuItems
      try tabScreen.expectMenuItem("Select Tab 2", AppShortcuts.selectTab(1), runs: "select 1", log: log, in: tabMenu)
      #expect(tabMenu.item(withTitle: "Select Tab 3")?.isEnabled == false)
      try tabScreen.expectMenuItem("Select Last Tab", AppShortcuts.selectTab(8), runs: "select 8", log: log, in: tabMenu)
      try tabScreen.expectMenuItem("Hide Split View", AppShortcuts.toggleSplit, runs: "split", log: log, in: tabMenu)

      let closeScreen = menuWindow(
        .close, closeWindow: log.log("window"),
        context: { NativeViewContext().setting(\.tabCommands, log.tabActions) })
      defer { closeScreen.close() }
      let closeMenu = try closeScreen.menuItems
      try closeScreen.expectMenuItem("Close Tab", AppShortcuts.closeTab, runs: "window", log: log, in: closeMenu)
      log.tabActions = tabs
      try closeScreen.expectMenuItem("Close Tab", AppShortcuts.closeTab, runs: "close", log: log, in: closeMenu)

      let presenter = SettingsScreenPresenter()
      presenter.open = log.log("settings")
      var serverActions = ServerCommandActions(
        reconnect: log.log("reconnect"), changeServer: log.log("change"), signOut: log.log("sign out"))
      serverActions.newSession = log.log("new session")
      serverActions.newWindow = log.log("new window")
      let serverScreen = menuWindow(
        .newSession, .reconnect, .server, .settings,
        context: {
          NativeViewContext()
            .setting(\.serverCommands, serverActions)
            .setting(\.openSettingsScreen, OpenSettingsScreenAction(presenter: presenter))
        })
      defer { serverScreen.close() }
      let serverMenu = try serverScreen.menuItems
      try serverScreen.expectMenuItem("New Session", AppShortcuts.newSession, runs: "new session", log: log, in: serverMenu)
      try serverScreen.expectMenuItem("New Window", AppShortcuts.newWindow, runs: "new window", log: log, in: serverMenu)
      try serverScreen.expectMenuItem("Reconnect", AppShortcuts.reconnect, runs: "reconnect", log: log, in: serverMenu)
      try serverScreen.expectMenuItem("Change Server\u{2026}", nil, runs: "change", log: log, in: serverMenu)
      try serverScreen.expectMenuItem("Sign Out of Server", nil, runs: "sign out", log: log, in: serverMenu)
      try serverScreen.expectMenuItem("Settings\u{2026}", AppShortcuts.settings, runs: "settings", log: log, in: serverMenu)

      let signedOut = menuWindow(
        .newSession, .reconnect, .server, .settings,
        context: { NativeViewContext().setting(\.serverCommands, ServerCommandActions()) })
      defer { signedOut.close() }
      let signedOutItems = try signedOut.menuItems
      #expect(signedOutItems.item(withTitle: "Sign Out of Server") != nil)
      #expect(signedOutItems.items.filter(\.isEnabled).isEmpty)
    }

    @Test("Presented palette runs selected result and focused session actions, opens shortcuts, and handles key aliases")
    func palettePresentationAndAliases() throws {
      final class Host: NSView {
        private let presentation = PalettePresentation()
        var ctx = NativeViewContext()

        init(events: EditedValue<[String]>, tabs: TabCommandActions? = nil, publishesSession: Bool = true) {
          super.init(frame: .zero)
          if publishesSession {
            var session = SessionCommandActions()
            session.focusComposer = { events.value.append("focus composer") }
            session.toggleInspector = { events.value.append("toggle inspector") }
            ctx.sessionCommands = session
          }
          ctx.tabCommands = tabs
          ctx.presentationAnchor = self
          presentation.update(
            context: &ctx,
            state: {
              PaletteViewState(
                scope: "Studio",
                sessions: [
                  PaletteEntry(
                    id: "a", title: "Alpha", detail: "", symbol: "bubble.left", target: .session("a"))
                ], servers: [], hasNextRequest: false)
            },
            actions: PaletteActions { events.value.append("perform \($0)") })
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
          let menu = OmnigentCommands(context: { [weak self] in self?.ctx }).menu(
            "Tab", groups: [.tabs, .aliases])
          return menu.performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
        }
      }

      let events = EditedValue([String]())
      var tabs = TabCommandActions()
      tabs.focusPane = { events.value.append("pane \($0)") }
      tabs.selectNextTab = { events.value.append("next tab") }
      tabs.selectPreviousTab = { events.value.append("previous tab") }

      let host = Host(events: events, tabs: tabs)
      let screen = OffscreenWindow(host, width: 640, height: 560)
      defer { screen.close() }

      host.ctx.openCommandPalette?()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      try screen.press(keyCode: 36, characters: "\r")
      #expect(MainLoop.settle(until: { events.value == ["perform session(\"a\")"] }))
      #expect(screen.window.attachedSheet == nil)

      // Focused session command runs through the palette.
      host.ctx.openCommandPalette?()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      try screen.type("Toggle inspector")
      try screen.press(keyCode: 36, characters: "\r")
      #expect(MainLoop.settle(until: { events.value.last == "toggle inspector" }))

      // Find session opens scoped and closes on Escape; Keyboard shortcuts sheet opens and closes.
      host.ctx.paletteCommands?.findSession()
      #expect(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      try screen.press(keyCode: 53, characters: "\u{1B}")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))

      host.ctx.paletteCommands?.openShortcuts()
      #expect(try MainLoop.settle(until: { try screen.shows("Keyboard shortcuts") }))
      try screen.clickControl(at: screen.controlFrames.count - 1)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))

      func pressReal<V>(
        _ target: OffscreenWindow<V>, _ chars: String, ignoring: String,
        _ flags: NSEvent.ModifierFlags
      ) {
        guard
          let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: target.window.windowNumber, context: nil, characters: chars,
            charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: 33)
        else {
          Issue.record("expected keyEvent")
          return
        }
        target.window.sendEvent(event)
        target.settle(0.02)
      }
      pressReal(screen, "\u{201C}", ignoring: "[", [.command, .option])
      pressReal(screen, "\u{201D}", ignoring: "{", [.command, .option, .shift])
      pressReal(screen, "\u{2019}", ignoring: "}", [.command, .option, .shift])
      pressReal(screen, "}", ignoring: "}", [.command, .shift])
      pressReal(screen, "{", ignoring: "{", [.command, .shift])
      #expect(
        events.value.suffix(5) == [
          "perform toggleSidebar", "pane leading", "pane trailing", "next tab", "previous tab",
        ])

      // Without split panes or extra tabs, pane and tab aliases do nothing while sidebar still works.
      let singleEvents = EditedValue([String]())
      let single = OffscreenWindow(
        Host(events: singleEvents, tabs: TabCommandActions(), publishesSession: false),
        width: 640, height: 560)
      defer { single.close() }
      pressReal(single, "\u{201D}", ignoring: "{", [.command, .option, .shift])
      pressReal(single, "}", ignoring: "}", [.command, .shift])
      #expect(singleEvents.value.isEmpty)
      pressReal(single, "\u{201C}", ignoring: "[", [.command, .option])
      #expect(singleEvents.value == ["perform toggleSidebar"])
    }
  }

  @MainActor @Observable
  private final class CommandReturnModel {
    var state: ConversationViewState
    var composer = ComposerViewState()
    var draft = ""
    var mode = SessionViewMode.chat
    @ObservationIgnored var commands: SessionCommandActions?
    init(_ state: ConversationViewState) { self.state = state }
  }

  private final class CommandReturnHost: NativeSlot {
    private let updates = NativeObservation()

    init(
      model: CommandReturnModel, actions: ConversationActions,
      composerActions: ComposerActions, in parent: NativeViewContext
    ) {
      super.init(frame: .zero)
      var context = parent
      context.workspaceCommands = { [weak model] published in
        model?.commands = published?.sessionCommands
      }
      updates.start {
        ConversationScreen(
          state: model.state, composer: model.composer,
          draft: ComposerDraft(get: { model.draft }, set: { model.draft = $0 }),
          showsInspector: .constant(false), mode: .constant(model.mode), actions: actions,
          composerActions: composerActions
        ) { _ in NSView() }
      } deliver: { [weak self] screen in
        if let content = self?.content { screen.update(content, in: context) } else {
          self?.content = screen.makeView(in: context)
        }
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
  }

  @Suite("Conversation Command-Return arbitration", .serialized)
  @MainActor
  struct ConversationCommandReturnTests {
    @Test("Command-Return approves pending decision until draft or attachment waits, then sends and hands back")
    func draftAndApprovalArbitration() async throws {
      let responses = EditedValue([String]())
      let sent = HostLog()
      let card = DecisionCard(
        id: "one", carryingSessionId: "session", title: "Approval requested", detail: "Do one",
        kind: .approval)
      let model = CommandReturnModel(
        ConversationViewState(
          header: SessionHeader(id: "session", title: "Session"), decisions: [card]))
      let actions = ConversationActions(respond: { card, response in
        responses.value.append("\(card.id):\(response.summary)")
      })
      let window = transcriptScreen(
        { context in
          CommandReturnHost(
            model: model, actions: actions,
            composerActions: ComposerActions(
              send: { sent.add("send") }, extras: ComposerExtraActions(queueDraft: {})),
            in: context)
        }, width: 900, height: 600)
      defer { window.close() }
      try await letTasksRun(window, milliseconds: 200)

      #expect(model.commands?.approveOwnsCommandReturn == true && model.commands?.send == nil)
      _ = try window.pressShortcut(keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
      #expect(responses.value == ["one:Approved"] && sent.entries.isEmpty)

      model.draft = "A reply"
      try await letTasksRun(window)
      #expect(model.commands?.approveOwnsCommandReturn == false && model.commands?.send != nil)
      _ = try window.pressShortcut(keyCode: ComposerKey.returnKey, characters: "\r", modifiers: .command)
      #expect(sent.entries == ["send"] && responses.value == ["one:Approved"])

      // Queueing keeps Send while in-flight, but uncertain delivery suspends it.
      model.composer.delivery = .sending
      try await letTasksRun(window)
      #expect(model.commands?.send != nil)
      model.composer.delivery = .uncertain(message: "Unclear")
      try await letTasksRun(window)
      #expect(model.commands?.send == nil)

      model.composer.delivery = .idle
      model.draft = "  "
      try await letTasksRun(window)
      #expect(model.commands?.approveOwnsCommandReturn == true)

      model.state.decisions = []
      try await letTasksRun(window)
      #expect(model.commands?.approveOwnsCommandReturn == false)
    }
  }
#endif
