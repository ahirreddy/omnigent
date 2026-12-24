import AppKit
import Foundation
import Testing

@testable import OmnigentDesktop

private struct FakeAcknowledger: DeepLinkAcknowledging {
  enum Answer: Sendable { case accept, decline, fail }
  let answer: Answer

  func acknowledge(_ acknowledgment: DeepLinkAcknowledgment)
    async throws(DeepLinkAcknowledgmentError) -> Bool
  {
    await Task.yield()
    switch answer {
    case .accept: return true
    case .decline: return false
    case .fail: throw .transport(URLError(.cannotConnectToHost))
    }
  }
}

@MainActor
private final class IssueLog {
  var issues: [DesktopIssue] = []
}

@MainActor
private final class RouterHarness {
  let registry: ServerWindowRegistry
  let router: DesktopRouter
  var opened: [ServerWindowID] = []
  private let log = IssueLog()
  var consentRequests: [ServerOrigin] = []
  var consentAnswer = true
  var remembered: [URL] = []
  var windowRequests = 0

  init(acknowledger: FakeAcknowledger.Answer = .accept, known: [URL] = []) {
    let log = log
    registry = ServerWindowRegistry { log.issues.append($0) }
    router = DesktopRouter(
      registry: registry, acknowledger: FakeAcknowledger(answer: acknowledger),
      reportIssue: { log.issues.append($0) })
    router.knownServers = { known }
    router.windowRequestDelay = .zero
    router.requestWindow = { [weak self] in self?.windowRequests += 1 }
    router.rememberServer = { [weak self] in self?.remembered.append($0) }
    router.confirmUnknownServer = { [weak self] origin in
      guard let self else { return false }
      consentRequests.append(origin)
      return consentAnswer
    }
  }

  var issues: [DesktopIssue] { log.issues }

  func attach() {
    router.attachWindowOpener { [weak self] in self?.opened.append($0) }
  }

  func open(_ raw: String) async throws {
    router.open([try url(raw)])
    await router.drainTask?.value
  }
}

@Suite("Desktop router")
@MainActor
struct DesktopRouterTests {
  static let token = String(repeating: "b", count: 64)

  @Test("queues cold-start links, requests a window, and delivers once a window attaches")
  func coldStartAndRestoration() async throws {
    let server = try url("http://localhost:8000")
    let harness = RouterHarness(known: [server])
    var requestedServers: [URL?] = []
    harness.router.requestWindow = { [router = harness.router] in
      requestedServers.append(router.requestedServerURL)
    }
    try await harness.open("omnigent://localhost:8000/c/c1")
    #expect(harness.opened.isEmpty)
    guard case .awaitingWindowOpener(pending: 1) = harness.issues.first else {
      Issue.record("expected awaitingWindowOpener, got \(harness.issues)")
      return
    }
    await harness.router.windowRequest?.value
    #expect(requestedServers == [server] && harness.router.requestedServerURL == nil)

    let window = ServerWindowID.newWindow(serverURL: server)
    harness.registry.update(window, isReady: false, viewedSessionID: nil, unreadCount: 0)
    harness.attach()
    await harness.router.drainTask?.value
    #expect(harness.opened == [window])
    #expect(harness.registry.pendingRoute(for: window.instance) == .conversation(sessionID: "c1"))

    let known = try url("https://team.example.com/workspace")
    let restoredHarness = RouterHarness(known: [known])
    restoredHarness.router.beginRestoringWindows { [weak restoredHarness] in
      restoredHarness?.opened.append($0)
    }
    try await restoredHarness.open("omnigent://team.example.com/c/c1")
    #expect(restoredHarness.router.windowRequest == nil && restoredHarness.opened.isEmpty)
    let restored = ServerWindowID(serverURL: known)
    restoredHarness.registry.update(restored, isReady: false, viewedSessionID: nil, unreadCount: 0)
    restoredHarness.router.finishRestoringWindows()
    await restoredHarness.router.drainTask?.value
    #expect(restoredHarness.opened == [restored])
    #expect(
      restoredHarness.registry.pendingRoute(for: restored.instance)
        == .conversation(sessionID: "c1"))
    #expect(restoredHarness.windowRequests == 0 && restoredHarness.issues.isEmpty)
  }

  @Test("routes into an existing window, opens beside it when requested, and preserves known mount")
  func existingNewAndKnownWindows() async throws {
    let server = try url("https://ws.example.com/ml/omnigents")
    let harness = RouterHarness(known: [server, try url("https://ws.example.com/other")])
    let window = ServerWindowID.newWindow(serverURL: server)
    harness.registry.update(window, isReady: true, viewedSessionID: nil, unreadCount: 0)
    harness.registry.setKey(window.instance, isKey: true)
    harness.attach()

    try await harness.open("omnigent://ws.example.com/c/c9")
    #expect(harness.opened == [window] && harness.consentRequests.isEmpty)
    #expect(
      harness.registry.takePendingRoute(for: window.instance) == .conversation(sessionID: "c9"))

    harness.router.openInNewWindow(.conversation(sessionID: "c10"), onServer: server)
    await harness.router.drainTask?.value
    let beside = try #require(harness.opened.last)
    #expect(beside.instance != window.instance && beside.serverURL == server)
    #expect(harness.registry.pendingRoute(for: beside.instance) == .conversation(sessionID: "c10"))
    #expect(harness.registry.pendingRoute(for: window.instance) == nil)

    let fresh = RouterHarness(known: [server, try url("https://ws.example.com/other")])
    fresh.attach()
    try await fresh.open("omnigent://ws.example.com/")
    #expect(fresh.opened.map(\.serverURL) == [server] && fresh.consentRequests.isEmpty)
  }

  @Test("enforces consent for unknown servers and CLI acknowledgment before opening")
  func consentAndAcknowledgment() async throws {
    let accepted = RouterHarness()
    accepted.attach()
    try await accepted.open("omnigent://new.example.com/c/c1")
    #expect(accepted.consentRequests == [try ServerOrigin(serialized: "https://new.example.com")])
    #expect(accepted.remembered == [try url("https://new.example.com")])
    #expect(accepted.opened.map(\.serverURL) == [try url("https://new.example.com")])

    let declined = RouterHarness()
    declined.consentAnswer = false
    declined.attach()
    try await declined.open("omnigent://new.example.com/c/c1")
    #expect(declined.opened.isEmpty && declined.remembered.isEmpty)
    guard case .consentDeclined = declined.issues.last else {
      Issue.record("expected consentDeclined, got \(declined.issues)")
      return
    }

    let ackOK = RouterHarness(acknowledger: .accept, known: [try url("http://localhost:6767")])
    ackOK.attach()
    try await ackOK.open("omnigent://localhost:6767/?desktop_ack=4242:\(Self.token)")
    #expect(ackOK.opened.count == 1)

    for answer in [FakeAcknowledger.Answer.decline, .fail] {
      let harness = RouterHarness(acknowledger: answer, known: [try url("http://localhost:6767")])
      harness.attach()
      try await harness.open("omnigent://localhost:6767/?desktop_ack=4242:\(Self.token)")
      #expect(harness.opened.isEmpty)
      switch (answer, harness.issues.last) {
      case (.decline, .acknowledgmentDeclined), (.fail, .acknowledgmentFailed): break
      default: Issue.record("unexpected issues \(harness.issues) for \(answer)")
      }
    }
  }

  @Test("handles trusted routes, serializes batches, and reports invalid links and missing targets")
  func trustedSerializedAndErrors() async throws {
    let harness = RouterHarness(known: [
      try url("mailto:x@example.com"), try url("https://a.example.com"),
      try url("https://b.example.com"),
    ])
    harness.attach()
    let trusted = try url("https://ws.example.com/ml/omnigents")
    harness.router.open(.conversation(sessionID: "c3"), onServer: trusted)
    harness.router.open([
      try url("omnigent://new.example.com/"), try url("omnigent://a.example.com/"),
      try url("omnigent://b.example.com/"), try url("omnigent://localhost/members"),
    ])
    harness.router.open(.home, onServer: try url("mailto:someone@example.com"))
    await harness.router.drainTask?.value

    #expect(
      harness.opened.compactMap(\.serverURL?.host) == [
        "ws.example.com", "new.example.com", "a.example.com", "b.example.com",
      ])
    #expect(
      harness.issues.contains {
        if case .deepLinkRejected(_, .unsupportedPath("/members")) = $0 { return true }
        return false
      })
    #expect(
      harness.issues.contains {
        if case .invalidServerURL = $0 { return true }
        return false
      })

    let origin = try ServerOrigin(url: try url("https://ws.example.com"))
    let missingCases: [(DeepLinkStrategy<UUID>, String)] = [
      (.navigate(UUID()), "closed while routing"),
      (.navigateWhenReady(UUID()), "closed while routing"),
      (.openKnownServer, "no known URL"),
      (.requireConsent, "Foundation rejected"),
    ]
    for (strategy, expected) in missingCases {
      let missing = RouterHarness()
      missing.attach()
      await missing.router.follow(
        strategy, route: .conversation(sessionID: "c1"), origin: origin, originURL: nil, known: [:])
      guard case .routingFailed(let reason) = missing.issues.first else {
        Issue.record("expected routingFailed, got \(missing.issues)")
        continue
      }
      #expect(missing.opened.isEmpty && reason.contains(expected))
    }
  }

  @Test("Settings routing targets explicit, key, last-key, or newly requested windows")
  func settingsRouting() throws {
    @MainActor final class PageState {
      var isShown = false
      var page: WindowSettingsPage {
        WindowSettingsPage(isShown: { self.isShown }, setShown: { self.isShown = $0 })
      }
    }
    let harness = RouterHarness()
    harness.attach()
    func addWindow(_ raw: String) throws -> (ServerWindowID, PageState) {
      let id = ServerWindowID.newWindow(serverURL: try url(raw))
      let state = PageState()
      harness.registry.update(id, isReady: true, viewedSessionID: nil, unreadCount: 0)
      harness.registry.setSettingsPage(for: id.instance, state.page)
      return (id, state)
    }

    harness.router.showSettings(toggling: true)
    #expect(harness.windowRequests == 1 && harness.registry.settingsPages.awaitsWindow)
    let (first, firstState) = try addWindow("https://a.test")
    #expect(firstState.isShown && !harness.registry.settingsPages.awaitsWindow)
    let (second, secondState) = try addWindow("https://b.test")
    #expect(!secondState.isShown)

    harness.router.showSettings(in: first.instance)
    #expect(firstState.isShown && harness.opened.last == first)
    harness.registry.setKey(first.instance, isKey: true)
    harness.router.showSettings(toggling: true)
    #expect(!firstState.isShown)
    harness.registry.setKey(first.instance, isKey: false)
    harness.router.showSettings()
    #expect(firstState.isShown && harness.opened.last == first)
    harness.router.showSettings()
    #expect(firstState.isShown, "non-toggling show never hides")

    harness.registry.remove(first.instance)
    harness.router.showSettings()
    #expect(secondState.isShown && harness.opened.last == second)
  }
}

@Suite("Server window registry")
@MainActor
struct ServerWindowRegistryTests {
  let workspace: ServerWindowID
  let workspaceTwin: ServerWindowID
  let local: ServerWindowID
  let connectScreen = ServerWindowID.newWindow(serverURL: nil)

  init() throws {
    workspace = try .newWindow(serverURL: url("https://workspace.example.com/ml/omnigents"))
    workspaceTwin = try .newWindow(serverURL: url("https://WORKSPACE.example.com:443/other"))
    local = try .newWindow(serverURL: url("http://localhost:8000"))
  }

  @Test("tracks windows in order, rebinds identity, validates URLs, and round-trips Codable")
  func lifecycleAndCodable() throws {
    var issues: [String] = []
    let registry = ServerWindowRegistry { issues.append("\($0)") }
    registry.update(workspace, isReady: false, viewedSessionID: nil, unreadCount: 0)
    registry.update(local, isReady: true, viewedSessionID: nil, unreadCount: 0)
    registry.update(workspace, isReady: true, viewedSessionID: "c1", unreadCount: 0)
    #expect(registry.entries.map(\.id) == [workspace, local])
    #expect(registry.entry(workspace.instance)?.viewedSessionID == "c1")

    registry.update(connectScreen, isReady: false, viewedSessionID: nil, unreadCount: 0)
    let bound = try connectScreen.rebound(to: url("http://localhost:8000"))
    registry.update(bound, isReady: true, viewedSessionID: nil, unreadCount: 0)
    #expect(registry.entry(connectScreen.instance)?.id == bound)

    let ftp = try ServerWindowID.newWindow(serverURL: url("ftp://files.example.com"))
    registry.update(ftp, isReady: true, viewedSessionID: nil, unreadCount: 1)
    #expect(registry.entry(ftp.instance)?.isReady == false && issues.count == 1)

    let data = try JSONEncoder().encode([workspace, connectScreen])
    #expect(
      try JSONDecoder().decode([ServerWindowID].self, from: data) == [workspace, connectScreen])
  }

  @Test("deduplicates unread counts per origin and sums across active servers")
  func unreadTotal() {
    let registry = ServerWindowRegistry()
    var published: [Int] = []
    registry.onUnreadTotalChange = { published.append($0) }
    registry.update(workspace, isReady: true, viewedSessionID: nil, unreadCount: 3)
    registry.update(workspaceTwin, isReady: true, viewedSessionID: nil, unreadCount: 4)
    registry.update(local, isReady: true, viewedSessionID: nil, unreadCount: 2)
    registry.update(connectScreen, isReady: false, viewedSessionID: nil, unreadCount: 9)
    #expect(registry.unreadTotal == 6)
    registry.remove(workspaceTwin.instance)
    #expect(registry.unreadTotal == 5)
    registry.update(workspace, isReady: true, viewedSessionID: nil, unreadCount: -1)
    #expect(registry.unreadTotal == 2)
    #expect(published == [3, 4, 6, 5, 2])
  }

  @Test("delivers routes when ready, delivers invites before sign-in, and cleans up on removal")
  func routesAndHandlers() {
    let registry = ServerWindowRegistry()
    registry.deliver(.register(invite: "t1"), to: local.instance)
    #expect(registry.takePendingRoute(for: local.instance) == nil)
    registry.update(local, isReady: false, viewedSessionID: nil, unreadCount: 0)
    #expect(registry.takePendingRoute(for: local.instance) == .register(invite: "t1"))

    var shown: [DeepLinkRoute] = []
    registry.deliver(.conversation(sessionID: "c1"), to: workspace.instance)
    registry.setRouteHandler(for: workspace.instance) { shown.append($0) }
    registry.update(workspace, isReady: false, viewedSessionID: nil, unreadCount: 0)
    #expect(shown.isEmpty)
    registry.update(workspace, isReady: true, viewedSessionID: nil, unreadCount: 0)
    registry.deliver(.home, to: workspace.instance)
    #expect(shown == [.conversation(sessionID: "c1"), .home])
    #expect(registry.pendingRoute(for: workspace.instance) == nil)

    registry.setKey(workspace.instance, isKey: true)
    registry.remove(workspace.instance)
    #expect(registry.keyWindow == nil && registry.entry(workspace.instance) == nil)
    registry.deliver(.home, to: workspace.instance)
    registry.update(workspace, isReady: true, viewedSessionID: nil, unreadCount: 0)
    #expect(shown.count == 2 && registry.pendingRoute(for: workspace.instance) == .home)
  }

  @Test("notification context tracks the active key window")
  func notificationContext() throws {
    let registry = ServerWindowRegistry()
    registry.update(workspace, isReady: true, viewedSessionID: "c1", unreadCount: 0)
    registry.update(local, isReady: true, viewedSessionID: "c2", unreadCount: 0)
    registry.setKey(workspace.instance, isKey: true)
    registry.setKey(local.instance, isKey: true)
    registry.setKey(workspace.instance, isKey: false)
    let context = registry.notificationContext(appIsActive: true)
    #expect(
      context.viewing
        == ViewedSession(
          origin: try ServerOrigin(serialized: "http://localhost:8000"), sessionID: "c2"))
    #expect(context.activeServerCount == 2 && context.appIsActive)
    registry.setKey(local.instance, isKey: false)
    #expect(registry.notificationContext(appIsActive: true).viewing == nil)
  }
}

@MainActor
struct ModalLoopTests {
  private final class Flag { var isSet = false }

  private func nestedLoopLetsATaskRun() -> Bool {
    let flag = Flag()
    Task { @MainActor in flag.isSet = true }
    let deadline = Date().addingTimeInterval(2)
    while !flag.isSet, Date() < deadline {
      RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
    }
    return flag.isSet
  }

  @Test("ModalLoop allows other main-actor tasks to run during a nested modal loop")
  func otherTasksKeepRunningUnderAModalLoop() async {
    #expect(!nestedLoopLetsATaskRun())
    let loop = nestedLoopLetsATaskRun
    #expect(await ModalLoop.run { loop() })
  }
}
