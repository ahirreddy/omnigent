#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentDesktop

  /// Settings > Local Server: status, the CLI, startup options and logs.
  @MainActor
  @Suite("Local Server settings", .serialized)
  struct LocalServerSettingsTests {
    init() { DesktopSideEffects.reset() }

    private func hosted(_ fixture: DesktopFixture) -> OffscreenWindow<NSView> {
      OffscreenWindow(
        LocalServerSettingsView(desktop: fixture.desktop).makeView(), width: 580, height: 1200)
    }

    private func button(
      _ title: String, help: String? = nil, in screen: OffscreenWindow<NSView>
    ) throws -> NSButton {
      try #require(
        screen.allViews.compactMap { $0 as? NSButton }.first {
          $0.title == title && (help == nil || $0.accessibilityHelp() == help)
        })
    }

    private func toggle(
      _ title: String, in screen: OffscreenWindow<NSView>
    ) throws -> NSSwitch {
      try #require(
        screen.allViews.compactMap { $0 as? NSSwitch }.first {
          $0.accessibilityLabel() == title
        })
    }

    @Test("this edition's reason replaces the controls when it can't run processes")
    func unavailable() throws {
      let fixture = try DesktopFixture(capability: .unavailable(.disabled("Off by policy.")))
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("Off by policy."))
      #expect(text.contains("Show Omnigent in the menu bar"))
      #expect(!text.contains("Data directory"))
      #expect(screen.controlFrames.count == 1, "only the menu bar switch")
      let before = fixture.desktop.localServerPreferences.showsMenuBarExtra
      try screen.click(toggle("Show Omnigent in the menu bar", in: screen))
      #expect(fixture.desktop.localServerPreferences.showsMenuBarExtra != before)
    }

    @Test("Start runs the server and says who started it; Stop stops it")
    func startStop() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.confirmOpenLocalServer = { _ in false }
      let url = try loopback(6767)
      fixture.local.runner.script(announces(6767))
      fixture.local.probe.answer(
        url, .ready(LocalServerManifest(manifestVersion: 1, serverVersion: "0.9.0")))
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(try screen.allText().contains("Not running"))
      let start = try button("Start", help: "Server", in: screen)
      try screen.click(start)
      #expect(await settle(screen) { fixture.manager.server.endpoint?.url == url })
      await flush(screen)
      let text = try screen.allText()
      #expect(text.contains("Running at http://127.0.0.1:6767"))
      #expect(text.contains("Started by"))
      #expect(text.contains("0.9.0"))
      let stop = try button("Stop", help: "Server", in: screen)
      #expect(stop === start)
      try screen.click(stop)
      #expect(await settle(screen) { fixture.manager.server.endpoint == nil })
    }

    @Test("Start Host needs a server to host for and says so")
    func hostWithoutServer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      try screen.click(button("Start…", help: "Host", in: screen))
      await flush(screen)
      #expect(fixture.manager.host == .failed(.noServerForHost))
      #expect(try screen.allText().contains(LocalServerError.noServerForHost.message))
      #expect(SystemSideEffects.record.alertMessages.isEmpty)
    }

    @Test("with this Mac's server running, Start Host connects without a question")
    func hostsOwnServer() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      fixture.desktop.confirmOpenLocalServer = { _ in false }
      let url = try await fixture.startServer()
      fixture.local.runner.script { $0.print("\u{2713} Connected as 'mac'.") }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let hostRow = try button("Start…", help: "Host", in: screen)
      try screen.click(hostRow)
      #expect(await settle(screen) { fixture.manager.host == .connected(serverURL: url, .owned) })
      #expect(SystemSideEffects.record.alertMessages.isEmpty)
      let stopHost = try button("Stop", help: "Host", in: screen)
      try screen.click(stopHost)
      #expect(await settle(screen) { fixture.manager.host == .stopped })
      await fixture.manager.stopOwnedProcesses()
    }

    @Test("the footer tells the truth about when hosting asks")
    func hostingFooter() throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("This Mac's own server hosts without asking"))
      #expect(text.contains("any other server asks first"))
      #expect(!text.contains("never hosts on its own"))
    }

    @Test("a missing command-line tool says so, and Refresh looks again")
    func missingCLI() async throws {
      // Installed where Automatic doesn't look.
      let installed = "/opt/tools/omnigent"
      let fixture = try DesktopFixture(executables: [installed])
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("Not found")) == true })
      guard case .missing(let error) = fixture.manager.cli else {
        Issue.record("expected the CLI to be missing, got \(fixture.manager.cli)")
        return
      }
      #expect(try screen.allText().contains(error.message))
      // The saved path changes behind the pane, which keeps what it last found until Refresh.
      fixture.desktop.localServerPreferences.cliPath = installed
      await flush(screen)
      #expect(try screen.allText().contains("Not found"))
      try screen.click(button("Refresh", in: screen))
      #expect(await settle(screen) { fixture.manager.cli.resolution != nil })
      await flush(screen)
      let text = try screen.allText()
      #expect(text.contains(installed))
      #expect(!text.contains("Not found"))
    }

    @Test("Choose takes the tool's path, and Use Automatic goes back to looking")
    func chooseCLI() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.localServerPreferences
      let screen = hosted(fixture)
      defer { screen.close() }
      #expect(await settle(screen) { fixture.manager.cli.resolution != nil })
      await flush(screen)
      #expect(try screen.allText().contains(LocalServerHarness.cliPath))
      let choose = try button("Choose…", help: "Choose command-line tool", in: screen)

      SystemSideEffects.answer(panel: .cancel)
      try screen.click(choose)
      #expect(SystemSideEffects.record.panelCount == 1)
      #expect(preferences.cliPath == nil, "cancelling keeps Automatic")

      SystemSideEffects.answer(panel: .OK)
      DesktopSideEffects.state.panelURL = URL(filePath: LocalServerHarness.cliPath)
      try screen.click(choose)
      await flush(screen)
      #expect(preferences.cliPath == LocalServerHarness.cliPath)

      let useAutomatic = try button("Use Automatic", in: screen)
      try screen.click(useAutomatic)
      await flush(screen)
      #expect(preferences.cliPath == nil)
    }

  }

  extension LocalServerSettingsTests {
    @Test("Menu Bar search reveals and focuses the switch below the fold")
    func menuBarSearch() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let request = SettingsRowRequest(anchor: "settings.local-server.menu-bar")
      var context = NativeViewContext()
      context.requestedSettingsRow = request
      let screen = OffscreenWindow(
        LocalServerSettingsView(desktop: fixture.desktop).makeView(in: context),
        width: 400, height: 270)
      defer { screen.close() }
      await flush(screen)
      let menu = try #require(
        screen.allViews.compactMap { $0 as? NSSwitch }.first {
          $0.accessibilityIdentifier() == request.anchor
        })
      #expect(screen.window.firstResponder === menu)
      #expect(!menu.visibleRect.isEmpty)
      #expect(menu.enclosingScrollView?.documentView is SettingsDocument)
    }

    @Test("the startup switches change their preferences")
    func startupSwitches() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.localServerPreferences
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let startOnLaunch = preferences.startOnLaunch
      let restartOnCrash = preferences.restartOnCrash
      let showsExtra = preferences.showsMenuBarExtra
      try screen.click(toggle("Start the server when Omnigent opens", in: screen))
      #expect(preferences.startOnLaunch != startOnLaunch)
      try screen.click(toggle("Restart the server or host after a crash", in: screen))
      #expect(preferences.restartOnCrash != restartOnCrash)
      try screen.click(toggle("Show Omnigent in the menu bar", in: screen))
      #expect(preferences.showsMenuBarExtra != showsExtra)
    }

    @Test("a fixed port takes real ports and refuses ones that aren't")
    func fixedPort() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.localServerPreferences
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      #expect(preferences.port == nil)
      let automatic = try toggle("Choose port automatically", in: screen)
      try screen.click(automatic)
      await flush(screen)
      #expect(preferences.port == 6767)
      #expect(automatic.state == .off)
      #expect(try toggle("Choose port automatically", in: screen) === automatic)
      let field = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.isEditable && $0.stringValue == "6767"
        })
      try screen.click(field)
      field.currentEditor()?.selectAll(nil)
      try screen.type("7000")
      let editing = try #require(field.currentEditor())
      await fixture.manager.refreshCLI()
      await flush(screen)
      #expect(field.currentEditor() === editing)
      #expect(editing.string == "7000")
      try screen.press(keyCode: 36, characters: "\r")
      await flush(screen)
      #expect(preferences.port == 7000)
      try screen.click(field)
      field.currentEditor()?.selectAll(nil)
      try screen.type("70000")
      try screen.press(keyCode: 36, characters: "\r")
      await flush(screen)
      #expect(preferences.port == 7000, "not a port")
      #expect(automatic.state == .off)
      #expect(try toggle("Choose port automatically", in: screen) === automatic)
      try screen.click(automatic)
      await flush(screen)
      #expect(automatic.state == .on)
      #expect(preferences.port == nil, "automatic again")
    }

    @Test("the data directory can be chosen and put back")
    func dataDirectory() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let preferences = fixture.desktop.localServerPreferences
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let choose = try button("Choose…", help: "Choose data directory", in: screen)
      let reset = try button("Use Default", in: screen)
      SystemSideEffects.answer(panel: .OK)
      let chosen = fixture.local.root.appending(path: "chosen")
      DesktopSideEffects.state.panelURL = chosen
      try screen.click(choose)
      await flush(screen)
      #expect(preferences.dataDirectory == chosen.path)
      #expect(try screen.allText().contains(chosen.path))
      let path = try #require(
        screen.allViews.compactMap { $0 as? NSTextField }.first {
          $0.stringValue == chosen.path
        })
      #expect(path.isSelectable && path.lineBreakMode == .byTruncatingMiddle)
      SystemSideEffects.answer(panel: .cancel)
      try screen.click(choose)
      #expect(preferences.dataDirectory == chosen.path, "cancelling keeps it")
      try screen.click(reset)
      await flush(screen)
      #expect(preferences.dataDirectory == nil)
    }

    @Test("Open Log Folder explains a folder that doesn't exist, else shows it in Finder")
    func logFolder() async throws {
      let fixture = try DesktopFixture()
      defer { fixture.cleanUp() }
      let screen = hosted(fixture)
      defer { screen.close() }
      await flush(screen)
      let open = try button("Open Log Folder", in: screen)
      let folder = fixture.manager.serverLogDirectory
      try screen.click(open)
      await flush(screen)
      #expect(try screen.allText().contains("does not exist yet"))
      #expect(SystemSideEffects.record.revealedURLs.isEmpty)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try screen.click(open)
      await flush(screen)
      #expect(SystemSideEffects.record.revealedURLs == [folder])
      #expect(try !screen.allText().contains("does not exist yet"))
      let showLogs = try button("Show Server Logs", in: screen)
      try screen.click(showLogs)
      defer { fixture.desktop.serverLogs.close() }
      #expect(fixture.desktop.serverLogs.window?.title == "Server Logs")
    }
  }

  /// Rows and states that aren't reachable by clicking: statuses as the manager reports them.
  @MainActor
  @Suite("Local service tones")
  struct LocalServiceToneTests {
    @Test("each status has a dot that matches how it's going")
    func tones() throws {
      let endpoint = try #require(LocalServerEndpoint(port: 6767, pid: 1, manifest: nil))
      #expect(LocalServerStatus.stopped.tone == .off)
      #expect(LocalServerStatus.checking.tone == .busy)
      #expect(LocalServerStatus.running(endpoint, .owned).tone == .good)
      #expect(LocalServerStatus.failed(.noServerForHost).tone == .bad)
      #expect(LocalHostStatus.stopped.tone == .off)
      #expect(LocalHostStatus.stopping.tone == .busy)
      #expect(LocalHostStatus.connected(serverURL: URL(filePath: "/"), .owned).tone == .good)
      #expect(LocalHostStatus.failed(.noServerForHost).tone == .bad)
    }
  }
#endif
