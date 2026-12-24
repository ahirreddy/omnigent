#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAuthUI

  /// The connect form: URL input, validation, managed servers, recent servers, and retries.
  @MainActor
  @Suite("Server picker", .serialized)
  struct ServerPickerTests {
    private static let localInstall = "http://127.0.0.1:\(LocalInstall.port)"
    private static let remote = "https://omnigent.example.com"

    private func picker(
      directory: ServerDirectory = ServerDirectory(), prefill: String = "",
      banner: AuthBanner? = nil, spy: AuthSpy, join: (@MainActor (String) -> Void)? = nil,
      startLocal: (@MainActor () -> Void)? = nil
    ) -> ServerPickerView {
      ServerPickerView(
        directory: directory, prefill: prefill, banner: banner, validator: .preview,
        actions: spy.actions(), localSetup: nil, back: nil, join: join, startLocal: startLocal)
    }

    private func hosted(_ view: ServerPickerView) -> OffscreenWindow<NSView> {
      OffscreenWindow(view, width: 560, height: 820)
    }

    /// Waits for the recent rows' probes to answer.
    private func settledOnProbes(_ screen: OffscreenWindow<NSView>) async throws {
      let answered = await settle(screen) {
        (try? screen.allText().contains("Checking")) == false
      }
      #expect(answered)
    }

    @Test("Connect normalizes a valid URL and submits by button or Return")
    func connects() throws {
      let spy = AuthSpy()
      let screen = hosted(picker(spy: spy))
      defer { screen.close() }
      let before = screen.authControlFrames.count
      try screen.fill(0, "agents.example.com/")
      #expect(screen.authControlFrames.count == before + 1)
      #expect(try screen.allText().contains("Connects to https://agents.example.com"))
      try screen.clickFromEnd()
      try screen.pressReturn()
      #expect(spy.log == ["connect https://agents.example.com", "connect https://agents.example.com"])
    }

    @Test("a rejected URL is flagged on submit, never connects, and clears on editing")
    func rejected() throws {
      let spy = AuthSpy()
      let screen = hosted(picker(spy: spy))
      defer { screen.close() }
      let message = "This build requires https:// server URLs."
      try screen.fill(0, "http://plain.example.com")
      #expect(try !screen.allText().contains(message))
      try screen.pressReturn()
      #expect(try screen.allText().contains(message) && spy.log.isEmpty)
      try screen.type("m")
      #expect(try !screen.allText().contains(message))
    }

    @Test("organization servers connect on click")
    func managed() throws {
      let spy = AuthSpy()
      let directory = ServerDirectory(managed: AuthSamples.directory.managed)
      let screen = hosted(picker(directory: directory, spy: spy))
      defer { screen.close() }
      #expect(screen.serverRows.count == 2)
      try screen.click(screen.serverRows[0])
      #expect(spy.log == ["connect https://omnigent.corp.example.com"])
    }

    @Test("recent servers probe reachability, connect on click, and forget via context menu")
    func recentsAndForget() async throws {
      let spy = AuthSpy()
      spy.reachabilityByServer = [
        Self.remote: .omnigent(name: "Team Agents"),
        "https://gone.example.com": .unreachable,
        "https://web.example.com": .reachable,
      ]
      let directory = ServerDirectory(recentServers: [
        Self.remote, "https://gone.example.com", "https://web.example.com",
      ])
      let screen = hosted(picker(directory: directory, spy: spy))
      defer { screen.close() }
      try await settledOnProbes(screen)
      let text = try screen.allText()
      #expect(text.contains("Team Agents (omnigent.example.com)") && text.contains("Can\u{2019}t reach"))
      try screen.click(screen.serverRows[2])
      #expect(spy.log == ["connect https://web.example.com"])
      let row = screen.serverRows[0]
      let menu = try #require(try screen.contextMenu(at: CGPoint(x: row.midX, y: row.midY)))
      try screen.choose("Forget Server", in: menu)
      #expect(spy.log.last == "forget \(Self.remote)")
    }

    @Test("picking the local install starts it when stopped and connects when running")
    func localInstallRouting() async throws {
      let stoppedSpy = AuthSpy()
      stoppedSpy.reachabilityByServer = [Self.localInstall: .unreachable]
      var started = 0
      let stopped = hosted(
        picker(
          directory: ServerDirectory(recentServers: [Self.localInstall]), spy: stoppedSpy,
          startLocal: { started += 1 }))
      defer { stopped.close() }
      try await settledOnProbes(stopped)
      try stopped.click(stopped.serverRows[0])
      #expect(started == 1 && stoppedSpy.log.isEmpty)

      let runningSpy = AuthSpy()
      runningSpy.reachabilityByServer = [Self.localInstall: .omnigent(name: nil)]
      let running = hosted(
        picker(
          directory: ServerDirectory(recentServers: [Self.localInstall]), spy: runningSpy,
          startLocal: { started += 1 }))
      defer { running.close() }
      try await settledOnProbes(running)
      try running.click(running.serverRows[0])
      #expect(started == 1 && runningSpy.log == ["connect \(Self.localInstall)"])
    }

    @Test("a flow's join hook intercepts connecting, and an error banner offers Retry")
    func joinAndRetry() throws {
      let spy = AuthSpy()
      var joined: [String] = []
      let failure = SignInError(
        category: .transport, message: "Couldn\u{2019}t reach the server.")
      let screen = hosted(picker(banner: .error(failure), spy: spy, join: { joined.append($0) }))
      defer { screen.close() }
      let retry = try #require(screen.authControlFrames.first)
      try screen.click(retry)
      #expect(spy.log == ["retry"])
      try screen.fill(0, Self.remote)
      try screen.pressReturn()
      #expect(joined == [Self.remote] && spy.log == ["retry"])
    }
  }
#endif
