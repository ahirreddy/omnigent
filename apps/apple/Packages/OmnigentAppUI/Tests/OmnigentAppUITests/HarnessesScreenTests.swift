import AppKit
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

/// A server with one online host where Codex needs installing and Claude needs a sign-in.
func harnessServer(
  codex: String = #""binary-missing""#, claude: String = #""needs-auth""#, extras: String = ""
) -> AppServer {
  let server = AppServer()
  server.route(
    "/v1/hosts",
    .json(
      #"{"hosts":[{"host_id":"h1","name":"Mac","status":"online","configured_harnesses":{"codex-native":\#(codex),"claude-native":\#(claude)}\#(extras)},{"host_id":"h2","name":"Box","status":"online","configured_harnesses":{"codex-native":true}}]}"#
    ))
  server.route(
    "/v1/harnesses",
    .json(
      #"{"data":[{"id":"codex-native","label":"Codex","setup_steps":[{"kind":"install","title":"Install Codex","detail":"We'll install it.","action":"install","status_key":"installed"},{"kind":"auth","title":"Set up authentication","detail":"Sign in.","action":"auth","command":"codex login","status_key":"authed"}]},{"id":"claude-native","label":"Claude Code","setup_steps":[{"kind":"auth","title":"Set up authentication","detail":"Sign in.","action":"auth","command":"claude login","status_key":"authed"}]}]}"#
    ))
  return server
}

/// Settings > Harnesses: choosing a host, setting up and opening a harness.
@MainActor
@Suite("Harnesses settings", .serialized, .timeLimit(.minutes(1)))
struct HarnessesScreenTests {
  func opened(
    _ server: AppServer = harnessServer()
  ) async throws -> OffscreenWindow<NSView> {
    let connection = try await signedInStore(server)
    server.route(
      "/v1/info",
      .json(
        #"{"single_user":true,"features":{"harness_install":true},"installable_harnesses":["codex-native"]}"#
      ))
    let screen = OffscreenWindow(
      HarnessesSettingsView(connection: connection).makeView(), width: 700, height: 600)
    try await settle(screen, untilShowing: "Codex")
    return screen
  }

  private func chooseHost(_ title: String, in screen: OffscreenWindow<NSView>) throws {
    let host = try #require(screen.setting("harness-settings-host") as? NSPopUpButton)
    try screen.choose(title, in: #require(host.menu))
  }

  private final class Backs {
    var count = 0
  }

  @Test("Refresh reads the catalog again, and another host shows its own harnesses")
  func refreshAndHost() async throws {
    let server = harnessServer()
    let screen = try await opened(server)
    defer { screen.close() }
    #expect(try screen.shows("Not installed"))
    let reads = server.requests("GET", "/v1/harnesses").count
    try screen.clickSetting("Refresh")
    try await settle(screen, until: "another read") {
      server.requests("GET", "/v1/harnesses").count > reads
    }
    try chooseHost("Box", in: screen)
    try await settle(screen, until: "Box's state") {
      (try? screen.shows("Not installed")) == false
    }
    #expect(try !screen.shows("Not installed"), "Codex is ready on Box")
  }

  @Test("Set Up installs what's missing, then reports the fresh state; Close dismisses")
  func install() async throws {
    let server = harnessServer()
    server.route(
      "/v1/hosts/h1/harnesses/codex-native/install", method: "POST",
      .json(#"{"configured_harnesses":{"codex-native":"needs-auth"}}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickSetting("harness-settings-setup-codex-native")
    try await settle(screen, untilShowing: "Set Up Codex on Mac")
    try screen.clickSetting("harness-setup-install")
    try await settle(screen, until: "the install") {
      !server.requests("POST", "/v1/hosts/h1/harnesses/codex-native/install").isEmpty
    }
    try await settle(
      screen, untilShowing: "Codex is installed on Mac. One more step to finish setup.")
    try screen.clickSetting("harness-setup-close")
    try await settle(screen, until: "the sheet to close") {
      (try? screen.shows("Set Up Codex on Mac")) == false
    }
    #expect(try !screen.shows("Set Up Codex on Mac"))
  }

  @Test("Details names a harness and reads its startup; Back returns to the list")
  func details() async throws {
    let server = harnessServer()
    server.route(
      "/v1/hosts/h1/harnesses/claude-native/startup",
      .json(#"{"command":"claude --flag","env":{}}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickSetting("harness-settings-open-claude-native")
    try await settle(screen, untilShowing: "Not signed in")
    #expect(!server.requests("GET", "/v1/hosts/h1/harnesses/claude-native/startup").isEmpty)
    try screen.clickSetting("harness-detail-back")
    try await settle(screen, until: "the search field to return") {
      screen.allViews.contains { ($0 as? NSTextField)?.placeholderString == "Search harnesses" }
    }
  }

  @Test("A harness that isn't installed offers the install in the setup sheet")
  func detailsInstall() async throws {
    let screen = try await opened()
    defer { screen.close() }
    try screen.clickSetting("harness-settings-open-codex-native")
    try await settle(screen, untilShowing: "Not installed")
    try screen.clickSetting("harness-detail-fix")
    try await settle(screen, untilShowing: "Set Up Codex on Mac")
  }

  @Test("An update that leaves a sign-in hands over to setup")
  func updateThenContinueSetup() async throws {
    let server = harnessServer(codex: #""version-too-low""#)
    server.route(
      "/v1/hosts/h1/harnesses/codex-native/install", method: "POST",
      .json(#"{"configured_harnesses":{"codex-native":"needs-auth"},"version":"2"}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickSetting("harness-settings-open-codex-native")
    try await settle(screen, untilShowing: "Codex is out of date on Mac.", contains: true)
    try screen.clickSetting("harness-detail-fix")
    try await settle(screen, until: "the update") {
      !server.requests("POST", "/v1/hosts/h1/harnesses/codex-native/install").isEmpty
    }
    try await pause(screen, .milliseconds(150))
    try screen.clickSetting("Continue Setup…")
    try await settle(screen, untilShowing: "Set Up Sign-In")
  }

  @Test("A failed update offers Retry, which tries again")
  func updateFailsThenRetry() async throws {
    let server = harnessServer(codex: #""version-too-low""#)
    server.route(
      "/v1/hosts/h1/harnesses/codex-native/install", method: "POST",
      .json(#"{"detail":"no disk"}"#, status: 500))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickSetting("harness-settings-open-codex-native")
    try await settle(screen, untilShowing: "Codex is out of date on Mac.", contains: true)
    try screen.clickSetting("harness-detail-fix")
    try await settle(screen, untilShowing: "Couldn\u{2019}t Update Codex")
    let attempts = server.requests("POST", "/v1/hosts/h1/harnesses/codex-native/install").count
    try screen.clickSetting("harness-fix-retry")
    try await settle(screen, until: "another attempt") {
      server.requests("POST", "/v1/hosts/h1/harnesses/codex-native/install").count > attempts
    }
  }

  @Test("Switching a signed-in account signs out, then shows the device code; Close cancels it")
  func switchAccount() async throws {
    let server = harnessServer(
      codex: "true",
      extras:
        #","harness_login_supported":true,"harness_accounts":{"codex":{"kind":"chatgpt","email":"a@b.co"}}"#
    )
    server.route(
      "/v1/hosts/h1/harnesses/codex/logout", method: "POST",
      .json(#"{"configured_harnesses":{"codex-native":"needs-auth"},"harness_accounts":null}"#))
    server.route(
      "/v1/hosts/h1/harnesses/codex/login", method: "POST",
      .json(
        #"{"login_id":"l1","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":4000000000}"#
      ))
    server.route(
      "/v1/hosts/h1/harnesses/codex/login/l1", method: "GET",
      .json(#"{"status":"pending","error":null,"expired":false}"#))
    server.route("/v1/hosts/h1/harnesses/codex/login/l1", method: "DELETE", .json("{}"))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickSetting("harness-settings-open-codex-native")
    try await settle(screen, untilShowing: "Machine")
    // A ready harness opens on its MCP servers, as the web's; the credential is under Settings.
    try screen.clickLastTab()
    try await settle(screen, untilShowing: "Switch Account")
    try screen.clickSetting("harness-detail-credential-action")
    try await settle(screen, untilShowing: "Switch Codex Account?")
    #expect(try screen.shownText().contains { $0.contains("a@b.co") })
    try screen.clickSetting("harness-fix-confirm-switch")
    try await settle(screen, untilShowing: "AB-12")
    #expect(!server.requests("POST", "/v1/hosts/h1/harnesses/codex/logout").isEmpty)
    try screen.clickSetting("Cancel")
    try await settle(screen, until: "the sign-in to end") {
      !server.requests("DELETE", "/v1/hosts/h1/harnesses/codex/login/l1").isEmpty
    }
  }

  @Test("A harness on a host that left says so and offers the way back")
  func aHostThatLeft() async throws {
    let server = harnessServer()
    let connection = try await signedInStore(server)
    let store = try #require(connection.harnessSetup())
    let fix = try #require(connection.harnessFix(setup: store))
    await store.load()
    let backs = Backs()
    let screen = OffscreenWindow(
      HarnessDetailContainer(
        setup: store, fix: fix, harness: "codex-native", name: "Codex", hostID: "gone",
        back: { backs.count += 1 },
        setupTarget: .local(nil)
      ).makeView(in: .init()), width: 500, height: 300)
    defer { screen.close() }
    try await settle(screen, untilShowing: "This host is no longer connected.")
    try screen.clickSetting("Harnesses")
    #expect(backs.count == 1)
  }

  @Test("A catalog that can't be read says why")
  func failure() async throws {
    let server = harnessServer()
    let connection = try await signedInStore(server)
    server.route("/v1/hosts", .json(#"{"detail":"down"}"#, status: 500))
    let screen = OffscreenWindow(
      HarnessesSettingsView(connection: connection).makeView(), width: 700, height: 600)
    defer { screen.close() }
    try await settle(
      screen, untilShowing: "The server returned HTTP 500. Check that it is running and try again.")
  }
}

extension HarnessesScreenTests {
  @Test(
    "Opening Settings probes the selected host; a refused probe keeps the inventory and can be retried"
  )
  func accountRefresh() async throws {
    let server = harnessServer(extras: #","harness_accounts_supported":true"#)
    let path = "/v1/hosts/h1/harnesses/accounts/refresh"
    server.route(path, method: "POST", .json(#"{"detail":"Account probe refused"}"#, status: 403))
    let screen = try await opened(server)
    defer { screen.close() }
    try await settle(screen, untilShowing: "Couldn’t refresh harness accounts.")
    #expect(try screen.shows("Codex"))
    #expect(server.requests("POST", path).count == 1)
    server.route(path, method: "POST", .json(#"{"harness_accounts":{}}"#))
    try screen.clickSetting("Retry")
    try await settle(screen, until: "the account probe recovered") {
      server.requests("POST", path).count == 2
        && (try? screen.shows("Couldn’t refresh harness accounts.")) == false
    }
    try screen.clickSetting("Refresh")
    try await settle(screen, until: "Refresh re-probed the same host") {
      server.requests("POST", path).count == 3
    }
  }
  @Test("Refreshing a selected host that newly supports account probes updates its account")
  func accountCapability() async throws {
    let server = harnessServer()
    let screen = try await opened(server)
    defer { screen.close() }
    try chooseHost("Box", in: screen)
    try await settle(screen, until: "Box's inventory") {
      (try? screen.shows("Not installed")) == false
    }
    let path = "/v1/hosts/h2/harnesses/accounts/refresh"
    #expect(server.requests("POST", path).isEmpty)
    server.route(
      "/v1/hosts",
      .json(
        #"{"hosts":[{"host_id":"h2","name":"Box","status":"online","harness_accounts_supported":true,"configured_harnesses":{"codex-native":true}}]}"#
      ))
    server.route(
      path, method: "POST",
      .json(#"{"harness_accounts":{"codex":{"kind":"chatgpt","email":"reader@example.com"}}}"#))
    try screen.clickSetting("Refresh")
    try await settle(screen, untilShowing: "reader@example.com")
    #expect(server.requests("POST", path).count == 1)
    #expect(server.requests("POST", "/v1/hosts/h1/harnesses/accounts/refresh").isEmpty)
  }

}

extension OffscreenWindow {
  /// Clicks the last segment of the first tab picker.
  fileprivate func clickLastTab() throws {
    let tabs = try #require(allViews.lazy.compactMap { $0 as? NSSegmentedControl }.first)
    let frame = tabs.convert(tabs.bounds, to: activeWindow.contentView)
    let segment = frame.width / CGFloat(tabs.segmentCount)
    try click(CGPoint(x: frame.maxX - segment / 2, y: frame.midY))
  }
}
