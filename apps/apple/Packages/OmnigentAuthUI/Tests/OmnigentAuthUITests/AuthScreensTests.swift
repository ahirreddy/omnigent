import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentViewTesting
import Testing

@testable import OmnigentAuthUI

private let base = "https://omnigent.example.com"
private let localUrl = "http://127.0.0.1:6767"
private let loopback = SignInOption.loopbackBrowser(path: "/oauth/callback")
private let bare = ServerIdentity(baseUrl: base)

private func chk(_ flags: Bool..., sourceLocation: SourceLocation = #_sourceLocation) {
  for flag in flags { #expect(flag, sourceLocation: sourceLocation) }
}
private func req<Val>(_ val: Val?, sourceLocation: SourceLocation = #_sourceLocation) throws -> Val
{ try #require(val, sourceLocation: sourceLocation) }
private func mod<Val>(_ val: Val, _ edit: (inout Val) throws -> Void) rethrows -> Val {
  var copy = val
  try edit(&copy)
  return copy
}
@discardableResult private func applying<Val>(_ val: Val, _ act: (Val) throws -> Void) rethrows
  -> Val
{
  try act(val)
  return val
}
private func signPhase(
  _ mode: SignInMode = .oidc, _ opt: [SignInOption] = [loopback, .browserTicket],
  err: SignInError? = nil, name: String? = "Example"
) -> SignInPhase {
  .signInRequired(baseUrl: base, serverName: name, mode: mode, methods: opt, reason: err)
}
private func oidcErr(_ fail: SignInFailure, _ msg: String = "msg") -> SignInError {
  .init(category: .oidc, failure: fail, message: msg)
}
private func srv(_ mode: SignInMode? = nil, _ name: String? = "Example") -> ServerIdentity {
  .init(baseUrl: base, serverName: name, mode: mode)
}
private func mapScreen(
  _ phase: SignInPhase = .disconnected, form: AccountForm = .signIn, note: String? = nil
) -> AuthScreen { AuthViewState(phase: phase, notice: note, accountForm: form).screen }

struct AuthModelTests {
  @Test func screenStateMappingsAndMetadata() {
    let (oidc, proxy) = (srv(.oidc), srv(.proxy))
    let (acc, accBare) = (srv(.accounts), srv(.accounts, nil))
    let netErr = SignInError(category: .transport, message: "offline")
    let authErr = SignInError(category: .auth, failure: .failed, message: "x")
    let pwErr = SignInError(
      category: .auth, failure: .signInRequired, message: "No", serverReason: "bad")
    let reason = "Sign-ins from <b>gmail.com</b> are not allowed."
    let refusal = oidcErr(.refused(reason: reason), reason)
    let dbc = SignInOption.databricksWorkspace(workspaceHost: "dbc.example.com")
    let app = BrowserApproval(loginUrl: "\(base)/auth/login?ticket=t", expiresAtMs: 1)
    let failed = AuthViewState(
      phase: .failed(serverUrl: "a.example", error: netErr), lastServerUrl: "old")
    let acct = SignedInAccount(
      baseUrl: base, serverName: nil, userId: "ada", accountId: "a", mode: .oidc)
    let local = SignedInAccount(
      baseUrl: localUrl, userId: "local", accountId: "l", mode: .localSingleUser)
    let (accPhase, sig) = (signPhase(.accounts, [.password], name: nil), SignInPhase.signingIn)
    let (pass, pkr, pwd) = (sig(base, .password), AuthScreen.serverPicker, AuthScreen.password)
    let mkAcc = { AuthScreen.createAccount(server: $0, form: $1, banner: nil, isSubmitting: $2) }
    let mkBr = {
      AuthScreen.browserSignIn(
        server: oidc, option: loopback, alternatives: [.browserTicket], banner: $0)
    }
    let mkWs = {
      AuthScreen.workspaceSignIn(
        server: $0, workspaceHost: "dbc.example.com", banner: nil, isSigningIn: $1)
    }
    let mkRe = {
      AuthScreen.reauthenticate(server: $0, cause: .init(failure: $1, message: $2), option: $3)
    }
    let disc = ServerIdentity(
      baseUrl: base, serverName: "Disc", serverVersion: "0.9.2", mode: .oidc, needsSetup: true)
    let same = AuthViewState(phase: .connecting(baseUrl: base), server: disc).screen.server
    let other = AuthViewState(phase: .connecting(baseUrl: "https://o.example"), server: disc).screen
      .server
    chk(
      mapScreen() == pkr(nil), mapScreen(note: "Out.") == pkr(.notice("Out.")),
      mapScreen(.discovering(serverUrl: "x")) == .discovering(serverUrl: "x"),
      mapScreen(.connecting(baseUrl: base)) == .connecting(server: bare),
      mapScreen(signPhase()) == mkBr(nil),
      mapScreen(signPhase(.accounts, [.password], err: pwErr)) == pwd(acc, .error(pwErr), false),
      mapScreen(pass) == pwd(bare, nil, true), mapScreen(sig(base, dbc)) == mkWs(bare, true),
      mapScreen(accPhase, form: .createAdmin) == mkAcc(accBare, .createAdmin, false),
      mapScreen(accPhase, form: .register) == mkAcc(accBare, .register, false),
      mapScreen(pass, form: .createAdmin) == mkAcc(bare, .createAdmin, true),
      mapScreen(signPhase(err: refusal), note: "No") == mkBr(.error(refusal)),
      mapScreen(sig(base, loopback)) == .signingIn(server: bare, option: loopback),
      mapScreen(.awaitingBrowserLogin(baseUrl: base, login: app))
        == .awaitingBrowserApproval(server: bare, approval: app),
      mapScreen(signPhase(.proxy, [dbc])) == mkWs(proxy, false),
      mapScreen(signPhase(.proxy, [dbc], err: oidcErr(.expired)))
        == mkRe(proxy, .expired, "msg", dbc),
      mapScreen(signPhase(.localSingleUser, [], err: authErr)) == pkr(.error(authErr)),
      mapScreen(.connected(server: acct)) == .signedIn(account: acct),
      failed.screen == pkr(.error(netErr)), failed.prefillServerUrl == "a.example",
      AuthViewState(phase: .disconnected, lastServerUrl: base).prefillServerUrl == base,
      pwErr.refusalReason == "bad", refusal.refusalReason == reason, refusal.detail == nil,
      acct.canSignOut, !local.canSignOut, local.userLabel == "Local user",
      same?.serverVersion == "0.9.2", same?.needsSetup == true, other?.serverName == nil,
      AuthViewState(phase: signPhase(name: "Phase"), server: disc).screen.server?.serverName
        == "Phase", mapScreen(.connecting(baseUrl: base)).isBusy, mapScreen(pass).isBusy,
      mapScreen(sig(base, dbc)).isBusy,
      [SignInFailure.expired, .endedByServer, .signInRequired].allSatisfy {
        mapScreen(signPhase(err: oidcErr($0, "w"))) == mkRe(oidc, $0, "w", loopback)
      },
      [SignInMode.proxy, .unsupported(mode: "saml"), .oidc].allSatisfy {
        let got = mapScreen(signPhase($0, []))
        return got == .unsupported(server: srv($0), mode: $0)
          && got.server?.webURL?.absoluteString == base
      })
  }
  @Test func errorsHostsOnboardingPairingAndValidation() throws {
    let setup = LocalSetupState(cli: .found, server: .stopped)
    let running = LocalSetupState(cli: .missing("x"), server: .running(url: localUrl))
    let (empty, rec) = (ServerDirectory(), ServerDirectory(recentServers: [base]))
    let mng = ServerDirectory(managed: [
      .init(
        url: base, name: "Acme", origin: base, authority: "omnigent.example.com",
        displayName: "Acme")
    ])
    let catErr = { SignInError(category: $0, message: "") }
    let (step, ask) = (OnboardingStep.initial, OnboardingStep.asksForRunner)
    let fail = AuthBanner.error(SignInError(category: .transport, message: "offline"))
    let remDown = RecentStatus(url: base, reachability: .unreachable, isLastUsed: false)
    let locDown = RecentStatus(url: localUrl, reachability: .unreachable, isLastUsed: false)
    let named = RecentStatus(url: base, reachability: .omnigent(name: "Acme"), isLastUsed: true)
    let fallback = SignInError(
      category: .oidc, failure: .refused(reason: nil), message: "m", serverReason: "dom")
    let prefix = "omnigent:pair?v=1&server="
    for url in [base, "https://host.example.com:8443/api/2.0/omnigent?o=12345&x=a b", localUrl] {
      let code = PairingCode(serverURL: url)
      try chk(
        code.text.hasPrefix(prefix), PairingCode(parsing: code.text) == code,
        PairingCode(parsing: "  \(code.text)\n") == code,
        !code.text.dropFirst(prefix.count).contains("&"))
    }
    for (raw, err) in [
      (base, PairingCodeError.notAPairingCode),
      ("omnigent://pair?v=1&server=https%3A%2F%2Fevil.example.com", .notAPairingCode),
      ("omnigent:pair?v=2&server=https%3A%2F%2Fa.example.com", .unsupportedVersion),
      ("omnigent:pair?v=1&server=%20", .missingServer),
    ] { #expect(throws: err) { try PairingCode(parsing: raw) } }
    let pairVal = ServerURLValidator { raw in
      raw.hasPrefix("https://") || raw.hasPrefix("http://127.0.0.1")
        ? .success(raw.lowercased()) : .failure(.init(message: "https required"))
    }
    let fwd = try PairingCode(parsing: "\(prefix)https%3A%2F%2Fa.example.com&token=abc")
    let ok = try PairingCode(serverURL: "https://Omnigent.Example.com:8443/api").confirmation(
      validator: pairVal)
    let loc = try PairingCode(serverURL: localUrl).confirmation(validator: pairVal)
    #expect(throws: PairingCodeError.invalidServer("https required")) {
      try PairingCode(serverURL: "http://evil.example.com").confirmation(validator: pairVal)
    }
    chk(
      catErr(.transport).isRetryable, catErr(.httpStatus(status: 502)).isRetryable,
      oidcErr(.transport).isRetryable, !catErr(.invalidUrl).isRetryable,
      !oidcErr(.refused(reason: nil)).isRetryable,
      oidcErr(.refused(reason: "  ")).refusalReason == nil, fallback.refusalReason == "dom",
      srv(nil, "  ").displayName == "omnigent.example.com",
      ServerIdentity.hostLabel("https://h.example:8443/api") == "h.example:8443",
      ServerIdentity.hostLabel(localUrl) == "127.0.0.1:6767",
      ServerIdentity.hostLabel("bad") == "bad", step(empty, nil, true) == .landing,
      step(rec, nil, true) == .servers, step(empty, fail, true) == .servers,
      step(empty, .notice("Out"), true) == .landing, step(empty, nil, false) == .servers,
      step(mng, nil, false) == .landing, ask(base, empty, setup), !ask(localUrl, empty, setup),
      !ask(base, empty, nil), !ask(base, rec, setup), LocalInstall.isLoopback("http://[::1]:9000"),
      !LocalInstall.isLoopback(base), !setup.needsCLI,
      LocalSetupState(cli: .missing("no"), server: .stopped).needsCLI, running.isRunning,
      !running.needsCLI, remDown.isError, !locDown.isError, locDown.subtitle == "Not running",
      named.title == "Acme (omnigent.example.com)", named.badge == "Last used",
      (QRCodeTile.render(PairingCode(serverURL: "https://a.example.com").text)?.width ?? 0) > 20,
      [
        (localUrl, true), ("http://localhost:6767/", true), ("http://127.0.0.1:8000", false),
        ("https://127.0.0.1:6767", false), ("http://127.0.0.1:6767/omnigent", false),
      ].allSatisfy { LocalInstall.isLocalInstall($0.0) == $0.1 },
      fwd.serverURL == "https://a.example.com", ok.host == "omnigent.example.com:8443",
      ok.serverURL == "https://omnigent.example.com:8443/api", !ok.isLoopback, loc.isLoopback)
  }
  @Test func urlAccountCredentialsAndTextValidation() throws {
    let val = ServerURLValidator { raw in
      raw == "http://x.example"
        ? .failure(.init(message: "no \(raw)"))
        : .success(raw == "h.example" ? "https://h.example" : raw)
    }
    let errHint = try req(val.hint(for: "http://x.example", revealed: true))
    let rewHint = try req(val.hint(for: "h.example", revealed: false))
    let mkReq = { (usr: String, tok: String?) in
      AccountFormInput.request(
        username: usr, password: "sample input", confirmation: "sample input", requiresInvite: true,
        invite: tok)
    }
    let (pre, inv) = (ServerURLValidator.preview, mkReq(" Member ", "tok"))
    let (prob, tok) = (AccountFormInput.problem, AuthActions.previewInviteToken)
    let (can, retStep) = (CredentialsInput.canSubmit, CredentialsInput.returnStep)
    let (esc, secret) = (ServerText.escaped, "correct horse battery staple")
    let creds = AccountCredentials(username: " ada\n", password: secret)
    let cap = esc(String(repeating: "a", count: 600), ServerText.defaultLimit)
    var dumped = ""
    dump(creds, to: &dumped)
    chk(
      val.check("") == .empty, !val.check("  \n ").canConnect,
      val.check(" h.example\n") == .valid(normalized: "https://h.example"),
      val.check("http://x.example") == .invalid(message: "no http://x.example"),
      val.hint(for: "http://x.example", revealed: false) == nil, errHint.isError,
      rewHint.text == "Connects to https://h.example", !rewHint.isError,
      val.hint(for: "https://s.example", revealed: true) == nil,
      AccountFormInput.normalizedUsername(" Ada.L ") == "ada.l", prob("", "") == nil,
      prob("short", "short") != nil, prob("longenough", "longenougH") != nil,
      prob("longenough", "longenough") == nil, inv?.kind == .invited(token: "tok"),
      inv?.credentials.username == "member", mkReq("ada", nil) == nil,
      tok("https://h.example.com/register?invite=abc") == "abc", tok(" abc ") == "abc",
      tok("two words") == nil, tok("https://h.example.com/register") == nil, can("ada", " ", false),
      !can("  ", "pw", false), !can("ada", "pw", true),
      retStep(false, "ada", "", false) == .focusPassword,
      retStep(true, "", "pw", false) == .focusUsername,
      retStep(true, "ada", "pw", false) == .submit, creds.username == "ada",
      creds.password == secret,
      [String(describing: creds), String(reflecting: creds), "\(creds)", dumped].allSatisfy {
        !$0.contains(secret) && $0.contains("ada")
      }, esc("<b>x</b>", 400) == "<b>x</b>", esc("a\u{202E}b", 400) == "a\\u{202E}b",
      esc("a\u{1B}[31m", 400) == "a\\u{1B}[31m", esc("a\nb\tc", 400) == "a\nb\tc",
      !esc("a\u{2028}b", 400).contains("\u{2028}"), cap.count == ServerText.defaultLimit + 1,
      cap.hasSuffix("\u{2026}"),
      [
        ("omnigent.example.com", base), ("\(base)/", base), ("127.0.0.1:6767", localUrl),
        ("http://localhost:6767", "http://localhost:6767"),
      ].allSatisfy { pre.check($0.0) == .valid(normalized: $0.1) },
      ["http://omnigent.example.com", "ftp://omnigent.example.com", "has space"].allSatisfy {
        !pre.check($0).canConnect
      })
  }
}

#if os(macOS)
  import AppKit
  import OmnigentViewTextReading

  final class AuthSpy {
    var (log, browser) = ([] as [String], [] as [SignInOption])
    var creations: [AccountCreationRequest] = []
    var reachability: [String: ServerReachability] = [:]
    func reset() { (log, browser, creations) = ([], [], []) }
    private func add(_ msg: String) { log.append(msg) }
    func actions(local: LocalSetupActions? = nil) -> AuthActions {
      AuthActions(
        connect: { self.add("connect \($0)") },
        submitCredentials: { self.add("cred \($0.username):\($0.password)") },
        startBrowserSignIn: { self.browser.append($0) }, cancel: { self.add("cancel") },
        signOut: { self.add("signOut") }, retry: { self.add("retry") },
        forgetServer: { self.add("forget \($0)") }, createAccount: { self.creations.append($0) },
        showAccountForm: { self.add("form \($0)") },
        checkServer: { self.reachability[$0] ?? .reachable }, localSetup: local)
    }
    func setup(canInstall: Bool = true) -> LocalSetupActions {
      LocalSetupActions(
        start: { self.add("setup start") }, recheckCLI: { self.add("setup recheck") },
        hostAfterSignIn: { self.add("setup host \($0)") }, showLogs: { self.add("setup logs") },
        installCLI: canInstall ? { @MainActor in self.add("setup install") } : nil)
    }
    var opts: AuthViewOptions {
      mod(AuthViewOptions()) { $0.openURL = { self.add("open \($0.absoluteString)") } }
    }
  }

  extension OffscreenWindow where Content == NSView {
    convenience init(
      _ view: some AuthContent, opts: AuthViewOptions = .init(), wid: CGFloat = 560,
      hgt: CGFloat = 560
    ) { self.init(view.makeView(options: opts), width: wid, height: hgt) }
    @discardableResult func show(_ content: some AuthContent) throws -> Self {
      try applying(self) {
        content.update(try req($0.allViews.compactMap { $0 as? AuthView }.first))
      }
    }
    @discardableResult func update(_ content: some AuthContent) async throws -> Self {
      _ = try await (show(content), settleTasks())
      return self
    }
  }

  extension OffscreenWindow {
    var fields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable).sorted {
        $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY
      }
    }
    var authFrames: [CGRect] {
      let enabled = controlFrames {
        ($0 as? NSButton).map {
          $0.isEnabled && $0.alphaValue > 0 && $0.accessibilityIdentifier().hasPrefix("auth.")
        } ?? false
      }
      let disabled = allViews.compactMap { view -> CGRect? in
        guard let btn = view as? NSButton, !btn.isEnabled,
          btn.accessibilityIdentifier().hasPrefix("auth.")
        else { return nil }
        return btn.convert(btn.bounds, to: host)
      }
      return enabled.filter { !disabled.contains($0) }
    }
    var serverRows: [CGRect] {
      let minY = fields.first.map { $0.convert($0.bounds, to: host).maxY } ?? 0
      return authFrames.filter { $0.width > 300 && $0.minY > minY }
    }
    var aboveFields: [CGRect] {
      fields.first.map { first in
        authFrames.filter { $0.maxY < first.convert(first.bounds, to: host).minY }
      } ?? []
    }
    var wideButtons: [CGRect] { controlFrames.filter { $0.width > 300 } }
    @discardableResult func fill(_ idx: Int, _ txt: String) throws -> Self {
      try applying(self) {
        try $0.click(try req($0.fields.dropFirst(idx).first))
        try $0.type(txt)
      }
    }
    @discardableResult func fillAll(_ vals: [String], from start: Int = 0) throws -> Self {
      try applying(self) { for (off, txt) in vals.enumerated() { try $0.fill(start + off, txt) } }
    }
    func allText() throws -> String { try shownText().joined(separator: "\n") }
    func has(_ sub: String) throws -> Bool { try allText().contains(sub) }
    @discardableResult func check(_ sub: String, _ want: Bool = true) throws -> Self {
      let matched = try has(sub)
      #expect(matched == want)
      return self
    }
    @discardableResult func clickEnd(_ idx: Int = 0) throws -> Self {
      try applying(self) { try $0.click(try req($0.authFrames.dropLast(idx).last)) }
    }
    @discardableResult func tap(_ box: CGRect) async throws -> Self {
      _ = try await (click(box), settleTasks())
      return self
    }
    @discardableResult func tapEnd(_ idx: Int = 0) async throws -> Self {
      _ = try await (clickEnd(idx), settleTasks())
      return self
    }
    @discardableResult func click(_ box: CGRect) throws -> Self {
      try applying(self) { try $0.click(CGPoint(x: box.midX, y: box.midY)) }
    }
    @discardableResult func ret() throws -> Self {
      try applying(self) { try $0.press(keyCode: 36, characters: "\r") }
    }
    @discardableResult func esc() throws -> Self {
      try applying(self) { try $0.press(keyCode: 53, characters: "\u{1B}") }
    }
    @discardableResult func settled() async -> Self {
      await settleTasks()
      return self
    }
    func wait(_ ready: () -> Bool) async -> Bool { await waitUntil(timeout: .seconds(5), ready) }
    func pick(_ title: String, at box: CGRect) throws {
      try choose(title, in: try openMenu(CGPoint(x: box.midX, y: box.midY)))
    }
  }

  @Suite("Auth screens", .serialized) struct AuthScreensTests {
    private static let ready = LocalSetupState(cli: .found, server: .stopped)
    private static let missing = LocalSetupState(cli: .missing("no cli"), server: .stopped)
    private static let oidcSrv = ServerIdentity(
      baseUrl: base, serverName: "Example Agents", serverVersion: "0.9.2", mode: .oidc)
    private static let accSrv = ServerIdentity(
      baseUrl: "https://agents.acme.dev/api/omnigent", serverName: "Acme Agents",
      serverVersion: "0.9.1", mode: .accounts)
    private static let managed = [
      ("omnigent.corp.example.com", "Acme Agents" as String?),
      ("staging.omnigent.corp.example.com", nil),
    ].map { host, name in
      ManagedServerEntry(
        url: "https://\(host)", name: name, origin: "https://\(host)", authority: host,
        displayName: name ?? host)
    }
    private func acct(_ signOut: Bool = true, _ name: String? = "Example Agents") -> SignedInAccount
    {
      .init(
        baseUrl: base, serverName: name, userId: "ada", accountId: "a1",
        mode: signOut ? .oidc : .localSingleUser)
    }
    private func picker(
      _ dir: ServerDirectory = .init(), banner: AuthBanner? = nil, spy: AuthSpy,
      join: (@MainActor (String) -> Void)? = nil, startLocal: (@MainActor () -> Void)? = nil
    ) -> ServerPickerView {
      ServerPickerView(
        directory: dir, prefill: "", banner: banner, validator: .preview, actions: spy.actions(),
        localSetup: nil, back: nil, join: join, startLocal: startLocal)
    }
    private func flow(
      _ dir: ServerDirectory = .init(), local: LocalSetupState? = ready, spy: AuthSpy,
      canInstall: Bool = true
    ) -> OnboardingFlowView {
      OnboardingFlowView(
        directory: dir, prefill: "", banner: nil, localSetup: local, validator: .preview,
        actions: spy.actions(local: spy.setup(canInstall: canInstall)))
    }
    private func runFlow(
      _ view: some AuthContent, _ spy: AuthSpy, _ exp: [String] = [],
      _ body: (OffscreenWindow<NSView>) async throws -> Void
    ) async throws {
      spy.reset()
      let win = OffscreenWindow(view, opts: spy.opts, wid: 620, hgt: 820)
      defer { win.close() }
      try await body(win)
      #expect(spy.log == exp)
    }
    @Test func browserApprovalReauthWorkspaceUnsupportedSignedInAndPairing() async throws {
      let (spy, srv, host) = (AuthSpy(), Self.oidcSrv, "workspace.example.com")
      let (act, cbOpt) = (spy.actions(), SignInOption.loopbackBrowser(path: "/cb"))
      let app = BrowserApproval(
        loginUrl: "\(base)/login?ticket=abc", userCode: "WXYZ-1234", expiresAtMs: 1_793_502_799_000)
      let brView = BrowserSignInView(
        server: srv, option: cbOpt, alternatives: [.browserTicket], banner: nil, actions: act)
      let win = OffscreenWindow(brView, opts: spy.opts)
      defer { win.close() }
      try win.check("Example Agents").ret().esc().clickEnd(0).clickEnd(1).clickEnd(2)
      chk(spy.browser == [cbOpt, cbOpt, .browserTicket], spy.log == ["cancel", "cancel"])
      func verify(
        _ view: some AuthContent, _ show: [String], hide: [String] = [], _ clicks: [Int],
        _ log: [String] = [], opts: [SignInOption] = []
      ) throws {
        spy.reset()
        let txt = try win.show(view).allText()
        for idx in clicks { try win.clickEnd(idx) }
        chk(
          show.allSatisfy(txt.contains), hide.allSatisfy { !txt.contains($0) }, spy.log == log,
          spy.browser == opts)
      }
      let wsSrv = ServerIdentity(
        baseUrl: "https://\(host)/omnigent?o=123", serverVersion: "0.9.2", mode: .proxy)
      try verify(
        BrowserApprovalView(server: srv, approval: app, actions: act), ["WXYZ-1234"],
        hide: ["ticket=abc"], [0, 1], ["open \(app.loginUrl)", "cancel"])
      try verify(
        ReauthPromptView(
          server: srv, cause: .init(failure: .expired, message: "Your session expired."),
          option: .browserTicket, actions: act), ["Your session expired."], [1, 0], ["cancel"],
        opts: [.browserTicket])
      try verify(
        WorkspaceSignInView(
          server: wsSrv, workspaceHost: host,
          banner: .error(.init(category: .transport, message: "No route.")), isSigningIn: false,
          actions: act), ["Databricks workspace \(host)", "No route."], [0, 1, 2],
        ["cancel", "retry"], opts: [.databricksWorkspace(workspaceHost: host)])
      try verify(
        UnsupportedModeView(server: srv, mode: .unsupported(mode: "saml"), actions: act),
        ["\u{201C}saml\u{201D}"], [0, 1], ["open \(base)", "cancel"])
      try verify(
        SignedInView(account: acct(), actions: act), ["connected to Example Agents"], [0],
        ["signOut"])
      let count = win.controlFrames.count
      #expect(
        try win.show(SignedInView(account: acct(false), actions: act)).controlFrames.count == count
          - 1)
      spy.reset()
      let chip = OffscreenWindow(AccountChip(account: acct(), actions: act), wid: 320, hgt: 120)
      defer { chip.close() }
      func chipMenu() throws -> NSMenu {
        let box = try req(chip.controlFrames.first)
        return try chip.openMenu(CGPoint(x: box.midX, y: box.midY))
      }
      let menu = try chipMenu()
      try chip.choose("Sign Out", in: menu)
      try chip.show(AccountChip(account: acct(false, nil), actions: act))
      let titles = try chipMenu().items.map(\.title)
      let pair = OffscreenWindow(
        PairingSettingsView(servers: ["https://team.example.com", "http://localhost:6767"]),
        wid: 520, hgt: 620)
      defer { pair.close() }
      try pair.check("only reachable from this Mac", false)
      let pop = try req(pair.allViews.compactMap { $0 as? NSPopUpButton }.first)
      try pair.pick("localhost:6767", at: pop.convert(pop.bounds, to: pair.host))
      try await pair.settled().check("http://localhost:6767").check("only reachable from this Mac")
      var pairOut: [String] = []
      let info = PairingConfirmation(
        serverURL: "https://team.example.com/api", host: "team.example.com", isLoopback: false)
      let conf = PairingConfirmationView(
        confirmation: info, connect: { pairOut.append("c") }, cancel: { pairOut.append("x") })
      try pair.show(conf).check("team.example.com").check(info.serverURL).clickEnd(0).clickEnd(1)
      chk(
        menu.items.map(\.title).contains("Signed in as ada"), spy.log == ["signOut"],
        !titles.contains("Sign Out"), titles.count { $0 == "omnigent.example.com" } == 1,
        pairOut == ["c", "x"])
    }
    @Test func passwordAndCreateAccountForms() throws {
      let (spy, setupSrv) = (AuthSpy(), mod(Self.accSrv) { $0.needsSetup = true })
      let err = SignInError(category: .transport, failure: .transport, message: "Timed out.")
      let pwView = PasswordSignInView(
        server: setupSrv, banner: .error(err), isSubmitting: false, actions: spy.actions())
      let form = OffscreenWindow(pwView, opts: spy.opts, hgt: 640)
      defer { form.close() }
      try #require(form.aboveFields.count >= 3)
      for idx in 0..<3 { try form.click(form.aboveFields[idx]) }
      #expect(spy.log == ["form createAdmin", "open \(setupSrv.baseUrl)", "retry"])
      spy.reset()
      let before = form.authFrames.count
      try form.clickEnd(0).clickEnd(1).fill(0, " ada ")
      try chk(
        spy.log == ["cancel", "form register"], form.authFrames.count == before,
        form.ret().fields[1].currentEditor() === form.window.firstResponder,
        form.fill(1, "hunter2").authFrames.count == before + 1,
        form.ret().fields[1].stringValue.isEmpty, spy.log.last == "cred ada:hunter2")
      let mkCreate = { (kind: AccountForm, banner: AuthBanner?, invite: String?) in
        OffscreenWindow(
          CreateAccountView(
            server: Self.accSrv, form: kind, banner: banner, isSubmitting: false,
            inviteLink: invite, actions: spy.actions()), hgt: 720)
      }
      spy.reset()
      let admin = mkCreate(.createAdmin, .error(err), nil)
      defer { admin.close() }
      try admin.click(try req(admin.aboveFields.first)).fillAll([
        "Ada", "correct-horse-1", "correct-horse-1",
      ]).clickEnd()
      let created = try req(spy.creations.first)
      chk(
        spy.log == ["retry"], admin.fields.count == 3, created.kind == .firstAdmin,
        admin.fields[0].stringValue == "ada", created.credentials.username == "ada",
        admin.fields[1].stringValue.isEmpty, admin.fields[2].stringValue.isEmpty)
      let invite = "\(base)/register?invite=tok-1"
      for prefill in [nil, invite] {
        spy.reset()
        let reg = mkCreate(.register, nil, prefill)
        defer { reg.close() }
        if prefill == nil {
          try reg.fill(0, "\(base)/register").check("That isn\u{2019}t an invite link.")
        } else {
          #expect(reg.fields[0].stringValue == invite)
        }
        try reg.fillAll(["ada", "correct-horse-1", "correct-horse-1"], from: 1).ret()
        #expect(spy.creations.first?.kind == (prefill == nil ? nil : .invited(token: "tok-1")))
      }
    }
    @Test func serverPickerUrlRecentsManagedAndLocalRouting() async throws {
      let spy = AuthSpy()
      var (joined, started) = ([] as [String], 0)
      let fail = SignInError(category: .transport, message: "Offline.")
      let valid = OffscreenWindow(
        picker(banner: .error(fail), spy: spy, join: { joined.append($0) }), hgt: 820)
      defer { valid.close() }
      let before = try valid.click(try req(valid.authFrames.first)).authFrames.count
      try valid.fill(0, "agents.example.com/").check("https://agents.example.com").clickEnd().ret()
      chk(
        valid.authFrames.count == before + 1, spy.log == ["retry"],
        joined == ["https://agents.example.com", "https://agents.example.com"])
      spy.reset()
      let rej = OffscreenWindow(picker(spy: spy), hgt: 820)
      defer { rej.close() }
      let msg = "This build requires https:// server URLs."
      try rej.fill(0, "http://plain.example.com").check(msg, false).ret().check(msg).type("m")
      try rej.check(msg, false)
      #expect(spy.log.isEmpty)
      spy.reset()
      spy.reachability = [
        base: .omnigent(name: "Team Agents"), "https://gone.example.com": .unreachable,
        "https://web.example.com": .reachable, localUrl: .omnigent(name: nil),
      ]
      let dir = ServerDirectory(
        managed: Self.managed,
        recentServers: [base, "https://gone.example.com", "https://web.example.com", localUrl])
      let list = OffscreenWindow(picker(dir, spy: spy, startLocal: { started += 1 }), hgt: 820)
      defer { list.close() }
      let doneCheck = await list.wait { (try? list.has("Checking")) == false }
      try list.check("Team Agents (omnigent.example.com)").check("Can\u{2019}t reach")
      for idx in [0, 4, 5] { try list.click(list.serverRows[idx]) }
      let row = list.serverRows[2]
      try list.choose(
        "Forget Server", in: try req(try list.contextMenu(at: CGPoint(x: row.midX, y: row.midY))))
      chk(
        doneCheck, list.serverRows.count == 6, started == 0,
        spy.log == [
          "connect https://omnigent.corp.example.com", "connect https://web.example.com",
          "connect \(localUrl)", "forget \(base)",
        ])
    }
    @Test func onboardingLocalAndRemoteFlows() async throws {
      let (spy, team) = (AuthSpy(), "https://team.example.com")
      try await runFlow(flow(spy: spy), spy, ["setup start", "setup start"]) { start in
        try await start.check("Meet Omnigent").tap(start.wideButtons[0]).check(
          "Set up Omnigent locally"
        ).tapEnd().check("Starting Omnigent").update(
          flow(local: .init(cli: .found, server: .failed("Port busy")), spy: spy)
        ).check("Try Again").clickEnd()
      }
      try await runFlow(
        flow(local: Self.missing, spy: spy, canInstall: false), spy,
        ["setup recheck", "setup start"]
      ) { cli in
        try await cli.tap(cli.wideButtons[0]).tapEnd()
        #expect(spy.log.isEmpty)
        try await cli.tapEnd().update(flow(local: Self.ready, spy: spy, canInstall: false)).check(
          "Starting Omnigent")
      }
      spy.reachability = [localUrl: .unreachable]
      try await runFlow(flow(.init(recentServers: [localUrl]), spy: spy), spy, ["setup start"]) {
        fromList in
        #expect(await fromList.wait { (try? fromList.has("Not running")) == true })
        try await fromList.tap(fromList.serverRows[0]).check("Starting Omnigent")
      }
      for hostHere in [true, false] {
        let exp = hostHere ? ["setup host \(team)", "connect \(team)"] : ["connect \(team)"]
        try await runFlow(flow(spy: spy), spy, exp) { win in
          try await win.tap(win.wideButtons[1]).fill(0, team).ret().settled().check(
            "Where do you work today?")
          if !hostHere { try await win.tap(win.wideButtons[0]) }
          try win.clickEnd()
        }
      }
      let runner = { (local: LocalSetupState) in
        OnboardingFlowView(
          step: .runnerInstall(serverUrl: team), directory: .init(), localSetup: local,
          actions: spy.actions(local: spy.setup()))
      }
      try await runFlow(runner(mod(Self.missing) { $0.install = .installing }), spy, []) {
        try await $0.tapEnd().check("How do you want to join?")
      }
      try await runFlow(
        runner(mod(Self.missing) { $0.install = .failed("download failed") }), spy,
        ["setup install", "connect \(team)", "setup host \(team)", "connect \(team)"]
      ) { try await $0.clickEnd(0).clickEnd(1).update(runner(Self.ready)) }
      try await runFlow(
        flow(.init(managed: Self.managed), local: nil, spy: spy), spy,
        [
          "connect https://omnigent.corp.example.com",
          "connect https://staging.omnigent.corp.example.com",
        ]
      ) { org in
        let topY = try req(org.controlFrames.first?.midY)
        let chooser = try req(org.controlFrames.last { abs($0.midY - topY) < 8 })
        for name in ["Acme Agents", "staging.omnigent.corp.example.com"] {
          _ = try await (org.pick(name, at: chooser), org.settleTasks())
        }
      }
    }
  }
#elseif os(iOS)
  import UIKit

  extension InProcessWindow {
    @discardableResult func act(_ label: String) async throws -> Self {
      try await activate(label)
      return self
    }
    @discardableResult func check(_ sub: String) -> Self {
      applying(self) { #expect($0.labels.contains { $0.contains(sub) }) }
    }
  }

  @Suite(.serialized) struct PhoneRelayScannerTests {
    @Test func relayCameraPairedActionsAndScannerConfirmation() async throws {
      let (srv, one) = ("https://server.example", "https://one.example.com")
      let two = "https://two.example.com"
      var (steps, calls, scan) = ([] as [String], [] as [String], [] as [String])
      try ScannedPhoneRelay(host: "mac.local", origin: srv, serverURL: srv) { steps.append("ok") }
        .connect()
      #expect(throws: PairingCodeError.missingServer) {
        try ScannedPhoneRelay(host: "mac.local", origin: srv, serverURL: srv) {
          throw PairingCodeError.missingServer
        }.connect()
      }
      var dir = PairingCameraDirections(forward: ["outer"], backward: ["rear", "ultra"])
      let rear = PairingCameraChoice(id: "rear", forward: false)
      let outer = PairingCameraChoice(id: "outer", forward: true)
      chk(
        steps == ["ok"], dir.canSwitch, dir.camera == rear,
        mod(dir) { $0.prefersForward = true }.camera == outer)
      (dir.prefersForward, dir.forward) = (true, [])
      chk(!dir.canSwitch, dir.camera == rear, mod(dir) { $0.forward = ["outer"] }.camera == outer)
      let listOpts = mod(AuthViewOptions()) {
        $0.phonePairingActions = PhonePairingActions(
          servers: [.init(origin: one, needsScan: false), .init(origin: two, needsScan: true)],
          readCameraCode: { _ in nil }, disconnect: { calls.append("d " + $0) },
          forget: { calls.append("f " + $0) })
      }
      let list = try InProcessWindow(view: PairedMacsSection().makeView(options: listOpts))
      defer { list.close() }
      await list.settle()
      try await list.act("Disconnect " + one).act("Forget pairing for " + two)
      chk(!list.labels.contains("Disconnect " + two), calls == ["d " + one, "f " + two])
      let scanner = mod(
        PairingScannerSheet(validator: .init { .success($0) }, connect: { scan.append($0) })
      ) {
        $0.camera = { receive in
          let stack = UIStackView()
          (stack.axis, stack.distribution) = (.vertical, .fillEqually)
          for (title, code) in [("Bad", "bad"), ("Good", "good")] {
            let btn = UIButton(
              type: .system, primaryAction: UIAction(title: title) { _ in receive(code) })
            btn.accessibilityLabel = title
            stack.addArrangedSubview(btn)
          }
          return stack
        }
      }
      let scanOpts = mod(AuthViewOptions()) {
        $0.phonePairingActions = PhonePairingActions(
          servers: [],
          readCameraCode: { raw in
            if raw == "bad" { throw ServerURLRejection.unsupportedForMacSharing }
            guard raw == "good" else { return nil }
            return ScannedPhoneRelay(host: "example.local", origin: srv, serverURL: srv) {
              scan.append("ok")
            }
          }, disconnect: { _ in }, forget: { _ in })
      }
      let win = try InProcessWindow(view: scanner.makeView(options: scanOpts))
      defer { win.close() }
      _ = try await (win.settle(), win.act("Bad").check("fully qualified DNS name"))
      let badEmpty = scan.isEmpty
      try await win.act("Good").check("example.local").act("pairing.cancel")
      let cancelEmpty = scan.isEmpty
      try await win.act("Good").act("pairing.connect")
      chk(badEmpty, cancelEmpty, scan == ["ok"])
    }
  }
#endif
