import AppKit
import Foundation
import Testing

@testable import OmnigentDesktop

private struct FakeAcknowledger: DeepLinkAcknowledging {
  let reply: Result<Bool, DeepLinkAcknowledgmentError>
  func acknowledge(_ ack: DeepLinkAcknowledgment) async throws(DeepLinkAcknowledgmentError) -> Bool
  {
    await Task.yield()
    return try reply.get()
  }
}

@MainActor
private final class RouterHarness {
  let reg: ServerWindowRegistry
  let rtr: DesktopRouter
  var issues: [DesktopIssue] = []
  var opened: [ServerWindowID] = []
  var consents: [ServerOrigin] = []
  var consentAnswer = true
  var remembered: [URL] = []
  var winReqs = 0
  init(ack: Result<Bool, DeepLinkAcknowledgmentError> = .success(true), known: [URL] = []) {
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
  }
  func attach() { rtr.attachWindowOpener { [weak self] in self?.opened.append($0) } }
  func put(_ win: ServerWindowID, ready: Bool = true) {
    reg.update(win, isReady: ready, viewedSessionID: nil, unreadCount: 0)
  }
  func open(_ raw: String) async throws {
    rtr.open([try url(raw)])
    await rtr.drainTask?.value
  }
}

@Suite @MainActor struct DesktopRouterAndWindowTests {
  private static let tok = String(repeating: "b", count: 64)

  @Test func coldStartRestorationAndWindowRouting() async throws {
    let conv = DeepLinkRoute.conversation
    let loc = try url("http://localhost:8000")
    let cold = RouterHarness(known: [loc])
    var reqs: [URL?] = []
    cold.rtr.requestWindow = { [rtr = cold.rtr] in reqs.append(rtr.requestedServerURL) }
    try await cold.open("omnigent://localhost:8000/c/c1")
    let awaited =
      if case .awaitingWindowOpener(pending: 1) = cold.issues.first { true } else { false }
    await cold.rtr.windowRequest?.value
    let coldWin = ServerWindowID.newWindow(serverURL: loc)
    cold.put(coldWin, ready: false)
    cold.attach()
    await cold.rtr.drainTask?.value
    #expect(awaited && reqs == [loc] && cold.rtr.requestedServerURL == nil)
    #expect(cold.opened == [coldWin] && cold.reg.pendingRoute(for: coldWin.instance) == conv("c1"))
    let known = try url("https://team.example/ws")
    let res = RouterHarness(known: [known])
    res.rtr.beginRestoringWindows { [weak res] in res?.opened.append($0) }
    try await res.open("omnigent://team.example/c/c1")
    let restWin = ServerWindowID(serverURL: known)
    res.put(restWin, ready: false)
    res.rtr.finishRestoringWindows()
    await res.rtr.drainTask?.value
    #expect(res.opened == [restWin] && res.winReqs == 0 && res.issues.isEmpty)
    #expect(res.reg.pendingRoute(for: restWin.instance) == conv("c1"))
    let srv = try url("https://ws.example/app")
    let cur = RouterHarness(known: [srv, try url("https://ws.example/other")])
    let win = ServerWindowID.newWindow(serverURL: srv)
    cur.put(win)
    cur.reg.setKey(win.instance, isKey: true)
    cur.attach()
    try await cur.open("omnigent://ws.example/c/c9")
    let taken = cur.reg.takePendingRoute(for: win.instance)
    cur.rtr.openInNewWindow(conv("c10"), onServer: srv)
    await cur.rtr.drainTask?.value
    let side = try #require(cur.opened.last)
    #expect(cur.opened == [win, side] && cur.consents.isEmpty && taken == conv("c9"))
    #expect(side.instance != win.instance && side.serverURL == srv)
    #expect(cur.reg.pendingRoute(for: side.instance) == conv("c10"))
  }

  @Test func consentAckErrorsAndSettings() async throws {
    let newOrig = try ServerOrigin(serialized: "https://new.example")
    let newURL = try url("https://new.example")
    for allow in [true, false] {
      let har = RouterHarness()
      har.consentAnswer = allow
      har.attach()
      try await har.open("omnigent://new.example/c/c1")
      if allow {
        #expect(har.consents == [newOrig] && har.remembered == [newURL])
        #expect(har.opened.map(\.serverURL) == [newURL])
      } else {
        let declined = if case .consentDeclined = har.issues.last { true } else { false }
        #expect(declined && har.opened.isEmpty && har.remembered.isEmpty)
      }
    }
    let ackSrv = try url("http://localhost:6767")
    let ackLink = "omnigent://localhost:6767/?desktop_ack=4242:\(Self.tok)"
    for (ans, opens) in [
      (.success(true), true), (.success(false), false),
      (.failure(.transport(URLError(.cannotConnectToHost))), false),
    ] as [(Result<Bool, DeepLinkAcknowledgmentError>, Bool)] {
      let har = RouterHarness(ack: ans, known: [ackSrv])
      har.attach()
      try await har.open(ackLink)
      #expect((har.opened.count == 1) == opens && (opens || !har.issues.isEmpty))
    }
    let known = try [url("mailto:x@a.example"), url("https://a.example"), url("https://b.example")]
    let batch = RouterHarness(known: known)
    batch.attach()
    batch.rtr.open(.conversation(sessionID: "c3"), onServer: try url("https://ws.example/app"))
    let links = try ["new.example/", "a.example/", "b.example/", "localhost/members"].map {
      try url("omnigent://" + $0)
    }
    batch.rtr.open(links)
    batch.rtr.open(.home, onServer: try url("mailto:x@example.com"))
    await batch.rtr.drainTask?.value
    let hasRej = batch.issues.contains {
      if case .deepLinkRejected(_, .unsupportedPath("/members")) = $0 { true } else { false }
    }
    let hasBad = batch.issues.contains { if case .invalidServerURL = $0 { true } else { false } }
    #expect(
      batch.opened.compactMap(\.serverURL?.host) == [
        "ws.example", "new.example", "a.example", "b.example",
      ])
    #expect(hasRej && hasBad)
    let set = RouterHarness()
    set.attach()
    var shown = [false, false]
    func addPage(_ idx: Int, _ raw: String) throws -> ServerWindowID {
      let id = ServerWindowID.newWindow(serverURL: try url(raw))
      set.put(id)
      let page = WindowSettingsPage(isShown: { shown[idx] }, setShown: { shown[idx] = $0 })
      set.reg.setSettingsPage(for: id.instance, page)
      return id
    }
    set.rtr.showSettings(toggling: true)
    let waited = set.winReqs == 1 && set.reg.settingsPages.awaitsWindow
    let first = try addPage(0, "https://a.test")
    let second = try addPage(1, "https://b.test")
    let autoOpened = shown == [true, false] && !set.reg.settingsPages.awaitsWindow
    set.reg.setKey(first.instance, isKey: true)
    set.rtr.showSettings(toggling: true)
    let toggledOff = !shown[0]
    set.reg.remove(first.instance)
    set.rtr.showSettings()
    #expect(waited && autoOpened && toggledOff && shown[1] && set.opened.last == second)
  }

  @Test func registryAndModalLoop() async throws {
    let wsWin = try ServerWindowID.newWindow(serverURL: url("https://ws.example/app"))
    let twin = try ServerWindowID.newWindow(serverURL: url("https://WS.example:443/other"))
    let loc = try ServerWindowID.newWindow(serverURL: url("http://localhost:8000"))
    let blank = ServerWindowID.newWindow(serverURL: nil)
    var issues: [String] = []
    var totals: [Int] = []
    let reg = ServerWindowRegistry { issues.append("\($0)") }
    reg.onUnreadTotalChange = { totals.append($0) }
    func put(_ win: ServerWindowID, _ ready: Bool = true, _ sess: String? = nil, _ unread: Int = 0)
    { reg.update(win, isReady: ready, viewedSessionID: sess, unreadCount: unread) }
    reg.deliver(.register(invite: "t1"), to: loc.instance)
    let preReg = reg.takePendingRoute(for: loc.instance)
    put(wsWin, false)
    put(loc, false)
    let postReg = reg.takePendingRoute(for: loc.instance)
    var shown: [DeepLinkRoute] = []
    reg.deliver(.conversation(sessionID: "c1"), to: wsWin.instance)
    reg.setRouteHandler(for: wsWin.instance) { shown.append($0) }
    put(wsWin, true, "c1", 3)
    reg.deliver(.home, to: wsWin.instance)
    put(twin, true, nil, 4)
    put(loc, true, "c2", 2)
    let midUnread = reg.unreadTotal
    reg.remove(twin.instance)
    put(wsWin, true, "c1", -1)
    let bound = try blank.rebound(to: url("http://localhost:8000"))
    put(bound)
    let ftp = try ServerWindowID.newWindow(serverURL: url("ftp://files.example"))
    put(ftp, true, nil, 1)
    let dec = try JSONDecoder().decode(
      [ServerWindowID].self, from: JSONEncoder().encode([wsWin, blank]))
    reg.setKey(wsWin.instance, isKey: true)
    reg.setKey(loc.instance, isKey: true)
    reg.setKey(wsWin.instance, isKey: false)
    let ctx = reg.notificationContext(appIsActive: true)
    let locOrig = try ServerOrigin(serialized: "http://localhost:8000")
    reg.remove(loc.instance)
    #expect(preReg == nil && postReg == .register(invite: "t1"))
    #expect(shown == [.conversation(sessionID: "c1"), .home] && midUnread == 6)
    #expect(reg.unreadTotal == 2 && totals == [3, 4, 6, 5, 2] && dec == [wsWin, blank])
    #expect(reg.entry(blank.instance)?.id == bound && reg.entry(ftp.instance)?.isReady == false)
    #expect(issues.count == 1 && reg.keyWindow == nil && ctx.activeServerCount == 2)
    #expect(ctx.viewing == ViewedSession(origin: locOrig, sessionID: "c2"))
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
    #expect(!runsTask() && ranInModal)
  }
}
