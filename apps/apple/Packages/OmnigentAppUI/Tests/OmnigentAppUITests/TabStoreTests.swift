import Foundation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

#if os(macOS)
  import AppKit
  import OmnigentViewTesting
#else
  import OmnigentAuthUI
  import OmnigentStores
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

@Suite("Window tabs and splits")
struct TabStoreTests {
  private func roundTrip(_ snap: TabWindowSnapshot, tiled: Bool = true) throws -> TabStore {
    let data = try JSONEncoder().encode(TabGroupRecord(savedAt: .now, snapshot: snap))
    var decoded = try JSONDecoder().decode(TabGroupRecord.self, from: data).snapshot
    let viewData = try JSONEncoder().encode(TabWindowView(decoded))
    try JSONDecoder().decode(TabWindowView.self, from: viewData).restore(into: &decoded)
    return TabStore(SessionTabGroups.normalized(decoded, for: "session"), tilingEnabled: tiled)
  }

  @Test func primaryChatShellConfirmationsOrderAndRemoval() {
    let store = TabStore()
    func ids() -> [String] { store.tabs.map(\.id) }
    let (cid, pin) = (store.open(chat()).id, store.open(web()).id)
    let one = store.pin(pin).open(term("s1", "one"), title: "Shell").id
    let (two, brw) = (store.open(term("s1", "two"), title: "Shell").id, store.open(web()).id)
    chk(
      !store.canClose(cid), store.canClose(one), store.drop(cid).tab(cid) != nil,
      store.detach(cid) == nil, store.duplicate(cid) == nil,
      run(store) { $0.closeOthers(cid) }.tab(brw) == nil, store.closed.last?.id == brw,
      store.selectedID == cid, store.closingShell == one,
      store.requestedTabs(one).map(\.id) == [one, two])
    store.closingShell = nil
    let sid = run(store) {
      #expect(run($0) { $0.requestClose(two) }.requestedTabs(two).map(\.id) == [two])
    }.open(side()).id
    for id in [sid, one] { store.requestClose(id) }
    chk(
      store.tab(sid) == nil, store.closeShell(one)?.terminalID == "one", store.tab(one) == nil,
      !store.closed.contains { $0.id == one }, run(store) { $0.closeAll() }.closingShell == two,
      store.selectedID == two, store.closeShell(two)?.terminalID == "two",
      Set(ids()) == [cid, pin], run(store) { $0.closeAll { _ in true } }.tabs.map(\.id) == [cid],
      !store.closed.contains { $0.id == cid })
    store.navigate(to: chat("s2")) { _ in true }
    store.replace(cid, with: .inbox)
    chk(store.tab(cid)?.content == chat(), store.tabs.contains { $0.content == .inbox })
    let trm = run(store) { $0.closeOthers(cid) }.open(term("s1", "t"), placement: .end).id
    let wtb = store.open(web(), placement: .end).id
    let norm = [AppTab(id: "t", content: term("s", "t")), AppTab(id: "c", content: chat("s"))]
    chk(
      [(trm, 0, [cid, trm, wtb]), (cid, 1, [wtb, cid, trm]), (cid, 0, [cid, wtb, trm])].allSatisfy {
        store.shift($0.0, $0.1).tabs.map(\.id) == $0.2
      },
      TabStore(TabWindowSnapshot(tabs: norm)).tabs.map(\.id) == ["c", "t"])
    let other = store.drop(trm).open(chat("s2")).id
    store.pick(other).removeSessions(["s1"])
    let stripped = TabStore(TabWindowSnapshot(tabs: [], closed: [AppTab(content: chat("s3"))]))
    chk(ids() == [wtb, other], store.closed.isEmpty, stripped.closed.isEmpty)
  }

  @Test func openNavigateReopenPinningLazyRestoreAndReadingPlace() throws {
    let store = TabStore()
    let first = store.open(chat()).id
    _ = store.open(chat("s2"))
    chk(store.open(chat()).id == first, store.selectedID == first)
    let blankA = run(store) { $0.open(term()) }.open(.newTab).id
    let blankB = store.open(.newTab).id
    chk(
      store.tabs.prefix(3).map(\.content) == [chat(), term(), chat("s2")],
      store.tabs.count { $0.content == .newTab } == 2,
      run(store) { $0.navigate(to: chat("s3")) }.tab(blankB)?.content == chat("s3"),
      run(store.pick(blankA)) { $0.navigate(to: chat()) }.selectedID == first,
      !store.tabs.contains { $0.content == .newTab })
    let reopen = TabStore()
    let sideIDs = ["a", "b", "c"].map { reopen.open(side($0), placement: .end).id }
    #expect(reopen.pick(sideIDs[1]).drop(sideIDs[1]).selectedID == sideIDs[2])
    let back = try #require(reopen.drop(sideIDs[2]).reopenClosed())
    reopen.willClose = { mod($0) { $0.browserState = Data("final".utf8) } }
    let wbID = reopen.open(web(), browserState: Data("first".utf8)).id
    chk(
      reopen.drop(reopen.open(.newTab).id).selectedID == sideIDs[2], back.id == sideIDs[2],
      reopen.closed.map(\.id) == [sideIDs[1]],
      reopen.drop(wbID).reopenClosed()?.browserState == Data("final".utf8),
      reopen.pin(sideIDs[2]).shift(sideIDs[0], 0).tabs.first?.id == sideIDs[2])
    let lazy = TabStore(
      TabWindowSnapshot(
        tabs: [
          AppTab(id: "1", content: chat("a"), isPinned: true),
          AppTab(id: "2", content: term("b", "t"), title: "zsh"),
          AppTab(id: "3", content: web(), title: "Docs"),
        ], selectedID: "2"))
    var retired: [AppTabContent] = []
    chk(
      lazy.materialized == ["2"], lazy.liveSessionIDs == ["b"],
      lazy.pick("1").drop("2").liveSessionIDs == ["a"])
    let leaving = lazy.open(term())
    lazy.willClose = { tab in run(tab) { retired.append($0.content) } }
    let (left, right) = (AppTab(content: .inbox), AppTab(content: .usage))
    let badSplit = TabSplitSnapshot(
      trailingIDs: [right.id], focused: .leading, otherSelectedID: left.id, fraction: 0.4)
    chk(
      run(lazy) { $0.restore(TabWindowSnapshot(tabs: [left], selectedID: left.id)) }.tabs.map(\.id)
        == [left.id], retired.contains(leaving.content),
      run(lazy) {
        $0.restore(TabWindowSnapshot(tabs: [left, right], selectedID: right.id, split: badSplit))
      }.selectedID == left.id, lazy.splitState?.activeID(.trailing) == right.id)
    let grp = SessionTabGroups()
    let storeA = grp.group("s1")
    let tab = try #require(storeA.tabs.first)
    let place = try #require(grp.readingPlace(for: tab))
    chk(
      grp.readingPlace(for: storeA.open(.sideChatSession(parentID: "s1", childID: "child")))
        !== place,
      grp.readingPlace(for: storeA.open(.newTab)) == nil,
      grp.visit(.session("s2")).visit(.session("s1")).readingPlace(for: tab) === place,
      SessionTabGroups().readingPlace(for: tab) !== place,
      run(grp) { $0.reset() }.readingPlace(for: tab) !== place)
    let shellTab = try #require(grp.visit(.session("one")).current).open(term("one", "t")).id
    grp.visit(.session("two")).select(shellTab)
    chk(grp.page == .session("one"), grp.current?.selectedID == shellTab)
    for id in [shellTab, "nothing"] { grp.close(id) }
    grp.select("nothing")
    chk(grp.groups["one"]?.tab(shellTab) == nil, grp.page == .session("one"))
  }

  @Test func splitPanesSwapToggleAndLifecycle() {
    let store = TabStore()
    let (cid, pid) = (store.open(chat(), placement: .end).id, store.open(web(), placement: .end).id)
    let sid = store.open(side("s2"), placement: .end).id
    func pair() -> [String?] { [store.splitState?.leadingID, store.splitState?.trailingID] }
    chk(
      store.pick(cid).put(pid, .trailing).selectedID == pid, pair() == [cid, pid],
      store.pane(of: sid) == .leading, store.tabs.map(\.id) == [cid, sid, pid],
      store.pick(sid).splitState?.focused == .leading, store.splitState?.leadingID == sid)
    let blank = store.foc(.trailing).open(.newTab).id
    chk(
      store.pane(of: blank) == .trailing,
      store.drop(blank).pick(cid).put(pid, .leading).tabs.map(\.id) == [sid, pid, cid],
      pair() == [pid, cid], store.put(cid, .leading).splitState?.leadingID == cid,
      store.selectedID == cid, store.put(sid, .trailing).drop(sid).drop(pid).split == nil,
      store.selectedID == cid, store.tog().splitState?.leadingID == cid,
      store.selected?.content == .newTab)
    let inbox = store.tog().open(.inbox).id
    let orphanSplit = TabSplitSnapshot(
      trailingIDs: ["gone"], focused: .trailing, otherSelectedID: nil, fraction: 0.5)
    let orphan = TabStore(
      TabWindowSnapshot(tabs: [AppTab(id: "a", content: .inbox)], split: orphanSplit))
    let (dep, miss) = (SessionTabsLifecycle.departed, SessionTabsLifecycle.missing)
    let prev = ["kept": false, "deleted": false, "archived": false, "old": true]
    let known = SessionPresence(
      isLoaded: true, archivedByID: ["archiving": false, "deleting": false, "kept": false])
    var pending = SessionPresence(
      isLoaded: true, archivedByID: ["archiving": true, "kept": false, "new": false],
      departing: ["archiving", "deleting", "new"])
    let held = pending.holding(known)
    pending.departing = []
    let ans = [
      SessionAnswer(id: "live", isClosed: false, answeredNotFound: false),
      SessionAnswer(id: "stale", isClosed: false, answeredNotFound: true),
      SessionAnswer(id: "restarting", isClosed: false, answeredNotFound: true),
      SessionAnswer(id: "removed", isClosed: true, answeredNotFound: false),
    ]
    chk(
      store.pick(cid).tog().selectedID == cid, pair() == [cid, inbox],
      store.put(cid, .trailing).put(cid, .leading).pane(of: cid) == .leading,
      store.pane(of: inbox) == .trailing, orphan.split == nil, orphan.selectedID == "a",
      dep(prev, ["kept": false, "archived": true, "old": false]) == ["deleted", "archived"],
      held.archivedByID == known.archivedByID, dep(known.archivedByID, held.archivedByID).isEmpty,
      dep(held.archivedByID, pending.holding(held).archivedByID) == ["archiving", "deleting"],
      miss(ans, true, ["live", "restarting"]) == ["stale", "removed"],
      miss(ans, false, []) == ["removed"])
  }

  @Test func workspaceTilingOrderArrangeCloseModeSwitchAndResize() throws {
    for promote in [false, true] {
      let store = TabStore(tilingEnabled: promote)
      let (cid, shell) = (store.open(chat("s")).id, store.open(term("s", "term")).id)
      let pin = store.open(.newTab).id
      chk(
        store.put(cid, .trailing).put(pin, .trailing).pin(pin).tabs.map(\.id) == [shell, pin, cid],
        promote ? store.split(cid, .rows).layout?.keys.count == 3 : store.tog().selectedID == pin,
        Array(store.tabs.prefix(3)).map(\.id) == [pin, cid, shell],
        TabStore(store.snapshot, tilingEnabled: promote).tabs == store.tabs,
        run(store) { $0.select(position: 0) }.selectedID == pin)
    }
    let store = TabStore(tilingEnabled: true)
    let cid = store.open(chat("session")).id
    let shell = store.open(term("session", "shell"), select: false).id
    let blank = try #require(store.split(cid, .columns).selected)
    let swapped = try #require(store.currentLayout).moving(cid, to: blank.id, edge: nil)
    let stacked = swapped.moving(cid, to: blank.id, edge: .above)
    chk(
      blank.content == .newTab, store.currentLayout?.keys == [cid, blank.id],
      run(store) { $0.arrangePanes(swapped, focus: cid) }.layout == swapped,
      store.visibleIDs == [cid, blank.id],
      run(store) { $0.arrangePanes(stacked, focus: blank.id) }.snapshot.layout == stacked,
      store.selectedID == blank.id)
    for pane in [blank.id, cid] { store.showTab(shell, inPane: pane) }
    store.movePane(blank.id, beside: cid, edge: .below)
    #expect(store.currentLayout?.paneNumbers == [shell: 1, cid: 2, blank.id: 3])
    for tabID in [cid, blank.id, shell] { store.hidePane(tabID) }
    store.showTab(cid, inPane: blank.id)
    chk(
      store.selectedID == shell, store.layout == nil,
      Set(store.tabs.map(\.id)) == [cid, shell, blank.id])
    store.movePane(shell, beside: cid, edge: .right)
    let blankTwo = try #require(store.split(cid, .rows).selectedID)
    chk(
      store.req(shell).closingShell == shell,
      run(store) { $0.closingShell = nil }.req(blankTwo).tab(blankTwo) == nil,
      store.currentLayout?.paneNumbers == [cid: 1, shell: 2], store.req(cid).selectedID == shell,
      store.layout == nil, store.tab(cid) != nil, store.req(shell).closingShell == nil,
      run(store) { $0.movePane(cid, beside: shell, edge: .above) }.req(shell).closeShell(shell)?
        .terminalID
        == "shell", store.selectedID == cid)
    let tShell = store.drop(blank.id).open(term("session", "shell")).id
    let bottom = try #require(store.put(tShell, .trailing).split(tShell, .rows).selectedID)
    #expect(Set(store.keptAlive(limit: 0).map(\.id)) == [cid, tShell, bottom])
    store.movePane(cid, beside: bottom, edge: .below)
    store.resizePane(at: [], to: 0.7)
    let tree = PaneLayout.split(
      axis: .rows, ratio: 0.7, first: .pane(tShell),
      second: .split(axis: .rows, ratio: 0.5, first: .pane(bottom), second: .pane(cid)))
    let classic = TabStore(store.snapshot)
    chk(
      store.layout == tree, !classic.tilingEnabled, classic.currentLayout == nil,
      classic.visibleIDs == [tShell, cid], classic.pane(of: bottom) == .trailing)
    classic.pick(bottom).setSplitFraction(0.64)
    let rel = try roundTrip(classic.snapshot)
    let hid = rel.open(.newTab, select: false).id
    chk(
      rel.layout == tree, rel.selectedID == cid, rel.pick(hid).visibleIDs == [tShell, bottom, hid],
      rel.drop(hid).tile(false).splitState == classic.splitState, rel.selectedID == bottom,
      rel.split(cid, .rows).drop(bottom).tog().tile(true).visibleIDs == [cid, tShell],
      rel.tab(bottom) == nil, rel.tile(false).splitState == nil, rel.selectedID == tShell)
  }

  @Test func keepAliveLimitsRotationUnreadAndBusyObservation() throws {
    let store = TabStore()
    let (first, second) = (store.open(chat()).id, store.open(chat("s2")).id)
    let third = store.open(chat("s3"), placement: .end).id
    let fourth = store.open(chat("s4"), placement: .end).id
    let readLive = { _ = store.liveSessionIDs }
    chk(
      store.pick(second).recentIDs.prefix(4) == [second, fourth, third, first],
      store.keptAlive(limit: 3).map(\.id) == [second, third, fourth],
      store.keptAlive(limit: 1).map(\.id) == [second],
      store.put(third, .trailing).shownTabs.map(\.id) == [third, second],
      store.keptAlive(limit: 1).map(\.id) == [second, third],
      run(store.foc(.leading)) { $0.closeSplit() }.shownTabs.map(\.id) == [second],
      store.keptAlive(limit: 2).map(\.id) == [second, third],
      !notifies(readLive) { store.select(first) }, !notifies(readLive) { store.select(second) })
    let next = store.open(.subagent(parentID: "s1", childID: "s5"), select: false).id
    chk(notifies(readLive) { store.select(next) }, store.liveSessionIDs.contains("s5"))
    let (grp, ids) = (SessionTabGroups(), (0..<SessionTabGroups.liveLimit).map { "s\($0)" })
    for _ in 0..<2 { for id in ids { grp.show(.session(id)) } }
    chk(
      grp.liveSessionIDs == Set(ids),
      !grp.visit(.session("one more")).liveSessionIDs.contains(ids[0]))
    grp.reset()
    grp.liveLimit = 2
    grp.showChat("a")
    let grpA = try #require(grp.current)
    let grpChat = try #require(grpA.selected)
    let grpSide = grpA.open(.sideChatSession(parentID: "a", childID: "side"))
    grpA.select(grpChat.id)
    for sid in ["b", "c", "a"] { grp.show(.session(sid)) }
    func alive(_ lim: Int) -> Set<AppTabContent> { Set(grp.keptAlive(limit: lim).map(\.content)) }
    func aliveIDs(_ lim: Int) -> Set<String> { Set(grp.keptAlive(limit: lim).map(\.id)) }
    chk(
      grp.keptAlive().map(\.content) == [grpChat.content, chat("c")],
      grpA.pick(grpSide.id).pick(grpChat.id).selectedID == grpChat.id,
      grp.keptAlive().map(\.id).contains(grpSide.id),
      run(grpA) { $0.show(grpSide.id, in: .trailing) }.pane(of: grpSide.id) == .trailing,
      run(grp) { $0.show(.session("b")) }.page == .session("b"),
      alive(3) == [grpChat.content, grpSide.content, chat("b")],
      run(grp) { $0.show(.session("c")) }.page == .session("c"),
      alive(3) == [chat("c"), chat("b"), grpSide.content],
      grp.visit(.session("a")).visit(.inbox).page == .inbox,
      aliveIDs(2) == [grpChat.id, grpSide.id])
    let browserTab = try #require(grp.visit(.session("a")).open(web(), select: false)).id
    grpA.show(browserTab, in: .trailing)
    let grpB = grp.group("b")
    let prev = try #require(grpB.selectedID)
    let readAlive = { _ = grp.keptAlive() }
    grp.liveLimit = 1
    chk(
      aliveIDs(1) == [browserTab, grpChat.id],
      !notifies(readAlive) { grpB.record(prev, title: "Bg") },
      notifies(readAlive) { grpA.record(grpChat.id, title: "Vis") })
  }

  @Test func unreadOwnerBusyAndStatusPriority() throws {
    let own = SessionTabGroups()
    for id in ["one", "two", "three"] { _ = own.group(id) }
    let keys = Array(own.groups.keys)
    let (shownID, otherID) = (try #require(keys.last), try #require(keys.first))
    let (shownStore, otherStore) = (
      try #require(own.visit(.session(shownID)).current), own.group(otherID)
    )
    let (shownTab, otherTab) = (
      try #require(shownStore.selected).id, try #require(otherStore.selected).id
    )
    let readTab = { _ = own.tab(shownTab) }
    let session = try ServerSession.demo()
    let busyStore = try #require(session.tabs.visit(.session("one")).current)
    let (primary, pageID, host) = (try #require(busyStore.selectedID), UUID(), StubBrowserHost())
    host.statuses[pageID] = BrowserTabStatus(title: "Page", isLoading: true)
    let busyTab = busyStore.open(.browser(browserID: pageID)).id
    let routes = WindowTabs(
      session: session, context: TabWindowContext(browser: host), showAll: {}, fail: { _ in })
    busyStore.show(busyTab, in: .trailing)
    func busyIDs() -> Set<String> { busyStore.busyIDs(session: session, browser: host) }
    let readBusy = { _ = busyIDs() }
    chk(
      own.tab(shownTab)?.sessionID == shownID, own.tab(otherTab)?.sessionID == otherID,
      !notifies(readTab) { _ = otherStore.open(.newTab) }, own.tab("missing") == nil,
      notifies(readTab) { _ = shownStore.open(.newTab) }, busyIDs() == [busyTab],
      busyIDs() == routes.state(busyStore).busyIDs,
      !notifies(readBusy) { busyStore.select(primary) },
      run(host) { $0.statuses[pageID]?.isLoading = false }.status(of: pageID)?.isLoading == false,
      busyIDs().isEmpty)
    busyStore.closeSplit()
    let uShell = busyStore.open(term()).id
    chk(
      run(busyStore) { $0.noteBusy([uShell]) }.unread.isEmpty,
      run(busyStore) { $0.noteBusy([]) }.pick(primary).unread == [uShell],
      busyStore.pick(uShell).unread.isEmpty,
      [
        (TabStatus.none, true, TabStatus.unread), (.exited, true, .unread),
        (.needsYou, true, .needsYou), (.running, true, .running), (.none, false, .none),
      ].allSatisfy { TabAdapter.status($0.0, isUnread: $0.1) == $0.2 })
  }
}

@Suite("Routing and deep links")
struct RoutingTests {
  private let local: URL
  private let team: URL
  init() throws {
    (local, team) = (try testURL(localBase), try testURL("https://team.example.com/omnigent"))
  }

  @Test func destinationsSettingsPlansInvitesAndHistory() throws {
    let gen = SettingsDestination.tab(SettingsNavigator.generalTab)
    let sess = try testURL("https://omni.example/c/conv_1")
    let ans = OmnigentUIComponents.Row(id: "msg_2", role: .assistant, responseId: "resp_9")
    let prm = OmnigentUIComponents.Row(id: "msg_1", role: .user, responseId: "resp_9")
    let live = OmnigentUIComponents.Row(id: "live:x", role: .assistant, isEphemeral: true)
    func msgURL(_ row: OmnigentUIComponents.Row, _ url: URL? = sess) -> String? {
      ConversationContainer.messageURL(row, in: url)?.absoluteString
    }
    let (bad, locURL) = (try testURL("not a server"), "omnigent://127.0.0.1:6767")
    let (otherLink, convA) = (
      "omnigent://other.example.com/c/abc", DeepLinkRoute.conversation(sessionID: "abc")
    )
    let cases: [(String, URL?, Bool, [URL], SceneLinkPlan)] = [
      ("\(locURL)/c/abc", local, true, [], .apply(convA)),
      ("\(locURL)/c/abc", local, false, [], .applyWhenReady(convA)),
      ("\(locURL)/register?invite=tok", local, false, [], .apply(.register(invite: "tok"))),
      (
        "omnigent://team.example.com/c/abc", local, true, [local, team], .switchServer(team, convA)
      ),
      (otherLink, local, true, [team], .confirm), (otherLink, nil, false, [], .confirm),
      ("\(locURL)/", nil, false, [bad, local], .switchServer(local, .home)),
    ]
    let spelled = try testURL("HTTP://127.0.0.1:6767//")
    let mounted = try testURL("https://team.example.com/omnigent/")
    let tabs = SessionTabGroups()
    var (history, capped) = (PageHistory(), PageHistory())
    for page in [SidebarDestination.inbox, .session("gone"), .inbox] { history.leave(page) }
    history.remove(sessions: ["gone"])
    for idx in 0..<60 { capped.leave(.session("s\(idx)")) }
    try chk(
      [
        (DeepLinkPage.newSession, SidebarDestination.newSession), (.usage, .usage),
        (.automations, .automations), (.inbox, .inbox), (.canvas, .canvas),
      ].allSatisfy { DeepLinkDestinations.selection(for: $0.0) == $0.1 },
      [
        (nil as String?, gen), ("general", gen), ("shortcuts", gen),
        ("appearance", .tab(SettingsNavigator.appearanceTab)),
        ("mcp", .server(url: localBase, pane: .mcp)),
        ("custom-agents", .server(url: localBase, pane: .customAgents)),
        ("import", .server(url: localBase, pane: .importSessions)),
        ("archived", .server(url: localBase, pane: .archived)),
      ].allSatisfy { DeepLinkDestinations.settings(section: $0.0, server: localBase) == $0.1 },
      msgURL(ans) == "\(sess)?message=resp_9", msgURL(prm) == "\(sess)?message=msg_1",
      msgURL(live) == nil, msgURL(ans, nil) == nil,
      [
        (SceneReturn.Phase.background, SceneReturn.Phase.inactive, false, false),
        (.background, .active, false, false), (.background, .inactive, true, true),
        (.background, .active, true, true), (.inactive, .active, true, false),
        (.active, .background, true, false),
      ].allSatisfy { SceneReturn.isReturn(from: $0.0, to: $0.1, hasBeenActive: $0.2) == $0.3 },
      cases.allSatisfy {
        SceneLinkPlan.plan(
          try OmnigentDeepLink(parsing: $0.0), sceneServer: $0.1, isReady: $0.2, knownServers: $0.3)
          == $0.4
      },
      ServerSession.sameServer(spelled, local), !ServerSession.sameServer(local, team),
      !ServerSession.sameServer(nil, local), !ServerSession.sameServer(nil, nil),
      SceneLinkPlan.inviteLink(server: mounted, invite: "a b")
        == "https://team.example.com/omnigent/register?invite=a%20b",
      SceneLinkPlan.inviteLink(server: local, invite: "tok") == "\(localBase)/register?invite=tok",
      !tabs.visit(.session("a")).visit(.session("a")).history.canGoBack,
      tabs.visit(.inbox).visit(.session("b")).history.canGoBack, !tabs.history.canGoForward,
      tabs.back().page == .inbox, tabs.back().page == .session("a"), !tabs.history.canGoBack,
      tabs.back().fwd().page == .inbox, !tabs.visit(.automations).history.canGoForward,
      tabs.back().page == .inbox, !tabs.drop(["a"]).history.canGoBack,
      history.back == [.inbox], capped.back.count == PageHistory.limit,
      capped.back.first == .session("s10"))
  }
}

#if os(macOS)
  extension TabStoreTests {
    @Test func compactPaneHeader() throws {
      let (session, store) = (try ServerSession.demo(), TabStore(tilingEnabled: true))
      let cid = store.open(chat("session")).id
      let tab = try #require(store.split(cid, .columns).selected)
      for width: CGFloat in [440, 210] {
        let pane = WorkspacePane(tab: tab, store: store, session: session, browser: nil) { _ in
          NSView()
        }
        let screen = openWin(pane.makeView(in: .init()), width, 100)
        defer { screen.close() }
        let (sel, close, more) = (
          try screen.center(of: "workspace-pane-tab-\(tab.id)"),
          try screen.center(of: "workspace-pane-close-\(tab.id)"),
          "workspace-pane-actions-\(tab.id)"
        )
        chk(sel.x > 0, sel.x < close.x, close.x < width)
        if width == 210 {
          let acts = try screen.center(of: more)
          let menu = try #require(try screen.contextMenu(at: acts))
          SystemSideEffects.chooseFromMenus("Hide Pane")
          defer { SystemSideEffects.reset() }
          try screen.click(acts)
          chk(
            sel.x < acts.x, acts.x < close.x, menu.item(withTitle: "Split Right") != nil,
            menu.item(withTitle: "Split Down") != nil, store.tab(tab.id) != nil,
            store.visibleIDs == [cid])
        } else {
          #expect(throws: OffscreenWindowError.notFound(more)) { try screen.center(of: more) }
          #expect(try screen.center(of: "workspace-pane-hide-\(tab.id)").x < close.x)
        }
      }
    }
  }
#endif

#if os(iOS)
  extension RoutingTests {
    @Test func phoneActivityEarlyLinksAndLaunchWait() async throws {
      let req = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let copy = try #require(PhoneWindowRequest(activity: req.activity()))
      let saved = try #require(PhoneWindowRequest(activity: req.activity(restoring: true)))
      let other = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let demo = try ServerSession.demo()
      defer { demo.connection.disconnect() }
      let sel = NativeValue<SidebarDestination?>.local(nil)
      var switches: [URL] = []
      let early = PhoneDeepLinks(selection: sel) { switches.append($0) }
      let dest = try testURL("omnigent://team.example.com/c/conv_a")
      chk(
        copy == req, saved.window == req.window, saved.serverURL == req.serverURL,
        saved.sessionID == nil, !req.activity().isEligibleForHandoff, other.window != req.window,
        PhoneWindowRequest(activity: NSUserActivity(activityType: "other")) == nil,
        early.receive(dest) == true, switches.isEmpty)
      for _ in 0..<2 {
        early.update(session: demo, restoringServer: local, knownServers: [team], in: .init())
      }
      let pageSel = NativeValue<SidebarDestination?>.local(nil)
      let links = PhoneDeepLinks(selection: pageSel) { _ in Issue.record("unexpected switch") }
      links.update(session: demo, restoringServer: local, knownServers: [], in: .init())
      try chk(
        switches == [team],
        early.receive(testURL(PairingCode(serverURL: team.absoluteString).text)) == false,
        links.receive(testURL("omnigent://127.0.0.1:6767/usage")) == true, pageSel.value == nil)
      await demo.signIn.connectNow(ServerSession.demoServerURL)
      links.update(session: demo, knownServers: [], in: .init())
      chk(
        pageSel.value == .usage,
        run(pageSel) {
          $0.value = .newSession
          links.update(session: demo, knownServers: [], in: .init())
        }.value == .newSession)
    }
  }
#endif
