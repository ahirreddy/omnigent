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

@Suite("Tab persistence")
struct TabPersistenceTests {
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
  ) -> (TabPersistence, SessionTabGroups, SessionTabGroups, UUID, UUID) {
    let pers = TabPersistence(directory: dir, debounce: .seconds(60))
    let (first, second, winOne, winTwo) = (SessionTabGroups(), SessionTabGroups(), UUID(), UUID())
    bind(first, win: winOne, to: pers, viewer: viewer)
    bind(second, win: winTwo, to: pers, viewer: viewer, release: release)
    return (pers, first, second, winOne, winTwo)
  }

  @Test func roundTripDefaultsWindowCloseAndRestoration() async throws {
    try withTempDir("omnigent-tabs") { dir in
      let (win, first, groups) = (
        UUID(), TabPersistence(directory: dir, debounce: .milliseconds(1)), SessionTabGroups()
      )
      #expect(claim(first, win) == nil)
      bind(groups, win: win, to: first)
      let store = try #require(groups.visit(.session("plain")).visit(.session("s1")).current)
      let cid = try #require(store.selected).id
      store.open(term("s1", "t1"), title: "zsh")
      let page = store.open(web(), browserState: Data("page".utf8)).id
      let gone = store.pin(cid).open(side("s1", "r1"), title: "Why?").id
      _ = store.drop(gone).pick(page)
      groups.show(.inbox)
      let (second, relaunched, restored) = (
        TabPersistence(directory: dir), UUID(), SessionTabGroups()
      )
      chk(
        run(first) { $0.flush() }.issue == nil, claim(second, relaunched) == .inbox,
        claim(second) == nil, saved(second, "plain") == nil)
      bind(restored, win: relaunched, to: second)
      let grp = try #require(restored.visit(.session("s1")).current)
      chk(
        grp.tabs.map(\.content) == store.tabs.map(\.content), grp.tabs.first?.isPinned == true,
        grp.selectedID == page, grp.closed.map(\.id) == [gone], grp.materialized == [page],
        saved(
          run(TabPersistence(directory: dir)) { _ in
            groups.removeSessions(["s1"])
            first.flush()
          }, "s1") == nil)
      let (kept, busy) = (UUID(), try #require(groups.visit(.session("busy")).current))
      let busyShell = busy.open(term("busy", "t")).id
      first.register(window: kept, server: server) { TabWindowState(page: .canvas) }
      first.flush()
      first.windowClosed(win)
      let after = TabPersistence(directory: dir)
      chk(claim(after, win) == .canvas, claim(after) == nil, saved(after, "busy")?.tabs.count == 2)
      _ = busy.closeShell(busyShell)
      busy.select(busy.tabs[0].id)
      bind(groups, win: kept, to: first)
      first.flush()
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
    grp.noteBusy([bgTab])
    session.tabs.show(.session("conv_a"))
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
      let page = firstGrp.open(web()).id
      let (other, peer) = (second.group("shared"), alsoFirst.group("shared"))
      let shell = firstGrp.open(term("shared", "term")).id
      second.removeSessions(["shared"])
      scoped.flush()
      let check = TabPersistence(directory: acctDir)
      chk(
        other.tab(page) == nil, peer.tab(page) != nil, other.tab(shell) == nil,
        peer.tab(shell) != nil, saved(check, "shared", viewer: "reader") == nil,
        saved(check, "shared", viewer: "Reader")?.tabs.last?.id == shell)
      let vid = "viewer"
      for peerCloses in [false, true] {
        let dir = root.appending(path: "unavail-\(peerCloses)")
        let (writer, groups, peerGroups, win, peerWin) = pair(dir, viewer: vid)
        let (retPage, peerGrp) = (
          groups.group("returning").open(web()).id, peerGroups.group("returning")
        )
        for id in ["absent", "archived", "deleted"] { groups.group(id).open(web()) }
        groups.suspendSessions(["returning", "absent", "archived", "deleted"])
        groups.suspendSessions(["returning"])
        let added = peerGrp.open(web(), browserState: Data("new page".utf8))
        writer.flush()
        let bgd = TabPersistence(directory: dir)
        _ = rec(bgd, ["returning": false], viewer: vid)
        let bgTabs = saved(bgd, "returning", win: peerWin, viewer: vid)
        peerGrp.close(retPage)
        if peerCloses {
          writer.unregister(window: peerWin, server: server, keepRecord: false, viewerID: vid)
        } else {
          peerGroups.suspendSessions(["returning"])
        }
        writer.removeSessions(["deleted"], server: server, viewerID: vid)
        writer.flush()
        let next = TabPersistence(directory: dir)
        let rest: (String) -> TabWindowSnapshot? = { saved(next, $0, win: win, viewer: vid) }
        chk(
          bgTabs?.tabs.suffix(2).map(\.id) == [retPage, added.id],
          !rec(next, ["returning": false], viewer: "other"), rest("returning") == nil,
          rec(next, ["returning": false, "archived": true, "deleted": false], viewer: vid))
        let layout = try #require(rest("returning"))
        chk(
          layout.tabs.map(\.id) == peerGrp.tabs.map(\.id), layout.closed.map(\.id) == [retPage],
          rest("absent") == nil, layout.tabs.last?.browserState == added.browserState,
          !rec(next, ["archived": false], viewer: vid), rest("archived") == nil,
          rest("deleted") == nil)
      }
      let rebDir = root.appending(path: "rebind")
      let (writer, left, right, win, peerWin) = pair(rebDir, viewer: vid)
      let (orig, peerGrp) = (left.group("s").open(web()).id, right.group("s"))
      let stale = peerGrp.snapshot
      left.suspendSessions(["s"])
      peerGrp.replace(orig, with: .newTab)
      #expect(SessionTabGroups.isDefault(peerGrp.drop(orig).snapshot))
      writer.unregister(window: peerWin, server: server, keepRecord: true, viewerID: vid)
      let rebound = SessionTabGroups()
      bind(rebound, win: peerWin, to: writer, viewer: vid)
      rebound.group("s").restore(stale)
      writer.flush()
      let after = TabPersistence(directory: rebDir)
      chk(rec(after, ["s": false], viewer: vid), saved(after, "s", win: win, viewer: vid) == nil)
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
      tabs.show(.usage)
      store.scheduleSave(server: server)
      resume.signal()
      store.flush()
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
        grp.group("s").open(.newTab)
        pers.flush()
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
      let loaded = try #require(saved(reader, "s"))
      chk(loaded.tabs.map(\.id) == ["b", "t"], loaded.selectedID == "t")
      func writeSplit(_ splitJSON: String) throws {
        let rec =
          #"{"window":"\#(UUID().uuidString)","launch":"\#(UUID().uuidString)","savedAt":"2026-11-01T10:00:00Z","selectedID":"a","closed":[],"split":\#(splitJSON),"tabs":[{"id":"a","isPinned":false,"content":{"chat":{"sessionID":"s"}}},{"id":"b","isPinned":false,"content":{"terminal":{"sessionID":"s","terminalID":"t"}}}]}"#
        try Data(#"{"version":1,"server":"\#(server)","windows":[\#(rec)]}"#.utf8).write(to: file)
      }
      try writeSplit(#"{"version":9,"trailingIDs":["b"],"focused":"leading","fraction":0.5}"#)
      let newer = TabPersistence(directory: dir)
      chk(claim(newer) == .session("s"), newer.issue?.description.contains("newer version") == true)
      let newerSaved = try #require(saved(newer, "s"))
      try writeSplit(#"{"version":1,"trailingIDs":"b"}"#)
      let broken = try #require(saved(TabPersistence(directory: dir), "s"))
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
          tab("a-page", web()), tab("blank", .newTab), tab("inbox", .inbox),
          tab("b", chat("b")), tab("b-side", side("b", "r")),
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
      let (pers, first, second, leftWin, rightWin) = pair(liveDir)
      let left = try #require(first.visit(.session("s")).current)
      let shell = left.open(term("s", "term")).id
      let right = try #require(second.visit(.session("s")).current)
      chk(right.tabs.map(\.content) == left.tabs.map(\.content), right.selectedID == shell)
      let cid = try #require(right.tabs.first).id
      let extraShell = run(left) { _ in right.select(cid) }.open(term("s", "t2")).id
      chk(right.selectedID == cid, !right.materialized.contains(extraShell))
      let sideID = right.open(side("s", "side")).id
      let extra = left.open(.newTab, placement: .end, select: false).id
      chk(
        right.shift(extra, 1).tabs.map(\.id) == left.tabs.map(\.id), left.tabs[1].id == extra,
        run(left) { _ in right.close(extra) }.tab(extra) == nil, left.selectedID == extraShell,
        run(right) { _ in left.setPinned(sideID, true) }.tabs.first?.id == sideID,
        right.tabs.first?.isPinned == true)
      right.put(cid, .trailing).setSplitFraction(0.67)
      left.select(shell)
      let partner = right.splitState
      first.show(.inbox)
      let child = right.open(.subagent(parentID: "s", childID: "child"), select: false).id
      chk(partner?.fraction == 0.67, left.split == nil, left.tab(child) != nil)
      _ = try #require(right.detach(child))
      let detached = SessionTabGroups()
      bind(detached, win: UUID(), to: pers)
      pers.flush()
      let launch = TabPersistence(directory: liveDir)
      let restL = TabStore(try #require(saved(launch, "s", win: leftWin)))
      let restR = TabStore(try #require(saved(launch, "s", win: rightWin)))
      chk(
        left.tab(child) == nil, left.closed.isEmpty, right.splitState == partner,
        detached.visit(.session("child")).selected?.content == chat("child"),
        claim(launch, leftWin) == .inbox, claim(launch, rightWin) == .session("s"),
        restL.selectedID == left.selectedID, restL.split == nil,
        restR.splitState == right.splitState, Set(restL.tabs.map(\.id)) == Set(left.tabs.map(\.id)),
        Set(restR.tabs.map(\.id)) == Set(left.tabs.map(\.id)))
      let repDir = root.appending(path: "rep")
      var (released, retired): ([AppTabContent], [AppTabContent]) = ([], [])
      let (repPers, repFirst, repSecond, winOne, winTwo) = pair(repDir) {
        released.append($0.content)
      }
      let (repL, repR) = (repFirst.group("s"), repSecond.group("s"))
      let page = repL.open(web(), browserState: Data([12]))
      let replica = try #require(repR.tab(page.id))
      repR.record(page.id, title: "Another page", browserState: Data([34]))
      repL.setPinned(page.id, true)
      repPers.flush()
      let check = TabPersistence(directory: repDir)
      let savedOne = try #require(saved(check, "s", win: winOne))
      let savedTwo = try #require(saved(check, "s", win: winTwo))
      chk(
        replica.content != page.content, replica.browserState == Data([12]),
        repR.tab(page.id)?.browserState == Data([34]),
        repR.tab(page.id)?.content == replica.content,
        savedOne.tabs.first { $0.id == page.id }?.browserState == Data([12]),
        savedTwo.tabs.first { $0.id == page.id }?.browserState == Data([34]))
      let remote = AppTabContent.remoteBrowser(sessionID: "s", tabID: "stream")
      let streamed = try #require(repL.replace(page.id, with: remote))
      repL.willClose = { tab in run(tab) { retired.append($0.content) } }
      repR.willClose = { _ in
        run(streamed) { _ in Issue.record("peer must only detach local stream") }
      }
      chk(
        released == [replica.content], repR.tab(streamed.id)?.content == remote,
        repL.drop(streamed.id).closed.map(\.id) == repR.closed.map(\.id),
        retired == [remote], released == [replica.content, remote])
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
      let tabs = try #require(groups.visit(.session("chat")).current)
      let tab = tabs.open(.newTab)
      let before = tabs.snapshot
      let tabIdx = try #require(before.tabs.firstIndex { $0.id == tab.id })
      let after = mod(before) { $0.tabs[tabIdx].content = term("chat", "shell") }
      func checkClears(_ id: String = tab.id, _ act: () throws -> Void) rethrows {
        first.store(pic, for: id)
        try act()
        #expect(first.image(for: id) == nil)
      }
      try checkClears {
        tabs.receive(try #require(SharedTabChange(from: before, to: after))) { _ in }
      }
      checkClears { tabs.restore(before) }
      first.store(pic, for: tab.id)
      tabs.select(position: 0)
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
      second.store(pic, for: "same")
      groups.reset()
      groups.savedTabAccount = nil
      let out = groups.previews
      out.store(pic, for: "same")
      chk(second.image(for: "same") == nil, out.image(for: "same") == nil)
    }
  }
#endif
