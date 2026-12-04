#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentDesktop

  /// The menu bar extra's panel and icon.
  @MainActor
  @Suite("Menu bar panel", .serialized)
  struct MenuBarPanelTests {
    init() { DesktopSideEffects.reset() }

    private func hosted(
      _ fixture: DesktopFixture, sessions: (any MenuBarSessionSource)? = nil
    ) -> OffscreenWindow<OmnigentMenuBarContent> {
      OffscreenWindow(
        OmnigentMenuBarContent(desktop: fixture.desktop, sessions: sessions),
        width: 340, height: 720)
    }

    private func button(_ title: String, in screen: OffscreenWindow<OmnigentMenuBarContent>) throws
      -> NSButton
    {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          !$0.isHiddenOrHasHiddenAncestor && ($0.accessibilityLabel() == title || $0.title == title)
        }, "Missing panel button \(title)")
    }

    private func click(_ title: String, in screen: OffscreenWindow<OmnigentMenuBarContent>) throws {
      let button = try button(title, in: screen)
      try screen.click(button.convert(button.bounds, to: screen.host))
    }

    @Test("the panel starts this Mac's server, then offers to stop it")
    func startsServer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.confirmOpenLocalServer = { _ in false }
      let url = try loopback(6767)
      fixture.local.runner.script(announces(6767))
      fixture.local.probe.answer(url, .ready(nil))
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("Local Server"))
      try click("Start", in: screen)
      #expect(await settle(screen) { fixture.manager.server.endpoint?.url == url })
      await flush(screen)
      #expect(try button("Stop", in: screen).isEnabled)
      try click("Stop", in: screen)
      #expect(await settle(screen) { fixture.manager.server.endpoint == nil })
    }

    @Test("Host waits for a server, then hosts this Mac's without asking and can stop")
    func hostsOwnServer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.confirmOpenLocalServer = { _ in false }
      let idle = hosted(fixture)
      defer { idle.close() }
      await flush(idle)
      #expect(try !button("Start…", in: idle).isEnabled)

      let url = try await fixture.startServer()
      fixture.local.runner.script { $0.print("\u{2713} Connected as 'mac'.") }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try button("Start…", in: screen).isEnabled)
      try click("Start…", in: screen)
      #expect(await settle(screen) { fixture.manager.host == .connected(serverURL: url, .owned) })
      #expect(SystemSideEffects.record.alertMessages.isEmpty)
      await flush(screen)
      try click("Stop hosting", in: screen)
      #expect(await settle(screen) { fixture.manager.host == .stopped })
      await fixture.manager.stopOwnedProcesses()
    }

    @Test("a default server that's remote asks before hosting")
    func hostsRemoteAfterAsking() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.preferences.defaultServerURL = try url("https://team.test")
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      try click("Start…", in: screen)
      #expect(await settle(screen) { !SystemSideEffects.record.alertMessages.isEmpty })
      #expect(SystemSideEffects.record.alertMessages == ["Allow agents to run on this Mac?"])
      await flush(screen)
      #expect(fixture.manager.host == .stopped, "the alert's first answer is Cancel")
    }

    @Test("an edition without a local server explains itself and drops the server rows")
    func unavailable() throws {
      let fixture = try DesktopFixture(capability: .unavailable(.appSandbox))
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("App Sandbox"))
      #expect(!text.contains("Local Server"))
      #expect(
        !screen.allViews.compactMap { $0 as? NSButton }.contains { $0.title == "Show Server Logs" })
    }

    @Test("sessions needing attention say why, and a click opens that conversation")
    func attention() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let server = try url("https://team.test")
      let sessions = FakeMenuBarSessionSource.sample(serverURL: server)
      let screen = hosted(fixture, sessions: sessions)
      defer { screen.close() }
      await flush(screen)
      let text =
        try screen.allText()
        + screen.allViews.compactMap { ($0 as? NSButton)?.attributedTitle.string }.joined()
      #expect(text.contains("1 need you"))
      #expect(text.contains("Waiting for your answer"))
      #expect(text.contains("Turn failed"))
      #expect(text.contains("3 unread"))
      var opened: [ServerWindowID] = []
      fixture.desktop.router.confirmUnknownServer = { _ in true }
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      try click("Approve the database migration plan", in: screen)
      #expect(await settle(screen) { !opened.isEmpty })
      #expect(opened.first?.serverURL == server)
      #expect(SystemSideEffects.record.activationCount >= 1, "the app comes forward")
      let window = try #require(opened.first?.instance)
      #expect(
        fixture.desktop.registry.pendingRoute(for: window)
          == .conversation(sessionID: "conv_review"))
    }

    @Test("nothing needing attention says so, and one unread reads singular")
    func quiet() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture, sessions: FakeMenuBarSessionSource())
      defer { screen.close() }
      #expect(try screen.allText().contains("Nothing needs you right now."))
      let one = AttentionSession(
        id: "c", title: "One", serverURL: try url("https://team.test"), reason: .unread(count: 1),
        updatedAt: Date())
      let single = hosted(
        fixture, sessions: FakeMenuBarSessionSource(sessions: [one], unreadCount: 0))
      defer { single.close() }
      #expect(try button("One", in: single).attributedTitle.string.contains("1 unread"))
      #expect(try !single.allText().contains("need you"), "no count while it's zero")
    }

    @Test("Quit quits and Settings comes forward")
    func quitAndSettings() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      try click("Quit Omnigent", in: screen)
      #expect(SystemSideEffects.record.terminationCount == 1)
      try click("Settings…", in: screen)
      #expect(SystemSideEffects.record.activationCount == 1)
      try click("Show Server Logs", in: screen)
      defer { fixture.desktop.serverLogs.close() }
      #expect(fixture.desktop.serverLogs.window?.title == "Server Logs")
    }

    @Test("Open Omnigent brings a window forward when there's one")
    func openOmnigent() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let workspace = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 320, height: 220), styleMask: [.titled],
        backing: .buffered, defer: false)
      workspace.isReleasedWhenClosed = false
      defer { workspace.close() }
      workspace.title = "Menu bar workspace"
      fixture.desktop.registry.attach(workspace, to: UUID())
      try click("Open Omnigent", in: screen)
      #expect(SystemSideEffects.record.shownWindowTitles.last == workspace.title)
    }

    @Test("New Session opens home on the local or default server")
    func newSession() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      var opened: [ServerWindowID] = []
      fixture.desktop.router.confirmUnknownServer = { _ in true }
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      let server = try url("https://team.test")
      fixture.desktop.preferences.defaultServerURL = server
      let screen = hosted(fixture)
      defer { screen.close() }
      // The panel attaches its own opener as it appears; take it back for the check.
      await flush(screen)
      fixture.desktop.router.attachWindowOpener { opened.append($0) }
      try click("New Session", in: screen)
      #expect(await settle(screen) { opened.first?.serverURL == server })
    }

    @Test("New Session with no server goes to the connect screen without routing")
    func newSessionNoServer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      var routed = 0
      fixture.desktop.router.attachWindowOpener { _ in routed += 1 }
      try click("New Session", in: screen)
      await flush(screen)
      #expect(routed == 0)
      #expect(SystemSideEffects.record.activationCount == 1)
    }

    @Test("the icon is filled while the server runs, and counts who needs you")
    func label() throws {
      let running = OmnigentMenuBarLabel.icon(isServerRunning: true)
      #expect(running !== OmnigentMenuBarLabel.icon(isServerRunning: false))
      #expect(running === OmnigentMenuBarLabel.icon(isServerRunning: true), "one image per state")
      let counted = OffscreenWindow(
        OmnigentMenuBarLabel(state: MenuBarLabelState(isServerRunning: true, unreadCount: 2)),
        width: 240, height: 40)
      defer { counted.close() }
      #expect(try counted.allText().contains("Omnigent, 2 need you"))
      let quiet = OffscreenWindow(
        OmnigentMenuBarLabel(state: MenuBarLabelState(isServerRunning: false, unreadCount: 0)),
        width: 240, height: 40)
      defer { quiet.close() }
      #expect(try !quiet.allText().contains("need you"))
    }

    @Test("Live attention updates preserve the panel actions and show up to six conversations")
    func liveRows() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let server = try url("https://team.test")
      let source = FakeMenuBarSessionSource()
      let screen = hosted(fixture, sessions: source)
      defer { screen.close() }
      let action = try button("Open Omnigent", in: screen)
      #expect(action.showsBorderOnlyWhileMouseInside)
      source.sessionsNeedingAttention = (1...7).map {
        AttentionSession(
          id: "s\($0)", title: "Session \($0)", serverURL: server,
          reason: .awaitingInput, updatedAt: .now)
      }
      try #require(
        await settle(screen) {
          screen.allViews.contains { ($0 as? NSButton)?.accessibilityLabel() == "Session 6" }
        })
      #expect(
        !screen.allViews.compactMap { $0 as? NSButton }.contains {
          $0.accessibilityLabel() == "Session 7"
        })
      #expect(try button("Open Omnigent", in: screen) === action)
      source.sessionsNeedingAttention = []
      #expect(
        await settle(screen) {
          (try? screen.allText().contains("Nothing needs you right now.")) == true
        })
    }
  }

  extension MenuBarPanelTests {
    @Test("The status item updates its badge in place and follows removal and reinsertion")
    func statusItemLifecycle() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let sessions = FakeMenuBarSessionSource(unreadCount: 1)
      let preferences = fixture.desktop.localServerPreferences
      preferences.showsMenuBarExtra = false
      let screen = OffscreenWindow(EmptyView(), width: 100, height: 100)
      defer { screen.close() }
      let owner = OmnigentStatusItem(
        desktop: fixture.desktop, sessions: sessions, openWorkspace: { _ in }, showSettings: {})
      #expect(owner.item == nil)
      preferences.showsMenuBarExtra = true
      try #require(await settle(screen) { owner.item?.button?.title == "1" })
      let original = try #require(owner.item)
      let button = try #require(original.button)
      sessions.unreadCount = 3
      try #require(await settle(screen) { button.title == "3" })
      #expect(owner.item === original && button.accessibilityLabel()?.contains("3") == true)
      let action = try #require(button.action)
      #expect(NSApp.sendAction(action, to: button.target, from: button))
      let panel = try #require(owner.panel)
      #expect(panel.contentViewController is StatusPanelController)
      #expect(panel.contentSize.width == 340 && panel.contentSize.height > 100)
      sessions.unreadCount = 0
      try #require(await settle(screen) { button.title.isEmpty })
      #expect(owner.panel === panel && button.imagePosition == .imageOnly)
      let closing = Notification(name: NSPopover.willCloseNotification, object: panel)
      panel.delegate?.popoverWillClose?(closing)
      #expect(owner.panel == nil)
      #expect(NSApp.sendAction(action, to: button.target, from: button))
      let reopened = try #require(owner.panel)
      #expect(reopened !== panel)
      panel.delegate?.popoverWillClose?(closing)
      #expect(owner.panel === reopened)
      preferences.showsMenuBarExtra = false
      try #require(await settle(screen) { owner.item == nil && owner.panel == nil })
      preferences.showsMenuBarExtra = true
      try #require(await settle(screen) { owner.item != nil })
      let restored = try #require(owner.item)
      #expect(restored !== original)
      restored.isVisible = false
      #expect(await settle(screen) { !preferences.showsMenuBarExtra && owner.item == nil })
    }

  }
#endif
