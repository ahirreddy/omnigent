import AppKit
import Foundation
import ObjectiveC
import Observation
import Synchronization
import Testing
import UserNotifications

@testable import OmnigentDesktop

#if os(macOS)
  private final class FakeNotificationSystem: NotificationSystemCenter {
    weak var delegate: (any UNUserNotificationCenterDelegate)?
    var requests: [UNNotificationRequest] = []
    var addFailure: (any Error)?
    var status = UNAuthorizationStatus.notDetermined
    func setNotificationCategories(_ cats: Set<UNNotificationCategory>) {}
    func removeDeliveredNotifications(withIdentifiers ids: [String]) {}
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
      await Task.yield()
      return true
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
    private struct NotDecoded: Error {}
    static func make<Obj: NSObject & NSCoding>(_ type: Obj.Type) throws -> Obj {
      let arch = NSKeyedArchiver(requiringSecureCoding: false)
      arch.finishEncoding()
      let coder = try NSKeyedUnarchiver(forReadingFrom: arch.encodedData)
      coder.requiresSecureCoding = false
      guard let obj = Obj(coder: coder) else { throw NotDecoded() }
      return obj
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
#endif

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
      try #require({ if case .deliver(let val) = item { val } else { nil } }())
    }
    for kind in [DesktopNotificationEvent.Kind.turnFinished, .turnFailed, .elicitation] {
      #expect(dec(kind, active: true) == .suppress(.viewingSession))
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
    #expect(bgItem.identifier == "https://ws.example/c/c1" && bgItem.requestsAttention)
    #expect(!bgItem.wantsSound && offItem.identifier == "https://ws.example/runner/mac")
    #expect(dec(prefs: offPrefs) == .suppress(.disabledByUser) && multi.title == "[ws.example] Fix")
    #expect(multi.wantsSound && played == [true, false, true, true])
    let noteEvt = DesktopNotificationEvent(
      kind: .elicitation, origin: srv, serverURL: srvURL, sessionID: "c1", title: "Fix",
      body: "Done",
      actions: .init(categoryIdentifier: "app", identifier: "id1", context: ["d": "1"]))
    let pay = DesktopNotificationCenter.payload(for: noteEvt)
    let key = DesktopNotificationCenter.payloadKey
    let actOf: ([String: Any]) -> DeepLinkRoute? = {
      DesktopNotificationCenter.activation(from: [key: $0])?.route
    }
    #expect(pay["actionContext"] as? [String: String] == ["d": "1"])
    #expect(actOf(pay) == .conversation(sessionID: "c1"))
    #expect(actOf(["version": 2, "serverURL": "https://a"]) == nil)
    #expect(actOf(["version": 1, "serverURL": "https://a", "sessionID": "a/b"]) == nil)
    var issues: [DesktopIssue] = []
    let ctr = DesktopNotificationCenter(reportIssue: { issues.append($0) })
    let defAct = UNNotificationDefaultActionIdentifier
    await ctr.respond(actionIdentifier: defAct, identifier: "bad", userInfo: ["x": 1], text: nil)
    #expect(issues.count == 1 && !DesktopNotificationCenter.isAvailable)
    #expect(throws: DesktopNotificationError.self) { try ctr.installAsDelegate() }
    await #expect(throws: DesktopNotificationError.self) { try await ctr.post(noteEvt) }
    ctr.preferencesProvider = { offPrefs }
    let sup = try await ctr.post(noteEvt)
    let isSup = if case .suppress = sup { true } else { false }
    #expect(isSup)
    #if os(macOS)
      DesktopSideEffects.reset()
      let sys = FakeNotificationSystem()
      ctr.systemCenter = { sys }
      ctr.preferencesProvider = { .init(soundEnabled: true) }
      ctr.soundNameProvider = { "Basso" }
      _ = try await ctr.post(noteEvt)
      _ = try await ctr.post(noteEvt)
      #expect(sys.requests.first?.content.categoryIdentifier == "app")
      #expect(DesktopSideEffects.state.playedSounds == ["Basso"])
      #expect(DesktopSideEffects.state.attentionRequests == 2)
      DesktopSideEffects.reset()
      sys.addFailure = Refused()
      await #expect(throws: DesktopNotificationError.self) { try await ctr.post(noteEvt) }
      #expect(DesktopSideEffects.state.playedSounds.isEmpty)
      #expect(DesktopSideEffects.state.attentionRequests == 0)
      (sys.addFailure, sys.status) = (nil, .authorized)
      let auth = try await ctr.requestAuthorization()
      try ctr.installAsDelegate()
      var opened: [NotificationActivation] = []
      var replied: [NotificationActionResponse] = []
      (ctr.onActivate, ctr.onAction) = ({ opened.append($0) }, { replied.append($0) })
      ctr.contextProvider = { .init(appIsActive: true, viewing: view, activeServerCount: 1) }
      let content = UNMutableNotificationContent()
      content.userInfo = [key: pay]
      let note = try SysNote.make(UNNotification.self)
      note.setValue(
        UNNotificationRequest(identifier: "n1", content: content, trigger: nil), forKey: "request")
      let ign = try #require(
        class_createInstance(UNUserNotificationCenter.self, 0) as? UNUserNotificationCenter)
      let opts = await ctr.userNotificationCenter(ign, willPresent: note)
      await ctr.userNotificationCenter(ign, didReceive: try SysNote.resp(defAct, note))
      await ctr.userNotificationCenter(ign, didReceive: try SysNote.resp("reply", note, "ship"))
      #expect(auth && ctr.authorization == .authorized && sys.delegate === ctr && opts.isEmpty)
      #expect(opened.map(\.route) == [.conversation(sessionID: "c1")])
      #expect(replied.first?.text == "ship" && replied.first?.context == ["d": "1"])
    #endif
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
    #expect(fSnap.servers.map(\.url.absoluteString) == ["https://m.example/"])
    #expect(fSnap.serversAreForced)
    #expect(throws: PrefErr.notAnArray(domain: mac)) {
      try reader([mac: [key: "https://m.example"]]).servers()
    }
    let doms = Prefs.domains(forBundleIdentifier:ownDomainOnly:)
    #expect(doms("ai.omnigent.mac.lab", false) == ["ai.omnigent.mac.lab", mac, dsk])
    #expect(doms("ai.omnigent.mac.appstore", true) == ["ai.omnigent.mac.appstore"])
    let parse = Prefs.parseServers(_:domain:)
    let named = try parse(
      [
        "https://a.example/?o=1&omnigentServerName=%20T%20",
        "https://a.example/x?omnigentServerName=D", "b.example",
      ], "d")
    let kept = try Prefs.excludingManaged(
      [url("https://a.example/old"), url("https://p.example/")], managed: named)
    #expect(named.map(\.displayName) == ["T", "b.example"])
    #expect(kept.map(\.absoluteString) == ["https://p.example/"])
    #expect(throws: PrefErr.invalidServer(domain: "d", index: 1, reason: "must use https://")) {
      try parse(["https://ok.example", "http://bad.example"], "d")
    }
    #expect(throws: PrefErr.tooManyServers(domain: "d", count: 11)) {
      try parse((0...Prefs.maximumServerCount).map { "h\($0).example" }, "d")
    }
    for bad in [
      "https://u:p@a.example", "https://a b.example", "https://a.example:99999", "ftp://a.example",
    ] { #expect(throws: ManagedServerEntryError.self) { try Prefs.parseServer(bad) } }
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
    #expect(before == 0 && writes.withLock { $0 } == 2)
    #expect(LocalServerPreferences(defaults: locDefs).port == 7000)
    let ctr = NotificationCenter()
    let wake = Notification.Name("test.wake")
    let mon = SystemWakeMonitor(sources: [.init(center: ctr, name: wake, trigger: .systemWake)])
    ctr.post(name: wake, object: nil)
    mon.stop()
    ctr.post(name: wake, object: nil)
    var seen: [ReconnectTrigger] = []
    for await item in mon.triggers { seen.append(item) }
    let src = FakeMenuBarSessionSource(unreadCount: 0)
    let def = DeferredObservedValue { src.unreadCount }
    src.unreadCount = 3
    let syncVal = def.value
    for _ in 0..<100 where def.value != 3 { await Task.yield() }
    #expect(seen == [.systemWake] && syncVal == 0 && def.value == 3)
    #expect(
      Set(SystemWakeMonitor.Source.system.map(\.trigger)) == [
        .systemWake, .screenUnlock, .sessionActivated,
      ])
  }
}
