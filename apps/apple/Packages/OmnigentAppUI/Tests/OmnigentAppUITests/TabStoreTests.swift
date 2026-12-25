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
    _ = (store.navigate(to: chat("s2")) { _ in true }, store.replace(cid, with: .inbox))
    chk(store.tab(cid)?.content == chat(), store.tabs.contains { $0.content == .inbox })
    let trm = run(store) { $0.closeOthers(cid) }.open(term("s1", "t"), placement: .end).id
    let wtb = store.open(web(), placement: .end).id
    let norm = [AppTab(id: "t", content: term("s", "t")), AppTab(id: "c", content: chat("s"))]
    chk(
      [(trm, 0, [cid, trm, wtb]), (cid, 1, [wtb, cid, trm]), (cid, 0, [cid, wtb, trm])].allSatisfy {
        store.shift($0.0, $0.1).tabs.map(\.id) == $0.2
      }, TabStore(TabWindowSnapshot(tabs: norm)).tabs.map(\.id) == ["c", "t"])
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
    let (blankA, blankB) = (run(store) { $0.open(term()) }.open(.newTab).id, store.open(.newTab).id)
    chk(
      store.tabs.prefix(3).map(\.content) == [chat(), term(), chat("s2")],
      store.tabs.count { $0.content == .newTab } == 2,
      run(store) { $0.navigate(to: chat("s3")) }.tab(blankB)?.content == chat("s3"),
      run(store.pick(blankA)) { $0.navigate(to: chat()) }.selectedID == first,
      !store.tabs.contains { $0.content == .newTab })
    let reopen = TabStore()
    let sideIDs = ["a", "b", "c"].map { reopen.open(side($0), placement: .end).id }
    #expect(reopen.pick(sideIDs[1]).drop(sideIDs[1]).selectedID == sideIDs[2])
    let back = try req(reopen.drop(sideIDs[2]).reopenClosed())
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
    let tab = try req(storeA.tabs.first)
    let place = try req(grp.readingPlace(for: tab))
    chk(
      grp.readingPlace(for: storeA.open(.sideChatSession(parentID: "s1", childID: "child")))
        !== place, grp.readingPlace(for: storeA.open(.newTab)) == nil,
      grp.visit(.session("s2")).visit(.session("s1")).readingPlace(for: tab) === place,
      SessionTabGroups().readingPlace(for: tab) !== place,
      run(grp) { $0.reset() }.readingPlace(for: tab) !== place)
    let shellTab = try req(grp.visit(.session("one")).current).open(term("one", "t")).id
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
      let cid = store.open(chat("s")).id
      let (shell, pin) = (store.open(term("s", "term")).id, store.open(.newTab).id)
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
    let blank = try req(store.split(cid, .columns).selected)
    let swapped = try req(store.currentLayout).moving(cid, to: blank.id, edge: nil)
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
    let blankTwo = try req(store.split(cid, .rows).selectedID)
    chk(
      store.req(shell).closingShell == shell,
      run(store) { $0.closingShell = nil }.req(blankTwo).tab(blankTwo) == nil,
      store.currentLayout?.paneNumbers == [cid: 1, shell: 2], store.req(cid).selectedID == shell,
      store.layout == nil, store.tab(cid) != nil, store.req(shell).closingShell == nil,
      run(store) { $0.movePane(cid, beside: shell, edge: .above) }.req(shell).closeShell(shell)?
        .terminalID == "shell", store.selectedID == cid)
    let tShell = store.drop(blank.id).open(term("session", "shell")).id
    let bottom = try req(store.put(tShell, .trailing).split(tShell, .rows).selectedID)
    #expect(Set(store.keptAlive(limit: 0).map(\.id)) == [cid, tShell, bottom])
    _ = (store.movePane(cid, beside: bottom, edge: .below), store.resizePane(at: [], to: 0.7))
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
    let grpA = try req(grp.current)
    let grpChat = try req(grpA.selected)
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
    let browserTab = try req(grp.visit(.session("a")).open(web(), select: false)).id
    grpA.show(browserTab, in: .trailing)
    let grpB = grp.group("b")
    let (prev, readAlive) = (try req(grpB.selectedID), { _ = grp.keptAlive() })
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
    let (shownID, otherID) = (try req(keys.last), try req(keys.first))
    let shownStore = try req(own.visit(.session(shownID)).current)
    let otherStore = own.group(otherID)
    let (shownTab, otherTab) = (try req(shownStore.selected).id, try req(otherStore.selected).id)
    let (readTab, session) = try ({ _ = own.tab(shownTab) }, ServerSession.demo())
    let busyStore = try req(session.tabs.visit(.session("one")).current)
    let (primary, pageID, host) = (try req(busyStore.selectedID), UUID(), StubBrowserHost())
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
  #if os(macOS)
    @Test func compactPaneHeader() throws {
      let (session, store) = (try ServerSession.demo(), TabStore(tilingEnabled: true))
      let cid = store.open(chat("session")).id
      let tab = try req(store.split(cid, .columns).selected)
      for width: CGFloat in [440, 210] {
        let pane = WorkspacePane(tab: tab, store: store, session: session, browser: nil) { _ in
          NSView()
        }
        let screen = openWin(pane.makeView(in: .init()), width, 100)
        defer { screen.close() }
        let sel = try screen.center(of: "workspace-pane-tab-\(tab.id)")
        let close = try screen.center(of: "workspace-pane-close-\(tab.id)")
        let more = "workspace-pane-actions-\(tab.id)"
        chk(sel.x > 0, sel.x < close.x, close.x < width)
        if width == 210 {
          let acts = try screen.center(of: more)
          let menu = try req(try screen.contextMenu(at: acts))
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
  #endif
}

@Suite("Routing and deep links") struct RoutingTests {
  private struct PlanCase {
    let raw: String
    let scene: URL?
    let ready: Bool
    let known: [URL]
    let plan: SceneLinkPlan
  }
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
    let otherLink = "omnigent://other.example.com/c/abc"
    let convA = DeepLinkRoute.conversation(sessionID: "abc")
    let cases = [
      PlanCase(raw: "\(locURL)/c/abc", scene: local, ready: true, known: [], plan: .apply(convA)),
      PlanCase(
        raw: "\(locURL)/c/abc", scene: local, ready: false, known: [], plan: .applyWhenReady(convA)),
      PlanCase(
        raw: "\(locURL)/register?invite=tok", scene: local, ready: false, known: [],
        plan: .apply(.register(invite: "tok"))),
      PlanCase(
        raw: "omnigent://team.example.com/c/abc", scene: local, ready: true, known: [local, team],
        plan: .switchServer(team, convA)),
      PlanCase(raw: otherLink, scene: local, ready: true, known: [team], plan: .confirm),
      PlanCase(raw: otherLink, scene: nil, ready: false, known: [], plan: .confirm),
      PlanCase(
        raw: "\(locURL)/", scene: nil, ready: false, known: [bad, local],
        plan: .switchServer(local, .home)),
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
          try OmnigentDeepLink(parsing: $0.raw), sceneServer: $0.scene, isReady: $0.ready,
          knownServers: $0.known) == $0.plan
      }, ServerSession.sameServer(spelled, local), !ServerSession.sameServer(local, team),
      !ServerSession.sameServer(nil, local), !ServerSession.sameServer(nil, nil),
      SceneLinkPlan.inviteLink(server: mounted, invite: "a b")
        == "https://team.example.com/omnigent/register?invite=a%20b",
      SceneLinkPlan.inviteLink(server: local, invite: "tok") == "\(localBase)/register?invite=tok",
      !tabs.visit(.session("a")).visit(.session("a")).history.canGoBack,
      tabs.visit(.inbox).visit(.session("b")).history.canGoBack, !tabs.history.canGoForward,
      tabs.back().page == .inbox, tabs.back().page == .session("a"), !tabs.history.canGoBack,
      tabs.back().fwd().page == .inbox, !tabs.visit(.automations).history.canGoForward,
      tabs.back().page == .inbox, !tabs.drop(["a"]).history.canGoBack, history.back == [.inbox],
      capped.back.count == PageHistory.limit, capped.back.first == .session("s10"))
  }
  #if os(iOS)
    @Test func phoneActivityEarlyLinksAndLaunchWait() async throws {
      let reqItem = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let copy = try req(PhoneWindowRequest(activity: reqItem.activity()))
      let saved = try req(PhoneWindowRequest(activity: reqItem.activity(restoring: true)))
      let other = PhoneWindowRequest(serverURL: team.absoluteString, sessionID: "conv_a")
      let demo = try ServerSession.demo()
      defer { demo.connection.disconnect() }
      let sel = NativeValue<SidebarDestination?>.local(nil)
      var switches: [URL] = []
      let early = PhoneDeepLinks(selection: sel) { switches.append($0) }
      let dest = try testURL("omnigent://team.example.com/c/conv_a")
      chk(
        copy == reqItem, saved.window == reqItem.window, saved.serverURL == reqItem.serverURL,
        saved.sessionID == nil, !reqItem.activity().isEligibleForHandoff,
        other.window != reqItem.window,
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
  #endif
}

@Suite("Tab persistence") struct TabPersistenceTests {
  private struct TabPair {
    let pers: TabPersistence
    let first: SessionTabGroups
    let second: SessionTabGroups
    let winOne: UUID
    let winTwo: UUID
  }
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
  private func claim(_ pers: TabPersistence, _ win: UUID = UUID(), viewer: String? = nil)
    -> SidebarDestination?
  { pers.claim(window: win, server: server, viewerID: viewer) }
  private func rec(_ pers: TabPersistence, _ map: [String: Bool], viewer: String) -> Bool {
    pers.reconcileUnavailable(map, server: server, viewerID: viewer)
  }
  private func pair(
    _ dir: URL, viewer: String? = nil, release: @escaping @MainActor (AppTab) -> Void = { _ in }
  ) -> TabPair {
    let pers = TabPersistence(directory: dir, debounce: .seconds(60))
    let (first, second, winOne, winTwo) = (SessionTabGroups(), SessionTabGroups(), UUID(), UUID())
    bind(first, win: winOne, to: pers, viewer: viewer)
    bind(second, win: winTwo, to: pers, viewer: viewer, release: release)
    return TabPair(pers: pers, first: first, second: second, winOne: winOne, winTwo: winTwo)
  }
  @Test func roundTripDefaultsWindowCloseAndRestoration() async throws {
    try withTempDir("omnigent-tabs") { dir in
      let (win, groups) = (UUID(), SessionTabGroups())
      let first = TabPersistence(directory: dir, debounce: .milliseconds(1))
      #expect(claim(first, win) == nil)
      bind(groups, win: win, to: first)
      let store = try req(groups.visit(.session("plain")).visit(.session("s1")).current)
      let cid = try req(store.selected).id
      store.open(term("s1", "t1"), title: "zsh")
      let page = store.open(web(), browserState: Data("page".utf8)).id
      let gone = store.pin(cid).open(side("s1", "r1"), title: "Why?").id
      _ = (store.drop(gone).pick(page), groups.show(.inbox))
      let second = TabPersistence(directory: dir)
      let (relaunched, restored) = (UUID(), SessionTabGroups())
      chk(
        run(first) { $0.flush() }.issue == nil, claim(second, relaunched) == .inbox,
        claim(second) == nil, saved(second, "plain") == nil)
      bind(restored, win: relaunched, to: second)
      let grp = try req(restored.visit(.session("s1")).current)
      chk(
        grp.tabs.map(\.content) == store.tabs.map(\.content), grp.tabs.first?.isPinned == true,
        grp.selectedID == page, grp.closed.map(\.id) == [gone], grp.materialized == [page],
        saved(
          run(TabPersistence(directory: dir)) { _ in
            _ = (groups.removeSessions(["s1"]), first.flush())
          }, "s1") == nil)
      let (kept, busy) = (UUID(), try req(groups.visit(.session("busy")).current))
      let busyShell = busy.open(term("busy", "t")).id
      first.register(window: kept, server: server) { TabWindowState(page: .canvas) }
      _ = (first.flush(), first.windowClosed(win))
      let after = TabPersistence(directory: dir)
      chk(claim(after, win) == .canvas, claim(after) == nil, saved(after, "busy")?.tabs.count == 2)
      _ = (busy.closeShell(busyShell), busy.select(busy.tabs[0].id))
      _ = (bind(groups, win: kept, to: first), first.flush())
      #expect(saved(TabPersistence(directory: dir), "busy") == nil)
    }
    let conn = try await signedInStore(threeSessionServer(), listLoaded: true)
    let session = ServerSession(connection: conn, opener: ExternalURLOpener { _ in true })
    let (owner, ctx) = (WindowTabRestoration(), TabWindowContext())
    let nav = owner.navigation
    nav.selection = .inbox
    for _ in 0..<2 {
      owner.start(session: session, context: ctx)
      await wait { session.tabs.page == .inbox }
    }
    let grp = session.tabs.group("conv_a")
    let bgTab = grp.open(web(), select: false).id
    _ = (grp.noteBusy([bgTab]), session.tabs.show(.session("conv_a")))
    await wait { session.openSessionIDs.contains("conv_a") && grp.unread.contains(bgTab) }
    #expect(nav.selection == .session("conv_a"))
    nav.selection = .newSession
    session.tabs.show(.inbox)
    await wait { nav.selection == .newSession && session.tabs.page == .newSession }
    for expected in [SidebarDestination.inbox, .session("conv_a")] {
      session.tabs.goBack()
      await wait { nav.selection == expected }
    }
    owner.stop()
    nav.selection = nil
    _ = await (conn.apply(.sessionListChanged(change: .remove(ids: ["conv_a"]))), Task.yield())
    #expect(session.tabs.page == .session("conv_a"))
  }
  @Test func viewerIsolationUnavailableReconcileAndRebind() throws {
    try withTempDir("omnigent-iso") { root in
      let acctDir = root.appending(path: "acct")
      let (scopedPair, second) = (pair(acctDir, viewer: "Reader"), SessionTabGroups())
      bind(second, win: UUID(), to: scopedPair.pers, viewer: "reader")
      let firstGrp = scopedPair.first.group("shared")
      let page = firstGrp.open(web()).id
      let (other, peer) = (second.group("shared"), scopedPair.second.group("shared"))
      let shell = firstGrp.open(term("shared", "term")).id
      _ = (second.removeSessions(["shared"]), scopedPair.pers.flush())
      let check = TabPersistence(directory: acctDir)
      chk(
        other.tab(page) == nil, peer.tab(page) != nil, other.tab(shell) == nil,
        peer.tab(shell) != nil, saved(check, "shared", viewer: "reader") == nil,
        saved(check, "shared", viewer: "Reader")?.tabs.last?.id == shell)
      let vid = "viewer"
      for peerCloses in [false, true] {
        let dir = root.appending(path: "unavail-\(peerCloses)")
        let ctx = pair(dir, viewer: vid)
        let retPage = ctx.first.group("returning").open(web()).id
        let peerGrp = ctx.second.group("returning")
        for id in ["absent", "archived", "deleted"] { ctx.first.group(id).open(web()) }
        ctx.first.suspendSessions(["returning", "absent", "archived", "deleted"])
        ctx.first.suspendSessions(["returning"])
        let added = peerGrp.open(web(), browserState: Data("new page".utf8))
        ctx.pers.flush()
        let bgd = TabPersistence(directory: dir)
        _ = rec(bgd, ["returning": false], viewer: vid)
        let bgTabs = saved(bgd, "returning", win: ctx.winTwo, viewer: vid)
        peerGrp.close(retPage)
        if peerCloses {
          ctx.pers.unregister(window: ctx.winTwo, server: server, keepRecord: false, viewerID: vid)
        } else {
          ctx.second.suspendSessions(["returning"])
        }
        _ = (ctx.pers.removeSessions(["deleted"], server: server, viewerID: vid), ctx.pers.flush())
        let next = TabPersistence(directory: dir)
        let rest: (String) -> TabWindowSnapshot? = { saved(next, $0, win: ctx.winOne, viewer: vid) }
        chk(
          bgTabs?.tabs.suffix(2).map(\.id) == [retPage, added.id],
          !rec(next, ["returning": false], viewer: "other"), rest("returning") == nil,
          rec(next, ["returning": false, "archived": true, "deleted": false], viewer: vid))
        let layout = try req(rest("returning"))
        chk(
          layout.tabs.map(\.id) == peerGrp.tabs.map(\.id), layout.closed.map(\.id) == [retPage],
          rest("absent") == nil, layout.tabs.last?.browserState == added.browserState,
          !rec(next, ["archived": false], viewer: vid), rest("archived") == nil,
          rest("deleted") == nil)
      }
      let rebDir = root.appending(path: "rebind")
      let reb = pair(rebDir, viewer: vid)
      let (orig, peerGrp) = (reb.first.group("s").open(web()).id, reb.second.group("s"))
      let stale = peerGrp.snapshot
      _ = (reb.first.suspendSessions(["s"]), peerGrp.replace(orig, with: .newTab))
      #expect(SessionTabGroups.isDefault(peerGrp.drop(orig).snapshot))
      reb.pers.unregister(window: reb.winTwo, server: server, keepRecord: true, viewerID: vid)
      let rebound = SessionTabGroups()
      bind(rebound, win: reb.winTwo, to: reb.pers, viewer: vid)
      _ = (rebound.group("s").restore(stale), reb.pers.flush())
      let after = TabPersistence(directory: rebDir)
      chk(
        rec(after, ["s": false], viewer: vid),
        saved(after, "s", win: reb.winOne, viewer: vid) == nil)
    }
  }
  @Test func autosaveFlushAndFailedSaveRetry() async throws {
    try await withTempDir("omnigent-auto") { root in
      let (autoDir, resume) = (root.appending(path: "auto"), DispatchSemaphore(value: 0))
      let (started, signal) = AsyncStream<Bool>.makeStream()
      let store = TabPersistence(directory: autoDir, debounce: .milliseconds(1)) { file, url in
        if file.windows.first?.page == .inbox {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else {
            throw CocoaError(.userCancelled)
          }
        }
        try file.write(to: url)
      }
      let (win, tabs) = (UUID(), SessionTabGroups().visit(.inbox))
      store.register(window: win, server: server) { TabWindowState(page: tabs.page) }
      var starts = started.makeAsyncIterator()
      #expect(await starts.next() == false)
      _ = (tabs.show(.usage), store.scheduleSave(server: server), resume.signal(), store.flush())
      chk(store.issue == nil, claim(TabPersistence(directory: autoDir), win) == .usage)
      for debounced in [false, true] {
        let dir = root.appending(path: "fail-\(debounced)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: dir)
        let (failWin, grp) = (UUID(), SessionTabGroups())
        let pers = TabPersistence(directory: dir, debounce: .milliseconds(1))
        pers.register(window: failWin, server: server, viewerID: "owner") {
          TabWindowState(page: grp.page, groups: grp.groups.mapValues(groupState))
        }
        if debounced {
          await wait("fail", timeout: .seconds(10)) { pers.issue != nil }
        } else {
          pers.flush()
        }
        #expect(pers.issue?.description.hasPrefix("Tabs could not be saved") == true)
        try FileManager.default.removeItem(at: dir)
        let tab = grp.group("s").open(web()).id
        pers.register(window: failWin, server: server, viewerID: "peer") {
          TabWindowState(page: .inbox)
        }
        #expect(run(pers) { $0.flush() }.issue == nil)
        _ = (grp.group("s").open(.newTab), pers.flush())
        let check = TabPersistence(directory: dir)
        chk(
          saved(check, "s", win: failWin, viewer: "owner")?.selectedID == tab,
          saved(check, "s", win: failWin, viewer: "peer") == nil,
          claim(check, failWin, viewer: "peer") == .inbox)
      }
    }
  }
  @Test func formatMigrationVersionLimitSessionCapAndGrouping() throws {
    try withTempDir("omnigent-mig") { root in
      let dir = root.appending(path: "mig")
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let file = dir.appending(path: "\(TabPersistence.key(server)).json")
      let rawV1 =
        #"{"version":1,"server":"\#(server)","windows":[{"window":"\#(UUID().uuidString)","launch":"\#(UUID().uuidString)","savedAt":"2026-11-01T10:00:00Z","selectedID":"t","closed":[],"tabs":[{"id":"a","isPinned":false,"content":{"hologram":{"sessionID":"x"}}},{"id":"b","isPinned":false,"content":{"chat":{"sessionID":"s"}}},{"id":"t","isPinned":false,"content":{"terminal":{"sessionID":"s","terminalID":"zsh"}}},{"id":"c","isPinned":false,"content":{"chat":{"sessionID":"u"}}}]}]}"#
      try Data(rawV1.utf8).write(to: file)
      let reader = TabPersistence(directory: dir)
      chk(claim(reader) == .session("s"), reader.issue != nil, saved(reader, "u") == nil)
      let loaded = try req(saved(reader, "s"))
      chk(loaded.tabs.map(\.id) == ["b", "t"], loaded.selectedID == "t")
      func writeSplit(_ splitJSON: String) throws {
        let rec =
          #"{"window":"\#(UUID().uuidString)","launch":"\#(UUID().uuidString)","savedAt":"2026-11-01T10:00:00Z","selectedID":"a","closed":[],"split":\#(splitJSON),"tabs":[{"id":"a","isPinned":false,"content":{"chat":{"sessionID":"s"}}},{"id":"b","isPinned":false,"content":{"terminal":{"sessionID":"s","terminalID":"t"}}}]}"#
        try Data(#"{"version":1,"server":"\#(server)","windows":[\#(rec)]}"#.utf8).write(to: file)
      }
      try writeSplit(#"{"version":9,"trailingIDs":["b"],"focused":"leading","fraction":0.5}"#)
      let newer = TabPersistence(directory: dir)
      chk(claim(newer) == .session("s"), newer.issue?.description.contains("newer version") == true)
      let newerSaved = try req(saved(newer, "s"))
      try writeSplit(#"{"version":1,"trailingIDs":"b"}"#)
      let broken = try req(saved(TabPersistence(directory: dir), "s"))
      let futBytes = Data(
        #"{"version":\#(TabPersistence.version + 1),"server":"\#(server)","windows":[]}"#.utf8)
      try futBytes.write(to: file)
      let future = TabPersistence(directory: dir, debounce: .milliseconds(1))
      chk(
        newerSaved.tabs.map(\.id) == ["a", "b"], newerSaved.split == nil, broken.tabs.count == 2,
        broken.split == nil, claim(future) == nil,
        future.issue?.description.contains("newer version") == true)
      future.flush()
      #expect(try Data(contentsOf: file) == futBytes)
      let win = UUID()
      let capped = TabPersistence(
        directory: root.appending(path: "cap"), debounce: .milliseconds(1))
      let snap = TabWindowSnapshot(tabs: [AppTab(content: .inbox)], selectedID: nil)
      let base = Date(timeIntervalSince1970: 1_000)
      let states = Dictionary(
        uniqueKeysWithValues: (0...TabPersistence.sessionLimit).map {
          ("s\($0)", TabGroupState(snapshot: snap, changedAt: base.addingTimeInterval(Double($0))))
        })
      capped.register(window: win, server: server) { TabWindowState(page: nil, groups: states) }
      capped.flush()
      chk(saved(capped, "s0", win: win) == nil, saved(capped, "s1", win: win) != nil)
    }
    func tab(_ id: String, _ content: AppTabContent) -> AppTab { AppTab(id: id, content: content) }
    let grp = TabMigration.group(
      TabWindowSnapshot(
        tabs: [
          tab("early", web()), tab("a", chat("a")), tab("a-shell", term("a", "t")),
          tab("a-page", web()), tab("blank", .newTab), tab("inbox", .inbox), tab("b", chat("b")),
          tab("b-side", side("b", "r")),
        ], selectedID: "b-side", closed: [tab("gone", term("a", "x")), tab("gone-page", web())]))
    let splitSnap = TabSplitSnapshot(
      trailingIDs: ["a-shell", "b"], focused: .trailing, otherSelectedID: "a", fraction: 0.4)
    let mig = TabMigration.group(
      TabWindowSnapshot(
        tabs: [
          tab("a", chat("a")), tab("a-shell", term("a", "t")), tab("b", chat("b")),
          tab("canvas", .canvas),
        ], selectedID: "canvas", split: splitSnap))
    chk(
      grp.page == chat("b"), grp.groups["b"]?.selectedID == "b-side",
      grp.groups["a"]?.tabs.map(\.id) == ["early", "a", "a-shell", "a-page"],
      grp.groups["b"]?.tabs.map(\.id) == ["b", "b-side"], grp.groups["a"]?.selectedID == nil,
      grp.groups["a"]?.closed.map(\.id) == ["gone"],
      grp.groups["b"]?.closed.map(\.id) == ["gone-page"], mig.page == .canvas,
      mig.groups["a"]?.split?.trailingIDs == ["a-shell"], mig.groups["a"]?.split?.fraction == 0.4,
      mig.groups["b"]?.split == nil)
  }
  @Test func liveMembershipSharedOpenAndLocalResources() throws {
    try withTempDir("omnigent-live") { root in
      let liveDir = root.appending(path: "live")
      let ctx = pair(liveDir)
      let left = try req(ctx.first.visit(.session("s")).current)
      let shell = left.open(term("s", "term")).id
      let right = try req(ctx.second.visit(.session("s")).current)
      chk(right.tabs.map(\.content) == left.tabs.map(\.content), right.selectedID == shell)
      let cid = try req(right.tabs.first).id
      let extraShell = run(left) { _ in right.select(cid) }.open(term("s", "t2")).id
      chk(right.selectedID == cid, !right.materialized.contains(extraShell))
      let sideID = right.open(side("s", "side")).id
      let extra = left.open(.newTab, placement: .end, select: false).id
      chk(
        right.shift(extra, 1).tabs.map(\.id) == left.tabs.map(\.id), left.tabs[1].id == extra,
        run(left) { _ in right.close(extra) }.tab(extra) == nil, left.selectedID == extraShell,
        run(right) { _ in left.setPinned(sideID, true) }.tabs.first?.id == sideID,
        right.tabs.first?.isPinned == true)
      _ = (right.put(cid, .trailing).setSplitFraction(0.67), left.select(shell))
      let partner = right.splitState
      ctx.first.show(.inbox)
      let child = right.open(.subagent(parentID: "s", childID: "child"), select: false).id
      chk(partner?.fraction == 0.67, left.split == nil, left.tab(child) != nil)
      _ = try req(right.detach(child))
      let detached = SessionTabGroups()
      _ = (bind(detached, win: UUID(), to: ctx.pers), ctx.pers.flush())
      let launch = TabPersistence(directory: liveDir)
      let restL = TabStore(try req(saved(launch, "s", win: ctx.winOne)))
      let restR = TabStore(try req(saved(launch, "s", win: ctx.winTwo)))
      chk(
        left.tab(child) == nil, left.closed.isEmpty, right.splitState == partner,
        detached.visit(.session("child")).selected?.content == chat("child"),
        claim(launch, ctx.winOne) == .inbox, claim(launch, ctx.winTwo) == .session("s"),
        restL.selectedID == left.selectedID, restL.split == nil,
        restR.splitState == right.splitState, Set(restL.tabs.map(\.id)) == Set(left.tabs.map(\.id)),
        Set(restR.tabs.map(\.id)) == Set(left.tabs.map(\.id)))
      let repDir = root.appending(path: "rep")
      var (released, retired) = ([] as [AppTabContent], [] as [AppTabContent])
      let rep = pair(repDir) { released.append($0.content) }
      let (repL, repR) = (rep.first.group("s"), rep.second.group("s"))
      let page = repL.open(web(), browserState: Data([12]))
      let replica = try req(repR.tab(page.id))
      repR.record(page.id, title: "Another page", browserState: Data([34]))
      _ = (repL.setPinned(page.id, true), rep.pers.flush())
      let check = TabPersistence(directory: repDir)
      let savedOne = try req(saved(check, "s", win: rep.winOne))
      let savedTwo = try req(saved(check, "s", win: rep.winTwo))
      chk(
        replica.content != page.content, replica.browserState == Data([12]),
        repR.tab(page.id)?.browserState == Data([34]),
        repR.tab(page.id)?.content == replica.content,
        savedOne.tabs.first { $0.id == page.id }?.browserState == Data([12]),
        savedTwo.tabs.first { $0.id == page.id }?.browserState == Data([34]))
      let remote = AppTabContent.remoteBrowser(sessionID: "s", tabID: "stream")
      let streamed = try req(repL.replace(page.id, with: remote))
      repL.willClose = { tab in run(tab) { retired.append($0.content) } }
      repR.willClose = { _ in
        run(streamed) { _ in Issue.record("peer must only detach local stream") }
      }
      chk(
        released == [replica.content], repR.tab(streamed.id)?.content == remote,
        repL.drop(streamed.id).closed.map(\.id) == repR.closed.map(\.id), retired == [remote],
        released == [replica.content, remote])
      rep.pers.windowClosed(rep.winTwo)
      #expect(repR.tab(repL.open(.newTab).id) == nil)
    }
  }
  #if os(iOS)
    @Test func previewPicturesFollowReplacementAccountAndLifetime() throws {
      let pic = try req(
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { ctx in
          _ = (UIColor.blue.setFill(), ctx.fill(ctx.format.bounds))
        }.cgImage)
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "first")
      let (first, tabs) = try (groups.previews, req(groups.visit(.session("chat")).current))
      let (tab, before) = (tabs.open(.newTab), tabs.snapshot)
      let tabIdx = try req(before.tabs.firstIndex { $0.id == tab.id })
      let after = mod(before) { $0.tabs[tabIdx].content = term("chat", "shell") }
      func checkClears(_ id: String = tab.id, _ act: () throws -> Void) rethrows {
        _ = try (first.store(pic, for: id), act())
        #expect(first.image(for: id) == nil)
      }
      try checkClears { tabs.receive(try req(SharedTabChange(from: before, to: after))) { _ in } }
      checkClears { tabs.restore(before) }
      _ = (first.store(pic, for: tab.id), tabs.select(position: 0))
      chk(
        first.image(for: tab.id) != nil, tabs.drop(tab.id).tab(tab.id) == nil,
        first.image(for: tab.id) == nil)
      let open = tabs.open(.newTab)
      checkClears(open.id) { _ = tabs.replace(open.id, with: web()) }
      first.store(pic, for: "same")
      groups.savedTabAccount = ("server", "second")
      let second = groups.previews
      first.store(pic, for: "same")
      chk(
        first.image(for: "same") == nil, second.image(for: "same") == nil, tabs.previews === second)
      _ = (second.store(pic, for: "same"), groups.reset())
      groups.savedTabAccount = nil
      let out = groups.previews
      out.store(pic, for: "same")
      chk(second.image(for: "same") == nil, out.image(for: "same") == nil)
    }
  #endif
}
