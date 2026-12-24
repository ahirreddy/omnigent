import CoreGraphics
import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentAuthUI

private let base = "https://omnigent.example.com"
private let localUrl = "http://127.0.0.1:6767"
private let loopback = SignInOption.loopbackBrowser(path: "/oauth/callback")
private let bare = ServerIdentity(baseUrl: base)

private func req(
  _ mode: SignInMode = .oidc, _ methods: [SignInOption] = [loopback, .browserTicket],
  err: SignInError? = nil, name: String? = "Example"
) -> SignInPhase {
  .signInRequired(baseUrl: base, serverName: name, mode: mode, methods: methods, reason: err)
}
private func oidcErr(_ fail: SignInFailure, _ msg: String = "msg") -> SignInError {
  SignInError(category: .oidc, failure: fail, message: msg)
}
private func srv(_ mode: SignInMode? = nil, _ name: String? = "Example") -> ServerIdentity {
  ServerIdentity(baseUrl: base, serverName: name, mode: mode)
}
private func map(
  _ phase: SignInPhase = .disconnected, form: AccountForm = .signIn, notice: String? = nil
) -> AuthScreen {
  AuthViewState(phase: phase, notice: notice, accountForm: form).screen
}

struct AuthModelTests {
  @Test func screenStateMappingsAndMetadata() {
    let oidc = srv(.oidc)
    let proxy = srv(.proxy)
    let acc = srv(.accounts)
    let accBare = srv(.accounts, nil)
    let netErr = SignInError(category: .transport, message: "offline")
    let failed = AuthViewState(
      phase: .failed(serverUrl: "a.example", error: netErr), lastServerUrl: "old")
    let pwErr = SignInError(
      category: .auth, failure: .signInRequired, message: "No", serverReason: "bad")
    let reason = "Sign-ins from <b>gmail.com</b> are not allowed."
    let refusal = oidcErr(.refused(reason: reason), reason)
    let app = BrowserApproval(loginUrl: "\(base)/auth/login?ticket=t", expiresAtMs: 1)
    let dbc = SignInOption.databricksWorkspace(workspaceHost: "dbc.example.com")
    let authErr = SignInError(category: .auth, failure: .failed, message: "x")
    let acct = SignedInAccount(
      baseUrl: base, serverName: nil, userId: "ada", accountId: "a", mode: .oidc)
    let accPhase = req(.accounts, [.password], name: nil)
    let pass = SignInPhase.signingIn(baseUrl: base, method: .password)
    let mkAcc = { (who: ServerIdentity, form: AccountForm, busy: Bool) in
      AuthScreen.createAccount(server: who, form: form, banner: nil, isSubmitting: busy)
    }
    let mkBr = {
      AuthScreen.browserSignIn(
        server: oidc, option: loopback, alternatives: [.browserTicket], banner: $0)
    }
    let mkWs = { (who: ServerIdentity, busy: Bool) in
      AuthScreen.workspaceSignIn(
        server: who, workspaceHost: "dbc.example.com", banner: nil, isSigningIn: busy)
    }
    let mkRe = { (who: ServerIdentity, fail: SignInFailure, msg: String, opt: SignInOption) in
      AuthScreen.reauthenticate(server: who, cause: .init(failure: fail, message: msg), option: opt)
    }
    #expect(map() == .serverPicker(banner: nil))
    #expect(map(notice: "Out.") == .serverPicker(banner: .notice("Out.")))
    #expect(map(.discovering(serverUrl: "x")) == .discovering(serverUrl: "x"))
    #expect(map(.connecting(baseUrl: base)) == .connecting(server: bare))
    let pwGot = map(req(.accounts, [.password], err: pwErr))
    #expect(pwGot == .password(server: acc, banner: .error(pwErr), isSubmitting: false))
    #expect(map(pass) == .password(server: bare, banner: nil, isSubmitting: true))
    #expect(map(accPhase, form: .createAdmin) == mkAcc(accBare, .createAdmin, false))
    #expect(map(accPhase, form: .register) == mkAcc(accBare, .register, false))
    #expect(map(pass, form: .createAdmin) == mkAcc(bare, .createAdmin, true))
    #expect(map(req()) == mkBr(nil))
    #expect(map(req(err: refusal), notice: "No") == mkBr(.error(refusal)))
    let sigLoop = map(.signingIn(baseUrl: base, method: loopback))
    #expect(sigLoop == .signingIn(server: bare, option: loopback))
    let awaitApp = map(.awaitingBrowserLogin(baseUrl: base, login: app))
    #expect(awaitApp == .awaitingBrowserApproval(server: bare, approval: app))
    #expect(map(req(.proxy, [dbc])) == mkWs(proxy, false))
    #expect(map(.signingIn(baseUrl: base, method: dbc)) == mkWs(bare, true))
    #expect(map(req(.proxy, [dbc], err: oidcErr(.expired))) == mkRe(proxy, .expired, "msg", dbc))
    #expect(map(req(.localSingleUser, [], err: authErr)) == .serverPicker(banner: .error(authErr)))
    #expect(map(.connected(server: acct)) == .signedIn(account: acct))
    for fail in [SignInFailure.expired, .endedByServer, .signInRequired] {
      #expect(map(req(err: oidcErr(fail, "w"))) == mkRe(oidc, fail, "w", loopback))
    }
    for mode in [SignInMode.proxy, .unsupported(mode: "saml"), .oidc] {
      let mapped = map(req(mode, []))
      #expect(mapped == .unsupported(server: srv(mode), mode: mode))
      #expect(mapped.server?.webURL?.absoluteString == base)
    }
    let local = SignedInAccount(
      baseUrl: localUrl, userId: "local", accountId: "l", mode: .localSingleUser)
    let disc = ServerIdentity(
      baseUrl: base, serverName: "Disc", serverVersion: "0.9.2", mode: .oidc, needsSetup: true)
    let same = AuthViewState(phase: .connecting(baseUrl: base), server: disc).screen.server
    let other = AuthViewState(phase: .connecting(baseUrl: "https://o.example"), server: disc).screen
      .server
    let named = AuthViewState(phase: req(name: "Phase"), server: disc).screen.server
    #expect(failed.screen == .serverPicker(banner: .error(netErr)))
    #expect(failed.prefillServerUrl == "a.example")
    #expect(AuthViewState(phase: .disconnected, lastServerUrl: base).prefillServerUrl == base)
    #expect(
      pwErr.refusalReason == "bad" && refusal.refusalReason == reason && refusal.detail == nil)
    #expect(acct.canSignOut && !local.canSignOut && local.userLabel == "Local user")
    #expect(same?.serverVersion == "0.9.2" && same?.needsSetup == true)
    #expect(other?.serverName == nil && named?.serverName == "Phase")
    #expect(map(.connecting(baseUrl: base)).isBusy && map(pass).isBusy)
    #expect(map(.signingIn(baseUrl: base, method: dbc)).isBusy)
  }

  @Test func errorsHostsOnboardingAndPairingCodes() throws {
    let setup = LocalSetupState(cli: .found, server: .stopped)
    let catErr = { SignInError(category: $0, message: "") }
    #expect(catErr(.transport).isRetryable && catErr(.httpStatus(status: 502)).isRetryable)
    #expect(oidcErr(.transport).isRetryable && !catErr(.invalidUrl).isRetryable)
    #expect(!oidcErr(.refused(reason: nil)).isRetryable)
    #expect(oidcErr(.refused(reason: "  ")).refusalReason == nil)
    let fallback = SignInError(
      category: .oidc, failure: .refused(reason: nil), message: "m", serverReason: "dom")
    #expect(fallback.refusalReason == "dom")
    #expect(ServerIdentity.hostLabel("https://h.example:8443/api") == "h.example:8443")
    #expect(ServerIdentity.hostLabel("http://127.0.0.1:6767") == "127.0.0.1:6767")
    #expect(ServerIdentity.hostLabel("bad") == "bad")
    #expect(srv(nil, "  ").displayName == "omnigent.example.com")
    let empty = ServerDirectory()
    let rec = ServerDirectory(recentServers: [base])
    let entry = ManagedServerEntry(
      url: base, name: "Acme", origin: base, authority: "omnigent.example.com", displayName: "Acme")
    let mng = ServerDirectory(managed: [entry])
    let fail = AuthBanner.error(SignInError(category: .transport, message: "offline"))
    let step = OnboardingStep.initial
    #expect(step(empty, nil, true) == .landing && step(rec, nil, true) == .servers)
    #expect(step(empty, fail, true) == .servers && step(empty, .notice("Out"), true) == .landing)
    #expect(step(empty, nil, false) == .servers && step(mng, nil, false) == .landing)
    let ask = OnboardingStep.asksForRunner
    #expect(ask(base, empty, setup) && !ask(localUrl, empty, setup))
    #expect(!ask(base, empty, nil) && !ask(base, rec, setup))
    let running = LocalSetupState(cli: .missing("x"), server: .running(url: localUrl))
    let remDown = RecentStatus(url: base, reachability: .unreachable, isLastUsed: false)
    let locDown = RecentStatus(url: localUrl, reachability: .unreachable, isLastUsed: false)
    let named = RecentStatus(url: base, reachability: .omnigent(name: "Acme"), isLastUsed: true)
    for (url, exp) in [
      (localUrl, true), ("http://localhost:6767/", true), ("http://127.0.0.1:8000", false),
      ("https://127.0.0.1:6767", false), ("http://127.0.0.1:6767/omnigent", false),
    ] { #expect(LocalInstall.isLocalInstall(url) == exp) }
    #expect(LocalInstall.isLoopback("http://[::1]:9000") && !LocalInstall.isLoopback(base))
    #expect(!setup.needsCLI && LocalSetupState(cli: .missing("no"), server: .stopped).needsCLI)
    #expect(running.isRunning && !running.needsCLI && remDown.isError && !locDown.isError)
    #expect(locDown.subtitle == "Not running" && named.title == "Acme (omnigent.example.com)")
    #expect(named.badge == "Last used")
    let prefix = "omnigent:pair?v=1&server="
    for url in [base, "https://host.example.com:8443/api/2.0/omnigent?o=12345&x=a b", localUrl] {
      let code = PairingCode(serverURL: url)
      let parsed = try PairingCode(parsing: code.text)
      let padded = try PairingCode(parsing: "  \(code.text)\n")
      #expect(code.text.hasPrefix(prefix) && parsed == code && padded == code)
      #expect(!code.text.dropFirst(prefix.count).contains("&"))
    }
    let tile = QRCodeTile.render(PairingCode(serverURL: "https://a.example.com").text)
    #expect((tile?.width ?? 0) > 20)
    for (raw, err) in [
      (base, PairingCodeError.notAPairingCode),
      ("omnigent://pair?v=1&server=https%3A%2F%2Fevil.example.com", .notAPairingCode),
      ("omnigent:pair?v=2&server=https%3A%2F%2Fa.example.com", .unsupportedVersion),
      ("omnigent:pair?v=1&server=%20", .missingServer),
    ] { #expect(throws: err) { try PairingCode(parsing: raw) } }
    let val = ServerURLValidator { raw in
      raw.hasPrefix("https://") || raw.hasPrefix("http://127.0.0.1")
        ? .success(raw.lowercased()) : .failure(.init(message: "https required"))
    }
    let fwd = try PairingCode(parsing: "\(prefix)https%3A%2F%2Fa.example.com&token=abc")
    let ok = try PairingCode(serverURL: "https://Omnigent.Example.com:8443/api").confirmation(
      validator: val)
    let loc = try PairingCode(serverURL: localUrl).confirmation(validator: val)
    #expect(fwd.serverURL == "https://a.example.com" && ok.host == "omnigent.example.com:8443")
    #expect(ok.serverURL == "https://omnigent.example.com:8443/api" && !ok.isLoopback)
    #expect(loc.isLoopback)
    #expect(throws: PairingCodeError.invalidServer("https required")) {
      try PairingCode(serverURL: "http://evil.example.com").confirmation(validator: val)
    }
  }

  @Test func urlAccountCredentialsAndTextValidation() throws {
    let val = ServerURLValidator { raw in
      raw == "http://x.example"
        ? .failure(.init(message: "no \(raw)"))
        : .success(raw == "h.example" ? "https://h.example" : raw)
    }
    let errHint = try #require(val.hint(for: "http://x.example", revealed: true))
    let rewHint = try #require(val.hint(for: "h.example", revealed: false))
    #expect(val.check("") == .empty && !val.check("  \n ").canConnect)
    #expect(val.check(" h.example\n") == .valid(normalized: "https://h.example"))
    #expect(val.check("http://x.example") == .invalid(message: "no http://x.example"))
    #expect(val.hint(for: "http://x.example", revealed: false) == nil && errHint.isError)
    #expect(rewHint.text == "Connects to https://h.example" && !rewHint.isError)
    #expect(val.hint(for: "https://s.example", revealed: true) == nil)
    let pre = ServerURLValidator.preview
    for (raw, exp) in [
      ("omnigent.example.com", base), ("\(base)/", base), ("127.0.0.1:6767", localUrl),
      ("http://localhost:6767", "http://localhost:6767"),
    ] { #expect(pre.check(raw) == .valid(normalized: exp)) }
    for bad in ["http://omnigent.example.com", "ftp://omnigent.example.com", "has space"] {
      #expect(!pre.check(bad).canConnect)
    }
    let mkReq = { (usr: String, tok: String?) in
      AccountFormInput.request(
        username: usr, password: "sample input", confirmation: "sample input",
        requiresInvite: true, invite: tok)
    }
    let inv = mkReq(" Member ", "tok")
    let prob = AccountFormInput.problem
    #expect(AccountFormInput.normalizedUsername(" Ada.L ") == "ada.l" && prob("", "") == nil)
    #expect(prob("short", "short") != nil && prob("longenough", "longenougH") != nil)
    #expect(prob("longenough", "longenough") == nil && inv?.kind == .invited(token: "tok"))
    #expect(inv?.credentials.username == "member" && mkReq("ada", nil) == nil)
    let tok = AuthActions.previewInviteToken
    #expect(tok("https://h.example.com/register?invite=abc") == "abc" && tok(" abc ") == "abc")
    #expect(tok("two words") == nil && tok("https://h.example.com/register") == nil)
    let can = CredentialsInput.canSubmit
    let step = CredentialsInput.returnStep
    #expect(can("ada", " ", false) && !can("  ", "pw", false) && !can("ada", "pw", true))
    #expect(step(false, "ada", "", false) == .focusPassword)
    #expect(step(true, "", "pw", false) == .focusUsername)
    #expect(step(true, "ada", "pw", false) == .submit)
    let secret = "correct horse battery staple"
    let creds = AccountCredentials(username: " ada\n", password: secret)
    var dumped = ""
    dump(creds, to: &dumped)
    let esc = ServerText.escaped
    let cap = esc(String(repeating: "a", count: 600), ServerText.defaultLimit)
    let desc = [String(describing: creds), String(reflecting: creds), "\(creds)", dumped]
    #expect(creds.username == "ada" && creds.password == secret)
    #expect(desc.allSatisfy { !$0.contains(secret) && $0.contains("ada") })
    #expect(esc("<b>x</b>", 400) == "<b>x</b>" && esc("a\u{202E}b", 400) == "a\\u{202E}b")
    #expect(esc("a\u{1B}[31m", 400) == "a\\u{1B}[31m" && esc("a\nb\tc", 400) == "a\nb\tc")
    #expect(!esc("a\u{2028}b", 400).contains("\u{2028}"))
    #expect(cap.count == ServerText.defaultLimit + 1 && cap.hasSuffix("\u{2026}"))
  }
}
