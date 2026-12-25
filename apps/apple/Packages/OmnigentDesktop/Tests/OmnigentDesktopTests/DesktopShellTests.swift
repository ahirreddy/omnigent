#if os(macOS)
  import AppKit
  import Darwin
  import Foundation
  import ObjectiveC
  import OmnigentPlatform
  import OmnigentViewTesting
  import Synchronization
  import Testing
  import UserNotifications

  @testable import OmnigentDesktop

  private final class FakeNotificationSystem: NotificationSystemCenter {
    weak var delegate: (any UNUserNotificationCenterDelegate)?
    var requests: [UNNotificationRequest] = []
    var addFailure: (any Error)?
    var status = UNAuthorizationStatus.notDetermined
    func setNotificationCategories(_ cats: Set<UNNotificationCategory>) {}
    func removeDeliveredNotifications(withIdentifiers ids: [String]) {}
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
      await Task { true }.value
    }
    func notificationSettings() async -> UNNotificationSettings {
      await Task.yield()
      do {
        let obj = try SysNote.make(UNNotificationSettings.self)
        obj.setValue(status.rawValue, forKey: "authorizationStatus")
        return obj
      } catch { preconditionFailure("decode failed: \(error)") }
    }
    func add(_ request: UNNotificationRequest) async throws {
      await Task.yield()
      if let addFailure { throw addFailure }
      requests.append(request)
    }
  }
  private enum SysNote {
    static func make<Obj: NSObject & NSCoding>(_ type: Obj.Type) throws -> Obj {
      let arch = NSKeyedArchiver(requiringSecureCoding: false)
      arch.finishEncoding()
      let coder = try NSKeyedUnarchiver(forReadingFrom: arch.encodedData)
      coder.requiresSecureCoding = false
      return try req(Obj(coder: coder))
    }
    static func resp(_ act: String, _ note: UNNotification, _ txt: String? = nil) throws
      -> UNNotificationResponse
    {
      let obj =
        try txt == nil
        ? make(UNNotificationResponse.self) : make(UNTextInputNotificationResponse.self)
      obj.setValue(note, forKey: "notification")
      obj.setValue(act, forKey: "actionIdentifier")
      if let txt { obj.setValue(txt, forKey: "userText") }
      return obj
    }
  }
  private struct FakeAcknowledger: DeepLinkAcknowledging {
    let reply: Result<Bool, DeepLinkAcknowledgmentError>
    func acknowledge(_ ack: DeepLinkAcknowledgment) async throws(DeepLinkAcknowledgmentError)
      -> Bool
    {
      await Task.yield()
      return try reply.get()
    }
  }
  @MainActor private final class RouterHarness {
    let reg: ServerWindowRegistry
    let rtr: DesktopRouter
    var (issues, opened) = ([] as [DesktopIssue], [] as [ServerWindowID])
    var (consents, remembered) = ([] as [ServerOrigin], [] as [URL])
    var (consentAnswer, winReqs) = (true, 0)
    init(
      ack: Result<Bool, DeepLinkAcknowledgmentError> = .success(true), known: [URL] = [],
      attached: Bool = true
    ) {
      var emit: (@MainActor (DesktopIssue) -> Void)?
      reg = ServerWindowRegistry { emit?($0) }
      rtr = DesktopRouter(
        registry: reg, acknowledger: FakeAcknowledger(reply: ack), reportIssue: { emit?($0) })
      emit = { [weak self] in self?.issues.append($0) }
      (rtr.knownServers, rtr.windowRequestDelay) = ({ known }, .zero)
      rtr.requestWindow = { [weak self] in self?.winReqs += 1 }
      rtr.rememberServer = { [weak self] in self?.remembered.append($0) }
      rtr.confirmUnknownServer = { [weak self] orig in
        guard let self else { return false }
        consents.append(orig)
        return consentAnswer
      }
      if attached { attach() }
    }
    func attach() { rtr.attachWindowOpener { [weak self] in self?.opened.append($0) } }
    func put(_ win: ServerWindowID, ready: Bool = true) {
      reg.update(win, isReady: ready, viewedSessionID: nil, unreadCount: 0)
    }
    func drain() async { await rtr.drainTask?.value }
    func open(_ raw: String) async throws {
      rtr.open([try url(raw)])
      await drain()
    }
  }
  @MainActor private final class FakeHotKeys {
    var (released, occupied) = ([] as [HotKeyChord], Set<HotKeyChord>())
    var actions: [@MainActor () -> Void] = []
    final class Reg: HotKeyRegistration {
      let release: () -> Void
      init(_ release: @escaping () -> Void) { self.release = release }
      func unregister() { release() }
    }
    var registrar: HotKeyRegistrar {
      { chord, action throws(SystemHotKeyError) in
        if self.occupied.contains(chord) { throw .inUse(chord.displayText) }
        self.actions.append(action)
        return Reg { self.released.append(chord) }
      }
    }
  }
  @MainActor @Suite(.serialized) struct DesktopNotificationsAndPreferencesTests {
    private struct Refused: Error {}
    @Test func notificationPolicyAndDelivery() async throws {
      let srv = try ServerOrigin(serialized: "https://ws.example")
      let srvURL = try url("https://ws.example/app")
      let view = ViewedSession(origin: srv, sessionID: "c1")
      func dec(
        _ kind: DesktopNotificationEvent.Kind = .turnFinished, _ sess: String? = "c1",
        active: Bool = false, count: Int = 1, prefs: NotificationPreferences = .init()
      ) -> NotificationDecision {
        NotificationPolicy.decide(
          .init(
            kind: kind, origin: srv, serverURL: srvURL, sessionID: sess, title: "Fix", body: "Done"),
          context: .init(appIsActive: active, viewing: view, activeServerCount: count),
          preferences: prefs)
      }
      func del(_ item: NotificationDecision) throws -> NotificationDelivery {
        try req({ if case .deliver(let val) = item { val } else { nil } }())
      }
      let offPrefs = NotificationPreferences(
        turnEnded: false, elicitations: false, runnerOffline: false)
      let bgItem = try del(dec())
      let offItem = try del(dec(.runnerOffline(runnerID: "mac"), nil, active: true))
      let multi = try del(dec(count: 2, prefs: .init(soundEnabled: true)))
      var throt = SoundThrottle(interval: 3)
      let base = Date(timeIntervalSinceReferenceDate: 1_000)
      let played = [("a", 0.0), ("a", 2.9), ("b", 2.9), ("a", 3.0)].map {
        throt.shouldPlay(key: $0.0, now: base.addingTimeInterval($0.1))
      }
      let noteEvt = DesktopNotificationEvent(
        kind: .elicitation, origin: srv, serverURL: srvURL, sessionID: "c1", title: "Fix",
        body: "Done",
        actions: .init(categoryIdentifier: "app", identifier: "id1", context: ["d": "1"]))
      let pay = DesktopNotificationCenter.payload(for: noteEvt)
      let key = DesktopNotificationCenter.payloadKey
      let actOf = { (raw: [String: Any]) in
        DesktopNotificationCenter.activation(from: [key: raw])?.route
      }
      var issues: [DesktopIssue] = []
      let ctr = DesktopNotificationCenter(reportIssue: { issues.append($0) })
      let defAct = UNNotificationDefaultActionIdentifier
      await ctr.respond(actionIdentifier: defAct, identifier: "bad", userInfo: ["x": 1], text: nil)
      let noDelErr = bad(DesktopNotificationError.self, try ctr.installAsDelegate())
      await #expect(throws: DesktopNotificationError.self) { try await ctr.post(noteEvt) }
      ctr.preferencesProvider = { offPrefs }
      let supDisabled = try await ctr.post(noteEvt) == .suppress(.disabledByUser)
      DesktopSideEffects.reset()
      let sys = FakeNotificationSystem()
      ctr.systemCenter = { sys }
      (ctr.preferencesProvider, ctr.soundNameProvider) = (
        { .init(soundEnabled: true) }, { "Basso" }
      )
      _ = try await ctr.post(noteEvt)
      _ = try await ctr.post(noteEvt)
      let postOK =
        sys.requests.first?.content.categoryIdentifier == "app"
        && DesktopSideEffects.state.sounds == ["Basso"] && DesktopSideEffects.state.attn == 2
      DesktopSideEffects.reset()
      sys.addFailure = Refused()
      await #expect(throws: DesktopNotificationError.self) { try await ctr.post(noteEvt) }
      let failClean = DesktopSideEffects.state.sounds.isEmpty && DesktopSideEffects.state.attn == 0
      (sys.addFailure, sys.status) = (nil, .authorized)
      let auth = try await ctr.requestAuthorization()
      try ctr.installAsDelegate()
      var (opened, replied) = ([] as [NotificationActivation], [] as [NotificationActionResponse])
      (ctr.onActivate, ctr.onAction) = ({ opened.append($0) }, { replied.append($0) })
      ctr.contextProvider = { .init(appIsActive: true, viewing: view, activeServerCount: 1) }
      let content = UNMutableNotificationContent()
      content.userInfo = [key: pay]
      let note = try SysNote.make(UNNotification.self)
      note.setValue(
        UNNotificationRequest(identifier: "n1", content: content, trigger: nil), forKey: "request")
      let ign = try req(
        class_createInstance(UNUserNotificationCenter.self, 0) as? UNUserNotificationCenter)
      let opts = await ctr.userNotificationCenter(ign, willPresent: note)
      await ctr.userNotificationCenter(ign, didReceive: try SysNote.resp(defAct, note))
      await ctr.userNotificationCenter(ign, didReceive: try SysNote.resp("reply", note, "ship"))
      chk(
        [DesktopNotificationEvent.Kind.turnFinished, .turnFailed, .elicitation].allSatisfy {
          dec($0, active: true) == .suppress(.viewingSession)
        }, bgItem.identifier == "https://ws.example/c/c1", bgItem.requestsAttention,
        !bgItem.wantsSound, offItem.identifier == "https://ws.example/runner/mac",
        multi.title == "[ws.example] Fix", dec(prefs: offPrefs) == .suppress(.disabledByUser),
        multi.wantsSound, played == [true, false, true, true],
        pay["actionContext"] as? [String: String] == ["d": "1"],
        actOf(pay) == .conversation(sessionID: "c1"),
        actOf(["version": 2, "serverURL": "https://a"]) == nil,
        actOf(["version": 1, "serverURL": "https://a", "sessionID": "a/b"]) == nil,
        issues.count == 1, !DesktopNotificationCenter.isAvailable, noDelErr, supDisabled, postOK,
        failClean, auth, ctr.authorization == .authorized, sys.delegate === ctr, opts.isEmpty,
        opened.map(\.route) == [.conversation(sessionID: "c1")], replied.first?.text == "ship",
        replied.first?.context == ["d": "1"])
    }
    @Test func preferencesWakeAndDeferred() async throws {
      typealias Prefs = ManagedPreferences
      typealias PrefErr = ManagedPreferencesError
      func reader(_ vals: [String: [String: Any]], forced: Set<String> = []) -> Prefs {
        Prefs(
          domains: Prefs.defaultDomains, readValue: { vals[$1]?[$0] },
          readForced: { forced.contains("\($1):\($0)") })
      }
      let (mac, dsk, key) = ("ai.omnigent.mac", "ai.omnigent.desktop", "serverUrls")
      let fSnap = try reader(
        [mac: [key: ["https://m.example"]], dsk: [key: ["https://d.example"]]],
        forced: ["\(mac):\(key)"]
      ).servers()
      let doms = Prefs.domains(forBundleIdentifier:ownDomainOnly:)
      let parse = Prefs.parseServers(_:domain:)
      let named = try parse(
        [
          "https://a.example/?o=1&omnigentServerName=%20T%20",
          "https://a.example/x?omnigentServerName=D", "b.example",
        ], "d")
      let kept = try Prefs.excludingManaged(
        [url("https://a.example/old"), url("https://p.example/")], managed: named)
      let locDefs = try freshDefaults()
      let loc = LocalServerPreferences(defaults: locDefs)
      let writes = Mutex(0)
      let obs = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: locDefs, queue: nil
      ) { _ in writes.withLock { $0 += 1 } }
      defer { NotificationCenter.default.removeObserver(obs) }
      (loc.showsMenuBarExtra, loc.port) = (true, nil)
      let before = writes.withLock { $0 }
      (loc.showsMenuBarExtra, loc.port) = (false, 7000)
      let (ctr, wake) = (NotificationCenter(), Notification.Name("test.wake"))
      let mon = SystemWakeMonitor(sources: [.init(center: ctr, name: wake, trigger: .systemWake)])
      _ = (ctr.post(name: wake, object: nil), mon.stop(), ctr.post(name: wake, object: nil))
      var seen: [ReconnectTrigger] = []
      for await item in mon.triggers { seen.append(item) }
      let src = FakeMenuBarSessionSource(unreadCount: 0)
      let def = DeferredObservedValue { src.unreadCount }
      src.unreadCount = 3
      let syncVal = def.value
      for _ in 0..<100 where def.value != 3 { await Task.yield() }
      let badURLs = [
        "https://u:p@a.example", "https://a b.example", "https://a.example:99999",
        "ftp://a.example",
      ]
      chk(
        fSnap.servers.map(\.url.absoluteString) == ["https://m.example/"], fSnap.serversAreForced,
        doms("ai.omnigent.mac.lab", false) == ["ai.omnigent.mac.lab", mac, dsk],
        doms("ai.omnigent.mac.appstore", true) == ["ai.omnigent.mac.appstore"],
        named.map(\.displayName) == ["T", "b.example"],
        kept.map(\.absoluteString) == ["https://p.example/"],
        try badURLs.allSatisfy { bad(ManagedServerEntryError.self, try Prefs.parseServer($0)) },
        before == 0, writes.withLock { $0 } == 2,
        LocalServerPreferences(defaults: locDefs).port == 7000, seen == [.systemWake], syncVal == 0,
        def.value == 3,
        Set(SystemWakeMonitor.Source.system.map(\.trigger)) == [
          .systemWake, .screenUnlock, .sessionActivated,
        ])
      #expect(throws: PrefErr.notAnArray(domain: mac)) {
        try reader([mac: [key: "https://m.example"]]).servers()
      }
      #expect(throws: PrefErr.invalidServer(domain: "d", index: 1, reason: "must use https://")) {
        try parse(["https://ok.example", "http://bad.example"], "d")
      }
      #expect(throws: PrefErr.tooManyServers(domain: "d", count: 11)) {
        try parse((0...Prefs.maximumServerCount).map { "h\($0).example" }, "d")
      }
    }
  }
  @Suite @MainActor struct DesktopRouterAndWindowTests {
    private static let tok = String(repeating: "b", count: 64)
    @Test func coldStartRestorationAndWindowRouting() async throws {
      let (conv, loc) = (DeepLinkRoute.conversation, try url("http://localhost:8000"))
      let cold = RouterHarness(known: [loc], attached: false)
      var reqs: [URL?] = []
      cold.rtr.requestWindow = { [rtr = cold.rtr] in reqs.append(rtr.requestedServerURL) }
      try await cold.open("omnigent://localhost:8000/c/c1")
      let awaited = cold.issues.contains {
        if case .awaitingWindowOpener(pending: 1) = $0 { true } else { false }
      }
      await cold.rtr.windowRequest?.value
      let coldWin = ServerWindowID.newWindow(serverURL: loc)
      _ = (cold.put(coldWin, ready: false), cold.attach())
      await cold.drain()
      let known = try url("https://team.example/ws")
      let res = RouterHarness(known: [known], attached: false)
      res.rtr.beginRestoringWindows { [weak res] in res?.opened.append($0) }
      try await res.open("omnigent://team.example/c/c1")
      let restWin = ServerWindowID(serverURL: known)
      _ = (res.put(restWin, ready: false), res.rtr.finishRestoringWindows())
      await res.drain()
      let srv = try url("https://ws.example/app")
      let cur = RouterHarness(known: [srv, try url("https://ws.example/other")])
      let win = ServerWindowID.newWindow(serverURL: srv)
      _ = (cur.put(win), cur.reg.setKey(win.instance, isKey: true))
      try await cur.open("omnigent://ws.example/c/c9")
      let taken = cur.reg.takePendingRoute(for: win.instance)
      _ = await (cur.rtr.openInNewWindow(conv("c10"), onServer: srv), cur.drain())
      let side = try req(cur.opened.last)
      chk(
        awaited, reqs == [loc], cold.rtr.requestedServerURL == nil, cold.opened == [coldWin],
        cold.reg.pendingRoute(for: coldWin.instance) == conv("c1"), res.opened == [restWin],
        res.winReqs == 0, res.issues.isEmpty,
        res.reg.pendingRoute(for: restWin.instance) == conv("c1"), cur.opened == [win, side],
        cur.consents.isEmpty, taken == conv("c9"), side.instance != win.instance,
        side.serverURL == srv, cur.reg.pendingRoute(for: side.instance) == conv("c10"))
    }
    @Test func consentAckErrorsAndSettings() async throws {
      let newOrig = try ServerOrigin(serialized: "https://new.example")
      let newURL = try url("https://new.example")
      for allow in [true, false] {
        let har = RouterHarness()
        har.consentAnswer = allow
        try await har.open("omnigent://new.example/c/c1")
        if allow {
          chk(
            har.consents == [newOrig], har.remembered == [newURL],
            har.opened.map(\.serverURL) == [newURL])
        } else {
          let dec = har.issues.contains { if case .consentDeclined = $0 { true } else { false } }
          chk(dec, har.opened.isEmpty, har.remembered.isEmpty)
        }
      }
      let ackSrv = try url("http://localhost:6767")
      let ackLink = "omnigent://localhost:6767/?desktop_ack=4242:\(Self.tok)"
      for (ans, opens): (Result<Bool, DeepLinkAcknowledgmentError>, Bool) in [
        (.success(true), true), (.success(false), false),
        (.failure(.transport(URLError(.cannotConnectToHost))), false),
      ] {
        let har = RouterHarness(ack: ans, known: [ackSrv])
        try await har.open(ackLink)
        chk((har.opened.count == 1) == opens, opens || !har.issues.isEmpty)
      }
      let known = try [
        url("mailto:x@a.example"), url("https://a.example"), url("https://b.example"),
      ]
      let batch = RouterHarness(known: known)
      batch.rtr.open(.conversation(sessionID: "c3"), onServer: try url("https://ws.example/app"))
      let links = try ["new.example/", "a.example/", "b.example/", "localhost/members"].map {
        try url("omnigent://" + $0)
      }
      _ = (batch.rtr.open(links), batch.rtr.open(.home, onServer: try url("mailto:x@example.com")))
      await batch.drain()
      let hasRej = batch.issues.contains {
        if case .deepLinkRejected(_, .unsupportedPath("/members")) = $0 { true } else { false }
      }
      let hasBad = batch.issues.contains { if case .invalidServerURL = $0 { true } else { false } }
      let set = RouterHarness()
      var shown = [false, false]
      func addPage(_ idx: Int, _ raw: String) throws -> ServerWindowID {
        let id = ServerWindowID.newWindow(serverURL: try url(raw))
        set.put(id)
        set.reg.setSettingsPage(
          for: id.instance,
          WindowSettingsPage(isShown: { shown[idx] }, setShown: { shown[idx] = $0 }))
        return id
      }
      set.rtr.showSettings(toggling: true)
      let waited = set.winReqs == 1 && set.reg.settingsPages.awaitsWindow
      let (first, second) = (try addPage(0, "https://a.test"), try addPage(1, "https://b.test"))
      let autoOpened = shown == [true, false] && !set.reg.settingsPages.awaitsWindow
      _ = (set.reg.setKey(first.instance, isKey: true), set.rtr.showSettings(toggling: true))
      let toggledOff = !shown[0]
      _ = (set.reg.remove(first.instance), set.rtr.showSettings())
      chk(
        batch.opened.compactMap(\.serverURL?.host) == [
          "ws.example", "new.example", "a.example", "b.example",
        ], hasRej, hasBad, waited, autoOpened, toggledOff, shown[1], set.opened.last == second)
    }
    @Test func registryAndModalLoop() async throws {
      let wsWin = try ServerWindowID.newWindow(serverURL: url("https://ws.example/app"))
      let twin = try ServerWindowID.newWindow(serverURL: url("https://WS.example:443/other"))
      let loc = try ServerWindowID.newWindow(serverURL: url("http://localhost:8000"))
      let blank = ServerWindowID.newWindow(serverURL: nil)
      var (issues, totals, shown) = ([] as [String], [] as [Int], [] as [DeepLinkRoute])
      let reg = ServerWindowRegistry { issues.append("\($0)") }
      reg.onUnreadTotalChange = { totals.append($0) }
      func put(
        _ win: ServerWindowID, _ ready: Bool = true, _ sess: String? = nil, _ unread: Int = 0
      ) { reg.update(win, isReady: ready, viewedSessionID: sess, unreadCount: unread) }
      reg.deliver(.register(invite: "t1"), to: loc.instance)
      let preReg = reg.takePendingRoute(for: loc.instance)
      _ = (put(wsWin, false), put(loc, false))
      let postReg = reg.takePendingRoute(for: loc.instance)
      reg.deliver(.conversation(sessionID: "c1"), to: wsWin.instance)
      reg.setRouteHandler(for: wsWin.instance) { shown.append($0) }
      _ = (put(wsWin, true, "c1", 3), reg.deliver(.home, to: wsWin.instance))
      _ = (put(twin, true, nil, 4), put(loc, true, "c2", 2))
      let midUnread = reg.unreadTotal
      _ = (reg.remove(twin.instance), put(wsWin, true, "c1", -1))
      let bound = try blank.rebound(to: url("http://localhost:8000"))
      let ftp = try ServerWindowID.newWindow(serverURL: url("ftp://files.example"))
      _ = (put(bound), put(ftp, true, nil, 1))
      let dec = try JSONDecoder().decode(
        [ServerWindowID].self, from: JSONEncoder().encode([wsWin, blank]))
      _ = (reg.setKey(wsWin.instance, isKey: true), reg.setKey(loc.instance, isKey: true))
      reg.setKey(wsWin.instance, isKey: false)
      let ctx = reg.notificationContext(appIsActive: true)
      let locOrig = try ServerOrigin(serialized: "http://localhost:8000")
      reg.remove(loc.instance)
      final class Flag { var isSet = false }
      func runsTask() -> Bool {
        let flag = Flag()
        Task { @MainActor in flag.isSet = true }
        let end = Date().addingTimeInterval(2)
        while !flag.isSet, Date() < end {
          RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        return flag.isSet
      }
      let loop = runsTask
      let ranInModal = await ModalLoop.run { loop() }
      chk(
        preReg == nil, postReg == .register(invite: "t1"), midUnread == 6,
        shown == [.conversation(sessionID: "c1"), .home], reg.unreadTotal == 2,
        totals == [3, 4, 6, 5, 2], dec == [wsWin, blank], issues.count == 1,
        reg.entry(blank.instance)?.id == bound, reg.entry(ftp.instance)?.isReady == false,
        reg.keyWindow == nil, ctx.activeServerCount == 2,
        ctx.viewing == ViewedSession(origin: locOrig, sessionID: "c2"), !runsTask(), ranInModal)
    }
  }
  @MainActor @Suite(.serialized) struct DesktopShellTests {
    init() { DesktopSideEffects.reset() }
    private final class MinimizedWindow: NSWindow {
      var restoreRequests = 0
      override var isMiniaturized: Bool { restoreRequests == 0 }
      override func deminiaturize(_ sender: Any?) { restoreRequests += 1 }
    }
    @Test func controllerAndWiring() async throws {
      let (fix, app) = (try DesktopFixture(), NSApplication.shared)
      var (asked, opened) = ([] as [URL], [] as [ServerWindowID])
      fix.desktop.confirmOpenLocalServer = {
        asked.append($0.url)
        return true
      }
      fix.desktop.router.confirmUnknownServer = { _ in true }
      fix.desktop.router.attachWindowOpener { opened.append($0) }
      let srv = try await fix.local.startReady(6767, trigger: .user)
      await waitUntil(.seconds(2)) { !opened.isEmpty }
      let offeredUser = asked == [srv] && opened.map(\.serverURL) == [srv]
      _ = await (fix.mgr.stopOwnedProcesses(), asked.removeAll())
      _ = await (fix.local.run.script(announces(6767)), fix.mgr.startServer(trigger: .launch))
      _ = await (Task.yield(), fix.mgr.stopOwnedProcesses())
      var badEnd = try req(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      badEnd.url = try url("file:///tmp/server")
      await fix.desktop.offerWindow(on: badEnd)
      let badURL = fix.issues.contains { if case .invalidServerURL = $0 { true } else { false } }
      let tgt = try url("https://a.test")
      let win = ServerWindowID.newWindow(serverURL: tgt)
      fix.desktop.registry.update(win, isReady: true, viewedSessionID: nil, unreadCount: 4)
      let badge = app.dockTile.badgeLabel
      _ = (fix.desktop.registry.remove(win.instance), opened.removeAll())
      fix.desktop.notifications.onActivate(
        .init(serverURL: tgt, route: .conversation(sessionID: "s1")))
      await fix.desktop.router.drainTask?.value
      (fix.desktop.preferences.notifyTurnEnded, fix.desktop.preferences.soundName) = (false, "Tink")
      let end = try req(LocalServerEndpoint(port: 6767, pid: nil, manifest: nil))
      let newOrig = try ServerOrigin(url: try url("https://new.test"))
      let firstBtn =
        await LocalServerReadyAlert.confirm(end) && !DeepLinkConsentAlert.confirm(newOrig)
      SystemSideEffects.answer(alert: .alertSecondButtonReturn)
      let secondBtn =
        await !LocalServerReadyAlert.confirm(end) && DeepLinkConsentAlert.confirm(newOrig)
      let hostOK = await HostModeConfirmation.confirm(serverURL: try url("https://team.test"))
      let sbox = LocalServerCapability.detect(environment: ["APP_SANDBOX_CONTAINER_ID": "x"])
      chk(
        offeredUser, asked.isEmpty, badURL, badge == "4", app.dockTile.badgeLabel == nil,
        opened.map(\.serverURL) == [tgt],
        !fix.desktop.notifications.preferencesProvider().turnEnded,
        fix.desktop.notifications.soundNameProvider() == "Tink", firstBtn, secondBtn, hostOK,
        sbox == .unavailable(.appSandbox), !sbox.isAvailable,
        LocalServerCapability.detect(environment: [:]) == .available)
    }
    @Test func appDelegateLifecycle() async throws {
      let (fix, app) = (try DesktopFixture(), NSApplication.shared)
      fix.desktop.localServerPreferences.startOnLaunch = true
      try await fix.local.startReady(6767, trigger: nil)
      let del = OmnigentDesktopAppDelegate(desktop: fix.desktop)
      let note = Notification(name: .init("launch"))
      del.applicationWillFinishLaunching(note)
      let noteErr = fix.issues.contains { if case .notificationFailed = $0 { true } else { false } }
      del.applicationDidFinishLaunching(note)
      await waitUntil(.seconds(2)) { fix.mgr.server.endpoint != nil }
      var opened: [ServerWindowID] = []
      fix.desktop.router.confirmUnknownServer = { _ in true }
      fix.desktop.router.attachWindowOpener { opened.append($0) }
      del.application(app, open: [try url("omnigent://open?server=https://a.test")])
      await fix.desktop.router.drainTask?.value
      let term1 = del.applicationShouldTerminate(app)
      await waitUntil(.seconds(2)) { !DesktopSideEffects.state.terms.isEmpty }
      let win = MinimizedWindow()
      win.isReleasedWhenClosed = false
      defer { win.close() }
      let id = ServerWindowID.newWindow(serverURL: nil)
      fix.desktop.registry.attach(win, to: id.instance)
      fix.desktop.registry.setKey(id.instance, isKey: true)
      let noReopen = !del.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
      let reopened = del.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true)
      chk(
        noteErr, opened.count == 1, term1 == .terminateLater,
        DesktopSideEffects.state.terms == [true], fix.mgr.server.endpoint == nil,
        del.applicationShouldTerminate(app) == .terminateNow, noReopen, win.restoreRequests == 1,
        reopened)
    }
    @Test func hotKeysPanelAndFind() throws {
      let custom = try req(HotKeyChord(keyCode: 49, flags: [.control, .option], characters: " "))
      let (store, keys) = (try freshDefaults("floating-panel"), FakeHotKeys())
      var presses = 0
      let cut = FloatingPanelShortcut(
        defaults: store, reportIssue: { _ in }, register: keys.registrar)
      (cut.onPress, cut.isAvailable) = ({ presses += 1 }, true)
      keys.actions.first?()
      cut.setting = .chord(custom)
      let savedCustom = FloatingPanelShortcut.load(store).setting
      (cut.setting, cut.isAvailable) = (.off, false)
      let cKeys = FakeHotKeys()
      cKeys.occupied = [
        .newAgentPanelDefault,
        .init(keyCode: 49, modifiers: [.control, .option, .shift], keyName: "Space"),
      ]
      var cIssues = 0
      let conflict = FloatingPanelShortcut(
        defaults: try freshDefaults("floating-panel"), reportIssue: { _ in cIssues += 1 },
        register: cKeys.registrar)
      conflict.isAvailable = true
      let (next, prob) = (try req(conflict.suggestion), conflict.problem)
      conflict.setting = .chord(next)
      typealias Panel = FloatingPanelController
      let pnl = NSPanel()
      let orig = Panel.origin(
        size: CGSize(width: 680, height: 200), in: CGRect(x: 0, y: 0, width: 1440, height: 900))
      let view = NSTextView()
      view.string = "  first needle  \nsecond line"
      let emptySeed = FindMenu.seedsFind(from: view)
      view.setSelectedRange(NSRange(location: 0, length: 16))
      let okSeed =
        FindMenu.seedsFind(from: view) && FindMenu.selection(from: view) == "first needle"
      view.setSelectedRange(NSRange(location: 0, length: 20))
      let multiSeed = FindMenu.seedsFind(from: view)
      view.isFieldEditor = true
      view.setSelectedRange(NSRange(location: 0, length: 5))
      chk(
        HotKeyChord.newAgentPanelDefault.displayText == "⇧⌘Space", custom.displayText == "⌃⌥Space",
        HotKeyChord(keyCode: 40, flags: [.shift], characters: "k") == nil, presses == 1,
        keys.released == [.newAgentPanelDefault, custom], cut.activeChord == nil,
        savedCustom == .chord(custom), FloatingPanelShortcut.load(store).setting == .off,
        prob == "Another app already uses ⇧⌘Space.", cIssues == 1, next.keyName == "K",
        conflict.activeChord == next, conflict.problem == nil, orig == CGPoint(x: 380, y: 520),
        !Panel.hidesFor(pnl, panel: pnl), Panel.hidesFor(NSWindow(), panel: pnl),
        !Panel.hidesFor(NSOpenPanel(), panel: pnl), Panel.isBareEscape(keyCode: 53, modifiers: []),
        !Panel.isBareEscape(keyCode: 53, modifiers: .command), !emptySeed, okSeed, !multiSeed,
        !FindMenu.seedsFind(from: view), !FindMenu.seedsFind(from: nil))
    }
  }
#endif
