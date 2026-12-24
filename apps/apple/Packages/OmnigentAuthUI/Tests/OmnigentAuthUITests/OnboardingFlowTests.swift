#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAuthUI

  /// The flow hosted with a spy behind every action.
  @MainActor
  enum OnboardingFixture {
    static let ready = LocalSetupState(cli: .found, server: .stopped)
    static let cliMissing = LocalSetupState(
      cli: .missing("omnigent isn't on your PATH."), server: .stopped)

    static func hosted(
      directory: ServerDirectory = ServerDirectory(), local: LocalSetupState? = ready,
      spy: AuthSpy, banner: AuthBanner? = nil, canInstall: Bool = true
    ) -> OffscreenWindow<NSView> {
      let flow = OnboardingFlowView(
        directory: directory, prefill: "", banner: banner, localSetup: local, validator: .preview,
        actions: spy.actions(localSetup: spy.setup(canInstall: canInstall)))
      return OffscreenWindow(flow, options: spy.options, width: 620, height: 820)
    }
  }

  extension OffscreenWindow {
    /// The landing's full-width buttons, top to bottom.
    var landingButtons: [CGRect] { controlFrames.filter { $0.width > 300 } }

    /// The landing's first row, left to right.
    var presetRow: [CGRect] {
      let frames = controlFrames
      guard let first = frames.first else { return [] }
      return frames.filter { abs($0.midY - first.midY) < 8 }
    }
  }

  /// Onboarding state transitions: local setup, CLI installation, team join, runner selection,
  /// and managed server chooser.
  @MainActor
  @Suite("Onboarding flow", .serialized)
  struct OnboardingFlowTests {
    @Test("a new user starts locally from the landing")
    func startsLocally() async throws {
      let spy = AuthSpy()
      let screen = OnboardingFixture.hosted(spy: spy)
      defer { screen.close() }
      #expect(try screen.allText().contains("Meet Omnigent"))
      try screen.click(screen.landingButtons[0])
      await flush(screen)
      #expect(try screen.allText().contains("Set up Omnigent locally"))
      try screen.clickFromEnd()
      await flush(screen)
      #expect(spy.log == ["setup start"])
      #expect(try screen.allText().contains("Starting Omnigent"))
    }

    @Test("once Check Again finds the missing CLI, the server starts on its own")
    func installedThenStarts() async throws {
      let spy = AuthSpy()
      let actions = spy.actions(localSetup: spy.setup(canInstall: false))
      let flow = { (local: LocalSetupState) in
        OnboardingFlowView(
          directory: ServerDirectory(), prefill: "", banner: nil, localSetup: local,
          validator: .preview, actions: actions)
      }
      let screen = OffscreenWindow(flow(OnboardingFixture.cliMissing), width: 620, height: 820)
      defer { screen.close() }
      try screen.click(screen.landingButtons[0])
      await flush(screen)
      try screen.clickFromEnd()
      await flush(screen)
      #expect(spy.log.isEmpty, "nothing starts without the CLI")
      try screen.clickFromEnd()
      await flush(screen)
      #expect(spy.log == ["setup recheck"])
      try screen.show(flow(OnboardingFixture.ready))
      await flush(screen)
      #expect(spy.log == ["setup recheck", "setup start"])
      #expect(try screen.allText().contains("Starting Omnigent"))
    }

    @Test("picking a stopped local install from the list starts it")
    func startsFromList() async throws {
      let spy = AuthSpy()
      let local = "http://127.0.0.1:\(LocalInstall.port)"
      spy.reachabilityByServer = [local: .unreachable]
      let screen = OnboardingFixture.hosted(
        directory: ServerDirectory(recentServers: [local]), spy: spy)
      defer { screen.close() }
      #expect(await settle(screen) { (try? screen.allText().contains("Not running")) == true })
      try screen.click(screen.serverRows[0])
      await flush(screen)
      #expect(spy.log == ["setup start"])
      #expect(try screen.allText().contains("Starting Omnigent"))
    }

    @Test("Try Again after a failed start starts the server again")
    func retriesFailedStart() async throws {
      let spy = AuthSpy()
      let actions = spy.actions(localSetup: spy.setup())
      let flow = { (local: LocalSetupState) in
        OnboardingFlowView(
          directory: ServerDirectory(), prefill: "", banner: nil, localSetup: local,
          validator: .preview, actions: actions)
      }
      let screen = OffscreenWindow(flow(OnboardingFixture.ready), width: 620, height: 820)
      defer { screen.close() }
      try screen.click(screen.landingButtons[0])
      await flush(screen)
      try screen.clickFromEnd()
      await flush(screen)
      try screen.show(
        flow(LocalSetupState(cli: .found, server: .failed("Port 6767 is in use."))))
      await flush(screen)
      #expect(try screen.allText().contains("Try Again"))
      try screen.clickFromEnd()
      #expect(spy.log == ["setup start", "setup start"])
    }

    @Test("joining a remote server asks where agents run, then hosts here or joins directly")
    func runnerChoice() async throws {
      let hostSpy = AuthSpy()
      let hostScreen = OnboardingFixture.hosted(spy: hostSpy)
      defer { hostScreen.close() }
      try hostScreen.click(hostScreen.landingButtons[1])
      await flush(hostScreen)
      try hostScreen.fill(0, "https://team.example.com")
      try hostScreen.pressReturn()
      await flush(hostScreen)
      #expect(try hostScreen.allText().contains("Where do you work today?"))
      try hostScreen.clickFromEnd()
      #expect(
        hostSpy.log == ["setup host https://team.example.com", "connect https://team.example.com"])

      let joinSpy = AuthSpy()
      let joinScreen = OnboardingFixture.hosted(spy: joinSpy)
      defer { joinScreen.close() }
      try joinScreen.click(joinScreen.landingButtons[1])
      await flush(joinScreen)
      try joinScreen.fill(0, "https://team.example.com")
      try joinScreen.pressReturn()
      await flush(joinScreen)
      let toggle = try #require(joinScreen.allViews.compactMap { $0 as? NSButton }.first)
      try joinScreen.click(toggle)
      await flush(joinScreen)
      try joinScreen.clickFromEnd()
      #expect(joinSpy.log == ["connect https://team.example.com"])
    }

    @Test("installing the CLI before joining handles cancel, failure retry/continue, and completion")
    func installFirst() async throws {
      let spy = AuthSpy()
      let server = "https://team.example.com"
      var state = OnboardingFixture.cliMissing
      state.install = .installing
      let installing = OffscreenWindow(
        OnboardingFlowView(
          step: .runnerInstall(serverUrl: server), directory: ServerDirectory(),
          localSetup: state, actions: spy.actions(localSetup: spy.setup())),
        width: 620, height: 820)
      defer { installing.close() }
      try installing.clickFromEnd()
      await flush(installing)
      #expect(try installing.allText().contains("How do you want to join?") && spy.log.isEmpty)

      state.install = .failed("uv could not be downloaded.")
      let failed = OffscreenWindow(
        OnboardingFlowView(
          step: .runnerInstall(serverUrl: server), directory: ServerDirectory(),
          localSetup: state, actions: spy.actions(localSetup: spy.setup())),
        width: 620, height: 820)
      defer { failed.close() }
      try failed.clickFromEnd()
      try failed.clickFromEnd(1)
      #expect(spy.log == ["setup install", "connect \(server)"])

      let installed = OffscreenWindow(
        OnboardingFlowView(
          step: .runnerInstall(serverUrl: server), directory: ServerDirectory(),
          localSetup: OnboardingFixture.ready, actions: spy.actions(localSetup: spy.setup())),
        width: 620, height: 820)
      defer { installed.close() }
      await flush(installed)
      #expect(spy.log.suffix(2) == ["setup host \(server)", "connect \(server)"])
    }

    @Test("the organization chooser lists every managed server and connects to the chosen one")
    func organizationChooser() async throws {
      let spy = AuthSpy()
      let directory = ServerDirectory(managed: AuthSamples.directory.managed)
      let screen = OnboardingFixture.hosted(directory: directory, local: nil, spy: spy)
      defer { screen.close() }
      let chooser = try #require(screen.presetRow.last)
      let point = CGPoint(x: chooser.midX, y: chooser.midY)
      for server in ["Acme Agents", "staging.omnigent.corp.example.com"] {
        let menu = try screen.openMenu(point)
        try screen.choose(server, in: menu)
        await flush(screen)
      }
      #expect(
        spy.log == [
          "connect https://omnigent.corp.example.com",
          "connect https://staging.omnigent.corp.example.com",
        ])
    }

    @Test("a failed connect opens on the server list with the failure")
    func failureOpensServers() throws {
      let spy = AuthSpy()
      let failure = SignInError(category: .transport, message: "Couldn\u{2019}t reach the server.")
      let screen = OnboardingFixture.hosted(spy: spy, banner: .error(failure))
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("Couldn\u{2019}t reach the server.") && !text.contains("Meet Omnigent"))
    }
  }
#endif
