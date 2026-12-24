#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentAuthUI

  /// Browser sign-in screens: starting options, ticket approval, reauthentication, workspace,
  /// unsupported modes, and card shortcuts.
  @MainActor
  @Suite("Browser sign-in screens", .serialized)
  struct BrowserSignInTests {
    private let server = AuthSamples.oidcServer

    @Test("the browser screen starts the best option, an alternative, or cancels")
    func browserOptions() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        BrowserSignInView(
          server: server, option: .loopbackBrowser(path: "/cb"), alternatives: [.browserTicket],
          banner: nil, actions: spy.actions()),
        width: 560, height: 560)
      defer { screen.close() }
      #expect(try screen.allText().contains("Example Agents"))
      try screen.clickFromEnd()
      #expect(spy.browserOptions == [.loopbackBrowser(path: "/cb")])
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel"])
      try screen.clickFromEnd(2)
      #expect(spy.browserOptions.last == .browserTicket)
    }

    @Test("Return starts the primary option and Escape cancels")
    func cardShortcuts() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        BrowserSignInView(
          server: server, option: .loopbackBrowser(path: "/cb"), alternatives: [.browserTicket],
          banner: nil, actions: spy.actions()),
        width: 560, height: 560)
      defer { screen.close() }
      try screen.pressReturn()
      #expect(spy.browserOptions == [.loopbackBrowser(path: "/cb")])
      try screen.pressEscape()
      #expect(spy.log == ["cancel"])
    }

    @Test("approving shows the user code, hides the ticket, and opens the login page")
    func approval() throws {
      let spy = AuthSpy()
      let approval = BrowserApproval(
        loginUrl: "https://omnigent.example.com/login?ticket=abc", userCode: "WXYZ-1234",
        expiresAtMs: 1_793_502_799_000)
      let screen = OffscreenWindow(
        BrowserApprovalView(server: server, approval: approval, actions: spy.actions()),
        options: spy.options, width: 560, height: 560)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("WXYZ-1234") && !text.contains("ticket=abc"))
      try screen.clickFromEnd()
      #expect(spy.opened.map(\.absoluteString) == [approval.loginUrl])
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel"])
    }

    @Test("signing in again names the cause, and only Sign In opens the browser")
    func reauth() throws {
      let spy = AuthSpy()
      let cause = ReauthCause(failure: .expired, message: "Your session on this server expired.")
      let screen = OffscreenWindow(
        ReauthPromptView(
          server: server, cause: cause, option: .browserTicket, actions: spy.actions()),
        width: 560, height: 480)
      defer { screen.close() }
      #expect(try screen.allText().contains("Your session on this server expired."))
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel"] && spy.browserOptions.isEmpty)
      try screen.clickFromEnd()
      #expect(spy.browserOptions == [.browserTicket])
    }

    @Test("Databricks sign-in names the workspace, starts it, and offers Retry on failure")
    func workspace() throws {
      let spy = AuthSpy()
      let host = "workspace.example.com"
      let screen = OffscreenWindow(
        WorkspaceSignInView(
          server: AuthSamples.workspaceServer, workspaceHost: host,
          banner: .error(SignInError(category: .transport, message: "No route to workspace.")),
          isSigningIn: false, actions: spy.actions()),
        width: 560, height: 560)
      defer { screen.close() }
      let text = try screen.allText()
      #expect(text.contains("Databricks workspace \(host)") && text.contains("No route to workspace."))
      try screen.clickFromEnd()
      #expect(spy.browserOptions == [.databricksWorkspace(workspaceHost: host)])
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel"])
      try screen.clickFromEnd(2)
      #expect(spy.log.last == "retry")
    }

    @Test("an unsupported mode opens the web URL or cancels")
    func unsupported() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        UnsupportedModeView(server: server, mode: .unsupported(mode: "saml"), actions: spy.actions()),
        options: spy.options, width: 560, height: 480)
      defer { screen.close() }
      #expect(try screen.allText().contains("\u{201C}saml\u{201D}"))
      try screen.clickFromEnd()
      #expect(spy.opened == [server.webURL].compactMap(\.self))
      try screen.clickFromEnd(1)
      #expect(spy.log == ["cancel"])
    }
  }

  /// The account chip's menu and signed-in actions.
  @MainActor
  @Suite("Signed-in account", .serialized)
  struct SignedInAccountTests {
    private func account(canSignOut: Bool = true, name: String? = "Example Agents")
      -> SignedInAccount
    {
      SignedInAccount(
        baseUrl: AuthSamples.oidcUrl, serverName: name, userId: "ada", accountId: "a1",
        mode: canSignOut ? .oidc : .localSingleUser)
    }

    @Test("the chip's menu names the account and server and signs out when allowed")
    func chipMenu() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        AccountChip(account: account(), actions: spy.actions()), width: 320, height: 120)
      defer { screen.close() }
      let chip = try #require(screen.controlFrames.first)
      let menu = try screen.openMenu(CGPoint(x: chip.midX, y: chip.midY))
      #expect(menu.items.map(\.title).contains("Signed in as ada"))
      try screen.choose("Sign Out", in: menu)
      #expect(spy.log == ["signOut"])

      let local = OffscreenWindow(
        AccountChip(account: account(canSignOut: false, name: nil), actions: spy.actions()),
        width: 320, height: 120)
      defer { local.close() }
      let localChip = try #require(local.controlFrames.first)
      let titles = try local.openMenu(CGPoint(x: localChip.midX, y: localChip.midY)).items.map(
        \.title)
      #expect(!titles.contains("Sign Out"))
      #expect(titles.filter { $0 == "omnigent.example.com" }.count == 1)
    }

    @Test("signed in says where, and Sign Out shows only when allowed")
    func signedIn() throws {
      let spy = AuthSpy()
      let screen = OffscreenWindow(
        SignedInView(account: account(), actions: spy.actions()), width: 560, height: 420)
      defer { screen.close() }
      #expect(try screen.allText().contains("connected to Example Agents"))
      try screen.clickFromEnd()
      #expect(spy.log == ["signOut"])
      let local = OffscreenWindow(
        SignedInView(account: account(canSignOut: false), actions: spy.actions()),
        width: 560, height: 420)
      defer { local.close() }
      #expect(local.controlFrames.count == screen.controlFrames.count - 1)
    }
  }
#endif
