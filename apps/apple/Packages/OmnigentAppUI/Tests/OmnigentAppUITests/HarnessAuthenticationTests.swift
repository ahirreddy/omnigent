import OmnigentTestSupport
import OmnigentViewTesting
import OmnigentViewTextReading
import Testing

@testable import OmnigentAppUI

extension HarnessesScreenTests {
  @Test("Set Up Sign-In looks for credentials on the host and saves the one typed")
  func credentials() async throws {
    let server = harnessServer()
    server.route(
      "/v1/hosts/h1/credentials/detected",
      .json(
        #"{"credentials":[{"family":"anthropic","source":"$ANTHROPIC_API_KEY","env_var":"ANTHROPIC_API_KEY"}]}"#
      ))
    server.route(
      "/v1/hosts/h1/harnesses/claude-native/credential", method: "POST",
      .json(#"{"configured_harnesses":{"claude-native":true}}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.claudeSetUp)
    try await settle(screen, untilShowing: "Set Up Claude Code on Mac")
    try screen.clickControl(at: 1)
    try await settle(screen, until: "the credential check") {
      !server.requests("GET", "/v1/hosts/h1/credentials/detected").isEmpty
    }
    try await settle(screen, untilShowing: "Use an API key or gateway URL instead")
    #expect(server.requests("POST", "/v1/hosts/h1/harnesses/claude-native/credential").isEmpty)
    try screen.clickControl(at: 3)
    try await settle(screen, untilShowing: "Found $ANTHROPIC_API_KEY on Mac.")
    try screen.clickControl(at: 1)
    try await settle(screen, until: "the credential") {
      !server.requests("POST", "/v1/hosts/h1/harnesses/claude-native/credential").isEmpty
    }
    let body = try #require(
      try server.posted("/v1/hosts/h1/harnesses/claude-native/credential").first)
    #expect(body["env_var"] as? String == "ANTHROPIC_API_KEY" || body["source"] != nil)
    try await settle(screen, untilShowing: "Claude Code is ready on Mac.")
  }

  @Test("Reconfigure shows the command to run; Check Again says if it's still not ready, then done")
  func reconfigureWithACommand() async throws {
    let server = harnessServer()
    server.route(
      "/v1/hosts/h1/harnesses/refresh", method: "POST",
      .json(#"{"host_id":"h1","configured_harnesses":{"claude-native":"needs-auth"}}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.claudeDetails)
    try await settle(screen, untilShowing: "Not signed in")
    // Back, the tabs (open on Settings while it needs a sign-in), then the credential's button.
    try screen.clickControl(at: 2)
    try await settle(screen, untilShowing: "Personal subscription")
    try screen.clickControl(at: 2)
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "Sign In to Claude Code on Mac")
    let controls = screen.controlFrames.count
    // Check Again is the last control but Close, and the sheet says what happened.
    try screen.clickControl(at: controls - 1)
    try await settle(screen, until: "the check") {
      !server.requests("POST", "/v1/hosts/h1/harnesses/refresh").isEmpty
    }
    try await settle(screen, untilShowing: "Still not signed in on Mac.")
    server.route(
      "/v1/hosts/h1/harnesses/refresh", method: "POST",
      .json(#"{"host_id":"h1","configured_harnesses":{"claude-native":true}}"#))
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "Claude Code is ready on Mac.")
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, until: "the sheet to close") {
      (try? screen.shows("Sign In to Claude Code on Mac")) == false
    }
    #expect(
      try screen.shows("Claude Code is ready on Mac."), "the notice stays on the details page")
    #expect(try !screen.shows("Sign In to Claude Code on Mac"))
  }

  @Test("Personal Codex sign-in waits for Continue and never signs out the host")
  func personalDevice() async throws {
    let server = harnessServer(
      codex: #""needs-auth""#,
      extras: #","harness_login_supported":true,"harness_accounts_supported":true"#)
    let login = "/v1/hosts/h1/harnesses/codex/login"
    server.route(
      "/v1/hosts/h1/harnesses/accounts/refresh", method: "POST", .json(#"{"harness_accounts":{}}"#))
    server.route("/v1/hosts/h1/credentials/detected", .json(#"{"credentials":[]}"#))
    server.route(
      login, method: "POST",
      .json(
        #"{"login_id":"pending","verification_url":"https://auth.openai.com/device","user_code":"AB-12","expires_at":4000000000}"#
      ))
    server.route(login + "/pending", method: "DELETE", .json("{}"))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.codexSetUp)
    try await settle(screen, untilShowing: "Set Up Sign-In")
    try screen.clickControl(at: 1)
    try await settle(screen, untilShowing: "Personal subscription")
    #expect(try !screen.shows("Managed gateway"))
    #expect(server.requests("POST", login).isEmpty)
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "AB-12")
    #expect(server.requests("POST", login).count == 1)
    #expect(server.requests("POST", "/v1/hosts/h1/harnesses/codex/logout").isEmpty)
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, until: "the device login was cancelled") {
      server.requests("DELETE", login + "/pending").count == 1
    }
  }

  @Test("Managed setup only instructs on the host; Check Again uses its own reported readiness")
  func managedGateway() async throws {
    let server = harnessServer()
    let path = "/v1/hosts/h1/harnesses/refresh"
    server.route("/v1/hosts/h1/credentials/detected", .json(#"{"credentials":[]}"#))
    server.route(
      path, method: "POST", .json(#"{"configured_harnesses":{"claude-native":"needs-auth"}}"#))
    let screen = try await opened(server)
    defer { screen.close() }
    try screen.clickControl(at: Self.claudeDetails)
    try await settle(screen, untilShowing: "Not signed in")
    try screen.clickControl(at: 2)
    try await settle(screen, untilShowing: "Managed gateway")
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "Set Up Managed Gateway on Mac")
    #expect(try screen.shows("omni setup"))
    #expect(server.requests("POST", "/v1/hosts/h1/harnesses/claude-native/credential").isEmpty)
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "Still not signed in on Mac.")
    server.route(path, method: "POST", .json(#"{"configured_harnesses":{"claude-native":true}}"#))
    try screen.clickControl(at: screen.controlFrames.count - 1)
    try await settle(screen, untilShowing: "Claude Code is ready on Mac.")
  }
}
