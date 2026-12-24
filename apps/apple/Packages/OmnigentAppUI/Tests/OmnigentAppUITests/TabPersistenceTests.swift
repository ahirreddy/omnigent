import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

#if os(macOS)
  import OmnigentUIComponents
#else
  @testable import OmnigentUIComponents
  import UIKit
#endif

@MainActor @Suite("Tab persistence")
struct TabPersistenceTests {
  private let server = "https://omnigent.example/"
  private func web() -> AppTabContent { .browser(browserID: UUID()) }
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
  private func claim(
    _ pers: TabPersistence, _ win: UUID = UUID(), viewer: String? = nil
  ) -> SidebarDestination? { pers.claim(window: win, server: server, viewerID: viewer) }
  private func rec(_ pers: TabPersistence, _ map: [String: Bool], viewer: String) -> Bool {
    pers.reconcileUnavailable(map, server: server, viewerID: viewer)
  }
  private func pair(
    _ dir: URL, viewer: String? = nil, release: @escaping @MainActor (AppTab) -> Void = { _ in }
  ) -> (TabPersistence, SessionTabGroups, SessionTabGroups, UUID, UUID) {
    let pers = TabPersistence(directory: dir, debounce: .seconds(60))
    let (first, second, winOne, winTwo) = (SessionTabGroups(), SessionTabGroups(), UUID(), UUID())
    bind(first, win: winOne, to: pers, viewer: viewer)
    bind(second, win: winTwo, to: pers, viewer: viewer, release: release)
    return (pers, first, second, winOne, winTwo)
  }

  @Test func roundTripDefaultsWindowCloseAndRestoration() async throws {
    try withTempDir("omnigent-tabs") { dir in
      let win = UUID()
      let first = TabPersistence(directory: dir, debounce: .milliseconds(1))
      #expect(claim(first, win) == nil)
      let groups = SessionTabGroups()
      bind(groups, win: win, to: first)
      groups.show(.session("plain"))
      groups.show(.session("s1"))
      let store = try #require(groups.current)
      let chat = try #require(store.selected)
      store.open(.terminal(sessionID: "s1", terminalID: "t1"), title: "zsh")
      let page = store.open(web(), browserState: Data("page".utf8))
      store.setPinned(chat.id, true)
      let gone = store.open(.sideChat(sessionID: "s1", rowID: "r1"), title: "Why?")
      store.close(gone.id)
      store.select(page.id)
      groups.show(.inbox)
      first.flush()
      #expect(first.issue == nil)
      let second = TabPersistence(directory: dir)
      let relaunched = UUID()
      #expect(claim(second, relaunched) == .inbox && claim(second) == nil)
      #expect(saved(second, "plain") == nil)
      let restored = SessionTabGroups()
      bind(restored, win: relaunched, to: second)
      restored.show(.session("s1"))
      let grp = try #require(restored.current)
      #expect(grp.tabs.map(\.content) == store.tabs.map(\.content))
      #expect(grp.tabs.first?.isPinned == true && grp.selectedID == page.id)
      #expect(grp.closed.map(\.id) == [gone.id] && grp.materialized == [page.id])
      groups.removeSessions(["s1"])
      first.flush()
      #expect(saved(TabPersistence(directory: dir), "s1") == nil)
      let kept = UUID()
      groups.show(.session("busy"))
      let busy = try #require(groups.current)
      let busyShell = busy.open(.terminal(sessionID: "busy", terminalID: "t"))
      first.register(window: kept, server: server) { TabWindowState(page: .canvas) }
      first.flush()
      first.windowClosed(win)
      let after = TabPersistence(directory: dir)
      #expect(claim(after, win) == .canvas && claim(after) == nil)
      #expect(saved(after, "busy")?.tabs.count == 2)
      busy.closeShell(busyShell.id)
      busy.select(busy.tabs[0].id)
      bind(groups, win: kept, to: first)
      first.flush()
      #expect(saved(TabPersistence(directory: dir), "busy") == nil)
    }
    let conn = try await signedInStore(threeSessionServer(), listLoaded: true)
    let session = ServerSession(connection: conn, opener: ExternalURLOpener { _ in true })
    let owner = WindowTabRestoration()
    let ctx = TabWindowContext()
    let nav = owner.navigation
    nav.selection = .inbox
    for _ in 0..<2 {
      owner.start(session: session, context: ctx)
      await eventually("initial") { session.tabs.page == .inbox }
    }
    let grp = session.tabs.group("conv_a")
    let bgTab = grp.open(web(), select: false)
    grp.noteBusy([bgTab.id])
    session.tabs.show(.session("conv_a"))
    await eventually("open") { session.openSessionIDs.contains("conv_a") }
    await eventually("unread") { grp.unread.contains(bgTab.id) }
    #expect(nav.selection == .session("conv_a"))
    nav.selection = .newSession
    session.tabs.show(.inbox)
    await eventually("wins") { nav.selection == .newSession && session.tabs.page == .newSession }
    session.tabs.goBack()
    await eventually("back inbox") { nav.selection == .inbox }
    session.tabs.goBack()
    await eventually("back conv") { nav.selection == .session("conv_a") }
    owner.stop()
    nav.selection = nil
    conn.apply(.sessionListChanged(change: .remove(ids: ["conv_a"])))
    await Task.yield()
    #expect(session.tabs.page == .session("conv_a"))
  }

  @Test func viewerIsolationUnavailableReconcileAndRebind() throws {
    try withTempDir("omnigent-iso") { root in
      let acctDir = root.appending(path: "acct")
      let (scoped, first, alsoFirst, _, _) = pair(acctDir, viewer: "Reader")
      let second = SessionTabGroups()
      bind(second, win: UUID(), to: scoped, viewer: "reader")
      let firstGrp = first.group("shared")
      let page = firstGrp.open(web())
      let (other, peer) = (second.group("shared"), alsoFirst.group("shared"))
      let shell = firstGrp.open(.terminal(sessionID: "shared", terminalID: "term"))
      #expect(other.tab(page.id) == nil && peer.tab(page.id) != nil)
      #expect(other.tab(shell.id) == nil && peer.tab(shell.id) != nil)
      second.removeSessions(["shared"])
      scoped.flush()
      let check = TabPersistence(directory: acctDir)
      #expect(saved(check, "shared", viewer: "reader") == nil)
      #expect(saved(check, "shared", viewer: "Reader")?.tabs.last?.id == shell.id)
      let vid = "viewer"
      for peerCloses in [false, true] {
        let dir = root.appending(path: "unavail-\(peerCloses)")
        let (writer, groups, peerGroups, win, peerWin) = pair(dir, viewer: vid)
        let retPage = groups.group("returning").open(web())
        let peerGrp = peerGroups.group("returning")
        for id in ["absent", "archived", "deleted"] { groups.group(id).open(web()) }
        groups.suspendSessions(["returning", "absent", "archived", "deleted"])
        groups.suspendSessions(["returning"])
        let added = peerGrp.open(web(), browserState: Data("new page".utf8))
        writer.flush()
        let bgd = TabPersistence(directory: dir)
        _ = rec(bgd, ["returning": false], viewer: vid)
        let bgTabs = saved(bgd, "returning", win: peerWin, viewer: vid)
        #expect(bgTabs?.tabs.suffix(2).map(\.id) == [retPage.id, added.id])
        peerGrp.close(retPage.id)
        if peerCloses {
          writer.unregister(window: peerWin, server: server, keepRecord: false, viewerID: vid)
        } else {
          peerGroups.suspendSessions(["returning"])
        }
        writer.removeSessions(["deleted"], server: server, viewerID: vid)
        writer.flush()
        let next = TabPersistence(directory: dir)
        let rest: (String) -> TabWindowSnapshot? = { saved(next, $0, win: win, viewer: vid) }
        #expect(!rec(next, ["returning": false], viewer: "other") && rest("returning") == nil)
        let recOK = rec(
          next, ["returning": false, "archived": true, "deleted": false], viewer: vid)
        let layout = try #require(rest("returning"))
        #expect(recOK && layout.tabs.map(\.id) == peerGrp.tabs.map(\.id))
        #expect(layout.closed.map(\.id) == [retPage.id] && rest("absent") == nil)
        #expect(layout.tabs.last?.browserState == added.browserState)
        #expect(!rec(next, ["archived": false], viewer: vid))
        #expect(rest("archived") == nil && rest("deleted") == nil)
      }
      let rebDir = root.appending(path: "rebind")
      let (writer, left, right, win, peerWin) = pair(rebDir, viewer: vid)
      let orig = left.group("s").open(web())
      let peerGrp = right.group("s")
      let stale = peerGrp.snapshot
      left.suspendSessions(["s"])
      peerGrp.replace(orig.id, with: .newTab)
      peerGrp.close(orig.id)
      #expect(SessionTabGroups.isDefault(peerGrp.snapshot))
      writer.unregister(window: peerWin, server: server, keepRecord: true, viewerID: vid)
      let rebound = SessionTabGroups()
      bind(rebound, win: peerWin, to: writer, viewer: vid)
      rebound.group("s").restore(stale)
      writer.flush()
      let after = TabPersistence(directory: rebDir)
      #expect(rec(after, ["s": false], viewer: vid))
      #expect(saved(after, "s", win: win, viewer: vid) == nil)
    }
  }

  @Test func autosaveFlushAndFailedSaveRetry() async throws {
    try await withTempDir("omnigent-auto") { root in
      let autoDir = root.appending(path: "auto")
      let (started, signal) = AsyncStream<Bool>.makeStream()
      let resume = DispatchSemaphore(value: 0)
      let store = TabPersistence(directory: autoDir, debounce: .milliseconds(1)) { file, url in
        if file.windows.first?.page == .inbox {
          signal.yield(Thread.isMainThread)
          guard resume.wait(timeout: .now() + 5) == .success else {
            throw CocoaError(.userCancelled)
          }
        }
        try file.write(to: url)
      }
      let win = UUID()
      let tabs = SessionTabGroups()
      tabs.show(.inbox)
      store.register(window: win, server: server) { TabWindowState(page: tabs.page) }
      var starts = started.makeAsyncIterator()
      #expect(await starts.next() == false)
      tabs.show(.usage)
      store.scheduleSave(server: server)
      resume.signal()
      store.flush()
      #expect(store.issue == nil && claim(TabPersistence(directory: autoDir), win) == .usage)
      for debounced in [false, true] {
        let dir = root.appending(path: "fail-\(debounced)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data().write(to: dir)
        let failWin = UUID()
        let pers = TabPersistence(directory: dir, debounce: .milliseconds(1))
        let grp = SessionTabGroups()
        pers.register(window: failWin, server: server, viewerID: "owner") {
          TabWindowState(page: grp.page, groups: grp.groups.mapValues(groupState))
        }
        if debounced {
          await eventually("fail", timeout: .seconds(10)) { pers.issue != nil }
        } else {
          pers.flush()
        }
        #expect(pers.issue?.description.hasPrefix("Tabs could not be saved") == true)
        try FileManager.default.removeItem(at: dir)
        let tab = grp.group("s").open(web())
        pers.register(window: failWin, server: server, viewerID: "peer") {
          TabWindowState(page: .inbox)
        }
        pers.flush()
        #expect(pers.issue == nil)
        grp.group("s").open(.newTab)
        pers.flush()
        let check = TabPersistence(directory: dir)
        #expect(saved(check, "s", win: failWin, viewer: "owner")?.selectedID == tab.id)
        #expect(saved(check, "s", win: failWin, viewer: "peer") == nil)
        #expect(claim(check, failWin, viewer: "peer") == .inbox)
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
      #expect(claim(reader) == .session("s") && reader.issue != nil)
      let loaded = try #require(saved(reader, "s"))
      #expect(loaded.tabs.map(\.id) == ["b", "t"] && loaded.selectedID == "t")
      #expect(saved(reader, "u") == nil)
      func writeSplit(_ splitJSON: String) throws {
        let rec =
          #"{"window":"\#(UUID().uuidString)","launch":"\#(UUID().uuidString)","savedAt":"2026-11-01T10:00:00Z","selectedID":"a","closed":[],"split":\#(splitJSON),"tabs":[{"id":"a","isPinned":false,"content":{"chat":{"sessionID":"s"}}},{"id":"b","isPinned":false,"content":{"terminal":{"sessionID":"s","terminalID":"t"}}}]}"#
        try Data(#"{"version":1,"server":"\#(server)","windows":[\#(rec)]}"#.utf8).write(to: file)
      }
      try writeSplit(#"{"version":9,"trailingIDs":["b"],"focused":"leading","fraction":0.5}"#)
      let newer = TabPersistence(directory: dir)
      #expect(claim(newer) == .session("s"))
      #expect(newer.issue?.description.contains("newer version") == true)
      let newerSaved = try #require(saved(newer, "s"))
      try writeSplit(#"{"version":1,"trailingIDs":"b"}"#)
      let broken = try #require(saved(TabPersistence(directory: dir), "s"))
      #expect(newerSaved.tabs.map(\.id) == ["a", "b"] && newerSaved.split == nil)
      #expect(broken.tabs.count == 2 && broken.split == nil)
      let futBytes = Data(
        #"{"version":\#(TabPersistence.version + 1),"server":"\#(server)","windows":[]}"#.utf8)
      try futBytes.write(to: file)
      let future = TabPersistence(directory: dir, debounce: .milliseconds(1))
      #expect(claim(future) == nil && future.issue?.description.contains("newer version") == true)
      future.flush()
      let keptBytes = try Data(contentsOf: file)
      #expect(keptBytes == futBytes)
      let win = UUID()
      let capped = TabPersistence(
        directory: root.appending(path: "cap"), debounce: .milliseconds(1))
      let snap = TabWindowSnapshot(tabs: [AppTab(content: .inbox)], selectedID: nil)
      let base = Date(timeIntervalSince1970: 1_000)
      let states = Dictionary(
        uniqueKeysWithValues: (0...TabPersistence.sessionLimit).map { idx in
          (
            "s\(idx)",
            TabGroupState(snapshot: snap, changedAt: base.addingTimeInterval(Double(idx)))
          )
        })
      capped.register(window: win, server: server) { TabWindowState(page: nil, groups: states) }
      capped.flush()
      #expect(saved(capped, "s0", win: win) == nil && saved(capped, "s1", win: win) != nil)
    }
    func tab(_ id: String, _ content: AppTabContent) -> AppTab { AppTab(id: id, content: content) }
    let grp = TabMigration.group(
      TabWindowSnapshot(
        tabs: [
          tab("early", web()), tab("a", .chat(sessionID: "a")),
          tab("a-shell", .terminal(sessionID: "a", terminalID: "t")), tab("a-page", web()),
          tab("blank", .newTab), tab("inbox", .inbox), tab("b", .chat(sessionID: "b")),
          tab("b-side", .sideChat(sessionID: "b", rowID: "r")),
        ], selectedID: "b-side",
        closed: [tab("gone", .terminal(sessionID: "a", terminalID: "x")), tab("gone-page", web())]))
    #expect(grp.page == .chat(sessionID: "b") && grp.groups["b"]?.selectedID == "b-side")
    #expect(grp.groups["a"]?.tabs.map(\.id) == ["early", "a", "a-shell", "a-page"])
    #expect(grp.groups["b"]?.tabs.map(\.id) == ["b", "b-side"])
    #expect(grp.groups["a"]?.selectedID == nil && grp.groups["a"]?.closed.map(\.id) == ["gone"])
    #expect(grp.groups["b"]?.closed.map(\.id) == ["gone-page"])
    let splitSnap = TabSplitSnapshot(
      trailingIDs: ["a-shell", "b"], focused: .trailing, otherSelectedID: "a", fraction: 0.4)
    let mig = TabMigration.group(
      TabWindowSnapshot(
        tabs: [
          tab("a", .chat(sessionID: "a")),
          tab("a-shell", .terminal(sessionID: "a", terminalID: "t")),
          tab("b", .chat(sessionID: "b")), tab("canvas", .canvas),
        ], selectedID: "canvas", split: splitSnap))
    #expect(mig.page == .canvas && mig.groups["a"]?.split?.trailingIDs == ["a-shell"])
    #expect(mig.groups["a"]?.split?.fraction == 0.4 && mig.groups["b"]?.split == nil)
  }

  @Test func liveMembershipSharedOpenAndLocalResources() throws {
    try withTempDir("omnigent-live") { root in
      let liveDir = root.appending(path: "live")
      let (pers, first, second, leftWin, rightWin) = pair(liveDir)
      first.show(.session("s"))
      let left = try #require(first.current)
      let shell = left.open(.terminal(sessionID: "s", terminalID: "term"))
      second.show(.session("s"))
      let right = try #require(second.current)
      #expect(right.tabs.map(\.content) == left.tabs.map(\.content) && right.selectedID == shell.id)
      let chat = try #require(right.tabs.first).id
      right.select(chat)
      let extraShell = left.open(.terminal(sessionID: "s", terminalID: "t2"))
      #expect(right.selectedID == chat && !right.materialized.contains(extraShell.id))
      let side = right.open(.sideChat(sessionID: "s", rowID: "side"))
      let extra = left.open(.newTab, placement: .end, select: false)
      right.move(extra.id, to: 1)
      #expect(left.tabs.map(\.id) == right.tabs.map(\.id) && left.tabs[1].id == extra.id)
      right.close(extra.id)
      #expect(left.tab(extra.id) == nil && left.selectedID == extraShell.id)
      left.setPinned(side.id, true)
      #expect(right.tabs.first?.id == side.id && right.tabs.first?.isPinned == true)
      right.show(chat, in: .trailing)
      right.setSplitFraction(0.67)
      left.select(shell.id)
      let partner = right.splitState
      first.show(.inbox)
      let child = right.open(.subagent(parentID: "s", childID: "child"), select: false)
      #expect(partner?.fraction == 0.67 && left.split == nil && left.tab(child.id) != nil)
      _ = try #require(right.detach(child.id))
      let detached = SessionTabGroups()
      bind(detached, win: UUID(), to: pers)
      detached.show(.session("child"))
      #expect(left.tab(child.id) == nil && left.closed.isEmpty && right.splitState == partner)
      #expect(detached.selected?.content == .chat(sessionID: "child"))
      pers.flush()
      let launch = TabPersistence(directory: liveDir)
      #expect(claim(launch, leftWin) == .inbox && claim(launch, rightWin) == .session("s"))
      let restL = TabStore(try #require(saved(launch, "s", win: leftWin)))
      let restR = TabStore(try #require(saved(launch, "s", win: rightWin)))
      #expect(restL.selectedID == left.selectedID && restL.split == nil)
      #expect(restR.splitState == right.splitState)
      #expect(Set(restL.tabs.map(\.id)) == Set(left.tabs.map(\.id)))
      #expect(Set(restR.tabs.map(\.id)) == Set(left.tabs.map(\.id)))
      let repDir = root.appending(path: "rep")
      var released: [AppTabContent] = []
      let (repPers, repFirst, repSecond, winOne, winTwo) = pair(repDir) {
        released.append($0.content)
      }
      let (repL, repR) = (repFirst.group("s"), repSecond.group("s"))
      let page = repL.open(web(), browserState: Data([12]))
      let replica = try #require(repR.tab(page.id))
      #expect(replica.content != page.content && replica.browserState == Data([12]))
      repR.record(page.id, title: "Another page", browserState: Data([34]))
      repL.setPinned(page.id, true)
      #expect(repR.tab(page.id)?.browserState == Data([34]))
      #expect(repR.tab(page.id)?.content == replica.content)
      repPers.flush()
      let check = TabPersistence(directory: repDir)
      let savedOne = try #require(saved(check, "s", win: winOne))
      let savedTwo = try #require(saved(check, "s", win: winTwo))
      #expect(savedOne.tabs.first { $0.id == page.id }?.browserState == Data([12]))
      #expect(savedTwo.tabs.first { $0.id == page.id }?.browserState == Data([34]))
      let remote = AppTabContent.remoteBrowser(sessionID: "s", tabID: "stream")
      let streamed = try #require(repL.replace(page.id, with: remote))
      #expect(released == [replica.content] && repR.tab(streamed.id)?.content == remote)
      var retired: [AppTabContent] = []
      repL.willClose = { tab in
        retired.append(tab.content)
        return tab
      }
      repR.willClose = { _ in
        Issue.record("peer must only detach local stream")
        return streamed
      }
      repL.close(streamed.id)
      #expect(retired == [remote] && released == [replica.content, remote])
      #expect(repL.closed.map(\.id) == repR.closed.map(\.id))
      repPers.windowClosed(winTwo)
      #expect(repR.tab(repL.open(.newTab).id) == nil)
    }
  }
}

#if os(iOS)
  extension TabPersistenceTests {
    @Test func previewPicturesFollowReplacementAccountAndLifetime() throws {
      let pic = try #require(
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { ctx in
          UIColor.blue.setFill()
          ctx.fill(ctx.format.bounds)
        }.cgImage)
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "first")
      let first = groups.previews
      groups.show(.session("chat"))
      let tabs = try #require(groups.current)
      let tab = tabs.open(.newTab)
      first.store(pic, for: tab.id)
      let before = tabs.snapshot
      var after = before
      let tabIdx = try #require(after.tabs.firstIndex { $0.id == tab.id })
      after.tabs[tabIdx].content = .terminal(sessionID: "chat", terminalID: "shell")
      tabs.receive(try #require(SharedTabChange(from: before, to: after))) { _ in }
      #expect(first.image(for: tab.id) == nil)
      first.store(pic, for: tab.id)
      tabs.restore(before)
      #expect(first.image(for: tab.id) == nil)
      first.store(pic, for: tab.id)
      tabs.select(position: 0)
      #expect(first.image(for: tab.id) != nil)
      tabs.close(tab.id)
      #expect(first.image(for: tab.id) == nil)
      let open = tabs.open(.newTab)
      first.store(pic, for: open.id)
      _ = tabs.replace(open.id, with: web())
      #expect(first.image(for: open.id) == nil)
      first.store(pic, for: "same")
      groups.savedTabAccount = ("server", "second")
      let second = groups.previews
      first.store(pic, for: "same")
      #expect(first.image(for: "same") == nil && second.image(for: "same") == nil)
      #expect(tabs.previews === second)
      second.store(pic, for: "same")
      groups.reset()
      #expect(second.image(for: "same") == nil)
      groups.savedTabAccount = nil
      let out = groups.previews
      out.store(pic, for: "same")
      #expect(out.image(for: "same") == nil)
    }
  }
#endif
