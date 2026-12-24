import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentAuthUI

private let base = "https://omnigent.example.com"
private let localInstall = "http://127.0.0.1:6767"
private let localSetup = LocalSetupState(cli: .found, server: .stopped)
private let browserMethods: [SignInOption] = [
  .loopbackBrowser(path: "/oauth/callback"), .browserTicket,
]

private func required(
  mode: SignInMode = .oidc, methods: [SignInOption] = browserMethods, reason: SignInError? = nil,
  serverName: String? = "Example"
) -> SignInPhase {
  .signInRequired(
    baseUrl: base, serverName: serverName, mode: mode, methods: methods, reason: reason)
}

private func oidcError(_ failure: SignInFailure, _ message: String = "message") -> SignInError {
  SignInError(category: .oidc, failure: failure, message: message)
}

struct ScreenMappingTests {
  @Test func disconnectedAndFailedShowPickerAndPrefill() {
    #expect(AuthViewState().screen == .serverPicker(banner: nil))
    let notice = AuthViewState(notice: "Signed out.")
    #expect(notice.screen == .serverPicker(banner: .notice("Signed out.")))
    let error = SignInError(category: .transport, message: "offline")
    let failed = AuthViewState(
      phase: .failed(serverUrl: "omnigent.example.com", error: error), lastServerUrl: "older")
    #expect(failed.screen == .serverPicker(banner: .error(error)))
    #expect(failed.prefillServerUrl == "omnigent.example.com")
    #expect(AuthViewState(phase: .disconnected, lastServerUrl: base).prefillServerUrl == base)
  }

  @Test func discoveringAndConnecting() {
    #expect(
      AuthViewState(phase: .discovering(serverUrl: "x")).screen == .discovering(serverUrl: "x"))
    let connecting = AuthViewState(phase: .connecting(baseUrl: base)).screen
    #expect(connecting == .connecting(server: ServerIdentity(baseUrl: base)))
    #expect(connecting.isBusy)
  }

  @Test func passwordSignInStates() {
    let error = SignInError(
      category: .auth, failure: .signInRequired, message: "Sign in again.",
      serverReason: "invalid username or password")
    let rejected = AuthViewState(
      phase: required(mode: .accounts, methods: [.password], reason: error)
    ).screen
    #expect(
      rejected
        == .password(
          server: ServerIdentity(baseUrl: base, serverName: "Example", mode: .accounts),
          banner: .error(error), isSubmitting: false))
    #expect(error.refusalReason == "invalid username or password")
    let submitting = AuthViewState(phase: .signingIn(baseUrl: base, method: .password)).screen
    #expect(
      submitting
        == .password(server: ServerIdentity(baseUrl: base), banner: nil, isSubmitting: true))
    #expect(submitting.isBusy)
  }

  @Test func browserSignInAndRefusal() {
    let screen = AuthViewState(phase: required()).screen
    #expect(
      screen
        == .browserSignIn(
          server: ServerIdentity(baseUrl: base, serverName: "Example", mode: .oidc),
          option: .loopbackBrowser(path: "/oauth/callback"), alternatives: [.browserTicket],
          banner: nil))
    let reason = "Sign-ins from <b>gmail.com</b> are not allowed."
    let error = oidcError(.refused(reason: reason), reason)
    let refused = AuthViewState(phase: required(reason: error), notice: "Cancelled.").screen
    guard case .browserSignIn(_, _, _, .error(let shown)) = refused else {
      Issue.record("expected browser sign-in with an error, got \(refused)")
      return
    }
    #expect(shown.refusalReason == reason && shown.detail == nil)
  }

  @Test(arguments: [SignInFailure.expired, .endedByServer, .signInRequired])
  func savedSignInFailurePromptsReauthentication(failure: SignInFailure) {
    let screen = AuthViewState(phase: required(reason: oidcError(failure, "why"))).screen
    #expect(
      screen
        == .reauthenticate(
          server: ServerIdentity(baseUrl: base, serverName: "Example", mode: .oidc),
          cause: ReauthCause(failure: failure, message: "why"),
          option: .loopbackBrowser(path: "/oauth/callback")))
  }

  @Test func inFlightBrowserAndTicketApproval() {
    let option = SignInOption.loopbackBrowser(path: "/oauth/callback")
    #expect(
      AuthViewState(phase: .signingIn(baseUrl: base, method: option)).screen
        == .signingIn(server: ServerIdentity(baseUrl: base), option: option))
    let approval = BrowserApproval(loginUrl: "\(base)/auth/login?ticket=t", expiresAtMs: 1)
    #expect(
      AuthViewState(phase: .awaitingBrowserLogin(baseUrl: base, login: approval)).screen
        == .awaitingBrowserApproval(server: ServerIdentity(baseUrl: base), approval: approval))
  }

  @Test func databricksWorkspace() {
    let option = SignInOption.databricksWorkspace(workspaceHost: "dbc.example.com")
    guard
      case .workspaceSignIn(_, "dbc.example.com", nil, false) = AuthViewState(
        phase: required(mode: .proxy, methods: [option])
      ).screen
    else {
      Issue.record("expected idle workspace sign-in")
      return
    }
    let busy = AuthViewState(phase: .signingIn(baseUrl: base, method: option)).screen
    guard case .workspaceSignIn(_, _, _, true) = busy else {
      Issue.record("expected workspace sign-in in flight, got \(busy)")
      return
    }
    #expect(busy.isBusy)
    let expired = AuthViewState(
      phase: required(mode: .proxy, methods: [option], reason: oidcError(.expired))
    ).screen
    guard case .reauthenticate(_, _, option) = expired else {
      Issue.record("expected reauthenticate, got \(expired)")
      return
    }
  }

  @Test func unsupportedLocalAndConnectedScreens() {
    for mode in [SignInMode.proxy, .unsupported(mode: "saml"), .oidc] {
      guard
        case .unsupported(let server, mode) = AuthViewState(
          phase: required(mode: mode, methods: [])
        ).screen
      else {
        Issue.record("expected unsupported for \(mode)")
        return
      }
      #expect(server.webURL?.absoluteString == base)
    }
    let error = SignInError(category: .auth, failure: .failed, message: "x")
    #expect(
      AuthViewState(phase: required(mode: .localSingleUser, methods: [], reason: error)).screen
        == .serverPicker(banner: .error(error)))
    let account = SignedInAccount(
      baseUrl: base, serverName: nil, userId: "ada", accountId: "a", mode: .oidc)
    #expect(AuthViewState(phase: .connected(server: account)).screen == .signedIn(account: account))
    #expect(account.canSignOut)
    let local = SignedInAccount(
      baseUrl: localInstall, userId: "local", accountId: "l", mode: .localSingleUser)
    #expect(!local.canSignOut && local.userLabel == "Local user")
  }

  @Test func discoveredDetailsApplyOnlyToTheSameServer() {
    let discovered = ServerIdentity(
      baseUrl: base, serverName: "Discovered", serverVersion: "0.9.2", mode: .oidc,
      needsSetup: true)
    let same = AuthViewState(phase: .connecting(baseUrl: base), server: discovered).screen
    #expect(same.server?.serverVersion == "0.9.2" && same.server?.needsSetup == true)
    let other = AuthViewState(
      phase: .connecting(baseUrl: "https://other.example"), server: discovered
    ).screen
    #expect(other.server?.serverVersion == nil && other.server?.serverName == nil)
    let named = AuthViewState(phase: required(serverName: "Phase"), server: discovered).screen
    #expect(named.server?.serverName == "Phase")
  }

  @Test func accountCreationScreenStates() {
    let phase = required(mode: .accounts, methods: [.password], serverName: nil)
    for form in [AccountForm.createAdmin, .register] {
      #expect(
        AuthViewState(phase: phase, accountForm: form).screen
          == .createAccount(
            server: ServerIdentity(baseUrl: base, mode: .accounts), form: form, banner: nil,
            isSubmitting: false))
    }
    let busy = AuthViewState(
      phase: .signingIn(baseUrl: base, method: .password), accountForm: .createAdmin)
    #expect(
      busy.screen
        == .createAccount(
          server: ServerIdentity(baseUrl: base), form: .createAdmin, banner: nil,
          isSubmitting: true))
  }
}

struct SignInErrorAndHostTests {
  @Test func retryabilityAndRefusalFallback() {
    #expect(SignInError(category: .transport, message: "").isRetryable)
    #expect(SignInError(category: .httpStatus(status: 502), message: "").isRetryable)
    #expect(SignInError(category: .oidc, failure: .transport, message: "").isRetryable)
    #expect(!SignInError(category: .invalidUrl, message: "").isRetryable)
    #expect(!SignInError(category: .oidc, failure: .refused(reason: nil), message: "").isRetryable)
    #expect(SignInError(category: .oidc, failure: .refused(reason: "  "), message: "m").refusalReason == nil)
    #expect(
      SignInError(
        category: .oidc, failure: .refused(reason: nil), message: "m", serverReason: "domain"
      ).refusalReason == "domain")
  }

  @Test func hostLabels() {
    #expect(ServerIdentity.hostLabel("https://h.example:8443/api") == "h.example:8443")
    #expect(ServerIdentity.hostLabel("http://127.0.0.1:6767") == "127.0.0.1:6767")
    #expect(ServerIdentity.hostLabel("not a url") == "not a url")
    #expect(ServerIdentity(baseUrl: base, serverName: "  ").displayName == "omnigent.example.com")
  }
}

struct OnboardingStepTests {
  private func managed(_ url: String) -> ManagedServerEntry {
    ManagedServerEntry(
      url: url, name: "Acme", origin: url, authority: "omnigent.example.com", displayName: "Acme")
  }

  @Test func initialStepFollowsHistoryFailureAndLocalOrOrgAvailability() {
    let empty = ServerDirectory()
    #expect(OnboardingStep.initial(directory: empty, banner: nil, offersLocalSetup: true) == .landing)
    #expect(
      OnboardingStep.initial(
        directory: ServerDirectory(recentServers: [base]), banner: nil, offersLocalSetup: true)
        == .servers)
    let failure = AuthBanner.error(SignInError(category: .transport, message: "offline"))
    #expect(
      OnboardingStep.initial(directory: empty, banner: failure, offersLocalSetup: true) == .servers)
    #expect(
      OnboardingStep.initial(directory: empty, banner: .notice("Out"), offersLocalSetup: true)
        == .landing)
    #expect(
      OnboardingStep.initial(directory: empty, banner: nil, offersLocalSetup: false) == .servers)
    #expect(
      OnboardingStep.initial(
        directory: ServerDirectory(managed: [managed(base)]), banner: nil, offersLocalSetup: false)
        == .landing)
  }

  @Test func asksForRunnerOnlyForNewUsersJoiningRemoteOnHostCapableMac() {
    let empty = ServerDirectory()
    #expect(OnboardingStep.asksForRunner(joining: base, directory: empty, localSetup: localSetup))
    #expect(!OnboardingStep.asksForRunner(joining: localInstall, directory: empty, localSetup: localSetup))
    #expect(!OnboardingStep.asksForRunner(joining: base, directory: empty, localSetup: nil))
    #expect(
      !OnboardingStep.asksForRunner(
        joining: base, directory: ServerDirectory(recentServers: [base]), localSetup: localSetup))
  }

  @Test func localInstallDetectionAndCLIRequirement() {
    #expect(LocalInstall.isLocalInstall("http://127.0.0.1:6767"))
    #expect(LocalInstall.isLocalInstall("http://localhost:6767/"))
    #expect(!LocalInstall.isLocalInstall("http://127.0.0.1:8000"))
    #expect(!LocalInstall.isLocalInstall("https://127.0.0.1:6767"))
    #expect(!LocalInstall.isLocalInstall("http://127.0.0.1:6767/omnigent"))
    #expect(LocalInstall.isLoopback("http://[::1]:9000") && !LocalInstall.isLoopback(base))
    #expect(!localSetup.needsCLI)
    #expect(LocalSetupState(cli: .missing("not found"), server: .stopped).needsCLI)
    let running = LocalSetupState(cli: .missing("x"), server: .running(url: localInstall))
    #expect(running.isRunning && !running.needsCLI)
  }

  @Test func recentServerReachabilityStatus() {
    let remoteDown = RecentStatus(url: base, reachability: .unreachable, isLastUsed: false)
    #expect(remoteDown.isError)
    let localDown = RecentStatus(url: localInstall, reachability: .unreachable, isLastUsed: false)
    #expect(!localDown.isError && localDown.subtitle == "Not running")
    let named = RecentStatus(url: base, reachability: .omnigent(name: "Acme"), isLastUsed: true)
    #expect(named.title == "Acme (omnigent.example.com)" && named.badge == "Last used")
  }
}

struct InputValidationTests {
  private func validator(
    rejecting rejected: Set<String> = [], rewriting rewrites: [String: String] = [:]
  ) -> ServerURLValidator {
    ServerURLValidator { raw in
      if rejected.contains(raw) {
        return .failure(ServerURLRejection(message: "rejected \(raw)"))
      }
      return .success(rewrites[raw] ?? raw)
    }
  }

  @Test func urlValidationAndHints() throws {
    let subject = validator(
      rejecting: ["http://x.example"], rewriting: ["host.example": "https://host.example"])
    #expect(subject.check("") == .empty && !subject.check("  \n\t ").canConnect)
    #expect(subject.check("  host.example \n") == .valid(normalized: "https://host.example"))
    #expect(subject.check("http://x.example") == .invalid(message: "rejected http://x.example"))
    #expect(subject.hint(for: "http://x.example", revealed: false) == nil)
    let errorHint = try #require(subject.hint(for: "http://x.example", revealed: true))
    #expect(errorHint.text == "rejected http://x.example" && errorHint.isError)
    let rewriteHint = try #require(subject.hint(for: "host.example", revealed: false))
    #expect(rewriteHint.text == "Connects to https://host.example" && !rewriteHint.isError)
    #expect(subject.hint(for: "https://same.example", revealed: true) == nil)
  }

  @Test(arguments: [
    ("omnigent.example.com", "https://omnigent.example.com"),
    ("https://omnigent.example.com/", "https://omnigent.example.com"),
    ("127.0.0.1:6767", "http://127.0.0.1:6767"),
    ("http://localhost:6767", "http://localhost:6767"),
  ])
  func previewValidatorAcceptsReleaseURLs(input: String, normalized: String) {
    #expect(ServerURLValidator.preview.check(input) == .valid(normalized: normalized))
  }

  @Test(arguments: ["http://omnigent.example.com", "ftp://omnigent.example.com", "has space"])
  func previewValidatorRejectsOthers(input: String) {
    #expect(!ServerURLValidator.preview.check(input).canConnect)
  }

  @Test func accountFormValidationAndInviteTokens() {
    #expect(AccountFormInput.normalizedUsername("  Ada.L ") == "ada.l")
    #expect(AccountFormInput.problem(password: "", confirmation: "") == nil)
    #expect(AccountFormInput.problem(password: "short", confirmation: "short") != nil)
    #expect(AccountFormInput.problem(password: "longenough", confirmation: "longenougH") != nil)
    #expect(AccountFormInput.problem(password: "longenough", confirmation: "longenough") == nil)
    let invited = AccountFormInput.request(
      username: "  Member  ", password: "sample input", confirmation: "sample input",
      requiresInvite: true, invite: "sample")
    #expect(invited?.kind == .invited(token: "sample") && invited?.credentials.username == "member")
    #expect(
      AccountFormInput.request(
        username: "ada", password: "sample input", confirmation: "sample input",
        requiresInvite: true, invite: nil) == nil)
    #expect(AuthActions.previewInviteToken("https://h.example.com/register?invite=abc") == "abc")
    #expect(AuthActions.previewInviteToken(" abc ") == "abc")
    #expect(AuthActions.previewInviteToken("two words") == nil)
    #expect(AuthActions.previewInviteToken("https://h.example.com/register") == nil)
  }

  @Test func credentialsSubmitStepAndRedaction() {
    #expect(CredentialsInput.canSubmit(username: "ada", password: " ", isSubmitting: false))
    #expect(!CredentialsInput.canSubmit(username: "  ", password: "pw", isSubmitting: false))
    #expect(!CredentialsInput.canSubmit(username: "ada", password: "pw", isSubmitting: true))
    #expect(
      CredentialsInput.returnStep(
        fromPassword: false, username: "ada", password: "", isSubmitting: false) == .focusPassword)
    #expect(
      CredentialsInput.returnStep(
        fromPassword: true, username: "", password: "pw", isSubmitting: false) == .focusUsername)
    #expect(
      CredentialsInput.returnStep(
        fromPassword: true, username: "ada", password: "pw", isSubmitting: false) == .submit)
    let secret = "correct horse battery staple"
    let credentials = AccountCredentials(username: "  ada \n", password: secret)
    #expect(credentials.username == "ada" && credentials.password == secret)
    var dumped = ""
    dump(credentials, to: &dumped)
    for text in [
      String(describing: credentials), String(reflecting: credentials), "\(credentials)", dumped,
    ] {
      #expect(!text.contains(secret) && text.contains("ada"))
    }
  }

  @Test func serverTextEscapingAndLengthCap() {
    let markup = "Sign-ins from <b>gmail.com</b> are not allowed."
    #expect(ServerText.escaped(markup) == markup)
    #expect(ServerText.escaped("abc\u{202E}gpj.exe") == "abc\\u{202E}gpj.exe")
    #expect(ServerText.escaped("a\u{1B}[31mred") == "a\\u{1B}[31mred")
    #expect(!ServerText.escaped("one\u{2028}two").contains("\u{2028}"))
    #expect(ServerText.escaped("line 1\nline\t2") == "line 1\nline\t2")
    let escaped = ServerText.escaped(String(repeating: "a", count: 600))
    #expect(escaped.count == ServerText.defaultLimit + 1 && escaped.hasSuffix("\u{2026}"))
  }
}
