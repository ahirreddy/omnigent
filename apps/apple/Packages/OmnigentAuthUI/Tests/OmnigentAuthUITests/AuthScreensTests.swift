import OmnigentViewTesting
import Testing

@testable import OmnigentAuthUI

private func chk(_ flags: Bool...) { for ok in flags { #expect(ok) } }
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

#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentCoreFFI
  import OmnigentViewTextReading

  final class AuthSpy {
    var log: [String] = []
    var browser: [SignInOption] = []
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
        content.update(try #require($0.allViews.compactMap { $0 as? AuthView }.first))
      }
    }
    @discardableResult func update(_ content: some AuthContent) async throws -> Self {
      try show(content)
      await settleTasks()
      return self
    }
  }

  extension OffscreenWindow {
    var fields: [NSTextField] {
      allViews.compactMap { $0 as? NSTextField }.filter(\.isEditable)
        .sorted { $0.convert($0.bounds, to: host).minY < $1.convert($1.bounds, to: host).minY }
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
        try $0.click(try #require($0.fields.dropFirst(idx).first))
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
      try applying(self) { try $0.click(try #require($0.authFrames.dropLast(idx).last)) }
    }
    @discardableResult func tap(_ box: CGRect) async throws -> Self {
      try click(box)
      await settleTasks()
      return self
    }
    @discardableResult func tapEnd(_ idx: Int = 0) async throws -> Self {
      try clickEnd(idx)
      await settleTasks()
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
      let (act, loopback) = (spy.actions(), SignInOption.loopbackBrowser(path: "/cb"))
      let app = BrowserApproval(
        loginUrl: "\(Self.oidcUrl)/login?ticket=abc", userCode: "WXYZ-1234",
        expiresAtMs: 1_793_502_799_000)
      let brView = BrowserSignInView(
        server: srv, option: loopback, alternatives: [.browserTicket], banner: nil, actions: act)
      let win = OffscreenWindow(brView, opts: spy.opts)
      defer { win.close() }
      try win.check("Example Agents").ret().esc().clickEnd(0).clickEnd(1).clickEnd(2)
      chk(spy.browser == [loopback, loopback, .browserTicket], spy.log == ["cancel", "cancel"])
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
        ["\u{201C}saml\u{201D}"], [0, 1], ["open \(Self.oidcUrl)", "cancel"])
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
        let box = try #require(chip.controlFrames.first)
        return try chip.openMenu(CGPoint(x: box.midX, y: box.midY))
      }
      let menu = try chipMenu()
      try chip.choose("Sign Out", in: menu)
      try chip.show(AccountChip(account: acct(false, nil), actions: act))
      let titles = try chipMenu().items.map(\.title)
      chk(
        menu.items.map(\.title).contains("Signed in as ada"), spy.log == ["signOut"],
        !titles.contains("Sign Out"), titles.count { $0 == "omnigent.example.com" } == 1)
      let pair = OffscreenWindow(
        PairingSettingsView(servers: ["https://team.example.com", "http://localhost:6767"]),
        wid: 520, hgt: 620)
      defer { pair.close() }
      try pair.check("only reachable from this Mac", false)
      let pop = try #require(pair.allViews.compactMap { $0 as? NSPopUpButton }.first)
      try pair.pick("localhost:6767", at: pop.convert(pop.bounds, to: pair.host))
      try await pair.settled().check("http://localhost:6767").check("only reachable from this Mac")
      var pairOut: [String] = []
      let info = PairingConfirmation(
        serverURL: "https://team.example.com/api", host: "team.example.com", isLoopback: false)
      let conf = PairingConfirmationView(
        confirmation: info, connect: { pairOut.append("c") }, cancel: { pairOut.append("x") })
      try pair.show(conf).check("team.example.com").check(info.serverURL).clickEnd(0).clickEnd(1)
      #expect(pairOut == ["c", "x"])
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
      try admin.click(try #require(admin.aboveFields.first))
        .fillAll(["Ada", "correct-horse-1", "correct-horse-1"]).clickEnd()
      let req = try #require(spy.creations.first)
      chk(
        spy.log == ["retry"], admin.fields.count == 3, req.kind == .firstAdmin,
        admin.fields[0].stringValue == "ada", req.credentials.username == "ada",
        admin.fields[1].stringValue.isEmpty, admin.fields[2].stringValue.isEmpty)
      let invite = "\(Self.oidcUrl)/register?invite=tok-1"
      for prefill in [nil, invite] {
        spy.reset()
        let reg = mkCreate(.register, nil, prefill)
        defer { reg.close() }
        if prefill == nil {
          try reg.fill(0, "\(Self.oidcUrl)/register").check("That isn\u{2019}t an invite link.")
        } else {
          #expect(reg.fields[0].stringValue == invite)
        }
        try reg.fillAll(["ada", "correct-horse-1", "correct-horse-1"], from: 1).ret()
        #expect(spy.creations.first?.kind == (prefill == nil ? nil : .invited(token: "tok-1")))
      }
    }

    @Test func serverPickerUrlRecentsManagedAndLocalRouting() async throws {
      let spy = AuthSpy()
      var (joined, started): ([String], Int) = ([], 0)
      let fail = SignInError(category: .transport, message: "Offline.")
      let valid = OffscreenWindow(
        picker(banner: .error(fail), spy: spy, join: { joined.append($0) }), hgt: 820)
      defer { valid.close() }
      let before = try valid.click(try #require(valid.authFrames.first)).authFrames.count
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
        Self.oidcUrl: .omnigent(name: "Team Agents"), "https://gone.example.com": .unreachable,
        "https://web.example.com": .reachable, Self.localUrl: .omnigent(name: nil),
      ]
      let dir = ServerDirectory(
        managed: Self.managed,
        recentServers: [
          Self.oidcUrl, "https://gone.example.com", "https://web.example.com", Self.localUrl,
        ])
      let list = OffscreenWindow(picker(dir, spy: spy, startLocal: { started += 1 }), hgt: 820)
      defer { list.close() }
      #expect(await list.wait { (try? list.has("Checking")) == false })
      try list.check("Team Agents (omnigent.example.com)").check("Can\u{2019}t reach")
      for idx in [0, 4, 5] { try list.click(list.serverRows[idx]) }
      let row = list.serverRows[2]
      try list.choose(
        "Forget Server",
        in: try #require(try list.contextMenu(at: CGPoint(x: row.midX, y: row.midY))))
      chk(
        list.serverRows.count == 6, started == 0,
        spy.log == [
          "connect https://omnigent.corp.example.com", "connect https://web.example.com",
          "connect \(Self.localUrl)", "forget \(Self.oidcUrl)",
        ])
    }

    @Test func onboardingLocalAndRemoteFlows() async throws {
      let (spy, team) = (AuthSpy(), "https://team.example.com")
      try await runFlow(flow(spy: spy), spy, ["setup start", "setup start"]) { start in
        try await start.check("Meet Omnigent").tap(start.wideButtons[0])
          .check("Set up Omnigent locally").tapEnd().check("Starting Omnigent")
          .update(flow(local: .init(cli: .found, server: .failed("Port busy")), spy: spy))
          .check("Try Again").clickEnd()
      }
      try await runFlow(
        flow(local: Self.missing, spy: spy, canInstall: false), spy,
        ["setup recheck", "setup start"]
      ) { cli in
        try await cli.tap(cli.wideButtons[0]).tapEnd()
        #expect(spy.log.isEmpty)
        try await cli.tapEnd().update(flow(local: Self.ready, spy: spy, canInstall: false))
          .check("Starting Omnigent")
      }
      spy.reachability = [Self.localUrl: .unreachable]
      try await runFlow(flow(.init(recentServers: [Self.localUrl]), spy: spy), spy, ["setup start"])
      { fromList in
        #expect(await fromList.wait { (try? fromList.has("Not running")) == true })
        try await fromList.tap(fromList.serverRows[0]).check("Starting Omnigent")
      }
      for hostHere in [true, false] {
        let exp = hostHere ? ["setup host \(team)", "connect \(team)"] : ["connect \(team)"]
        try await runFlow(flow(spy: spy), spy, exp) { win in
          try await win.tap(win.wideButtons[1]).fill(0, team).ret().settled()
            .check("Where do you work today?")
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
        let topY = try #require(org.controlFrames.first?.midY)
        let chooser = try #require(org.controlFrames.last { abs($0.midY - topY) < 8 })
        for name in ["Acme Agents", "staging.omnigent.corp.example.com"] {
          try org.pick(name, at: chooser)
          await org.settleTasks()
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
      run(self) { #expect($0.labels.contains { $0.contains(sub) }) }
    }
  }

  @Suite(.serialized)
  struct PhoneRelayScannerTests {
    @Test func relayCameraPairedActionsAndScannerConfirmation() async throws {
      let (srv, one, two) = (
        "https://server.example", "https://one.example.com", "https://two.example.com"
      )
      var (steps, calls, scan): ([String], [String], [String]) = ([], [], [])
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
      await win.settle()
      try await win.act("Bad").check("fully qualified DNS name")
      #expect(scan.isEmpty)
      try await win.act("Good").check("example.local").act("pairing.cancel")
      #expect(scan.isEmpty)
      try await win.act("Good").act("pairing.connect")
      #expect(scan == ["ok"])
    }
  }
#endif
