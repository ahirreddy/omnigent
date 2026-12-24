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

@MainActor private final class StubBrowserHost: BrowserTabHosting {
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
  private func chat(_ sid: String = "s1") -> AppTabContent { .chat(sessionID: sid) }
  private func term(_ sid: String = "s1", _ tid: String = "t1") -> AppTabContent {
    .terminal(sessionID: sid, terminalID: tid)
  }
  private func side(_ sid: String = "s1", _ row: String = "r") -> AppTabContent {
    .sideChat(sessionID: sid, rowID: row)
  }
  private func web() -> AppTabContent { .browser(browserID: UUID()) }
  private func roundTrip(_ snap: TabWindowSnapshot, tiled: Bool = true) throws -> TabStore {
    let data = try JSONEncoder().encode(TabGroupRecord(savedAt: .now, snapshot: snap))
    var decoded = try JSONDecoder().decode(TabGroupRecord.self, from: data).snapshot
    let viewData = try JSONEncoder().encode(TabWindowView(decoded))
    try JSONDecoder().decode(TabWindowView.self, from: viewData).restore(into: &decoded)
    return TabStore(SessionTabGroups.normalized(decoded, for: "session"), tilingEnabled: tiled)
  }

  @Test func primaryChatShellConfirmationsOrderAndRemoval() {
    let store = TabStore()
    func tabIDs() -> [String] { store.tabs.map(\.id) }
    let chatTab = store.open(chat())
    let pin = store.open(web())
    store.setPinned(pin.id, true)
    let first = store.open(term("s1", "one"), title: "Shell")
    let second = store.open(term("s1", "two"), title: "Shell")
    let browser = store.open(web())
    #expect(!store.canClose(chatTab.id) && store.canClose(first.id))
    store.close(chatTab.id)
    #expect(store.tab(chatTab.id) != nil && store.detach(chatTab.id) == nil)
    #expect(store.duplicate(chatTab.id) == nil)
    store.closeOthers(chatTab.id)
    #expect(store.tab(browser.id) == nil && store.closed.last?.id == browser.id)
    #expect(store.selectedID == chatTab.id && store.closingShell == first.id)
    #expect(store.requestedTabs(first.id).map(\.id) == [first.id, second.id])
    store.closingShell = nil
    store.requestClose(second.id)
    #expect(store.requestedTabs(second.id).map(\.id) == [second.id])
    let sideTab = store.open(side())
    store.requestClose(sideTab.id)
    store.requestClose(first.id)
    #expect(store.tab(sideTab.id) == nil && store.closeShell(first.id)?.terminalID == "one")
    #expect(store.tab(first.id) == nil && !store.closed.contains { $0.id == first.id })
    store.closeAll()
    #expect(store.closingShell == second.id && store.selectedID == second.id)
    #expect(
      store.closeShell(second.id)?.terminalID == "two" && Set(tabIDs()) == [chatTab.id, pin.id])
    store.closeAll { _ in true }
    #expect(tabIDs() == [chatTab.id] && !store.closed.contains { $0.id == chatTab.id })
    store.navigate(to: chat("s2")) { _ in true }
    store.replace(chatTab.id, with: .inbox)
    #expect(
      store.tab(chatTab.id)?.content == chat() && store.tabs.contains { $0.content == .inbox })
    store.closeOthers(chatTab.id)
    let termTab = store.open(term("s1", "t"), placement: .end)
    let webTab = store.open(web(), placement: .end)
    store.move(termTab.id, to: 0)
    #expect(tabIDs() == [chatTab.id, termTab.id, webTab.id])
    store.move(chatTab.id, to: 1)
    #expect(tabIDs() == [webTab.id, chatTab.id, termTab.id])
    store.move(chatTab.id, to: 0)
    let norm = [AppTab(id: "t", content: term("s", "t")), AppTab(id: "c", content: chat("s"))]
    #expect(TabStore(TabWindowSnapshot(tabs: norm)).tabs.map(\.id) == ["c", "t"])
    store.close(termTab.id)
    let other = store.open(chat("s2"))
    store.select(other.id)
    store.removeSessions(["s1"])
    let stripped = TabStore(TabWindowSnapshot(tabs: [], closed: [AppTab(content: chat("s3"))]))
    #expect(tabIDs() == [webTab.id, other.id] && store.closed.isEmpty && stripped.closed.isEmpty)
  }

  @Test func openNavigateReopenPinningLazyRestoreAndReadingPlace() throws {
    let store = TabStore()
    let first = store.open(chat())
    _ = store.open(chat("s2"))
    #expect(store.open(chat()).id == first.id && store.selectedID == first.id)
    store.open(term())
    let blankA = store.open(.newTab)
    let blankB = store.open(.newTab)
    #expect(store.tabs.prefix(3).map(\.content) == [chat(), term(), chat("s2")])
    #expect(store.tabs.count { $0.content == .newTab } == 2)
    store.navigate(to: chat("s3"))
    #expect(store.tab(blankB.id)?.content == chat("s3"))
    store.select(blankA.id)
    store.navigate(to: chat())
    #expect(store.selectedID == first.id && !store.tabs.contains { $0.content == .newTab })
    let reopen = TabStore()
    let tabA = reopen.open(side("a"), placement: .end)
    let tabB = reopen.open(side("b"), placement: .end)
    let tabC = reopen.open(side("c"), placement: .end)
    reopen.select(tabB.id)
    reopen.close(tabB.id)
    #expect(reopen.selectedID == tabC.id)
    reopen.close(tabC.id)
    let back = try #require(reopen.reopenClosed())
    reopen.close(reopen.open(.newTab).id)
    #expect(back.id == tabC.id && reopen.selectedID == tabC.id)
    #expect(reopen.closed.map(\.id) == [tabB.id])
    reopen.willClose = { tab in
      var copy = tab
      copy.browserState = Data("final".utf8)
      return copy
    }
    reopen.close(reopen.open(web(), browserState: Data("first".utf8)).id)
    #expect(reopen.reopenClosed()?.browserState == Data("final".utf8))
    reopen.setPinned(tabC.id, true)
    reopen.move(tabA.id, to: 0)
    #expect(reopen.tabs.first?.id == tabC.id)
    let lazy = TabStore(
      TabWindowSnapshot(
        tabs: [
          AppTab(id: "1", content: chat("a"), isPinned: true),
          AppTab(id: "2", content: term("b", "t"), title: "zsh"),
          AppTab(id: "3", content: web(), title: "Docs"),
        ], selectedID: "2"))
    #expect(lazy.materialized == ["2"] && lazy.liveSessionIDs == ["b"])
    lazy.select("1")
    lazy.close("2")
    #expect(lazy.liveSessionIDs == ["a"])
    var retired: [AppTabContent] = []
    let leaving = lazy.open(term())
    lazy.willClose = { tab in
      retired.append(tab.content)
      return tab
    }
    let left = AppTab(content: .inbox)
    let right = AppTab(content: .usage)
    lazy.restore(TabWindowSnapshot(tabs: [left], selectedID: left.id))
    #expect(lazy.tabs.map(\.id) == [left.id] && retired.contains(leaving.content))
    let badSplit = TabSplitSnapshot(
      trailingIDs: [right.id], focused: .leading, otherSelectedID: left.id, fraction: 0.4)
    lazy.restore(TabWindowSnapshot(tabs: [left, right], selectedID: right.id, split: badSplit))
    #expect(lazy.selectedID == left.id && lazy.splitState?.activeID(.trailing) == right.id)
    let grp = SessionTabGroups()
    let storeA = grp.group("s1")
    let tab = try #require(storeA.tabs.first)
    let place = try #require(grp.readingPlace(for: tab))
    let childTab = storeA.open(.sideChatSession(parentID: "s1", childID: "child"))
    #expect(grp.readingPlace(for: childTab) !== place)
    #expect(grp.readingPlace(for: storeA.open(.newTab)) == nil)
    grp.show(.session("s2"))
    grp.show(.session("s1"))
    #expect(grp.readingPlace(for: tab) === place)
    #expect(SessionTabGroups().readingPlace(for: tab) !== place)
    grp.reset()
    #expect(grp.readingPlace(for: tab) !== place)
    grp.show(.session("one"))
    let shellTab = try #require(grp.current).open(term("one", "t"))
    grp.show(.session("two"))
    grp.select(shellTab.id)
    #expect(grp.page == .session("one") && grp.current?.selectedID == shellTab.id)
    grp.close(shellTab.id)
    grp.select("nothing")
    grp.close("nothing")
    #expect(grp.groups["one"]?.tab(shellTab.id) == nil && grp.page == .session("one"))
  }

  @Test func splitPanesSwapToggleAndLifecycle() {
    let store = TabStore()
    let chatTab = store.open(chat(), placement: .end)
    let page = store.open(web(), placement: .end)
    let sideTab = store.open(side("s2"), placement: .end)
    store.select(chatTab.id)
    store.show(page.id, in: .trailing)
    #expect(store.splitState?.leadingID == chatTab.id && store.splitState?.trailingID == page.id)
    #expect(store.selectedID == page.id && store.pane(of: sideTab.id) == .leading)
    #expect(store.tabs.map(\.id) == [chatTab.id, sideTab.id, page.id])
    store.select(sideTab.id)
    #expect(store.splitState?.focused == .leading && store.splitState?.leadingID == sideTab.id)
    store.focus(.trailing)
    let blank = store.open(.newTab)
    #expect(store.pane(of: blank.id) == .trailing)
    store.close(blank.id)
    store.select(chatTab.id)
    store.show(page.id, in: .leading)
    #expect(store.splitState?.leadingID == page.id && store.splitState?.trailingID == chatTab.id)
    #expect(store.tabs.map(\.id) == [sideTab.id, page.id, chatTab.id])
    store.show(chatTab.id, in: .leading)
    #expect(store.splitState?.leadingID == chatTab.id && store.selectedID == chatTab.id)
    store.show(sideTab.id, in: .trailing)
    store.close(sideTab.id)
    store.close(page.id)
    #expect(store.split == nil && store.selectedID == chatTab.id)
    store.toggleSplit()
    #expect(store.splitState?.leadingID == chatTab.id && store.selected?.content == .newTab)
    store.toggleSplit()
    let inbox = store.open(.inbox)
    store.select(chatTab.id)
    store.toggleSplit()
    #expect(store.splitState?.leadingID == chatTab.id && store.splitState?.trailingID == inbox.id)
    #expect(store.selectedID == chatTab.id)
    store.show(chatTab.id, in: .trailing)
    store.show(chatTab.id, in: .leading)
    #expect(store.pane(of: chatTab.id) == .leading && store.pane(of: inbox.id) == .trailing)
    let orphanSplit = TabSplitSnapshot(
      trailingIDs: ["gone"], focused: .trailing, otherSelectedID: nil, fraction: 0.5)
    let orphan = TabStore(
      TabWindowSnapshot(tabs: [AppTab(id: "a", content: .inbox)], split: orphanSplit))
    #expect(orphan.split == nil && orphan.selectedID == "a")
    let dep = SessionTabsLifecycle.departed
    let miss = SessionTabsLifecycle.missing
    let prev = ["kept": false, "deleted": false, "archived": false, "old": true]
    #expect(dep(prev, ["kept": false, "archived": true, "old": false]) == ["deleted", "archived"])
    let known = SessionPresence(
      isLoaded: true, archivedByID: ["archiving": false, "deleting": false, "kept": false])
    var pending = SessionPresence(
      isLoaded: true, archivedByID: ["archiving": true, "kept": false, "new": false],
      departing: ["archiving", "deleting", "new"])
    let held = pending.holding(known)
    pending.departing = []
    let afterHold = pending.holding(held).archivedByID
    #expect(held.archivedByID == known.archivedByID)
    #expect(dep(known.archivedByID, held.archivedByID).isEmpty)
    #expect(dep(held.archivedByID, afterHold) == ["archiving", "deleting"])
    let ans = [
      SessionAnswer(id: "live", isClosed: false, answeredNotFound: false),
      SessionAnswer(id: "stale", isClosed: false, answeredNotFound: true),
      SessionAnswer(id: "restarting", isClosed: false, answeredNotFound: true),
      SessionAnswer(id: "removed", isClosed: true, answeredNotFound: false),
    ]
    #expect(miss(ans, true, ["live", "restarting"]) == ["stale", "removed"])
    #expect(miss(ans, false, []) == ["removed"])
  }

  @Test func workspaceTilingOrderArrangeCloseModeSwitchAndResize() throws {
    for promote in [false, true] {
      let store = TabStore(tilingEnabled: promote)
      let chatTab = store.open(chat("s"))
      let shell = store.open(term("s", "term"))
      let pinned = store.open(.newTab)
      store.show(chatTab.id, in: .trailing)
      store.show(pinned.id, in: .trailing)
      store.setPinned(pinned.id, true)
      #expect(store.tabs.map(\.id) == [shell.id, pinned.id, chatTab.id])
      if promote {
        store.splitPane(chatTab.id, axis: .rows)
        #expect(store.layout?.keys.count == 3)
      } else {
        store.toggleSplit()
        #expect(store.selectedID == pinned.id)
      }
      #expect(Array(store.tabs.prefix(3)).map(\.id) == [pinned.id, chatTab.id, shell.id])
      #expect(TabStore(store.snapshot, tilingEnabled: promote).tabs == store.tabs)
      store.select(position: 0)
      #expect(store.selectedID == pinned.id)
    }
    let store = TabStore(tilingEnabled: true)
    let chatTab = store.open(chat("session")).id
    let shell = store.open(term("session", "shell"), select: false).id
    store.splitPane(chatTab, axis: .columns)
    let blank = try #require(store.selected)
    #expect(blank.content == .newTab && store.currentLayout?.keys == [chatTab, blank.id])
    let swapped = try #require(store.currentLayout).moving(chatTab, to: blank.id, edge: nil)
    store.arrangePanes(swapped, focus: chatTab)
    #expect(store.layout == swapped && store.visibleIDs == [chatTab, blank.id])
    let stacked = swapped.moving(chatTab, to: blank.id, edge: .above)
    store.arrangePanes(stacked, focus: blank.id)
    #expect(store.snapshot.layout == stacked && store.selectedID == blank.id)
    store.showTab(shell, inPane: blank.id)
    store.showTab(shell, inPane: chatTab)
    store.movePane(blank.id, beside: chatTab, edge: .below)
    #expect(store.currentLayout?.paneNumbers == [shell: 1, chatTab: 2, blank.id: 3])
    for tabID in [chatTab, blank.id, shell] { store.hidePane(tabID) }
    store.showTab(chatTab, inPane: blank.id)
    #expect(store.selectedID == shell && store.layout == nil)
    #expect(Set(store.tabs.map(\.id)) == [chatTab, shell, blank.id])
    store.movePane(shell, beside: chatTab, edge: .right)
    store.splitPane(chatTab, axis: .rows)
    let blankTwo = try #require(store.selectedID)
    store.requestClosePane(shell)
    #expect(store.closingShell == shell)
    store.closingShell = nil
    store.requestClosePane(blankTwo)
    #expect(store.tab(blankTwo) == nil)
    #expect(store.currentLayout?.paneNumbers == [chatTab: 1, shell: 2])
    store.requestClosePane(chatTab)
    #expect(store.selectedID == shell && store.layout == nil && store.tab(chatTab) != nil)
    store.requestClosePane(shell)
    #expect(store.closingShell == nil)
    store.movePane(chatTab, beside: shell, edge: .above)
    store.requestClosePane(shell)
    #expect(store.closeShell(shell)?.terminalID == "shell" && store.selectedID == chatTab)
    store.close(blank.id)
    let tShell = store.open(term("session", "shell")).id
    store.show(tShell, in: .trailing)
    store.splitPane(tShell, axis: .rows)
    let bottom = try #require(store.selectedID)
    #expect(Set(store.keptAlive(limit: 0).map(\.id)) == [chatTab, tShell, bottom])
    store.movePane(chatTab, beside: bottom, edge: .below)
    store.resizePane(at: [], to: 0.7)
    let tree = PaneLayout.split(
      axis: .rows, ratio: 0.7, first: .pane(tShell),
      second: .split(axis: .rows, ratio: 0.5, first: .pane(bottom), second: .pane(chatTab)))
    #expect(store.layout == tree)
    let classic = TabStore(store.snapshot)
    #expect(!classic.tilingEnabled && classic.currentLayout == nil)
    #expect(classic.visibleIDs == [tShell, chatTab] && classic.pane(of: bottom) == .trailing)
    classic.select(bottom)
    classic.setSplitFraction(0.64)
    let rel = try roundTrip(classic.snapshot)
    #expect(rel.layout == tree && rel.selectedID == chatTab)
    let hid = rel.open(.newTab, select: false).id
    rel.select(hid)
    #expect(rel.visibleIDs == [tShell, bottom, hid])
    rel.close(hid)
    rel.setTilingEnabled(false)
    #expect(rel.splitState == classic.splitState && rel.selectedID == bottom)
    rel.splitPane(chatTab, axis: .rows)
    rel.close(bottom)
    rel.toggleSplit()
    rel.setTilingEnabled(true)
    #expect(rel.visibleIDs == [chatTab, tShell] && rel.tab(bottom) == nil)
    rel.setTilingEnabled(false)
    #expect(rel.splitState == nil && rel.selectedID == tShell)
  }

  @Test func keepAliveLimitsRotationUnreadAndBusyObservation() throws {
    let store = TabStore()
    let first = store.open(chat())
    let second = store.open(chat("s2"))
    let third = store.open(chat("s3"), placement: .end)
    let fourth = store.open(chat("s4"), placement: .end)
    store.select(second.id)
    #expect(store.recentIDs.prefix(4) == [second.id, fourth.id, third.id, first.id])
    #expect(store.keptAlive(limit: 3).map(\.id) == [second.id, third.id, fourth.id])
    #expect(store.keptAlive(limit: 1).map(\.id) == [second.id])
    store.show(third.id, in: .trailing)
    #expect(store.shownTabs.map(\.id) == [third.id, second.id])
    #expect(store.keptAlive(limit: 1).map(\.id) == [second.id, third.id])
    store.focus(.leading)
    store.closeSplit()
    #expect(store.shownTabs.map(\.id) == [second.id])
    #expect(store.keptAlive(limit: 2).map(\.id) == [second.id, third.id])
    let readLive = { _ = store.liveSessionIDs }
    #expect(!observationNotifies(readLive) { store.select(first.id) })
    #expect(!observationNotifies(readLive) { store.select(second.id) })
    let next = store.open(.subagent(parentID: "s1", childID: "s5"), select: false)
    #expect(observationNotifies(readLive) { store.select(next.id) })
    #expect(store.liveSessionIDs.contains("s5"))
    let grp = SessionTabGroups()
    let ids = (0..<SessionTabGroups.liveLimit).map { "s\($0)" }
    for _ in 0..<2 { for id in ids { grp.show(.session(id)) } }
    #expect(grp.liveSessionIDs == Set(ids))
    grp.show(.session("one more"))
    #expect(!grp.liveSessionIDs.contains(ids[0]))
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
    #expect(grp.keptAlive().map(\.content) == [grpChat.content, chat("c")])
    grpA.select(grpSide.id)
    grpA.select(grpChat.id)
    #expect(grp.keptAlive().map(\.id).contains(grpSide.id))
    grpA.show(grpSide.id, in: .trailing)
    grp.show(.session("b"))
    #expect(alive(3) == [grpChat.content, grpSide.content, chat("b")])
    grp.show(.session("c"))
    #expect(alive(3) == [chat("c"), chat("b"), grpSide.content])
    grp.show(.session("a"))
    grp.show(.inbox)
    #expect(aliveIDs(2) == [grpChat.id, grpSide.id])
    grp.show(.session("a"))
    let browserTab = try #require(grp.open(web(), select: false))
    grpA.show(browserTab.id, in: .trailing)
    #expect(aliveIDs(1) == [browserTab.id, grpChat.id])
    grp.liveLimit = 1
    let grpB = grp.group("b")
    let prev = try #require(grpB.selectedID)
    let readAlive = { _ = grp.keptAlive() }
    #expect(!observationNotifies(readAlive) { grpB.record(prev, title: "Bg") })
    #expect(observationNotifies(readAlive) { grpA.record(grpChat.id, title: "Vis") })
  }

  @Test func unreadOwnerBusyAndStatusPriority() throws {
    let own = SessionTabGroups()
    for id in ["one", "two", "three"] { _ = own.group(id) }
    let keys = Array(own.groups.keys)
    let shownID = try #require(keys.last)
    let otherID = try #require(keys.first)
    own.show(.session(shownID))
    let shownStore = try #require(own.current)
    let otherStore = own.group(otherID)
    let shownTab = try #require(shownStore.selected)
    let otherTab = try #require(otherStore.selected)
    let readTab = { _ = own.tab(shownTab.id) }
    #expect(own.tab(shownTab.id)?.sessionID == shownID)
    #expect(own.tab(otherTab.id)?.sessionID == otherID)
    #expect(!observationNotifies(readTab) { _ = otherStore.open(.newTab) })
    #expect(observationNotifies(readTab) { _ = shownStore.open(.newTab) })
    #expect(own.tab("missing") == nil)
    let session = try ServerSession.demo()
    session.tabs.show(.session("one"))
    let busyStore = try #require(session.tabs.current)
    let primary = try #require(busyStore.selectedID)
    let pageID = UUID()
    let host = StubBrowserHost()
    host.statuses[pageID] = BrowserTabStatus(title: "Page", isLoading: true)
    let busyTab = busyStore.open(.browser(browserID: pageID))
    let routes = WindowTabs(
      session: session, context: TabWindowContext(browser: host), showAll: {}, fail: { _ in })
    busyStore.show(busyTab.id, in: .trailing)
    func busyIDs() -> Set<String> { busyStore.busyIDs(session: session, browser: host) }
    #expect(busyIDs() == [busyTab.id] && busyIDs() == routes.state(busyStore).busyIDs)
    #expect(!observationNotifies({ _ = busyIDs() }, when: { busyStore.select(primary) }))
    host.statuses[pageID]?.isLoading = false
    #expect(busyIDs().isEmpty)
    busyStore.closeSplit()
    let uShell = busyStore.open(term())
    busyStore.noteBusy([uShell.id])
    #expect(busyStore.unread.isEmpty)
    busyStore.noteBusy([])
    busyStore.select(primary)
    #expect(busyStore.unread == [uShell.id])
    busyStore.select(uShell.id)
    #expect(busyStore.unread.isEmpty)
    for (status, flag, expected) in [
      (TabStatus.none, true, TabStatus.unread), (.exited, true, .unread),
      (.needsYou, true, .needsYou), (.running, true, .running), (.none, false, .none),
    ] { #expect(TabAdapter.status(status, isUnread: flag) == expected) }
  }
}

@Suite("Routing and deep links")
struct RoutingTests {
  private let local: URL
  private let team: URL
  init() throws {
    local = try testURL(localBase)
    team = try testURL("https://team.example.com/omnigent")
  }

  @Test func destinationsSettingsPlansInvitesAndHistory() throws {
    for (page, dest) in [
      (DeepLinkPage.newSession, SidebarDestination.newSession), (.usage, .usage),
      (.automations, .automations), (.inbox, .inbox), (.canvas, .canvas),
    ] { #expect(DeepLinkDestinations.selection(for: page) == dest) }
    let gen = SettingsDestination.tab(SettingsNavigator.generalTab)
    for (sec, dest) in [
      (nil as String?, gen), ("general", gen), ("shortcuts", gen),
      ("appearance", .tab(SettingsNavigator.appearanceTab)),
      ("mcp", .server(url: localBase, pane: .mcp)),
      ("custom-agents", .server(url: localBase, pane: .customAgents)),
      ("import", .server(url: localBase, pane: .importSessions)),
      ("archived", .server(url: localBase, pane: .archived)),
    ] { #expect(DeepLinkDestinations.settings(section: sec, server: localBase) == dest) }
    let sess = try testURL("https://omni.example/c/conv_1")
    let ans = OmnigentUIComponents.Row(id: "msg_2", role: .assistant, responseId: "resp_9")
    let prm = OmnigentUIComponents.Row(id: "msg_1", role: .user, responseId: "resp_9")
    let live = OmnigentUIComponents.Row(id: "live:x", role: .assistant, isEphemeral: true)
    func msgURL(_ row: OmnigentUIComponents.Row, _ url: URL? = sess) -> String? {
      ConversationContainer.messageURL(row, in: url)?.absoluteString
    }
    #expect(msgURL(ans) == "\(sess)?message=resp_9" && msgURL(prm) == "\(sess)?message=msg_1")
    #expect(msgURL(live) == nil && msgURL(ans, nil) == nil)
    for (from, next, active, expected) in [
      (SceneReturn.Phase.background, SceneReturn.Phase.inactive, false, false),
      (.background, .active, false, false), (.background, .inactive, true, true),
      (.background, .active, true, true), (.inactive, .active, true, false),
      (.active, .background, true, false),
    ] { #expect(SceneReturn.isReturn(from: from, to: next, hasBeenActive: active) == expected) }
    let bad = try testURL("not a server")
    let locURL = "omnigent://127.0.0.1:6767"
    let otherLink = "omnigent://other.example.com/c/abc"
    let convA = DeepLinkRoute.conversation(sessionID: "abc")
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
    for (raw, scene, ready, known, expected) in cases {
      let parsed = try OmnigentDeepLink(parsing: raw)
      let plan = SceneLinkPlan.plan(parsed, sceneServer: scene, isReady: ready, knownServers: known)
      #expect(plan == expected)
    }
    let spelled = try testURL("HTTP://127.0.0.1:6767//")
    let mounted = try testURL("https://team.example.com/omnigent/")
    #expect(ServerSession.sameServer(spelled, local) && !ServerSession.sameServer(local, team))
    #expect(!ServerSession.sameServer(nil, local) && !ServerSession.sameServer(nil, nil))
    let invM = SceneLinkPlan.inviteLink(server: mounted, invite: "a b")
    let invL = SceneLinkPlan.inviteLink(server: local, invite: "tok")
    #expect(invM == "https://team.example.com/omnigent/register?invite=a%20b")
    #expect(invL == "\(localBase)/register?invite=tok")
    let tabs = SessionTabGroups()
    tabs.show(.session("a"))
    tabs.show(.session("a"))
    #expect(!tabs.history.canGoBack)
    tabs.show(.inbox)
    tabs.show(.session("b"))
    #expect(tabs.history.canGoBack && !tabs.history.canGoForward)
    tabs.goBack()
    #expect(tabs.page == .inbox)
    tabs.goBack()
    #expect(tabs.page == .session("a") && !tabs.history.canGoBack)
    tabs.goBack()
    tabs.goForward()
    #expect(tabs.page == .inbox)
    tabs.show(.automations)
    #expect(!tabs.history.canGoForward)
    tabs.goBack()
    #expect(tabs.page == .inbox)
    tabs.removeSessions(["a"])
    var history = PageHistory()
    for page in [SidebarDestination.inbox, .session("gone"), .inbox] { history.leave(page) }
    history.remove(sessions: ["gone"])
    var capped = PageHistory()
    for idx in 0..<60 { capped.leave(.session("s\(idx)")) }
    #expect(history.back == [.inbox] && !tabs.history.canGoBack)
    #expect(capped.back.count == PageHistory.limit && capped.back.first == .session("s10"))
  }
}

#if os(macOS)
  extension TabStoreTests {
    @Test func compactPaneHeader() throws {
      let session = try ServerSession.demo()
      let store = TabStore(tilingEnabled: true)
      let chatTab = store.open(chat("session")).id
      store.splitPane(chatTab, axis: .columns)
      let tab = try #require(store.selected)
      for width: CGFloat in [440, 210] {
        let pane = WorkspacePane(tab: tab, store: store, session: session, browser: nil) { _ in
          NSView()
        }
        let screen = OffscreenWindow(pane.makeView(in: .init()), width: width, height: 100)
        defer { screen.close() }
        let sel = try center(of: "workspace-pane-tab-\(tab.id)", in: screen)
        let close = try center(of: "workspace-pane-close-\(tab.id)", in: screen)
        #expect(sel.x > 0 && sel.x < close.x && close.x < width)
        let more = "workspace-pane-actions-\(tab.id)"
        if width == 210 {
          let acts = try center(of: more, in: screen)
          let menu = try #require(try screen.contextMenu(at: acts))
          #expect(sel.x < acts.x && acts.x < close.x)
          #expect(menu.item(withTitle: "Split Right") != nil)
          #expect(menu.item(withTitle: "Split Down") != nil)
          SystemSideEffects.chooseFromMenus("Hide Pane")
          defer { SystemSideEffects.reset() }
          try screen.click(acts)
          #expect(store.tab(tab.id) != nil && store.visibleIDs == [chatTab])
        } else {
          #expect(throws: OffscreenWindowError.notFound(more)) { try center(of: more, in: screen) }
          let hide = try center(of: "workspace-pane-hide-\(tab.id)", in: screen)
          #expect(hide.x < close.x)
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
      #expect(copy == req && saved.window == req.window && saved.serverURL == req.serverURL)
      #expect(saved.sessionID == nil && !req.activity().isEligibleForHandoff)
      #expect(other.window != req.window)
      #expect(PhoneWindowRequest(activity: NSUserActivity(activityType: "other")) == nil)
      let demo = try ServerSession.demo()
      defer { demo.connection.disconnect() }
      let sel = NativeValue<SidebarDestination?>.local(nil)
      var switches: [URL] = []
      let early = PhoneDeepLinks(selection: sel) { switches.append($0) }
      let dest = try testURL("omnigent://team.example.com/c/conv_a")
      #expect(early.receive(dest) == true && switches.isEmpty)
      for _ in 0..<2 {
        early.update(session: demo, restoringServer: local, knownServers: [team], in: .init())
      }
      let codeURL = try testURL(PairingCode(serverURL: team.absoluteString).text)
      #expect(switches == [team] && early.receive(codeURL) == false)
      let pageSel = NativeValue<SidebarDestination?>.local(nil)
      let links = PhoneDeepLinks(selection: pageSel) { _ in Issue.record("unexpected switch") }
      let page = try testURL("omnigent://127.0.0.1:6767/usage")
      links.update(session: demo, restoringServer: local, knownServers: [], in: .init())
      #expect(links.receive(page) == true && pageSel.value == nil)
      await demo.signIn.connectNow(ServerSession.demoServerURL)
      links.update(session: demo, knownServers: [], in: .init())
      #expect(pageSel.value == .usage)
      pageSel.value = .newSession
      links.update(session: demo, knownServers: [], in: .init())
      #expect(pageSel.value == .newSession)
    }
  }
#endif
