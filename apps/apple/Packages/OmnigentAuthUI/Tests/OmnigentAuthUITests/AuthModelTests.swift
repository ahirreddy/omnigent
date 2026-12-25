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
private func map(
  _ phase: SignInPhase = .disconnected, form: AccountForm = .signIn, note: String? = nil
) -> AuthScreen { AuthViewState(phase: phase, notice: note, accountForm: form).screen }
private func chk(_ flags: Bool...) { for ok in flags { #expect(ok) } }

struct AuthModelTests {
  @Test func screenStateMappingsAndMetadata() {
    let (oidc, proxy, acc, accBare) = (srv(.oidc), srv(.proxy), srv(.accounts), srv(.accounts, nil))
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
    let (accPhase, sig) = (req(.accounts, [.password], name: nil), SignInPhase.signingIn)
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
      map() == pkr(nil), map(note: "Out.") == pkr(.notice("Out.")),
      map(.discovering(serverUrl: "x")) == .discovering(serverUrl: "x"),
      map(.connecting(baseUrl: base)) == .connecting(server: bare), map(req()) == mkBr(nil),
      map(req(.accounts, [.password], err: pwErr)) == pwd(acc, .error(pwErr), false),
      map(pass) == pwd(bare, nil, true), map(sig(base, dbc)) == mkWs(bare, true),
      map(accPhase, form: .createAdmin) == mkAcc(accBare, .createAdmin, false),
      map(accPhase, form: .register) == mkAcc(accBare, .register, false),
      map(pass, form: .createAdmin) == mkAcc(bare, .createAdmin, true),
      map(req(err: refusal), note: "No") == mkBr(.error(refusal)),
      map(sig(base, loopback)) == .signingIn(server: bare, option: loopback),
      map(.awaitingBrowserLogin(baseUrl: base, login: app))
        == .awaitingBrowserApproval(server: bare, approval: app),
      map(req(.proxy, [dbc])) == mkWs(proxy, false),
      map(req(.proxy, [dbc], err: oidcErr(.expired))) == mkRe(proxy, .expired, "msg", dbc),
      map(req(.localSingleUser, [], err: authErr)) == pkr(.error(authErr)),
      map(.connected(server: acct)) == .signedIn(account: acct),
      failed.screen == pkr(.error(netErr)), failed.prefillServerUrl == "a.example",
      AuthViewState(phase: .disconnected, lastServerUrl: base).prefillServerUrl == base,
      pwErr.refusalReason == "bad", refusal.refusalReason == reason, refusal.detail == nil,
      acct.canSignOut, !local.canSignOut, local.userLabel == "Local user",
      same?.serverVersion == "0.9.2", same?.needsSetup == true, other?.serverName == nil,
      AuthViewState(phase: req(name: "Phase"), server: disc).screen.server?.serverName == "Phase",
      map(.connecting(baseUrl: base)).isBusy, map(pass).isBusy, map(sig(base, dbc)).isBusy,
      [SignInFailure.expired, .endedByServer, .signInRequired].allSatisfy {
        map(req(err: oidcErr($0, "w"))) == mkRe(oidc, $0, "w", loopback)
      },
      [SignInMode.proxy, .unsupported(mode: "saml"), .oidc].allSatisfy {
        let got = map(req($0, []))
        return got == .unsupported(server: srv($0), mode: $0)
          && got.server?.webURL?.absoluteString == base
      })
  }

  @Test func errorsHostsOnboardingAndPairingCodes() throws {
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
      ].allSatisfy { LocalInstall.isLocalInstall($0.0) == $0.1 })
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
    let val = ServerURLValidator { raw in
      raw.hasPrefix("https://") || raw.hasPrefix("http://127.0.0.1")
        ? .success(raw.lowercased()) : .failure(.init(message: "https required"))
    }
    let fwd = try PairingCode(parsing: "\(prefix)https%3A%2F%2Fa.example.com&token=abc")
    let ok = try PairingCode(serverURL: "https://Omnigent.Example.com:8443/api").confirmation(
      validator: val)
    let loc = try PairingCode(serverURL: localUrl).confirmation(validator: val)
    chk(
      fwd.serverURL == "https://a.example.com", ok.host == "omnigent.example.com:8443",
      ok.serverURL == "https://omnigent.example.com:8443/api", !ok.isLoopback, loc.isLoopback)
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
    let mkReq = { (usr: String, tok: String?) in
      AccountFormInput.request(
        username: usr, password: "sample input", confirmation: "sample input",
        requiresInvite: true, invite: tok)
    }
    let (pre, inv) = (ServerURLValidator.preview, mkReq(" Member ", "tok"))
    let (prob, tok) = (AccountFormInput.problem, AuthActions.previewInviteToken)
    let (can, step, esc) = (
      CredentialsInput.canSubmit, CredentialsInput.returnStep, ServerText.escaped
    )
    let secret = "correct horse battery staple"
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
      step(false, "ada", "", false) == .focusPassword,
      step(true, "", "pw", false) == .focusUsername, step(true, "ada", "pw", false) == .submit,
      creds.username == "ada", creds.password == secret,
      [String(describing: creds), String(reflecting: creds), "\(creds)", dumped].allSatisfy {
        !$0.contains(secret) && $0.contains("ada")
      },
      esc("<b>x</b>", 400) == "<b>x</b>", esc("a\u{202E}b", 400) == "a\\u{202E}b",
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
