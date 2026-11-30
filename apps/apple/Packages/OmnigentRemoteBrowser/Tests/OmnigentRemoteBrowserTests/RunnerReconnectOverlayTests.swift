#if os(macOS)
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import SwiftUI
  import Testing

  @testable import OmnigentRemoteBrowser

  @MainActor
  @Suite("Remote tab reconnect and retry", .serialized)
  struct RunnerReconnectOverlayTests {
    @Test("a temporary disconnect recovers quietly, a sustained one can retry the same tab")
    func outage() async throws {
      let hosted = HostedStore()
      defer { hosted.finish() }
      await hosted.hostSends(HostedStore.snapshot())
      let screen = OffscreenWindow(
        RemoteBrowserStatusOverlay(store: hosted.store, reopen: nil), width: 520, height: 320)
      defer { screen.close() }
      let reason = CoreError.RemoteBrowser(
        kind: .runnerUnavailable, message: "HTTP 503", requiresSignIn: false)
      #expect(
        reason.remoteBrowserMessage
          == "Can’t reach the browser’s host. Check that the host is online and try again.")
      let retrying = RemoteBrowserConnection.reconnecting(reason: reason, failures: 1, delayMs: 500)
      await hosted.hostSends(HostedStore.snapshot(connection: retrying))
      screen.settle()
      #expect(try screen.shownText().isEmpty)
      await hosted.hostSends(HostedStore.snapshot())
      screen.settle()
      #expect(screen.controlFrames.isEmpty)
      await hosted.hostSends(HostedStore.snapshot(connection: retrying))
      screen.settle()
      #expect(screen.controlFrames.isEmpty)
      #expect(
        try await eventually(seconds: 6) {
          screen.settle()
          return !screen.controlFrames.isEmpty
        })
      #expect(try screen.shows("Reconnecting to the host…"))
      try screen.clickControl(at: 0)
      #expect(hosted.driverCalls.last == "foreground")
      await hosted.hostSends(HostedStore.snapshot())
      screen.settle()
      #expect(screen.controlFrames.isEmpty)
    }

    @Test("exhausting the reconnect budget offers a retry while sign-in retains its own action")
    func failure() async throws {
      let hosted = HostedStore()
      defer { hosted.finish() }
      let reason = CoreError.InvalidState(message: "debug")
      let exhausted = RemoteBrowserConnection.failed(
        failure: .reconnectBudgetExhausted(last: reason, attempts: 15), message: "debug",
        requiresSignIn: false)
      await hosted.hostSends(HostedStore.snapshot(connection: exhausted))
      let screen = OffscreenWindow(
        RemoteBrowserStatusOverlay(store: hosted.store, reopen: nil), width: 520, height: 320)
      defer { screen.close() }
      screen.settle()
      #expect(try screen.shows("Can’t reconnect to this browser"))
      try screen.clickControl(at: 0)
      #expect(hosted.driverCalls.last == "foreground")
      await hosted.hostSends(
        HostedStore.snapshot(
          connection: .failed(
            failure: .authenticationRequired(detail: "expired"), message: "Expired.",
            requiresSignIn: true)))
      screen.settle()
      #expect(try screen.shows("Expired. Sign in again to continue."))
      #expect(screen.controlFrames.isEmpty)
    }
  }
#endif
