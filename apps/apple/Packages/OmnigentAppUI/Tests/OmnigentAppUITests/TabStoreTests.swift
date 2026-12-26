import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

#if os(macOS)
  import AppKit
  import OmnigentUIComponents
  import OmnigentViewTesting
#else
  import OmnigentAuthUI
  @testable import OmnigentUIComponents
  import UIKit
#endif

private final class StubBrowserHost: BrowserTabHosting {
  var statuses: [UUID: BrowserTabStatus] = [:]
  func makePage(url: URL?) -> (id: UUID, state: Data?) { (UUID(), nil) }
  func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext, onChange: @escaping @MainActor () -> Void
  ) -> NativeView { contentLabel("", font: context.font(.body)) }
  func update(_ view: NativeView, in context: NativeViewContext) {}
  func status(of id: UUID) -> BrowserTabStatus? { statuses[id] }
  func snapshot(of id: UUID) throws -> Data? { nil }
  func close(_ id: UUID) throws -> Data? { nil }
  func agentContent(for sessionID: String, in context: NativeViewContext) -> NativeView? { nil }
  func attach(window: UUID, tabs: SessionTabGroups) {}
  func isPageShown(_ id: UUID, outside window: UUID) -> Bool { false }
  func detach(window: UUID) {}
}

@Suite("Window tabs and splits") struct TabStoreTests {
  private func roundTrip(_ snap: TabWindowSnapshot, tiled: Bool = true) throws -> TabStore {
    let data = try JSONEncoder().encode(TabGroupRecord(savedAt: .now, snapshot: snap))
    var decoded = try JSONDecoder().decode(TabGroupRecord.self, from: data).snapshot
    let viewData = try JSONEncoder().encode(TabWindowView(decoded))
    try JSONDecoder().decode(TabWindowView.self, from: viewData).restore(into: &decoded)
    return TabStore(SessionTabGroups.normalized(decoded, for: "session"), tilingEnabled: tiled)
  }
  @Test func primaryChatShellsReopenPinningSplitsAndHeader() throws {
    let store = TabStore()
    let (cid, pin) = (store.open(chat()).id, store.open(web()).id)
    store.setPinned(pin, true)
    let (one, two, brw) = (
      store.open(term("s1", "one"), title: "Shell").id,
      store.open(term("s1", "two"), title: "Shell").id, store.open(web()).id
    )
    store.close(cid)
    store.closeOthers(cid)
    chk(
      !store.canClose(cid), store.canClose(one), store.tab(cid) != nil, store.detach(cid) == nil,
      store.duplicate(cid) == nil, store.tab(brw) == nil, store.closed.last?.id == brw,
      store.closingShell == one, store.requestedTabs(one).map(\.id) == [one, two])
    store.closingShell = nil
    let sid = store.open(side()).id
    for id in [sid, one] { store.requestClose(id) }
    chk(store.tab(sid) == nil, store.closeShell(one)?.terminalID == "one", store.tab(one) == nil)
    store.closeAll()
    chk(store.closingShell == two, store.closeShell(two)?.terminalID == "two")
    store.closeAll { _ in true }
    chk(store.tabs.map(\.id) == [cid])
    store.navigate(to: chat("s2")) { _ in true }
    store.replace(cid, with: .inbox)
    store.closeOthers(cid)
    let (trm, wtb) = (
      store.open(term("s1", "t"), placement: .end).id, store.open(web(), placement: .end).id
    )
    store.move(trm, to: 0)
    let afterShift1 = store.tabs.map(\.id)
    store.move(cid, to: 1)
    let afterShift2 = store.tabs.map(\.id)
    let norm = [AppTab(id: "t", content: term("s", "t")), AppTab(id: "c", content: chat("s"))]
    store.close(trm)
    let other = store.open(chat("s2")).id
    store.select(other)
    store.removeSessions(["s1"])
    let reopen = TabStore()
    let sideIDs = ["a", "b", "c"].map { reopen.open(side($0), placement: .end).id }
    reopen.select(sideIDs[1])
    reopen.close(sideIDs[1])
    reopen.close(sideIDs[2])
    let back = try req(reopen.reopenClosed())
    reopen.willClose = { modifying($0) { $0.browserState = Data("final".utf8) } }
    let wbID = reopen.open(web(), browserState: Data("first".utf8)).id
    reopen.close(wbID)
    let reopenedData = reopen.reopenClosed()?.browserState
    reopen.setPinned(sideIDs[2], true)
    reopen.move(sideIDs[0], to: 0)
    let lazy = TabStore(
      TabWindowSnapshot(
        tabs: [
          AppTab(id: "1", content: chat("a"), isPinned: true),
          AppTab(id: "2", content: term("b", "t")),
        ], selectedID: "2"))
    let mat = lazy.materialized
    lazy.select("1")
    lazy.close("2")
    let grp = SessionTabGroups()
    let tab = try req(grp.group("s1").tabs.first)
    let place = try req(grp.readingPlace(for: tab))
    grp.show(.session("one"))
    let shellTab = try req(grp.current).open(term("one", "t")).id
    grp.show(.session("two"))
    grp.select(shellTab)
    grp.close(shellTab)
    grp.show(.session("s2"))
    grp.show(.session("s1"))
    chk(
      store.tab(cid)?.content == chat(), afterShift1 == [cid, trm, wtb],
      afterShift2 == [wtb, cid, trm],
      TabStore(TabWindowSnapshot(tabs: norm)).tabs.map(\.id) == ["c", "t"],
      store.tabs.map(\.id) == [wtb, other], store.closed.isEmpty, back.id == sideIDs[2],
      reopenedData == Data("final".utf8), reopen.tabs.first?.id == sideIDs[2], mat == ["2"],
      lazy.liveSessionIDs == ["a"], grp.readingPlace(for: tab) === place,
      grp.readingPlace(for: grp.group("s1").open(.newTab)) == nil,
      grp.groups["one"]?.tab(shellTab) == nil)
  }
  @Test func splitsTilingKeepAliveBusyAndHeader() throws {
    let tiled = TabStore(tilingEnabled: true)
    let (tCid, shell) = (
      tiled.open(chat("session")).id, tiled.open(term("session", "shell"), select: false).id
    )
    tiled.splitPane(tCid, axis: .columns)
    let blank = try req(tiled.selected)
    let swapped = try req(tiled.currentLayout).moving(tCid, to: blank.id, edge: nil)
    tiled.arrangePanes(swapped, focus: tCid)
    chk(blank.content == .newTab, tiled.layout == swapped, tiled.visibleIDs == [tCid, blank.id])
    tiled.movePane(shell, beside: tCid, edge: .right)
    tiled.splitPane(tCid, axis: .rows)
    let blankTwo = try req(tiled.selectedID)
    tiled.requestClosePane(shell)
    let shellReq = tiled.closingShell == shell
    tiled.closingShell = nil
    tiled.requestClosePane(blankTwo)
    tiled.requestClosePane(tCid)
    chk(shellReq, tiled.tab(blankTwo) == nil, tiled.selectedID == shell, tiled.layout == nil)
    tiled.movePane(tCid, beside: shell, edge: .above)
    tiled.requestClosePane(shell)
    chk(tiled.closeShell(shell)?.terminalID == "shell")
    tiled.close(blank.id)
    let tShell = tiled.open(term("session", "shell")).id
    tiled.show(tShell, in: .trailing)
    tiled.splitPane(tShell, axis: .rows)
    let bottom = try req(tiled.selectedID)
    tiled.movePane(tCid, beside: bottom, edge: .below)
    tiled.resizePane(at: [], to: 0.7)
    let classic = TabStore(tiled.snapshot)
    classic.select(bottom)
    classic.setSplitFraction(0.64)
    let rel = try roundTrip(classic.snapshot)
    let relLayout = rel.layout
    rel.setTilingEnabled(false)
    let relSplit = rel.splitState
    rel.setTilingEnabled(true)
    let (dep, miss) = (SessionTabsLifecycle.departed, SessionTabsLifecycle.missing)
    let known = SessionPresence(isLoaded: true, archivedByID: ["arch": false, "kept": false])
    var pending = SessionPresence(
      isLoaded: true, archivedByID: ["arch": true, "kept": false], departing: ["arch"])
    let held = pending.holding(known)
    pending.departing = []
    let ans = [
      SessionAnswer(id: "live", isClosed: false, answeredNotFound: false),
      SessionAnswer(id: "stale", isClosed: false, answeredNotFound: true),
      SessionAnswer(id: "removed", isClosed: true, answeredNotFound: false),
    ]
    let lim = SessionTabGroups()
    lim.liveLimit = 2
    for sid in ["a", "b", "c"] { lim.show(.session(sid)) }
    let (session, pageID, host) = (
      ServerSession(
        connection: ConnectionStore(core: try makeClientCore(http: ScriptedServer().http))),
      UUID(), StubBrowserHost()
    )
    session.tabs.show(.session("one"))
    let busyStore = try req(session.tabs.current)
    let primary = try req(busyStore.selectedID)
    host.statuses[pageID] = BrowserTabStatus(title: "Page", isLoading: true)
    let busyTab = busyStore.open(.browser(browserID: pageID)).id
    let routes = WindowTabs(
      session: session, context: TabWindowContext(browser: host), showAll: {}, fail: { _ in })
    busyStore.show(busyTab, in: .trailing)
    let busyMatch =
      busyStore.busyIDs(session: session, browser: host) == routes.state(busyStore).busyIDs
    busyStore.closeSplit()
    let uShell = busyStore.open(term()).id
    busyStore.noteBusy([uShell])
    let busyUnread0 = busyStore.unread.isEmpty
    busyStore.noteBusy([])
    busyStore.select(primary)
    let busyUnread1 = busyStore.unread == [uShell]
    busyStore.select(uShell)
    chk(
      !classic.tilingEnabled, classic.pane(of: bottom) == .trailing, relLayout == tiled.layout,
      relSplit == classic.splitState, rel.visibleIDs == [tShell, bottom, tCid],
      dep(["kept": false, "arch": false], ["kept": false, "arch": true]) == ["arch"],
      dep(known.archivedByID, held.archivedByID).isEmpty,
      dep(held.archivedByID, pending.holding(held).archivedByID) == ["arch"],
      miss(ans, true, ["live"]) == ["stale", "removed"], lim.liveSessionIDs == ["b", "c"],
      busyMatch, busyUnread0, busyUnread1, busyStore.unread.isEmpty,
      TabAdapter.status(.none, isUnread: true) == .unread,
      TabAdapter.status(.needsYou, isUnread: true) == .needsYou)
    #if os(macOS)
      let hdrStore = TabStore(tilingEnabled: true)
      let hCid = hdrStore.open(chat("session")).id
      hdrStore.splitPane(hCid, axis: .columns)
      let hTab = try req(hdrStore.selected)
      for width: CGFloat in [440, 210] {
        let screen = openWin(
          WorkspacePane(tab: hTab, store: hdrStore, session: session, browser: nil) { _ in NSView()
          }
          .makeView(in: .init()), width, 100)
        defer { screen.close() }
        let (sel, close, more) = (
          try screen.center(of: "workspace-pane-tab-\(hTab.id)"),
          try screen.center(of: "workspace-pane-close-\(hTab.id)"),
          "workspace-pane-actions-\(hTab.id)"
        )
        chk(sel.x > 0, sel.x < close.x, close.x < width)
        if width == 210 {
          let acts = try screen.center(of: more)
          SystemSideEffects.chooseFromMenus("Hide Pane")
          defer { SystemSideEffects.reset() }
          try screen.click(acts)
          chk(sel.x < acts.x, acts.x < close.x, hdrStore.visibleIDs == [hCid])
        } else {
          #expect(throws: OffscreenWindowError.notFound(more)) { try screen.center(of: more) }
        }
      }
    #endif
  }
}

@Suite("Routing and deep links") struct RoutingTests {
  private let (local, team): (URL, URL)
  init() throws {
    (local, team) = (try reqURL(localBase), try reqURL("https://team.example.com/omnigent"))
  }
  @Test func destinationsSettingsPlansInvitesAndHistory() throws {
    let (gen, sess) = (
      SettingsDestination.tab(SettingsNavigator.generalTab),
      try reqURL("https://omni.example/c/conv_1")
    )
    let (ans, prm, live) = (
      UIRow(id: "msg_2", role: .assistant, responseId: "resp_9"),
      UIRow(id: "msg_1", role: .user, responseId: "resp_9"),
      UIRow(id: "live:x", role: .assistant, isEphemeral: true)
    )
    let (locURL, convA) = (
      "omnigent://127.0.0.1:6767", DeepLinkRoute.conversation(sessionID: "abc")
    )
    struct PlanCase {
      let raw: String
      let scene: URL?
      let ready: Bool
      let known: [URL]
      let expected: SceneLinkPlan
    }
    let cases = [
      PlanCase(
        raw: "\(locURL)/c/abc", scene: local, ready: true, known: [], expected: .apply(convA)),
      PlanCase(
        raw: "\(locURL)/c/abc", scene: local, ready: false, known: [],
        expected: .applyWhenReady(convA)),
      PlanCase(
        raw: "\(locURL)/register?invite=tok", scene: local, ready: false, known: [],
        expected: .apply(.register(invite: "tok"))),
      PlanCase(
        raw: "omnigent://team.example.com/c/abc", scene: local, ready: true, known: [local, team],
        expected: .switchServer(team, convA)),
      PlanCase(
        raw: "omnigent://other.example.com/c/abc", scene: local, ready: true, known: [team],
        expected: .confirm),
      PlanCase(
        raw: "\(locURL)/", scene: nil, ready: false, known: [local],
        expected: .switchServer(local, .home)),
    ]
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    tabs.show(.inbox)
    tabs.show(.session("b"))
    tabs.goBack()
    let backPage = tabs.page
    tabs.goBack()
    tabs.goForward()
    let fwdPage = tabs.page
    tabs.removeSessions(["a"])
    var capped = PageHistory()
    for idx in 0..<60 { capped.leave(.session("s\(idx)")) }
    try chk(
      [(DeepLinkPage.newSession, Dest.newSession), (.usage, .usage), (.inbox, .inbox)].allSatisfy {
        DeepLinkDestinations.selection(for: $0.0) == $0.1
      },
      [
        (nil as String?, gen), ("appearance", .tab(SettingsNavigator.appearanceTab)),
        ("mcp", .server(url: localBase, pane: .mcp)),
      ].allSatisfy { DeepLinkDestinations.settings(section: $0.0, server: localBase) == $0.1 },
      ConversationContainer.messageURL(ans, in: sess)?.absoluteString == "\(sess)?message=resp_9",
      ConversationContainer.messageURL(prm, in: sess)?.absoluteString == "\(sess)?message=msg_1",
      ConversationContainer.messageURL(live, in: sess) == nil,
      !SceneReturn.isReturn(from: .background, to: .active, hasBeenActive: false),
      SceneReturn.isReturn(from: .background, to: .active, hasBeenActive: true),
      !SceneReturn.isReturn(from: .inactive, to: .active, hasBeenActive: true),
      cases.allSatisfy {
        SceneLinkPlan.plan(
          try OmnigentDeepLink(parsing: $0.raw), sceneServer: $0.scene, isReady: $0.ready,
          knownServers: $0.known) == $0.expected
      }, ServerSession.sameServer(try reqURL("HTTP://127.0.0.1:6767//"), local),
      !ServerSession.sameServer(local, team),
      SceneLinkPlan.inviteLink(
        server: try reqURL("https://team.example.com/omnigent/"), invite: "a b")
        == "https://team.example.com/omnigent/register?invite=a%20b",
      backPage == .inbox, fwdPage == .inbox, !tabs.history.canGoBack,
      capped.back.count == PageHistory.limit, capped.back.first == .session("s10"))
  }
  #if os(iOS)
    @Test func phoneActivityEarlyLinksAndLaunchWait() async throws {
      let reqItem = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let (copy, saved, session) = try (
        req(PhoneWindowRequest(activity: reqItem.activity())),
        req(PhoneWindowRequest(activity: reqItem.activity(restoring: true))),
        ServerSession(
          connection: ConnectionStore(core: try makeClientCore(http: ScriptedServer().http)))
      )
      defer { session.connection.disconnect() }
      var switches: [URL] = []
      let early = PhoneDeepLinks(selection: .local(nil)) { switches.append($0) }
      chk(
        copy == reqItem, saved.window == reqItem.window, saved.sessionID == nil,
        !reqItem.activity().isEligibleForHandoff,
        early.receive(try reqURL("omnigent://team.example.com/c/conv_a")))
      for _ in 0..<2 {
        early.update(session: session, restoringServer: local, knownServers: [team], in: .init())
      }
      let pageSel = NativeValue<Dest?>.local(nil)
      let links = PhoneDeepLinks(selection: pageSel) { _ in Issue.record("unexpected switch") }
      try chk(
        switches == [team],
        !early.receive(reqURL(PairingCode(serverURL: team.absoluteString).text)),
        links.receive(reqURL("omnigent://127.0.0.1:6767/usage")), pageSel.value == nil)
      await session.signIn.connectNow(localBase)
      links.update(session: session, knownServers: [], in: .init())
      #expect(pageSel.value == .usage)
    }
  #endif
}

@Suite("Tab persistence") struct TabPersistenceTests {
  private let server = "https://omnigent.example/"
  private func groupState(_ store: TabStore) -> TabGroupState {
    TabGroupState(snapshot: store.snapshot, changedAt: store.changedAt)
  }
  private func bind(
    _ groups: SessionTabGroups, win: UUID, to pers: TabPersistence, viewer: String? = nil,
    release: @escaping @MainActor (AppTab) -> Void = { _ in }
  ) {
    let srv = server
    groups.loadSaved = { pers.savedTabs(session: $0, server: srv, for: win, viewerID: viewer) }
    if let viewer {
      groups.onUnavailable = {
        pers.suspendSessions($0, window: win, server: srv, viewerID: viewer)
      }
    }
    groups.onRemove = { pers.removeSessions($0, server: srv, viewerID: viewer) }
    pers.register(
      window: win, server: srv, viewerID: viewer,
      snapshot: { TabWindowState(page: groups.page, groups: groups.groups.mapValues(groupState)) },
      group: { groups.groups[$0].map(groupState) })
    pers.connectTabs(groups, window: win, server: srv, viewerID: viewer, release: release)
  }
  private func saved(
    _ pers: TabPersistence, _ sid: String, win: UUID = UUID(), viewer: String? = nil
  ) -> TabWindowSnapshot? {
    pers.savedTabs(session: sid, server: server, for: win, viewerID: viewer)
  }
  private func claim(_ pers: TabPersistence, _ win: UUID = UUID(), viewer: String? = nil) -> Dest? {
    pers.claim(window: win, server: server, viewerID: viewer)
  }
  @Test func roundTripSyncAutosaveMigrationAndCap() throws {
    try withTempDir("omnigent-tabs") { root in
      let dir = root.appending(path: "rt")
      let (win, groups, first) = (
        UUID(), SessionTabGroups(), TabPersistence(directory: dir, debounce: .milliseconds(1))
      )
      bind(groups, win: win, to: first)
      groups.show(.session("plain"))
      groups.show(.session("s1"))
      let store = try req(groups.current)
      let cid = try req(store.selected).id
      store.setPinned(cid, true)
      let page = store.open(term("s1", "t1"), title: "zsh").id
      let gone = store.open(side("s1", "r1")).id
      store.close(gone)
      store.select(page)
      groups.show(.inbox)
      first.flush()
      let (second, relaunched, restored) = (
        TabPersistence(directory: dir), UUID(), SessionTabGroups()
      )
      bind(restored, win: relaunched, to: second)
      restored.show(.session("s1"))
      let grp = try req(restored.current)
      let kept = UUID()
      first.register(window: kept, server: server) { TabWindowState(page: .canvas) }
      groups.removeSessions(["s1"])
      first.flush()
      first.windowClosed(win)
      let after = TabPersistence(directory: dir)
      chk(
        first.issue == nil, claim(second, relaunched) == .inbox, saved(second, "plain") == nil,
        grp.tabs.map(\.content) == store.tabs.map(\.content), grp.selectedID == page,
        grp.closed.map(\.id) == [gone], saved(after, "s1") == nil, claim(after, win) == .canvas)
      var released: [AppTabContent] = []
      let isoDir = root.appending(path: "iso")
      let (pers, grp1, grp2, other, win1, win2) = (
        TabPersistence(directory: isoDir, debounce: .seconds(60)), SessionTabGroups(),
        SessionTabGroups(), SessionTabGroups(), UUID(), UUID()
      )
      bind(grp1, win: win1, to: pers, viewer: "Reader")
      bind(grp2, win: win2, to: pers, viewer: "Reader") { released.append($0.content) }
      bind(other, win: UUID(), to: pers, viewer: "reader")
      let retTab = grp1.group("ret").open(web(), browserState: Data([12]))
      let remote = AppTabContent.remoteBrowser(sessionID: "ret", tabID: "stream")
      let streamed = try req(grp1.group("ret").replace(retTab.id, with: remote))
      let peerGrp = grp2.group("ret")
      peerGrp.close(streamed.id)
      grp1.suspendSessions(["ret"])
      grp2.suspendSessions(["ret"])
      pers.flush()
      pers.windowClosed(win2)
      let next = TabPersistence(directory: isoDir)
      chk(
        other.group("ret").tab(streamed.id) == nil, released.contains(remote),
        !next.reconcileUnavailable(["ret": false], server: server, viewerID: "other"),
        saved(next, "ret", win: win1, viewer: "Reader") == nil,
        next.reconcileUnavailable(["ret": false], server: server, viewerID: "Reader"),
        saved(next, "ret", win: win1, viewer: "Reader")?.closed.map(\.id) == [streamed.id])
    }
  }
  @Test func autosaveFailureMigrationCapAndRestoration() async throws {
    try await withTempDir("omnigent-tabs-mig") { root in
      let (autoDir, resume) = (root.appending(path: "auto"), DispatchSemaphore(value: 0))
      let (started, signal) = AsyncStream<Bool>.makeStream()
      let aStore = TabPersistence(directory: autoDir, debounce: .milliseconds(1)) { file, url in
        if file.windows.first?.page == .inbox {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else {
            throw CocoaError(.userCancelled)
          }
        }
        try file.write(to: url)
      }
      let (aWin, aTabs) = (UUID(), SessionTabGroups())
      aTabs.show(.inbox)
      aStore.register(window: aWin, server: server) { TabWindowState(page: aTabs.page) }
      var starts = started.makeAsyncIterator()
      #expect(await starts.next() == false)
      aTabs.show(.usage)
      aStore.scheduleSave(server: server)
      resume.signal()
      aStore.flush()
      let failDir = root.appending(path: "fail")
      try Data().write(to: failDir)
      let (failWin, fGrp, fPers) = (
        UUID(), SessionTabGroups(), TabPersistence(directory: failDir, debounce: .milliseconds(1))
      )
      fPers.register(window: failWin, server: server, viewerID: "owner") {
        TabWindowState(page: fGrp.page, groups: fGrp.groups.mapValues(groupState))
      }
      fPers.flush()
      let failedIssue = fPers.issue?.description.hasPrefix("Tabs could not be saved") == true
      try FileManager.default.removeItem(at: failDir)
      let tabID = fGrp.group("s").open(web()).id
      fPers.flush()
      let migDir = root.appending(path: "mig")
      try FileManager.default.createDirectory(at: migDir, withIntermediateDirectories: true)
      let file = migDir.appending(path: "\(TabPersistence.key(server)).json")
      let rawV1 =
        #"{"version":1,"server":"\#(server)","windows":[{"window":"\#(UUID().uuidString)","launch":"\#(UUID().uuidString)","savedAt":"2026-11-01T10:00:00Z","selectedID":"t","closed":[],"tabs":[{"id":"a","isPinned":false,"content":{"hologram":{"sessionID":"x"}}},{"id":"b","isPinned":false,"content":{"chat":{"sessionID":"s"}}},{"id":"t","isPinned":false,"content":{"terminal":{"sessionID":"s","terminalID":"zsh"}}}]}]}"#
      try Data(rawV1.utf8).write(to: file)
      let reader = TabPersistence(directory: migDir)
      let loaded = try req(saved(reader, "s"))
      let futBytes = Data(
        #"{"version":\#(TabPersistence.version + 1),"server":"\#(server)","windows":[]}"#.utf8)
      try futBytes.write(to: file)
      let future = TabPersistence(directory: migDir, debounce: .milliseconds(1))
      future.flush()
      let (capWin, capped, snap, base) = (
        UUID(), TabPersistence(directory: root.appending(path: "cap"), debounce: .milliseconds(1)),
        TabWindowSnapshot(tabs: [AppTab(content: .inbox)], selectedID: nil),
        Date(timeIntervalSince1970: 1_000)
      )
      capped.register(window: capWin, server: server) {
        TabWindowState(
          page: nil,
          groups: Dictionary(
            uniqueKeysWithValues: (0...TabPersistence.sessionLimit).map {
              (
                "s\($0)",
                TabGroupState(snapshot: snap, changedAt: base.addingTimeInterval(Double($0)))
              )
            }))
      }
      capped.flush()
      let mig = TabMigration.group(
        TabWindowSnapshot(
          tabs: [
            AppTab(id: "a", content: chat("a")), AppTab(id: "a-sh", content: term("a", "t")),
            AppTab(id: "b", content: chat("b")), AppTab(id: "c", content: .canvas),
          ], selectedID: "c",
          split: TabSplitSnapshot(
            trailingIDs: ["a-sh", "b"], focused: .trailing, otherSelectedID: "a", fraction: 0.4)))
      chk(
        claim(TabPersistence(directory: autoDir), aWin) == .usage, failedIssue, fPers.issue == nil,
        saved(TabPersistence(directory: failDir), "s", win: failWin, viewer: "owner")?.selectedID
          == tabID,
        claim(reader) == .session("s"), reader.issue != nil, loaded.tabs.map(\.id) == ["b", "t"],
        claim(future) == nil, future.issue?.description.contains("newer version") == true,
        try Data(contentsOf: file) == futBytes, saved(capped, "s0", win: capWin) == nil,
        saved(capped, "s1", win: capWin) != nil, mig.page == .canvas,
        mig.groups["a"]?.split?.trailingIDs == ["a-sh"], mig.groups["b"]?.split == nil)
    }
    let session = try await signedInSession(threeSessionServer())
    let (owner, ctx) = (WindowTabRestoration(), TabWindowContext())
    let nav = owner.navigation
    nav.selection = .inbox
    owner.start(session: session, context: ctx)
    await wait { session.tabs.page == .inbox }
    session.tabs.show(.session("conv_a"))
    await wait { nav.selection == .session("conv_a") && session.openSessionIDs.contains("conv_a") }
    session.tabs.goBack()
    await wait { nav.selection == .inbox }
    owner.stop()
  }
  #if os(iOS)
    @Test func previewPicturesFollowReplacementAccountAndLifetime() throws {
      let pic = try req(
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { ctx in
          UIColor.blue.setFill()
          ctx.fill(ctx.format.bounds)
        }.cgImage)
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "first")
      groups.show(.session("chat"))
      let (first, tabs) = try (groups.previews, req(groups.current))
      let tab = tabs.open(.newTab)
      first.store(pic, for: tab.id)
      let replaced = tabs.replace(tab.id, with: web()) != nil
      let clearedReplace = first.image(for: tab.id) == nil
      first.store(pic, for: "same")
      groups.savedTabAccount = ("server", "second")
      let second = groups.previews
      chk(
        replaced, clearedReplace, first.image(for: "same") == nil, second.image(for: "same") == nil,
        tabs.previews === second)
      second.store(pic, for: "same")
      groups.reset()
      groups.savedTabAccount = nil
      chk(second.image(for: "same") == nil)
    }
  #endif
}
