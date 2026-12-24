import OmnigentViewTesting
import Testing

@testable import OmnigentAuthUI

#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTextReading

  @MainActor
  final class AuthSpy {
    var log: [String] = []
    var browser: [SignInOption] = []
    var creations: [AccountCreationRequest] = []
    var reachability: [String: ServerReachability] = [:]
    func reset() { (log, browser, creations) = ([], [], []) }
    func actions(local: LocalSetupActions? = nil) -> AuthActions {
      AuthActions(
        connect: { self.log.append("connect \($0)") },
        submitCredentials: { self.log.append("cred \($0.username):\($0.password)") },
        startBrowserSignIn: { self.browser.append($0) }, cancel: { self.log.append("cancel") },
        signOut: { self.log.append("signOut") }, retry: { self.log.append("retry") },
        forgetServer: { self.log.append("forget \($0)") },
        createAccount: { self.creations.append($0) },
        showAccountForm: { self.log.append("form \($0)") },
        checkServer: { self.reachability[$0] ?? .reachable }, localSetup: local)
    }
    func setup(canInstall: Bool = true) -> LocalSetupActions {
      let installCLI: (@MainActor () -> Void)? =
        canInstall ? { @MainActor in self.log.append("setup install") } : nil
      return LocalSetupActions(
        start: { self.log.append("setup start") }, recheckCLI: { self.log.append("setup recheck") },
        hostAfterSignIn: { self.log.append("setup host \($0)") },
        showLogs: { self.log.append("setup logs") },
        installCLI: installCLI)
    }
    var opts: AuthViewOptions {
      var res = AuthViewOptions()
      res.openURL = { self.log.append("open \($0.absoluteString)") }
      return res
    }
  }

  extension OffscreenWindow where Content == NSView {
    convenience init(
      _ view: some AuthContent, opts: AuthViewOptions = .init(), width: CGFloat = 560,
      height: CGFloat = 560
    ) { self.init(view.makeView(options: opts), width: width, height: height) }
    func show(_ content: some AuthContent) throws {
      content.update(try #require(allViews.compactMap { $0 as? AuthView }.first))
    }
    func update(_ content: some AuthContent) async throws {
      try show(content)
      await settleTasks()
    }
  }

  extension OffscreenWindow {
    var fields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
    }
    var authFrames: [CGRect] {
      let enabled = controlFrames(including: {
        ($0 as? NSButton).map {
          $0.isEnabled && $0.alphaValue > 0 && $0.accessibilityIdentifier().hasPrefix("auth.")
        } ?? false
      })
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
      guard let first = fields.first else { return [] }
      return authFrames.filter { $0.maxY < first.convert(first.bounds, to: host).minY }
    }
    var wideButtons: [CGRect] { controlFrames.filter { $0.width > 300 } }
    func fill(_ idx: Int, _ txt: String) throws {
      try click(try #require(fields.dropFirst(idx).first))
      try type(txt)
    }
    func fillAll(_ vals: [String], from start: Int = 0) throws {
      for (off, txt) in vals.enumerated() { try fill(start + off, txt) }
    }
    func allText() throws -> String { try shownText().joined(separator: "\n") }
    func has(_ sub: String) throws -> Bool { try allText().contains(sub) }
    func clickEnd(_ idx: Int = 0) throws { try click(try #require(authFrames.dropLast(idx).last)) }
    func tap(_ box: CGRect) async throws {
      try click(box)
      await settleTasks()
    }
    func tapEnd(_ idx: Int = 0) async throws {
      try clickEnd(idx)
      await settleTasks()
    }
    func click(_ box: CGRect) throws { try click(CGPoint(x: box.midX, y: box.midY)) }
    func pressReturn() throws { try press(keyCode: 36, characters: "\r") }
    func pressEscape() throws { try press(keyCode: 53, characters: "\u{1B}") }
    func wait(_ ready: () -> Bool) async -> Bool { await waitUntil(timeout: .seconds(5), ready) }
  }

  @MainActor
  @Suite("Auth screens", .serialized)
  struct AuthScreensTests {
    private static let oidcUrl = "https://omnigent.example.com"
    private static let localUrl = "http://127.0.0.1:\(LocalInstall.port)"
    private static let ready = LocalSetupState(cli: .found, server: .stopped)
    private static let missing = LocalSetupState(cli: .missing("no cli"), server: .stopped)
    private static let oidcSrv = ServerIdentity(
      baseUrl: oidcUrl, serverName: "Example Agents", serverVersion: "0.9.2", mode: .oidc)
    private static let accSrv = ServerIdentity(
      baseUrl: "https://agents.acme.dev/api/omnigent", serverName: "Acme Agents",
      serverVersion: "0.9.1", mode: .accounts)
    private static func managedEntry(_ host: String, _ name: String? = nil) -> ManagedServerEntry {
      let url = "https://\(host)"
      return ManagedServerEntry(
        url: url, name: name, origin: url, authority: host, displayName: name ?? host)
    }
    private static let managed = [
      managedEntry("omnigent.corp.example.com", "Acme Agents"),
      managedEntry("staging.omnigent.corp.example.com"),
    ]

    private func acct(_ signOut: Bool = true, _ name: String? = "Example Agents") -> SignedInAccount
    {
      SignedInAccount(
        baseUrl: Self.oidcUrl, serverName: name, userId: "ada", accountId: "a1",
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
    private func flowWin(_ view: some AuthContent, _ spy: AuthSpy) -> OffscreenWindow<NSView> {
      OffscreenWindow(view, opts: spy.opts, width: 620, height: 820)
    }

    @Test func browserApprovalReauthWorkspaceUnsupportedSignedInAndPairing() async throws {
      let spy = AuthSpy()
      let srv = Self.oidcSrv
      let host = "workspace.example.com"
      let app = BrowserApproval(
        loginUrl: "\(Self.oidcUrl)/login?ticket=abc", userCode: "WXYZ-1234",
        expiresAtMs: 1_793_502_799_000)
      let cause = ReauthCause(failure: .expired, message: "Your session expired.")
      let wsErr = SignInError(category: .transport, message: "No route.")
      let wsSrv = ServerIdentity(
        baseUrl: "https://\(host)/omnigent?o=123", serverVersion: "0.9.2", mode: .proxy)
      let act = spy.actions()
      let loopback = SignInOption.loopbackBrowser(path: "/cb")
      let brView = BrowserSignInView(
        server: srv, option: loopback, alternatives: [.browserTicket], banner: nil, actions: act)
      let win = OffscreenWindow(brView, opts: spy.opts)
      defer { win.close() }
      #expect(try win.has("Example Agents"))
      try win.pressReturn()
      try win.pressEscape()
      for idx in [0, 1, 2] { try win.clickEnd(idx) }
      #expect(spy.browser == [loopback, loopback, .browserTicket])
      #expect(spy.log == ["cancel", "cancel"])
      func verify(
        _ view: some AuthContent, _ show: [String], hide: [String] = [], _ clicks: [Int],
        _ log: [String] = [], opts: [SignInOption] = []
      ) throws {
        spy.reset()
        try win.show(view)
        let txt = try win.allText()
        for sub in show { #expect(txt.contains(sub)) }
        for sub in hide { #expect(!txt.contains(sub)) }
        for idx in clicks { try win.clickEnd(idx) }
        #expect(spy.log == log && spy.browser == opts)
      }
      let appView = BrowserApprovalView(server: srv, approval: app, actions: act)
      let reView = ReauthPromptView(server: srv, cause: cause, option: .browserTicket, actions: act)
      let wsView = WorkspaceSignInView(
        server: wsSrv, workspaceHost: host, banner: .error(wsErr), isSigningIn: false, actions: act)
      let unsup = UnsupportedModeView(server: srv, mode: .unsupported(mode: "saml"), actions: act)
      try verify(
        appView, ["WXYZ-1234"], hide: ["ticket=abc"], [0, 1], ["open \(app.loginUrl)", "cancel"])
      try verify(reView, ["Your session expired."], [1, 0], ["cancel"], opts: [.browserTicket])
      try verify(
        wsView, ["Databricks workspace \(host)", "No route."], [0, 1, 2], ["cancel", "retry"],
        opts: [.databricksWorkspace(workspaceHost: host)])
      try verify(unsup, ["\u{201C}saml\u{201D}"], [0, 1], ["open \(Self.oidcUrl)", "cancel"])
      try verify(
        SignedInView(account: acct(), actions: act), ["connected to Example Agents"], [0],
        ["signOut"])
      let count = win.controlFrames.count
      try win.show(SignedInView(account: acct(false), actions: act))
      #expect(win.controlFrames.count == count - 1)
      spy.reset()
      let chipWin = OffscreenWindow(
        AccountChip(account: acct(), actions: act), width: 320, height: 120)
      defer { chipWin.close() }
      let chip = try #require(chipWin.controlFrames.first)
      let menu = try chipWin.openMenu(CGPoint(x: chip.midX, y: chip.midY))
      try chipWin.choose("Sign Out", in: menu)
      #expect(menu.items.map(\.title).contains("Signed in as ada") && spy.log == ["signOut"])
      try chipWin.show(AccountChip(account: acct(false, nil), actions: act))
      let locChip = try #require(chipWin.controlFrames.first)
      let titles = try chipWin.openMenu(CGPoint(x: locChip.midX, y: locChip.midY)).items.map(
        \.title)
      #expect(
        !titles.contains("Sign Out") && titles.filter { $0 == "omnigent.example.com" }.count == 1)
      let pairView = PairingSettingsView(servers: [
        "https://team.example.com", "http://localhost:6767",
      ])
      let pairWin = OffscreenWindow(pairView, width: 520, height: 620)
      defer { pairWin.close() }
      #expect(try !pairWin.has("only reachable from this Mac"))
      let pop = try #require(pairWin.allViews.compactMap { $0 as? NSPopUpButton }.first)
      let box = pop.convert(pop.bounds, to: pairWin.host)
      try pairWin.choose(
        "localhost:6767", in: try pairWin.openMenu(CGPoint(x: box.midX, y: box.midY)))
      await pairWin.settleTasks()
      let pairTxt = try pairWin.allText()
      #expect(
        pairTxt.contains("http://localhost:6767")
          && pairTxt.contains("only reachable from this Mac"))
      var pairOut: [String] = []
      let info = PairingConfirmation(
        serverURL: "https://team.example.com/api", host: "team.example.com", isLoopback: false)
      let confView = PairingConfirmationView(
        confirmation: info, connect: { pairOut.append("c") }, cancel: { pairOut.append("x") })
      try pairWin.show(confView)
      let conf = try pairWin.allText()
      try pairWin.clickEnd()
      try pairWin.clickEnd(1)
      #expect(
        conf.contains("team.example.com") && conf.contains(info.serverURL) && pairOut == ["c", "x"])
    }

    @Test func passwordAndCreateAccountForms() throws {
      let spy = AuthSpy()
      var setupSrv = Self.accSrv
      setupSrv.needsSetup = true
      let err = SignInError(category: .transport, failure: .transport, message: "Timed out.")
      let pwView = PasswordSignInView(
        server: setupSrv, banner: .error(err), isSubmitting: false, actions: spy.actions())
      let form = OffscreenWindow(pwView, opts: spy.opts, height: 640)
      defer { form.close() }
      let above = form.aboveFields
      try #require(above.count >= 3)
      for idx in 0..<3 { try form.click(above[idx]) }
      #expect(spy.log == ["form createAdmin", "open \(setupSrv.baseUrl)", "retry"])
      spy.reset()
      let before = form.authFrames.count
      try form.clickEnd()
      try form.clickEnd(1)
      try form.fill(0, " ada ")
      #expect(spy.log == ["cancel", "form register"] && form.authFrames.count == before)
      try form.pressReturn()
      #expect(form.fields[1].currentEditor() === form.window.firstResponder)
      try form.fill(1, "hunter2")
      #expect(form.authFrames.count == before + 1)
      try form.pressReturn()
      #expect(spy.log.last == "cred ada:hunter2" && form.fields[1].stringValue.isEmpty)
      let mkCreate = { (kind: AccountForm, banner: AuthBanner?, invite: String?) in
        let view = CreateAccountView(
          server: Self.accSrv, form: kind, banner: banner, isSubmitting: false, inviteLink: invite,
          actions: spy.actions())
        return OffscreenWindow(view, height: 720)
      }
      spy.reset()
      let admin = mkCreate(.createAdmin, .error(err), nil)
      defer { admin.close() }
      try admin.click(try #require(admin.aboveFields.first))
      try admin.fillAll(["Ada", "correct-horse-1", "correct-horse-1"])
      try admin.clickEnd()
      let req = try #require(spy.creations.first)
      #expect(spy.log == ["retry"] && admin.fields.count == 3)
      #expect(admin.fields[0].stringValue == "ada" && req.kind == .firstAdmin)
      #expect(req.credentials.username == "ada" && admin.fields[1].stringValue.isEmpty)
      #expect(admin.fields[2].stringValue.isEmpty)
      let invite = "\(Self.oidcUrl)/register?invite=tok-1"
      for prefill in [nil, invite] {
        spy.reset()
        let reg = mkCreate(.register, nil, prefill)
        defer { reg.close() }
        if prefill == nil {
          try reg.fill(0, "\(Self.oidcUrl)/register")
          #expect(try reg.shows("That isn\u{2019}t an invite link."))
        } else {
          #expect(reg.fields[0].stringValue == invite)
        }
        try reg.fillAll(["ada", "correct-horse-1", "correct-horse-1"], from: 1)
        try reg.pressReturn()
        #expect(spy.creations.first?.kind == (prefill == nil ? nil : .invited(token: "tok-1")))
      }
    }

    @Test func serverPickerUrlRecentsManagedAndLocalRouting() async throws {
      let spy = AuthSpy()
      var joined: [String] = []
      let fail = SignInError(category: .transport, message: "Offline.")
      let valid = OffscreenWindow(
        picker(banner: .error(fail), spy: spy, join: { joined.append($0) }), height: 820)
      defer { valid.close() }
      try valid.click(try #require(valid.authFrames.first))
      let before = valid.authFrames.count
      try valid.fill(0, "agents.example.com/")
      let hasHint = try valid.has("https://agents.example.com")
      try valid.clickEnd()
      try valid.pressReturn()
      #expect(valid.authFrames.count == before + 1 && hasHint && spy.log == ["retry"])
      #expect(joined == ["https://agents.example.com", "https://agents.example.com"])
      spy.reset()
      let rej = OffscreenWindow(picker(spy: spy), height: 820)
      defer { rej.close() }
      let msg = "This build requires https:// server URLs."
      try rej.fill(0, "http://plain.example.com")
      let initFlag = try rej.has(msg)
      try rej.pressReturn()
      let flagged = try rej.has(msg)
      try rej.type("m")
      let cleared = try !rej.has(msg)
      #expect(!initFlag && flagged && cleared && spy.log.isEmpty)
      spy.reset()
      spy.reachability = [
        Self.oidcUrl: .omnigent(name: "Team Agents"), "https://gone.example.com": .unreachable,
        "https://web.example.com": .reachable, Self.localUrl: .omnigent(name: nil),
      ]
      let recents = [
        Self.oidcUrl, "https://gone.example.com", "https://web.example.com", Self.localUrl,
      ]
      var started = 0
      let dir = ServerDirectory(managed: Self.managed, recentServers: recents)
      let list = OffscreenWindow(picker(dir, spy: spy, startLocal: { started += 1 }), height: 820)
      defer { list.close() }
      #expect(await list.wait { (try? list.has("Checking")) == false })
      let txt = try list.allText()
      #expect(list.serverRows.count == 6 && txt.contains("Team Agents (omnigent.example.com)"))
      #expect(txt.contains("Can\u{2019}t reach"))
      for idx in [0, 4, 5] { try list.click(list.serverRows[idx]) }
      let row = list.serverRows[2]
      let menu = try #require(try list.contextMenu(at: CGPoint(x: row.midX, y: row.midY)))
      try list.choose("Forget Server", in: menu)
      let exp = [
        "connect https://omnigent.corp.example.com", "connect https://web.example.com",
        "connect \(Self.localUrl)", "forget \(Self.oidcUrl)",
      ]
      #expect(started == 0 && spy.log == exp)
    }

    @Test func onboardingLocalAndRemoteFlows() async throws {
      let spy = AuthSpy()
      let start = flowWin(flow(spy: spy), spy)
      defer { start.close() }
      #expect(try start.has("Meet Omnigent"))
      try await start.tap(start.wideButtons[0])
      #expect(try start.has("Set up Omnigent locally"))
      try await start.tapEnd()
      let starting = try start.has("Starting Omnigent")
      try await start.update(
        flow(local: .init(cli: .found, server: .failed("Port busy")), spy: spy))
      let retryShown = try start.has("Try Again")
      try start.clickEnd()
      #expect(starting && retryShown && spy.log == ["setup start", "setup start"])
      spy.reset()
      let cli = flowWin(flow(local: Self.missing, spy: spy, canInstall: false), spy)
      defer { cli.close() }
      try await cli.tap(cli.wideButtons[0])
      try await cli.tapEnd()
      #expect(spy.log.isEmpty)
      try await cli.tapEnd()
      try await cli.update(flow(local: Self.ready, spy: spy, canInstall: false))
      let cliStarted = try cli.has("Starting Omnigent")
      #expect(cliStarted && spy.log == ["setup recheck", "setup start"])
      spy.reset()
      spy.reachability = [Self.localUrl: .unreachable]
      let fromList = flowWin(flow(.init(recentServers: [Self.localUrl]), spy: spy), spy)
      defer { fromList.close() }
      #expect(await fromList.wait { (try? fromList.has("Not running")) == true })
      try await fromList.tap(fromList.serverRows[0])
      let listStarted = try fromList.has("Starting Omnigent")
      #expect(listStarted && spy.log == ["setup start"])
      let team = "https://team.example.com"
      for hostHere in [true, false] {
        spy.reset()
        let win = flowWin(flow(spy: spy), spy)
        defer { win.close() }
        try await win.tap(win.wideButtons[1])
        try win.fill(0, team)
        try win.pressReturn()
        await win.settleTasks()
        #expect(try win.has("Where do you work today?"))
        if !hostHere { try await win.tap(win.wideButtons[0]) }
        try win.clickEnd()
        let exp = hostHere ? ["setup host \(team)", "connect \(team)"] : ["connect \(team)"]
        #expect(spy.log == exp)
      }
      spy.reset()
      let runner = { (local: LocalSetupState) in
        OnboardingFlowView(
          step: .runnerInstall(serverUrl: team), directory: .init(), localSetup: local,
          actions: spy.actions(local: spy.setup()))
      }
      var state = Self.missing
      state.install = .installing
      let instWin = flowWin(runner(state), spy)
      defer { instWin.close() }
      try await instWin.tapEnd()
      let back = try instWin.has("How do you want to join?")
      #expect(back && spy.log.isEmpty)
      state.install = .failed("download failed")
      let failWin = flowWin(runner(state), spy)
      defer { failWin.close() }
      try failWin.clickEnd()
      try failWin.clickEnd(1)
      try await failWin.update(runner(Self.ready))
      let expRun = ["setup install", "connect \(team)", "setup host \(team)", "connect \(team)"]
      #expect(spy.log == expRun)
      spy.reset()
      let orgWin = flowWin(flow(.init(managed: Self.managed), local: nil, spy: spy), spy)
      defer { orgWin.close() }
      let frames = orgWin.controlFrames
      let topY = try #require(frames.first?.midY)
      let chooser = try #require(frames.last { abs($0.midY - topY) < 8 })
      let point = CGPoint(x: chooser.midX, y: chooser.midY)
      for name in ["Acme Agents", "staging.omnigent.corp.example.com"] {
        try orgWin.choose(name, in: try orgWin.openMenu(point))
        await orgWin.settleTasks()
      }
      let expOrg = [
        "connect https://omnigent.corp.example.com",
        "connect https://staging.omnigent.corp.example.com",
      ]
      #expect(spy.log == expOrg)
    }
  }
#elseif os(iOS)
  import UIKit

  @MainActor
  @Suite(.serialized)
  struct PhoneRelayScannerTests {
    @Test func relayCameraPairedActionsAndScannerConfirmation() async throws {
      let srv = "https://server.example"
      var steps: [String] = []
      let relay = ScannedPhoneRelay(host: "mac.local", origin: srv, serverURL: srv) {
        steps.append("ok")
      }
      try relay.connect()
      #expect(steps == ["ok"])
      #expect(throws: PairingCodeError.missingServer) {
        try ScannedPhoneRelay(host: "mac.local", origin: srv, serverURL: srv) {
          throw PairingCodeError.missingServer
        }.connect()
      }
      var dir = PairingCameraDirections(forward: ["outer"], backward: ["rear", "ultra"])
      #expect(dir.canSwitch && dir.camera == .init(id: "rear", forward: false))
      dir.prefersForward = true
      #expect(dir.camera == .init(id: "outer", forward: true))
      dir.forward = []
      #expect(!dir.canSwitch && dir.camera == .init(id: "rear", forward: false))
      dir.forward = ["outer"]
      #expect(dir.camera == .init(id: "outer", forward: true))
      let one = "https://one.example.com"
      let two = "https://two.example.com"
      var calls: [String] = []
      var listOpts = AuthViewOptions()
      listOpts.phonePairingActions = PhonePairingActions(
        servers: [.init(origin: one, needsScan: false), .init(origin: two, needsScan: true)],
        readCameraCode: { _ in nil }, disconnect: { calls.append("d " + $0) },
        forget: { calls.append("f " + $0) })
      let list = try InProcessWindow(view: PairedMacsSection().makeView(options: listOpts))
      defer { list.close() }
      await list.settle()
      try await list.activate("Disconnect " + one)
      try await list.activate("Forget pairing for " + two)
      #expect(!list.labels.contains("Disconnect " + two) && calls == ["d " + one, "f " + two])
      var scan: [String] = []
      var scanner = PairingScannerSheet(
        validator: .init { .success($0) }, connect: { scan.append($0) })
      scanner.camera = { receive in
        let stack = UIStackView()
        (stack.axis, stack.distribution) = (.vertical, .fillEqually)
        for (title, code) in [("Bad", "bad"), ("Good", "good")] {
          let act = UIAction(title: title) { _ in receive(code) }
          let btn = UIButton(type: .system, primaryAction: act)
          btn.accessibilityLabel = title
          stack.addArrangedSubview(btn)
        }
        return stack
      }
      var scanOpts = AuthViewOptions()
      scanOpts.phonePairingActions = PhonePairingActions(
        servers: [],
        readCameraCode: { raw in
          if raw == "bad" { throw ServerURLRejection.unsupportedForMacSharing }
          guard raw == "good" else { return nil }
          return ScannedPhoneRelay(host: "example.local", origin: srv, serverURL: srv) {
            scan.append("ok")
          }
        }, disconnect: { _ in }, forget: { _ in })
      let win = try InProcessWindow(view: scanner.makeView(options: scanOpts))
      defer { win.close() }
      await win.settle()
      try await win.activate("Bad")
      #expect(win.labels.contains { $0.contains("fully qualified DNS name") } && scan.isEmpty)
      try await win.activate("Good")
      #expect(win.labels.contains { $0.contains("example.local") })
      try await win.activate("pairing.cancel")
      #expect(scan.isEmpty)
      try await win.activate("Good")
      try await win.activate("pairing.connect")
      #expect(scan == ["ok"])
    }
  }
#endif
