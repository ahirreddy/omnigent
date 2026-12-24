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
@MainActor
struct TabPersistenceTests {
  func directory() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-tabs-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  let server = "https://omnigent.example/"

  func remove(_ folder: URL) {
    do {
      try FileManager.default.removeItem(at: folder)
    } catch CocoaError.fileNoSuchFile {
      // Nothing was written.
    } catch {
      Issue.record(error, "could not remove \(folder.path)")
    }
  }

  /// A window's groups bound to `persistence` the way ``TabRestoration`` binds them.
  func bind(
    _ groups: SessionTabGroups, window: UUID, to persistence: TabPersistence,
    viewerID: String? = nil,
    release: @escaping @MainActor (AppTab) -> Void = { _ in }
  ) {
    let server = server
    groups.loadSaved = {
      persistence.savedTabs(session: $0, server: server, for: window, viewerID: viewerID)
    }
    if let viewerID {
      groups.onUnavailable = {
        persistence.suspendSessions($0, window: window, server: server, viewerID: viewerID)
      }
    }
    groups.onRemove = { persistence.removeSessions($0, server: server, viewerID: viewerID) }
    persistence.register(
      window: window, server: server, viewerID: viewerID,
      snapshot: {
        TabWindowState(
          page: groups.page,
          groups: groups.groups.mapValues {
            TabGroupState(snapshot: $0.snapshot, changedAt: $0.changedAt)
          })
      },
      group: { id in
        groups.groups[id].map { TabGroupState(snapshot: $0.snapshot, changedAt: $0.changedAt) }
      })
    persistence.connectTabs(
      groups, window: window, server: server, viewerID: viewerID, release: release)
  }

  @Test("A session's tabs and the window's page survive a relaunch")
  func roundTrip() throws {
    let folder = directory()
    defer { remove(folder) }
    let window = UUID()
    let first = TabPersistence(directory: folder, debounce: .milliseconds(1))
    #expect(first.claim(window: window, server: server) == nil)
    let groups = SessionTabGroups()
    bind(groups, window: window, to: first)
    groups.show(.session("s1"))
    let store = try #require(groups.current)
    let chat = try #require(store.selected)
    store.open(.terminal(sessionID: "s1", terminalID: "t1"), title: "zsh")
    let page = store.open(.browser(browserID: UUID()), browserState: Data("page".utf8))
    store.setPinned(chat.id, true)
    let gone = store.open(.sideChat(sessionID: "s1", rowID: "r1"), title: "Why?")
    store.close(gone.id)
    store.select(page.id)
    groups.show(.inbox)
    first.flush()
    #expect(first.issue == nil)

    // A new launch with a new window id (window restoration off) adopts the saved window.
    let second = TabPersistence(directory: folder)
    let relaunched = UUID()
    #expect(second.claim(window: relaunched, server: server) == .inbox)
    let restored = SessionTabGroups()
    bind(restored, window: relaunched, to: second)
    restored.show(.session("s1"))
    let group = try #require(restored.current)
    #expect(group.tabs.map(\.content) == store.tabs.map(\.content))
    #expect(group.tabs.first?.isPinned == true)
    #expect(group.selectedID == page.id, "the session comes back on its selected tab")
    #expect(group.closed.map(\.id) == [gone.id])
    #expect(group.materialized == [page.id], "only the selected tab builds")
    // A second window in the same launch starts on no page.
    #expect(second.claim(window: UUID(), server: server) == nil)
  }

  @Test("A session showing just its chat saves nothing, and going back to it clears its record")
  func defaultGroupsLeaveNoRecord() throws {
    let folder = directory()
    defer { remove(folder) }
    let window = UUID()
    let writer = TabPersistence(directory: folder, debounce: .milliseconds(1))
    let groups = SessionTabGroups()
    bind(groups, window: window, to: writer)
    groups.show(.session("plain"))
    groups.show(.session("busy"))
    let busy = try #require(groups.current)
    let shell = busy.open(.terminal(sessionID: "busy", terminalID: "t"))
    writer.flush()
    #expect(
      TabPersistence(directory: folder).savedTabs(session: "plain", server: server, for: UUID())
        == nil)
    #expect(
      TabPersistence(directory: folder).savedTabs(session: "busy", server: server, for: UUID())?
        .selectedID == shell.id)
    busy.closeShell(shell.id)
    busy.select(busy.tabs[0].id)
    writer.flush()
    #expect(
      TabPersistence(directory: folder).savedTabs(session: "busy", server: server, for: UUID())
        == nil)
  }

  @Test("Another window showing a session gets its newest tabs, live or saved")
  func sharedAcrossWindows() throws {
    let folder = directory()
    defer { remove(folder) }
    let persistence = TabPersistence(directory: folder, debounce: .seconds(60))
    let left = SessionTabGroups()
    let right = SessionTabGroups()
    let leftWindow = UUID()
    let rightWindow = UUID()
    bind(left, window: leftWindow, to: persistence)
    bind(right, window: rightWindow, to: persistence)
    left.show(.session("s"))
    let shell = try #require(left.current).open(.terminal(sessionID: "s", terminalID: "t"))
    // Not written yet: the right window reads the left one's live tabs.
    right.show(.session("s"))
    #expect(right.current?.tabs.map(\.content) == left.current?.tabs.map(\.content))
    #expect(right.current?.selectedID == shell.id)
    // The right window changes them last, so its tabs are the ones saved.
    try #require(right.current).select(try #require(right.current?.tabs.first).id)
    persistence.flush()
    let saved = TabPersistence(directory: folder).savedTabs(
      session: "s", server: server, for: UUID())
    #expect(saved?.selectedID == right.current?.tabs.first?.id)
  }

  @Test(
    "Unavailable layouts keep edits from a live peer and only return to the listed account",
    arguments: [false, true])
  func unavailableAcrossLaunches(peerClosesWindow: Bool) throws {
    let folder = directory()
    defer { remove(folder) }
    let window = UUID()
    let viewer = "viewer"
    let writer = TabPersistence(directory: folder, debounce: .seconds(60))
    let groups = SessionTabGroups()
    bind(groups, window: window, to: writer, viewerID: viewer)
    let page = groups.group("returning").open(.browser(browserID: UUID()))
    let peer = SessionTabGroups()
    let peerWindow = UUID()
    bind(peer, window: peerWindow, to: writer, viewerID: viewer)
    let peerGroup = peer.group("returning")
    for id in ["absent", "archived", "deleted"] {
      groups.group(id).open(.browser(browserID: UUID()))
    }
    groups.suspendSessions(["returning", "absent", "archived", "deleted"])
    groups.suspendSessions(["returning"])
    let added = peerGroup.open(.browser(browserID: UUID()), browserState: Data("new page".utf8))
    writer.flush()
    let backgrounded = TabPersistence(directory: folder)
    backgrounded.reconcileUnavailable(["returning": false], server: server, viewerID: viewer)
    #expect(
      backgrounded.savedTabs(
        session: "returning", server: server, for: peerWindow, viewerID: viewer)?
        .tabs.suffix(2).map(\.id) == [page.id, added.id])

    peerGroup.close(page.id)
    if peerClosesWindow {
      writer.unregister(window: peerWindow, server: server, keepRecord: false, viewerID: viewer)
    } else {
      peer.suspendSessions(["returning"])
    }
    writer.removeSessions(["deleted"], server: server, viewerID: viewer)
    writer.flush()

    let next = TabPersistence(directory: folder)
    func restored(_ id: String) -> TabWindowSnapshot? {
      next.savedTabs(session: id, server: server, for: window, viewerID: viewer)
    }
    #expect(!next.reconcileUnavailable(["returning": false], server: server, viewerID: "other"))
    #expect(restored("returning") == nil)
    #expect(
      next.reconcileUnavailable(
        ["returning": false, "archived": true, "deleted": false], server: server, viewerID: viewer))
    let layout = try #require(restored("returning"))
    #expect(layout.tabs.map(\.id) == peerGroup.tabs.map(\.id))
    #expect(layout.tabs.last?.browserState == added.browserState)
    #expect(layout.closed.map(\.id) == [page.id])
    #expect(restored("absent") == nil)
    #expect(!next.reconcileUnavailable(["archived": false], server: server, viewerID: viewer))
    #expect(restored("archived") == nil)
    #expect(restored("deleted") == nil)
  }

  @Test("Archived or deleted sessions lose their saved tabs")
  func removal() throws {
    let folder = directory()
    defer { remove(folder) }
    let writer = TabPersistence(directory: folder, debounce: .milliseconds(1))
    let groups = SessionTabGroups()
    bind(groups, window: UUID(), to: writer)
    groups.show(.session("s"))
    try #require(groups.current).open(.terminal(sessionID: "s", terminalID: "t"))
    writer.flush()
    groups.removeSessions(["s"])
    writer.flush()
    #expect(
      TabPersistence(directory: folder).savedTabs(session: "s", server: server, for: UUID()) == nil)
  }

  @Test("Closing a window drops its page, not its sessions' tabs; quitting keeps both")
  func windowClose() throws {
    let folder = directory()
    defer { remove(folder) }
    let kept = UUID()
    let closed = UUID()
    let writer = TabPersistence(directory: folder, debounce: .milliseconds(1))
    let groups = SessionTabGroups()
    bind(groups, window: closed, to: writer)
    groups.show(.session("s"))
    try #require(groups.current).open(.terminal(sessionID: "s", terminalID: "t"))
    writer.register(window: kept, server: server) { TabWindowState(page: .canvas) }
    writer.flush()
    writer.windowClosed(closed)
    let reader = TabPersistence(directory: folder)
    #expect(reader.claim(window: closed, server: server) == .canvas, "the kept window is adopted")
    #expect(reader.claim(window: UUID(), server: server) == nil, "the closed window is gone")
    #expect(reader.savedTabs(session: "s", server: server, for: UUID())?.tabs.count == 2)
  }
}

extension TabPersistenceTests {
  @Test("A page change during an autosave survives an immediate lifecycle flush")
  func flushDuringAutosave() async throws {
    let folder = directory()
    defer { remove(folder) }
    let (started, signal) = AsyncStream<Bool>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let store = TabPersistence(directory: folder, debounce: .milliseconds(1)) { file, url in
      if file.windows.first?.page == .inbox {
        signal.yield(Thread.isMainThread)
        guard resume.wait(timeout: .now() + 5) == .success else { throw CocoaError(.userCancelled) }
      }
      try file.write(to: url)
    }
    let window = UUID()
    let tabs = SessionTabGroups()
    tabs.show(.inbox)
    store.register(window: window, server: server) { TabWindowState(page: tabs.page) }
    var starts = started.makeAsyncIterator()
    #expect(await starts.next() == false)
    tabs.show(.usage)
    store.scheduleSave(server: server)
    resume.signal()
    store.flush()
    #expect(store.issue == nil)
    #expect(TabPersistence(directory: folder).claim(window: window, server: server) == .usage)
  }

  @Test("Format-1 windows are grouped by session, an unknown tab skipped and reported")
  func migratesFormatOne() throws {
    let folder = directory()
    defer { remove(folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let window = UUID()
    let json = """
      {"version": 1, "server": "\(server)", "windows": [{
        "window": "\(window.uuidString)", "launch": "\(UUID().uuidString)",
        "savedAt": "2026-11-01T10:00:00Z", "selectedID": "t", "closed": [],
        "tabs": [
          {"id": "a", "isPinned": false, "content": {"hologram": {"sessionID": "x"}}},
          {"id": "b", "isPinned": false, "content": {"chat": {"sessionID": "s"}}},
          {"id": "t", "isPinned": false,
           "content": {"terminal": {"sessionID": "s", "terminalID": "zsh"}}},
          {"id": "c", "isPinned": false, "content": {"chat": {"sessionID": "u"}}}
        ]}]}
      """
    let file = folder.appending(path: "\(TabPersistence.key(server)).json")
    try Data(json.utf8).write(to: file)
    let reader = TabPersistence(directory: folder)
    #expect(reader.claim(window: UUID(), server: server) == .session("s"))
    let saved = try #require(reader.savedTabs(session: "s", server: server, for: UUID()))
    #expect(saved.tabs.map(\.id) == ["b", "t"])
    #expect(saved.selectedID == "t")
    #expect(reader.issue != nil, "the unknown tab is reported")
    #expect(
      reader.savedTabs(session: "u", server: server, for: UUID()) == nil,
      "a session with just its chat needs no record")
  }
}

// MARK: - Accounts

extension TabPersistenceTests {
  @Test("A shared session ID never crosses accounts, including after relaunch")
  func differentViewers() throws {
    let folder = directory()
    defer { remove(folder) }
    let persistence = TabPersistence(directory: folder, debounce: .seconds(60))
    let first = SessionTabGroups()
    let second = SessionTabGroups()
    let alsoFirst = SessionTabGroups()
    bind(first, window: UUID(), to: persistence, viewerID: "Reader")
    bind(second, window: UUID(), to: persistence, viewerID: "reader")
    bind(alsoFirst, window: UUID(), to: persistence, viewerID: "Reader")
    let firstGroup = first.group("shared")
    let page = firstGroup.open(.browser(browserID: UUID()))
    let other = second.group("shared")
    let peer = alsoFirst.group("shared")
    #expect(other.tab(page.id) == nil && peer.tab(page.id) != nil)
    let shell = firstGroup.open(.terminal(sessionID: "shared", terminalID: "term"))
    #expect(other.tab(shell.id) == nil && peer.tab(shell.id) != nil)
    second.removeSessions(["shared"])
    persistence.flush()
    let relaunched = TabPersistence(directory: folder)
    #expect(
      relaunched.savedTabs(session: "shared", server: server, for: UUID(), viewerID: "reader")
        == nil)
    #expect(
      relaunched.savedTabs(session: "shared", server: server, for: UUID(), viewerID: "Reader")?.tabs
        .last?.id == shell.id)
  }

  @Test("A reused window cannot revive tabs a peer closed down to the default chat")
  func suspendedWindowRebind() throws {
    let folder = directory()
    defer { remove(folder) }
    let viewer = "viewer"
    let window = UUID()
    let peerWindow = UUID()
    let writer = TabPersistence(directory: folder, debounce: .seconds(60))
    let left = SessionTabGroups()
    let right = SessionTabGroups()
    bind(left, window: window, to: writer, viewerID: viewer)
    bind(right, window: peerWindow, to: writer, viewerID: viewer)
    let original = left.group("s").open(.browser(browserID: UUID()))
    let peer = right.group("s")
    let stale = peer.snapshot
    left.suspendSessions(["s"])
    peer.replace(original.id, with: .newTab)
    peer.close(original.id)
    #expect(SessionTabGroups.isDefault(peer.snapshot))
    writer.unregister(window: peerWindow, server: server, keepRecord: true, viewerID: viewer)

    let rebound = SessionTabGroups()
    bind(rebound, window: peerWindow, to: writer, viewerID: viewer)
    rebound.group("s").restore(stale)
    writer.flush()

    let next = TabPersistence(directory: folder)
    #expect(next.reconcileUnavailable(["s": false], server: server, viewerID: viewer))
    #expect(next.savedTabs(session: "s", server: server, for: window, viewerID: viewer) == nil)
  }
}

// MARK: - Membership

extension TabPersistenceTests {
  @Test("Interleaved window edits share membership and restore each window's own panes")
  func liveMembership() throws {
    let folder = directory()
    defer { remove(folder) }
    let persistence = TabPersistence(directory: folder, debounce: .seconds(60))
    let first = SessionTabGroups()
    let second = SessionTabGroups()
    let leftWindow = UUID()
    let rightWindow = UUID()
    bind(first, window: leftWindow, to: persistence)
    bind(second, window: rightWindow, to: persistence)
    first.show(.session("s"))
    second.show(.session("s"))
    let left = try #require(first.current)
    let right = try #require(second.current)
    let chat = try #require(right.selectedID)
    let shell = left.open(.terminal(sessionID: "s", terminalID: "term"))
    #expect(right.selectedID == chat && !right.materialized.contains(shell.id))
    let side = right.open(.sideChat(sessionID: "s", rowID: "side"))
    let extra = left.open(.newTab, placement: .end, select: false)
    right.move(extra.id, to: 1)
    #expect(left.tabs.map(\.id) == right.tabs.map(\.id))
    #expect(left.tabs[1].id == extra.id)
    right.close(extra.id)
    #expect(left.tab(extra.id) == nil && left.selectedID == shell.id)
    left.setPinned(side.id, true)
    #expect(right.tabs.first?.id == side.id && right.tabs.first?.isPinned == true)
    right.show(chat, in: .trailing)
    right.setSplitFraction(0.67)
    left.select(shell.id)
    let partner = right.splitState
    #expect(partner?.fraction == 0.67 && left.split == nil)
    first.show(.inbox)
    let child = right.open(.subagent(parentID: "s", childID: "child"), select: false)
    #expect(first.page == .inbox && left.tab(child.id) != nil)
    _ = try #require(right.detach(child.id))
    let detached = SessionTabGroups()
    bind(detached, window: UUID(), to: persistence)
    detached.show(.session("child"))
    #expect(left.tab(child.id) == nil && left.closed.isEmpty)
    #expect(detached.selected?.content == .chat(sessionID: "child"))
    #expect(right.splitState == partner && left.selectedID == shell.id)
    persistence.flush()
    try expectRestored(folder, left: (leftWindow, left), right: (rightWindow, right))
  }

  private func expectRestored(
    _ folder: URL, left: (id: UUID, tabs: TabStore), right: (id: UUID, tabs: TabStore)
  ) throws {
    let newLaunch = TabPersistence(directory: folder)
    #expect(newLaunch.claim(window: left.id, server: server) == .inbox)
    #expect(newLaunch.claim(window: right.id, server: server) == .session("s"))
    let savedLeft = try #require(newLaunch.savedTabs(session: "s", server: server, for: left.id))
    let savedRight = try #require(
      newLaunch.savedTabs(session: "s", server: server, for: right.id))
    let restoredLeft = TabStore(savedLeft)
    let restoredRight = TabStore(savedRight)
    #expect(restoredLeft.selectedID == left.tabs.selectedID && restoredLeft.split == nil)
    #expect(
      restoredRight.selectedID == right.tabs.selectedID
        && restoredRight.splitState == right.tabs.splitState)
    #expect(Set(restoredLeft.tabs.map(\.id)) == Set(left.tabs.tabs.map(\.id)))
    #expect(Set(restoredRight.tabs.map(\.id)) == Set(left.tabs.tabs.map(\.id)))
  }

  @Test("Replicated tabs keep local browser pages, release once, and ignore closed windows")
  func localResources() throws {
    let folder = directory()
    defer { remove(folder) }
    let persistence = TabPersistence(directory: folder, debounce: .seconds(60))
    let first = SessionTabGroups()
    let second = SessionTabGroups()
    let secondWindow = UUID()
    var released: [AppTabContent] = []
    let firstWindow = UUID()
    bind(first, window: firstWindow, to: persistence)
    bind(second, window: secondWindow, to: persistence) { released.append($0.content) }
    let left = first.group("s")
    let right = second.group("s")
    let page = left.open(.browser(browserID: UUID()), browserState: Data([12]))
    let replica = try #require(right.tab(page.id))
    #expect(replica.content != page.content && replica.browserState == Data([12]))
    right.record(page.id, title: "Another page", browserState: Data([34]))
    left.setPinned(page.id, true)
    #expect(
      right.tab(page.id)?.browserState == Data([34])
        && right.tab(page.id)?.content == replica.content)
    persistence.flush()
    let relaunched = TabPersistence(directory: folder)
    let savedFirst = try #require(
      relaunched.savedTabs(session: "s", server: server, for: firstWindow))
    let savedSecond = try #require(
      relaunched.savedTabs(session: "s", server: server, for: secondWindow))
    #expect(savedFirst.tabs.first { $0.id == page.id }?.browserState == Data([12]))
    #expect(savedSecond.tabs.first { $0.id == page.id }?.browserState == Data([34]))
    #expect(savedSecond.tabs.first { $0.id == page.id }?.content == replica.content)
    let remote = AppTabContent.remoteBrowser(sessionID: "s", tabID: "stream")
    let streamed = try #require(left.replace(page.id, with: remote))
    #expect(released == [replica.content] && right.tab(streamed.id)?.content == remote)
    var retired: [AppTabContent] = []
    left.willClose = {
      retired.append($0.content)
      return $0
    }
    right.willClose = { _ in
      Issue.record("A peer must only detach its local stream")
      return streamed
    }
    left.close(streamed.id)
    #expect(retired == [remote] && released == [replica.content, remote])
    #expect(left.closed.map(\.id) == right.closed.map(\.id))
    persistence.windowClosed(secondWindow)
    let next = left.open(.newTab)
    #expect(right.tab(next.id) == nil)
  }

  @Test("A window observes live tabs once without a content view and stops when detached")
  func windowLifetime() async throws {
    let connection = try await signedInStore(threeSessionServer())
    try await eventually("the session list") { connection.sessionList.isLoaded }
    let session = ServerSession(connection: connection, opener: ExternalURLOpener { _ in true })
    let owner = WindowTabRestoration()
    let context = TabWindowContext()
    let navigation = owner.navigation
    navigation.selection = .inbox
    for _ in 0..<2 {
      owner.start(session: session, context: context)
      try await eventually("the window's initial page") { session.tabs.page == .inbox }
    }
    let group = session.tabs.group("conv_a")
    let background = group.open(.browser(browserID: UUID()), select: false)
    group.noteBusy([background.id])
    session.tabs.show(.session("conv_a"))
    try await eventually("the open conversation") { session.openSessionIDs.contains("conv_a") }
    try await eventually("the background page to settle without a strip") {
      group.unread.contains(background.id)
    }
    #expect(navigation.selection == .session("conv_a"))
    navigation.selection = .newSession
    session.tabs.show(.inbox)
    try await eventually("the explicit selection to win without a view") {
      navigation.selection == .newSession && session.tabs.page == .newSession
    }
    session.tabs.goBack()
    try await eventually("back to the other page") { navigation.selection == .inbox }
    session.tabs.goBack()
    try await eventually("back to the original session") {
      navigation.selection == .session("conv_a")
    }
    owner.stop()
    navigation.selection = nil
    connection.apply(.sessionListChanged(change: .remove(ids: ["conv_a"])))
    await Task.yield()
    #expect(session.tabs.page == .session("conv_a"))
  }
}

// MARK: - Migration

@Suite("Tab migration")
struct TabMigrationTests {
  private func tab(_ id: String, _ content: AppTabContent, pinned: Bool = false) -> AppTab {
    AppTab(id: id, content: content, isPinned: pinned)
  }

  @Test("A window's tabs split by session; browser tabs follow the session they opened from")
  func groupsBySession() {
    let snapshot = TabWindowSnapshot(
      tabs: [
        tab("early", .browser(browserID: UUID())),
        tab("a", .chat(sessionID: "a")),
        tab("a-shell", .terminal(sessionID: "a", terminalID: "t")),
        tab("a-page", .browser(browserID: UUID())),
        tab("blank", .newTab),
        tab("inbox", .inbox),
        tab("b", .chat(sessionID: "b")),
        tab("b-side", .sideChat(sessionID: "b", rowID: "r")),
      ],
      selectedID: "b-side",
      closed: [
        tab("gone", .terminal(sessionID: "a", terminalID: "x")),
        tab("gone-page", .browser(browserID: UUID())),
      ])
    let grouped = TabMigration.group(snapshot)
    #expect(grouped.page == .chat(sessionID: "b"))
    #expect(grouped.groups["a"]?.tabs.map(\.id) == ["early", "a", "a-shell", "a-page"])
    #expect(grouped.groups["b"]?.tabs.map(\.id) == ["b", "b-side"])
    #expect(grouped.groups["b"]?.selectedID == "b-side")
    #expect(grouped.groups["a"]?.selectedID == nil, "a falls back to its chat")
    #expect(grouped.groups["a"]?.closed.map(\.id) == ["gone"])
    #expect(grouped.groups["b"]?.closed.map(\.id) == ["gone-page"], "a closed page joins b")
  }

  @Test("A session-less page stays the window's page; a split survives only within a session")
  func pageAndSplit() {
    let snapshot = TabWindowSnapshot(
      tabs: [
        tab("a", .chat(sessionID: "a")),
        tab("a-shell", .terminal(sessionID: "a", terminalID: "t")),
        tab("b", .chat(sessionID: "b")),
        tab("canvas", .canvas),
      ],
      selectedID: "canvas",
      split: TabSplitSnapshot(
        trailingIDs: ["a-shell", "b"], focused: .trailing, otherSelectedID: "a",
        fraction: 0.4))
    let grouped = TabMigration.group(snapshot)
    #expect(grouped.page == .canvas)
    #expect(grouped.groups["a"]?.split?.trailingIDs == ["a-shell"])
    #expect(grouped.groups["a"]?.split?.fraction == 0.4)
    #expect(grouped.groups["b"]?.split == nil, "b's only tab can't fill two panes")
  }
}

// MARK: - Preview Selection

#if os(iOS)
  @MainActor
  struct TabPreviewSelectionTests {
    @Test func replacingInAnotherWindowDropsTheOldPicture() throws {
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "viewer")
      let tabs = groups.group("chat")
      let tab = tabs.open(.newTab)
      let picture = try #require(
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
          UIColor.blue.setFill()
          context.fill(context.format.bounds)
        }.cgImage)
      groups.previews.store(picture, for: tab.id)
      let before = tabs.snapshot
      var after = before
      let index = try #require(after.tabs.firstIndex { $0.id == tab.id })
      after.tabs[index].content = .terminal(sessionID: "chat", terminalID: "shell")
      let change = try #require(SharedTabChange(from: before, to: after))
      tabs.receive(change) { _ in }
      #expect(groups.previews.image(for: tab.id) == nil)
      groups.previews.store(picture, for: tab.id)
      tabs.restore(before)
      #expect(groups.previews.image(for: tab.id) == nil)
    }

    @Test func picturesFollowTheAccountAndTabLifetime() throws {
      let groups = SessionTabGroups()
      groups.savedTabAccount = ("server", "first")
      let first = groups.previews
      groups.show(.session("chat"))
      let tabs = try #require(groups.current)
      let tab = tabs.open(.newTab)
      let picture = try #require(
        UIGraphicsImageRenderer(size: CGSize(width: 3, height: 2)).image { context in
          UIColor.red.setFill()
          context.fill(context.format.bounds)
        }.cgImage)
      first.store(picture, for: tab.id)
      tabs.select(position: 0)
      #expect(first.image(for: tab.id) != nil)
      tabs.close(tab.id)
      #expect(first.image(for: tab.id) == nil)
      let open = tabs.open(.newTab)
      first.store(picture, for: open.id)
      _ = tabs.replace(open.id, with: .browser(browserID: UUID()))
      #expect(first.image(for: open.id) == nil)
      first.store(picture, for: "same")
      groups.savedTabAccount = ("server", "second")
      let second = groups.previews
      first.store(picture, for: "same")
      #expect(first.image(for: "same") == nil)
      #expect(second.image(for: "same") == nil)
      #expect(tabs.previews === second)
      second.store(picture, for: "same")
      groups.reset()
      #expect(second.image(for: "same") == nil)
      groups.savedTabAccount = nil
      let signedOut = groups.previews
      signedOut.store(picture, for: "same")
      #expect(signedOut.image(for: "same") == nil)
    }
  }
#endif
