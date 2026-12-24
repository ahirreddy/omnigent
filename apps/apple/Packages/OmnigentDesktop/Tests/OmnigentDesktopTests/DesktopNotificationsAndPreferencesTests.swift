import AppKit
import Foundation
import ObjectiveC
import Observation
import Synchronization
import Testing
import UserNotifications

@testable import OmnigentDesktop

@Suite("Notification policy and center")
struct NotificationPolicyAndCenterTests {
  let server: ServerOrigin
  let otherServer: ServerOrigin
  let serverURL: URL

  init() throws {
    server = try ServerOrigin(serialized: "https://workspace.example.com")
    otherServer = try ServerOrigin(serialized: "http://localhost:8000")
    serverURL = try url("https://workspace.example.com/ml/omnigents")
  }

  private func event(
    _ kind: DesktopNotificationEvent.Kind = .turnFinished, session: String? = "conv_a",
    actions: NotificationActions? = nil
  ) -> DesktopNotificationEvent {
    DesktopNotificationEvent(
      kind: kind, origin: server, serverURL: serverURL, sessionID: session, title: "Fix the build",
      body: "Agent finished.", actions: actions)
  }

  private func context(active: Bool, viewing: ViewedSession? = nil, servers: Int = 1)
    -> NotificationContext
  { NotificationContext(appIsActive: active, viewing: viewing, activeServerCount: servers) }

  private func delivery(_ decision: NotificationDecision) -> NotificationDelivery? {
    guard case .deliver(let delivery) = decision else { return nil }
    return delivery
  }

  @Test("enforces viewing suppression, per-kind preferences, prefixing, throttling, and payloads")
  @MainActor
  func policyAndPayloads() throws {
    let bg = try #require(
      delivery(NotificationPolicy.decide(event(), context: context(active: false), preferences: NotificationPreferences())))
    #expect(bg.identifier == "https://workspace.example.com/c/conv_a" && bg.requestsAttention && !bg.wantsSound)

    let viewing = ViewedSession(origin: server, sessionID: "conv_a")
    for kind in [DesktopNotificationEvent.Kind.turnFinished, .turnFailed, .elicitation] {
      #expect(
        NotificationPolicy.decide(
          event(kind), context: context(active: true, viewing: viewing),
          preferences: NotificationPreferences()) == .suppress(.viewingSession))
    }
    #expect(
      try #require(
        delivery(
          NotificationPolicy.decide(
            event(), context: context(active: false, viewing: viewing),
            preferences: NotificationPreferences()))
      ).requestsAttention)
    #expect(
      try !#require(
        delivery(
          NotificationPolicy.decide(
            event(), context: context(active: true, viewing: ViewedSession(origin: otherServer, sessionID: "conv_a")),
            preferences: NotificationPreferences()))
      ).requestsAttention)
    let offline = try #require(
      delivery(
        NotificationPolicy.decide(
          event(.runnerOffline(runnerID: "mac-mini"), session: nil),
          context: context(active: true, viewing: viewing), preferences: NotificationPreferences())))
    #expect(offline.identifier == "https://workspace.example.com/runner/mac-mini")

    let off = NotificationPreferences(turnEnded: false, elicitations: false, runnerOffline: false)
    #expect(NotificationPolicy.decide(event(), context: context(active: false), preferences: off) == .suppress(.disabledByUser))
    let multi = try #require(
      delivery(
        NotificationPolicy.decide(
          event(), context: context(active: false, servers: 2),
          preferences: NotificationPreferences(soundEnabled: true))))
    #expect(multi.title == "[workspace.example.com] Fix the build" && multi.wantsSound)

    var throttle = SoundThrottle(interval: 3)
    let start = Date(timeIntervalSinceReferenceDate: 1_000)
    #expect(
      [
        throttle.shouldPlay(key: "a", now: start),
        throttle.shouldPlay(key: "a", now: start.addingTimeInterval(2.9)),
        throttle.shouldPlay(key: "b", now: start.addingTimeInterval(2.9)),
        throttle.shouldPlay(key: "a", now: start.addingTimeInterval(3)),
      ] == [true, false, true, true])

    let actions = NotificationActions(
      categoryIdentifier: "omnigent.approval", identifier: "https://w/d/elic_1",
      context: ["decision_id": "elic_1"])
    let payload = DesktopNotificationCenter.payload(for: event(.elicitation, actions: actions))
    #expect(payload["actionContext"] as? [String: String] == ["decision_id": "elic_1"])
    let key = DesktopNotificationCenter.payloadKey
    #expect(DesktopNotificationCenter.activation(from: [key: payload])?.route == .conversation(sessionID: "conv_a"))
    #expect(DesktopNotificationCenter.activation(from: [key: ["version": 2, "serverURL": "https://a"]]) == nil)
    #expect(DesktopNotificationCenter.activation(from: [key: ["version": 1, "serverURL": "https://a", "sessionID": "a/b"]]) == nil)
  }

  @Test("handles responses, banner suppression, bad URLs, and short-circuits unavailable bundle calls")
  @MainActor
  func centerResponsesAndBundleGuard() async throws {
    var issues: [DesktopIssue] = []
    var activations: [NotificationActivation] = []
    var actions: [NotificationActionResponse] = []
    let center = DesktopNotificationCenter(reportIssue: { issues.append($0) })
    center.onActivate = { activations.append($0) }
    center.onAction = { actions.append($0) }

    let key = DesktopNotificationCenter.payloadKey
    let info: [AnyHashable: Any] = [key: ["version": 1, "serverURL": "https://a.test", "sessionID": "s1"]]
    let actionInfo: [AnyHashable: Any] = [
      key: ["version": 1, "serverURL": "https://a.test", "sessionID": "s1", "actionContext": ["r": "1"]]
    ]
    await center.respond(actionIdentifier: UNNotificationDefaultActionIdentifier, identifier: "n1", userInfo: info, text: nil)
    await center.respond(actionIdentifier: UNNotificationDismissActionIdentifier, identifier: "n2", userInfo: info, text: nil)
    await center.respond(actionIdentifier: "approve", identifier: "n3", userInfo: actionInfo, text: "yes")
    await center.respond(actionIdentifier: UNNotificationDefaultActionIdentifier, identifier: "bad", userInfo: ["x": 1], text: nil)
    await center.respond(actionIdentifier: "approve", identifier: "no-ctx", userInfo: info, text: nil)
    #expect(activations.map(\.route) == [.conversation(sessionID: "s1")])
    #expect(actions.first?.text == "yes" && actions.first?.context == ["r": "1"] && issues.count == 2)

    let aURL = try url("https://a.test")
    let aOrigin = try ServerOrigin(url: aURL)
    let viewed = NotificationActivation(serverURL: aURL, route: .conversation(sessionID: "s1"))
    center.contextProvider = { NotificationContext(appIsActive: true, viewing: ViewedSession(origin: aOrigin, sessionID: "s1"), activeServerCount: 1) }
    #expect(center.presentationOptions(for: viewed).isEmpty)
    #expect(center.presentationOptions(for: NotificationActivation(serverURL: try url("file:///tmp"), route: .home)) == [.banner, .list])

    #expect(!DesktopNotificationCenter.isAvailable)
    #expect(throws: DesktopNotificationError.self) { try center.installAsDelegate() }
    await #expect(throws: DesktopNotificationError.self) { try await center.post(event()) }
    center.preferencesProvider = { NotificationPreferences(turnEnded: false, elicitations: true, runnerOffline: true, soundEnabled: false) }
    guard case .suppress = try await center.post(event()) else {
      Issue.record("expected suppression")
      return
    }
  }
}

#if os(macOS)
  final class FakeNotificationSystem: NotificationSystemCenter {
    weak var delegate: (any UNUserNotificationCenterDelegate)?
    var categories: Set<UNNotificationCategory> = []
    var requests: [UNNotificationRequest] = []
    var removedIdentifiers: [[String]] = []
    var requestedOptions: [UNAuthorizationOptions] = []
    var authorizationAnswer = true
    var authorizationFailure: (any Error)?
    var addFailure: (any Error)?
    var status = UNAuthorizationStatus.notDetermined

    func setNotificationCategories(_ categories: Set<UNNotificationCategory>) { self.categories = categories }
    func requestAuthorization(options: UNAuthorizationOptions) async throws -> Bool {
      await Task.yield()
      requestedOptions.append(options)
      if let authorizationFailure { throw authorizationFailure }
      return authorizationAnswer
    }
    func notificationSettings() async -> UNNotificationSettings {
      await Task.yield()
      // swiftlint:disable:next force_try
      let settings = try! SystemNotificationObjects.make(UNNotificationSettings.self)
      settings.setValue(status.rawValue, forKey: "authorizationStatus")
      return settings
    }
    func add(_ request: UNNotificationRequest) async throws {
      await Task.yield()
      if let addFailure { throw addFailure }
      requests.append(request)
    }
    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) { removedIdentifiers.append(identifiers) }
  }

  enum SystemNotificationObjects {
    private struct NotDecoded: Error {}
    static func make<Object: NSObject & NSCoding>(_ type: Object.Type) throws -> Object {
      let archive = NSKeyedArchiver(requiringSecureCoding: false)
      archive.finishEncoding()
      let coder = try NSKeyedUnarchiver(forReadingFrom: archive.encodedData)
      coder.requiresSecureCoding = false
      guard let object = Object(coder: coder) else { throw NotDecoded() }
      return object
    }
    static func notification(identifier: String, userInfo: [AnyHashable: Any]) throws -> UNNotification {
      let content = UNMutableNotificationContent()
      content.userInfo = userInfo
      let note = try make(UNNotification.self)
      note.setValue(UNNotificationRequest(identifier: identifier, content: content, trigger: nil), forKey: "request")
      return note
    }
    static func response(action: String, notification: UNNotification, typed: String? = nil) throws -> UNNotificationResponse {
      let response = try typed == nil ? make(UNNotificationResponse.self) : make(UNTextInputNotificationResponse.self)
      response.setValue(notification, forKey: "notification")
      response.setValue(action, forKey: "actionIdentifier")
      if let typed { response.setValue(typed, forKey: "userText") }
      return response
    }
    static func ignoredCenter() throws -> UNUserNotificationCenter {
      guard let center = class_createInstance(UNUserNotificationCenter.self, 0) as? UNUserNotificationCenter
      else { throw NotDecoded() }
      return center
    }
  }

  @MainActor
  @Suite("Notification delivery", .serialized)
  struct NotificationDeliveryTests {
    private struct Refused: Error {}
    init() { DesktopSideEffects.reset() }

    @Test("posts with throttled sound/Dock bounce, requests auth, and dispatches delegate callbacks")
    func deliveryAuthAndCallbacks() async throws {
      let system = FakeNotificationSystem()
      let issues = IssueRecorder()
      let center = DesktopNotificationCenter(reportIssue: { issues.issues.append($0) })
      center.systemCenter = { system }
      center.preferencesProvider = { NotificationPreferences(soundEnabled: true) }
      center.soundNameProvider = { "Basso" }

      let server = try url("https://a.test/mount")
      let origin = try ServerOrigin(url: server)
      let actions = NotificationActions(categoryIdentifier: "approval", identifier: "req-1", context: ["r": "1"])
      let event = DesktopNotificationEvent(
        kind: .elicitation, origin: origin, serverURL: server, sessionID: "s1",
        title: "Title", body: "Body", actions: actions)
      _ = try await center.post(event)
      _ = try await center.post(event)
      #expect(
        system.requests.first?.content.categoryIdentifier == "approval"
          && DesktopSideEffects.state.playedSounds == ["Basso"]
          && DesktopSideEffects.state.attentionRequests == 2)

      DesktopSideEffects.reset()
      system.addFailure = Refused()
      await #expect(throws: DesktopNotificationError.self) { try await center.post(event) }
      #expect(DesktopSideEffects.state.playedSounds.isEmpty && DesktopSideEffects.state.attentionRequests == 0)

      system.addFailure = nil
      system.status = .authorized
      #expect(try await center.requestAuthorization())
      #expect(system.requestedOptions == [[.alert, .sound, .badge]] && center.authorization == .authorized)

      try center.installAsDelegate()
      try center.setCategories([UNNotificationCategory(identifier: "approval", actions: [], intentIdentifiers: [])])
      try center.removeDelivered(sessionID: "s1", origin: origin)
      #expect(system.delegate === center && system.categories.count == 1 && system.removedIdentifiers.count == 1)

      var opened: [NotificationActivation] = []
      var answered: [NotificationActionResponse] = []
      center.onActivate = { opened.append($0) }
      center.onAction = { answered.append($0) }
      center.contextProvider = { NotificationContext(appIsActive: true, viewing: ViewedSession(origin: origin, sessionID: "s1"), activeServerCount: 1) }
      let payload = DesktopNotificationCenter.payload(for: event)
      let note = try SystemNotificationObjects.notification(identifier: "n1", userInfo: [DesktopNotificationCenter.payloadKey: payload])
      #expect(await center.userNotificationCenter(try SystemNotificationObjects.ignoredCenter(), willPresent: note).isEmpty)
      await center.userNotificationCenter(
        try SystemNotificationObjects.ignoredCenter(),
        didReceive: try SystemNotificationObjects.response(action: UNNotificationDefaultActionIdentifier, notification: note))
      await center.userNotificationCenter(
        try SystemNotificationObjects.ignoredCenter(),
        didReceive: try SystemNotificationObjects.response(action: "reply", notification: note, typed: "ship it"))
      #expect(opened.map(\.route) == [.conversation(sessionID: "s1")] && answered.map(\.text) == ["ship it"])
    }
  }
#endif

@MainActor
private func managedReader(
  _ values: [String: [String: Any]], forced: Set<String> = [],
  domains: [String] = ManagedPreferences.defaultDomains
) -> (ManagedPreferences, () -> [String]) {
  var calls: [String] = []
  let preferences = ManagedPreferences(
    domains: domains,
    readValue: { key, domain in
      calls.append("\(domain):\(key)")
      return values[domain]?[key]
    },
    readForced: { key, domain in forced.contains("\(domain):\(key)") })
  return (preferences, { calls })
}

@Suite("Managed preferences, desktop preferences, wake monitor, origin, and deferred values")
@MainActor
struct PreferencesAndCoreUtilitiesTests {
  @Test("reads managed servers by precedence, deduplicates, parses display names, and validates flags")
  func managedPreferences() throws {
    let (preferences, calls) = managedReader([
      "ai.omnigent.desktop": [
        "serverUrls": ["omnigent.example.com", "https://workspace.example.com/ml/omnigents?o=123"]
      ]
    ])
    let snapshot = try preferences.servers()
    #expect(snapshot.servers.map(\.url.absoluteString) == ["https://omnigent.example.com/", "https://workspace.example.com/ml/omnigents?o=123"])
    #expect(snapshot.serversDomain == "ai.omnigent.desktop" && calls() == ["ai.omnigent.mac:serverUrls", "ai.omnigent.desktop:serverUrls"])

    let (forced, _) = managedReader(
      ["ai.omnigent.mac": ["serverUrls": ["https://mac.example.com"]], "ai.omnigent.desktop": ["serverUrls": ["https://desktop.example.com"]]],
      forced: ["ai.omnigent.mac:serverUrls"])
    let forcedSnapshot = try forced.servers()
    #expect(forcedSnapshot.servers.map(\.url.absoluteString) == ["https://mac.example.com/"] && forcedSnapshot.serversAreForced)

    #expect(throws: ManagedPreferencesError.notAnArray(domain: "ai.omnigent.mac")) {
      try managedReader(["ai.omnigent.mac": ["serverUrls": "https://mac.example.com"]]).0.servers()
    }
    #expect(ManagedPreferences.domains(forBundleIdentifier: "ai.omnigent.mac.lab") == ["ai.omnigent.mac.lab", "ai.omnigent.mac", "ai.omnigent.desktop"])
    #expect(ManagedPreferences.domains(forBundleIdentifier: "ai.omnigent.mac.appstore", ownDomainOnly: true) == ["ai.omnigent.mac.appstore"])

    let named = try ManagedPreferences.parseServers(
      ["https://workspace.example.com/?o=123&omnigentServerName=%20Team%20A%20", "https://workspace.example.com/other?omnigentServerName=Dropped", "plain.example.com"],
      domain: "d")
    #expect(named.map(\.displayName) == ["Team A", "plain.example.com"])
    #expect(try ManagedPreferences.excludingManaged([url("https://workspace.example.com/old"), url("https://personal.example.com/")], managed: named).map(\.absoluteString) == ["https://personal.example.com/"])

    #expect(throws: ManagedPreferencesError.invalidServer(domain: "d", index: 1, reason: "must use https://")) {
      try ManagedPreferences.parseServers(["https://ok.example.com", "http://bad.example.com"], domain: "d")
    }
    #expect(throws: ManagedPreferencesError.tooManyServers(domain: "d", count: 11)) {
      try ManagedPreferences.parseServers((0...ManagedPreferences.maximumServerCount).map { "host\($0).com" }, domain: "d")
    }
    for bad in ["https://user:pass@example.com", "https://exa mple.com", "https://example.com:99999", "ftp://example.com"] {
      #expect(throws: ManagedServerEntryError.self) { try ManagedPreferences.parseServer(bad) }
    }
  }

  private func freshDefaults() throws -> UserDefaults {
    let suite = "ai.omnigent.desktop.tests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  @Test("desktop and local server preferences persist and skip no-op writes")
  func preferencesPersistence() throws {
    let defaults = try freshDefaults()
    let desktop = DesktopPreferences(defaults: defaults)
    desktop.defaultServerURL = try url("https://ws.example.com/ml/omnigents")
    desktop.notifyRunnerOffline = false
    desktop.soundEnabled = true
    desktop.soundName = "Ping"
    let reloaded = DesktopPreferences(defaults: defaults)
    #expect(
      reloaded.defaultServerURL == (try url("https://ws.example.com/ml/omnigents"))
        && reloaded.notificationPreferences == NotificationPreferences(runnerOffline: false, soundEnabled: true)
        && reloaded.soundName == "Ping")

    let localDefaults = try freshDefaults()
    let local = LocalServerPreferences(defaults: localDefaults)
    let notifications = Mutex(0)
    let observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: localDefaults, queue: nil) { _ in
      notifications.withLock { $0 += 1 }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    local.showsMenuBarExtra = true
    local.port = nil
    #expect(notifications.withLock { $0 } == 0)
    local.showsMenuBarExtra = false
    local.port = 7000
    #expect(notifications.withLock { $0 } == 2 && LocalServerPreferences(defaults: localDefaults).port == 7000)
  }

  @Test("SystemWakeMonitor, ServerOrigin, and DeferredObservedValue preserve core contracts")
  func coreUtilities() async throws {
    let center = NotificationCenter()
    let wake = Notification.Name("test.wake")
    let unlock = Notification.Name("test.unlock")
    let monitor = SystemWakeMonitor(sources: [
      .init(center: center, name: wake, trigger: .systemWake),
      .init(center: center, name: unlock, trigger: .screenUnlock),
    ])
    center.post(name: wake, object: nil)
    center.post(name: unlock, object: nil)
    monitor.stop()
    center.post(name: wake, object: nil)
    var received: [ReconnectTrigger] = []
    for await trigger in monitor.triggers { received.append(trigger) }
    #expect(received == [.systemWake, .screenUnlock])
    #expect(Set(SystemWakeMonitor.Source.system.map(\.trigger)) == [.systemWake, .screenUnlock, .sessionActivated])

    #expect(try ServerOrigin(url: url("HTTPS://Example.COM:443/a")).serialized == "https://example.com")
    #expect(throws: ServerOriginError.credentialsNotAllowed) { try ServerOrigin(url: url("https://user@example.com")) }
    let origin = try ServerOrigin(serialized: "https://example.com:8443/")
    #expect(try JSONDecoder().decode([ServerOrigin].self, from: JSONEncoder().encode([origin])) == [origin])
    #expect(ServerOrigin.inferredScheme(forHost: "localhost") == .http && ServerOrigin.inferredScheme(forHost: "127.0.0.2") == .https)

    let source = FakeMenuBarSessionSource(unreadCount: 0)
    let deferred = DeferredObservedValue { source.unreadCount }
    source.unreadCount = 3
    #expect(deferred.value == 0)
    for _ in 0..<100 where deferred.value != 3 { await Task.yield() }
    #expect(deferred.value == 3)
    let flag = DeferredObservedValue { source.unreadCount > 0 }
    let notified = Mutex(false)
    withObservationTracking { _ = flag.value } onChange: { notified.withLock { $0 = true } }
    source.unreadCount = 5
    for _ in 0..<20 { await Task.yield() }
    #expect(flag.value && !notified.withLock { $0 })
  }
}
