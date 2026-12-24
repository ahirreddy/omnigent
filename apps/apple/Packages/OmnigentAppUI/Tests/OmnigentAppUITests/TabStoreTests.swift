import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

@Suite("Window tabs")
struct TabStoreTests {
  @Test("Close Other Tabs keeps focus and closes ordinary tabs before a shell confirmation")
  func shellCloseGroup() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "s"))
    let first = store.open(.terminal(sessionID: "s", terminalID: "one"), title: "Shell")
    let second = store.open(.terminal(sessionID: "s", terminalID: "two"), title: "Shell")
    let browser = store.open(.browser(browserID: UUID()))
    store.closeOthers(chat.id)
    #expect(store.tab(browser.id) == nil && store.closed.last?.id == browser.id)
    #expect(store.selectedID == chat.id)
    #expect(store.closingShell == first.id)
    #expect(store.requestedTabs(first.id).map(\.id) == [first.id, second.id])
    store.closingShell = nil
    #expect(store.tab(first.id) != nil && store.tab(second.id) != nil)
    #expect(store.tab(browser.id) == nil && store.selectedID == chat.id)
    store.requestClose(second.id)
    #expect(store.requestedTabs(second.id).map(\.id) == [second.id])
  }

  @Test("Close All Tabs preserves the primary chat, pinned tabs and a selected shell on cancel")
  func closeAllWithShell() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "s"))
    let pin = store.open(.browser(browserID: UUID()))
    store.setPinned(pin.id, true)
    let ordinary = store.open(.browser(browserID: UUID()))
    let shell = store.open(.terminal(sessionID: "s", terminalID: "one"))
    store.closeAll()
    #expect(store.tab(ordinary.id) == nil)
    #expect(store.requestedTabs(shell.id).map(\.id) == [shell.id])
    #expect(store.closingShell == shell.id && store.selectedID == shell.id)
    store.closingShell = nil
    #expect(store.tab(shell.id) != nil && store.selectedID == shell.id)
    store.closeAll()
    #expect(store.closeShell(shell.id)?.terminalID == "one")
    #expect(Set(store.tabs.map(\.id)) == [chat.id, pin.id])
    #expect(store.selectedID == chat.id)
  }

  @Test("Opening a session's chat twice focuses the first tab; new tabs open after the selection")
  func openAndFocus() {
    let store = TabStore()
    let first = store.open(.chat(sessionID: "s1"))
    let second = store.open(.chat(sessionID: "s2"))
    let again = store.open(.chat(sessionID: "s1"))
    #expect(again.id == first.id)
    #expect(store.selectedID == first.id)
    store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    #expect(
      store.tabs.map(\.content) == [
        .chat(sessionID: "s1"), .terminal(sessionID: "s1", terminalID: "t1"),
        .chat(sessionID: "s2"),
      ])
    #expect(store.tab(second.id) != nil)
    // Two new-tab pages and two browser pages are separate tabs.
    store.open(.newTab)
    store.open(.newTab)
    #expect(store.tabs.count { $0.content == .newTab } == 2)
  }

  @Test("Closing a shell tab asks first and is not offered to Reopen; other tabs close at once")
  func closeShell() {
    let store = TabStore()
    store.open(.chat(sessionID: "s1"))
    let shell = store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    let side = store.open(.sideChat(sessionID: "s1", rowID: "r"))
    store.requestClose(side.id)
    #expect(store.tab(side.id) == nil)
    store.requestClose(shell.id)
    #expect(store.closingShell == shell.id)
    #expect(store.tab(shell.id) != nil, "the shell waits for the confirmation")
    let ended = store.closeShell(shell.id)
    #expect(ended?.sessionID == "s1" && ended?.terminalID == "t1")
    #expect(store.tab(shell.id) == nil)
    #expect(store.closingShell == nil)
    #expect(!store.closed.contains { $0.id == shell.id })
  }

  @Test("Navigating from the new-tab page replaces it; a session open elsewhere is focused")
  func navigate() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "s1"))
    let blank = store.open(.newTab)
    store.navigate(to: .chat(sessionID: "s2"))
    #expect(store.tab(blank.id)?.content == .chat(sessionID: "s2"))
    store.open(.newTab)
    store.navigate(to: .chat(sessionID: "s1"))
    #expect(store.selectedID == chat.id)
    #expect(!store.tabs.contains { $0.content == .newTab }, "the blank tab gave way to s1")
  }

  @Test("Closing selects the tab to the right, else the left; Reopen restores it in place")
  func closeAndReopen() throws {
    let store = TabStore()
    let tabA = store.open(.sideChat(sessionID: "a", rowID: "r"), placement: .end)
    let tabB = store.open(.sideChat(sessionID: "b", rowID: "r"), placement: .end)
    let tabC = store.open(.sideChat(sessionID: "c", rowID: "r"), placement: .end)
    store.select(tabB.id)
    store.close(tabB.id)
    #expect(store.selectedID == tabC.id)
    store.close(tabC.id)
    #expect(store.selectedID == tabA.id)
    #expect(store.closed.map(\.id) == [tabB.id, tabC.id])
    let reopened = try #require(store.reopenClosed())
    #expect(reopened.id == tabC.id)
    #expect(store.selectedID == tabC.id)
    #expect(store.closed.map(\.id) == [tabB.id])
    // A closed new-tab page is not worth reopening.
    let blank = store.open(.newTab)
    store.close(blank.id)
    #expect(store.closed.map(\.id) == [tabB.id])
  }

  @Test("Pinned tabs stay first, and moves stay within their group")
  func pinAndReorder() {
    let store = TabStore()
    let tabA = store.open(.sideChat(sessionID: "a", rowID: "r"), placement: .end)
    let tabB = store.open(.sideChat(sessionID: "b", rowID: "r"), placement: .end)
    let tabC = store.open(.sideChat(sessionID: "c", rowID: "r"), placement: .end)
    store.setPinned(tabC.id, true)
    #expect(store.tabs.map(\.id) == [tabC.id, tabA.id, tabB.id])
    store.move(tabA.id, to: 0)
    #expect(
      store.tabs.map(\.id) == [tabC.id, tabA.id, tabB.id],
      "an unpinned tab cannot pass a pinned one")
    store.move(tabB.id, to: 1)
    #expect(store.tabs.map(\.id) == [tabC.id, tabB.id, tabA.id])
    store.setPinned(tabC.id, false)
    #expect(store.tabs.map(\.id) == [tabC.id, tabB.id, tabA.id])
    #expect(store.tabs.allSatisfy { !$0.isPinned })
    // Close Others keeps pinned tabs.
    store.setPinned(tabA.id, true)
    store.closeOthers(tabB.id)
    #expect(store.tabs.map(\.id) == [tabA.id, tabB.id])
  }

  @Test("Closing a browser tab lets the host keep the page's final state for Reopen")
  func browserClose() throws {
    let store = TabStore()
    store.willClose = { tab in
      var tab = tab
      tab.browserState = Data("final".utf8)
      return tab
    }
    let page = store.open(.browser(browserID: UUID()), browserState: Data("first".utf8))
    store.close(page.id)
    let reopened = try #require(store.reopenClosed())
    #expect(reopened.browserState == Data("final".utf8))
  }

  @Test("Restored tabs build only when selected, and keep their sessions out until then")
  func lazyRestore() {
    let tabs = [
      AppTab(id: "1", content: .chat(sessionID: "a"), isPinned: true),
      AppTab(id: "2", content: .terminal(sessionID: "b", terminalID: "t"), title: "zsh"),
      AppTab(id: "3", content: .browser(browserID: UUID()), title: "Docs"),
    ]
    let store = TabStore(TabWindowSnapshot(tabs: tabs, selectedID: "2"))
    #expect(store.materialized == ["2"])
    #expect(store.liveSessionIDs == ["b"])
    store.select("1")
    #expect(store.liveSessionIDs == ["a", "b"])
    store.close("2")
    #expect(store.liveSessionIDs == ["a"])
  }

  @Test("A chat keeps its viewport within its own tab and window until the account changes")
  func readingPlaceScope() throws {
    let first = SessionTabGroups()
    let second = SessionTabGroups()
    let group = first.group("s1")
    let tab = try #require(group.tabs.first)
    let place = try #require(first.readingPlace(for: tab))
    let child = group.open(.sideChatSession(parentID: "s1", childID: "child"))
    let childPlace = try #require(first.readingPlace(for: child))
    #expect(childPlace !== place)
    #expect(first.readingPlace(for: group.open(.newTab)) == nil)
    first.show(.session("s2"))
    first.show(.session("s1"))
    #expect(first.readingPlace(for: tab) === place)
    let otherWindow = try #require(second.readingPlace(for: tab))
    #expect(otherWindow !== place)
    first.reset()
    let newAccount = try #require(first.readingPlace(for: tab))
    #expect(newAccount !== place)
  }
}

// MARK: - Details And Limits

/// What the strip does to its tabs beyond opening and closing them.
@MainActor
@Suite("Tab store details", .timeLimit(.minutes(1)))
struct TabStoreDetailTests {
  @Test("Restoring a window replaces its tabs and retires the ones that left")
  func restoring() {
    let store = TabStore()
    let leaving = store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    var retired: [AppTabContent] = []
    store.willClose = { tab in
      retired.append(tab.content)
      return tab
    }
    let kept = AppTab(content: .inbox)
    store.restore(
      TabWindowSnapshot(tabs: [kept], selectedID: kept.id, closed: [], split: nil))
    #expect(store.tabs.map(\.id) == [kept.id])
    #expect(store.selectedID == kept.id)
    #expect(store.tab(leaving.id) == nil)
    #expect(retired == [leaving.content])
  }

  @Test("A saved split whose selections are in the wrong panes picks a tab in each")
  func aBrokenSplitSelection() {
    let left = AppTab(content: .inbox)
    let right = AppTab(content: .usage)
    let store = TabStore()
    store.restore(
      TabWindowSnapshot(
        tabs: [left, right], selectedID: right.id, closed: [],
        split: TabSplitSnapshot(
          trailingIDs: [right.id], focused: .leading, otherSelectedID: left.id, fraction: 0.4)))
    #expect(store.selectedID == left.id, "the focused pane's own tab")
    #expect(store.splitState?.activeID(.trailing) == right.id)
    #expect(store.splitState?.activeID(.leading) == left.id)
  }

  @Test("A tab of any session can be selected or closed by its id")
  func acrossSessions() throws {
    let groups = SessionTabGroups()
    groups.show(.session("one"))
    let shell = try #require(groups.current).open(.terminal(sessionID: "one", terminalID: "t"))
    groups.show(.session("two"))
    groups.select(shell.id)
    #expect(groups.page == .session("one"))
    #expect(groups.current?.selectedID == shell.id)
    groups.close(shell.id)
    #expect(groups.groups["one"]?.tab(shell.id) == nil)

    groups.select("nothing")
    groups.close("nothing")
    #expect(groups.page == .session("one"), "an unknown tab changes nothing")
  }
}

/// Saved tabs that can't be used as they are, and a full store.
@MainActor
@Suite("Tab persistence limits", .timeLimit(.minutes(1)))
struct TabPersistenceLimitTests {
  private let server = "https://omnigent.example/"

  private func folder() -> URL {
    FileManager.default.temporaryDirectory.appending(
      path: "omnigent-tabs-\(UUID().uuidString)", directoryHint: .isDirectory)
  }

  private func remove(_ folder: URL) {
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      Issue.record(error, "could not remove \(folder.path)")
    }
  }

  private func register(
    _ persistence: TabPersistence, window: UUID, groups: SessionTabGroups, viewerID: String? = nil
  ) {
    persistence.register(
      window: window, server: server, viewerID: viewerID,
      snapshot: {
        TabWindowState(
          page: groups.page,
          groups: groups.groups.mapValues {
            TabGroupState(snapshot: $0.snapshot, changedAt: $0.changedAt)
          })
      })
  }

  @Test("Tabs saved by a newer app are left alone and the window says so")
  func aNewerFile() throws {
    let directory = folder()
    defer { remove(directory) }
    let window = UUID()
    let first = TabPersistence(directory: directory, debounce: .milliseconds(1))
    let groups = SessionTabGroups()
    groups.show(.session("s1"))
    try #require(groups.current).open(.inbox)
    register(first, window: window, groups: groups)
    first.flush()
    let file = try #require(
      FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
    var json = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    json["version"] = TabPersistence.version + 1
    let future = try JSONSerialization.data(withJSONObject: json)
    try future.write(to: file)

    let second = TabPersistence(directory: directory, debounce: .milliseconds(1))
    #expect(second.claim(window: UUID(), server: server) == nil)
    #expect(second.issue?.description.contains("newer version") == true)
    second.flush()
    #expect(try Data(contentsOf: file) == future, "a fix can still read it")
  }

  @Test("Past the limit the sessions changed longest ago lose their saved tabs")
  func theSessionLimit() throws {
    let directory = folder()
    defer { remove(directory) }
    let window = UUID()
    let persistence = TabPersistence(directory: directory, debounce: .milliseconds(1))
    let snapshot = TabWindowSnapshot(
      tabs: [AppTab(content: .inbox)], selectedID: nil, closed: [], split: nil)
    let base = Date(timeIntervalSince1970: 1_000)
    var states: [String: TabGroupState] = [:]
    for index in 0...TabPersistence.sessionLimit {
      states["s\(index)"] = TabGroupState(
        snapshot: snapshot, changedAt: base.addingTimeInterval(Double(index)))
    }
    persistence.register(
      window: window, server: server,
      snapshot: { TabWindowState(page: nil, groups: states) })
    persistence.flush()
    #expect(persistence.savedTabs(session: "s0", server: server, for: window) == nil)
    #expect(persistence.savedTabs(session: "s1", server: server, for: window) != nil)
  }

  @Test("A lifecycle flush retries the latest tabs after a failed write", arguments: [false, true])
  func aFailedSave(debounced: Bool) async throws {
    let directory = folder()
    defer { remove(directory) }
    try Data().write(to: directory)
    let window = UUID()
    let persistence = TabPersistence(directory: directory, debounce: .milliseconds(1))
    let groups = SessionTabGroups()
    register(persistence, window: window, groups: groups, viewerID: "owner")
    if debounced {
      let deadline = ContinuousClock.now + .seconds(10)
      while persistence.issue == nil, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
    } else {
      persistence.flush()
    }
    #expect(persistence.issue?.description.hasPrefix("Tabs could not be saved") == true)

    try FileManager.default.removeItem(at: directory)
    let tab = groups.group("s").open(.browser(browserID: UUID()))
    persistence.register(window: window, server: server, viewerID: "peer") {
      TabWindowState(page: .inbox)
    }
    persistence.flush()

    #expect(persistence.issue == nil)
    // The completed retry should not read this provider again without another scheduled change.
    groups.group("s").open(.newTab)
    persistence.flush()
    let next = TabPersistence(directory: directory)
    #expect(
      next.savedTabs(session: "s", server: server, for: window, viewerID: "owner")?.selectedID
        == tab.id)
    #expect(next.savedTabs(session: "s", server: server, for: window, viewerID: "peer") == nil)
    #expect(next.claim(window: window, server: server, viewerID: "peer") == .inbox)
  }
}

// MARK: - Keep Alive

@Suite("Tabs kept built while hidden")
struct TabKeepAliveTests {
  @Test("The selected tab and the most recently shown chats stay built, in strip order")
  func recentChats() {
    let store = TabStore()
    let first = store.open(.chat(sessionID: "s1"))
    let second = store.open(.chat(sessionID: "s2"))
    let third = store.open(.chat(sessionID: "s3"), placement: .end)
    let fourth = store.open(.chat(sessionID: "s4"), placement: .end)
    store.select(second.id)
    #expect(store.recentIDs.prefix(4) == [second.id, fourth.id, third.id, first.id])
    #expect(store.keptAlive(limit: 3).map(\.id) == [second.id, third.id, fourth.id])
    #expect(store.keptAlive(limit: 1).map(\.id) == [second.id])
    #expect(store.keptAlive().count == 4, "all four are within the limit")
  }

  @Test("A split keeps both panes' chats built, with the recent chats behind them")
  func split() {
    let store = TabStore()
    let behind = store.open(.chat(sessionID: "s0"))
    let left = store.open(.chat(sessionID: "s1"), placement: .end)
    let right = store.open(.chat(sessionID: "s2"), placement: .end)
    #expect(store.shownTabs.map(\.id) == [right.id])
    store.select(left.id)
    store.show(right.id, in: .trailing)
    #expect(store.split != nil)
    #expect(store.shownTabs.map(\.id) == [right.id, left.id], "the focused pane's tab first")
    #expect(store.keptAlive().map(\.id) == [behind.id, left.id, right.id])
    #expect(store.keptAlive(limit: 2).map(\.id) == [left.id, right.id])
    #expect(
      store.keptAlive(limit: 1).map(\.id) == [left.id, right.id], "what shows always stays")
    store.focus(.leading)
    #expect(store.shownTabs.map(\.id) == [left.id, right.id])
    #expect(store.keptAlive(limit: 2).map(\.id) == [left.id, right.id])
    store.closeSplit()
    #expect(store.shownTabs.map(\.id) == [left.id])
    #expect(store.keptAlive(limit: 2).map(\.id) == [left.id, right.id], "the pane that left")
  }

  @Test("A window's owner moves among as many sessions as stay open, and none closes")
  func rotation() {
    let groups = SessionTabGroups()
    let sessions = (0..<SessionTabGroups.liveLimit).map { "s\($0)" }
    for _ in 0..<2 {
      for id in sessions { groups.show(.session(id)) }
    }
    #expect(groups.liveSessionIDs == Set(sessions))
    #expect(Set(groups.keptAlive().map(\.content)) == Set(sessions.map { .chat(sessionID: $0) }))
    groups.show(.session("one more"))
    #expect(!groups.liveSessionIDs.contains(sessions[0]), "the least recently shown closes")
    #expect(!groups.keptAlive().contains { $0.content == .chat(sessionID: sessions[0]) })
  }

  @Test("A retained window ignores changes to tabs in sessions that left it")
  func ignoresInactiveGroups() throws {
    let groups = SessionTabGroups()
    groups.liveLimit = 1
    groups.show(.session("first"))
    let first = try #require(groups.current)
    let previous = try #require(first.selectedID)
    groups.show(.session("second"))
    let second = try #require(groups.current)
    let shown = try #require(second.selectedID)
    let read = { _ = groups.keptAlive() }
    #expect(!observationNotifies(read) { first.record(previous, title: "Background change") })
    #expect(observationNotifies(read) { second.record(shown, title: "Visible change") })
    #expect(groups.keptAlive().map(\.id) == [shown])
  }

  @Test("Returning to an open tab preserves its live sessions without notifying their reader")
  func retainedSessionObservation() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "s1"))
    let child = store.open(.subagent(parentID: "s1", childID: "s2"))
    let read = { _ = store.liveSessionIDs }
    #expect(!observationNotifies(read) { store.select(chat.id) })
    #expect(!observationNotifies(read) { store.select(child.id) })
    let next = store.open(.subagent(parentID: "s1", childID: "s3"), select: false)
    #expect(observationNotifies(read) { store.select(next.id) })
    #expect(store.liveSessionIDs.contains("s3"))
  }

  @Test("A split session's panes both stay built: shown, behind another session, under a page")
  func splitStaysBuilt() throws {
    let groups = SessionTabGroups()
    groups.showChat("a")
    let groupA = try #require(groups.current)
    let chat = try #require(groupA.selected)
    let side = groupA.open(.sideChatSession(parentID: "a", childID: "side"), select: false)
    groupA.show(side.id, in: .trailing)
    #expect(groups.keptAlive().map(\.id) == [chat.id, side.id])
    #expect(groups.keptAlive(limit: 1).map(\.id) == [chat.id, side.id], "what shows stays")
    // Both panes count as shown as recently as each other, whichever has the focus.
    groups.show(.session("b"))
    let behind = groups.keptAlive(limit: 3).map(\.content)
    #expect(
      behind == [chat.content, side.content, .chat(sessionID: "b")],
      "the split's panes stay built behind b")
    groups.show(.session("c"))
    #expect(
      Set(groups.keptAlive(limit: 3).map(\.content))
        == [.chat(sessionID: "c"), .chat(sessionID: "b"), side.content],
      "then the focused pane's tab outlasts the other")
    // A session-less page over the split keeps both panes, hidden.
    groups.show(.session("a"))
    groups.show(.inbox)
    #expect(Set(groups.keptAlive(limit: 2).map(\.id)) == [chat.id, side.id])
    // A browser beside the chat is built with it and takes no chat's place.
    groups.show(.session("a"))
    let page = try #require(groups.open(.browser(browserID: UUID()), select: false))
    groupA.show(page.id, in: .trailing)
    #expect(Set(groups.keptAlive(limit: 1).map(\.id)) == [page.id, chat.id])
  }

  @Test("A session that closed comes back with what it shows: its other chats wait their turn")
  func reopenedBuildsWhatShows() throws {
    let groups = SessionTabGroups()
    groups.liveLimit = 2
    groups.showChat("a")
    let groupA = try #require(groups.current)
    let chat = try #require(groupA.selected)
    let side = groupA.open(.sideChatSession(parentID: "a", childID: "side"))
    groupA.select(chat.id)
    groups.show(.session("b"))
    #expect(
      groups.keptAlive().map(\.content) == [chat.content, side.content, .chat(sessionID: "b")],
      "a is still open, with both its chats built")
    groups.show(.session("c"))
    #expect(!groups.liveSessionIDs.contains("a"))
    groups.show(.session("a"))
    #expect(
      groups.keptAlive().map(\.content) == [chat.content, .chat(sessionID: "c")],
      "the side chat is not built behind the chat that opens again")
    groupA.select(side.id)
    groupA.select(chat.id)
    #expect(groups.keptAlive().map(\.id).contains(side.id), "once shown, it stays built")
  }
}

// MARK: - Unread

@Suite("Tab unread marks")
struct TabUnreadTests {
  @Test("A shown tab's status reader observes its group and still finds tabs owned elsewhere")
  func shownOwner() throws {
    let groups = SessionTabGroups()
    for id in ["one", "two", "three"] { _ = groups.group(id) }
    // Choose the last dictionary entry so the global search would read the other group first.
    let ids = Array(groups.groups.keys)
    let shownID = try #require(ids.last)
    let otherID = try #require(ids.first)
    groups.show(.session(shownID))
    let shown = try #require(groups.current)
    let other = groups.group(otherID)
    let tab = try #require(shown.selected)
    let otherTab = try #require(other.selected)
    let read = { _ = groups.tab(tab.id) }
    #expect(groups.tab(tab.id)?.sessionID == shownID)
    #expect(!observationNotifies(read) { _ = other.open(.newTab) })
    #expect(observationNotifies(read) { _ = shown.open(.newTab) })
    #expect(groups.tab(otherTab.id)?.sessionID == otherID)
    #expect(groups.tab("missing") == nil)
  }

  @Test("The busy-tab observer tracks work independently of tab and pane focus")
  func busyObservation() throws {
    let session = try ServerSession.demo()
    session.tabs.show(.session("one"))
    let store = try #require(session.tabs.current)
    let primary = try #require(store.selectedID)
    let page = UUID()
    let browser = FakeBrowserHost()
    browser.statuses[page] = BrowserTabStatus(title: "Page", isLoading: true)
    let tab = store.open(.browser(browserID: page))
    let routes = WindowTabs(
      session: session, context: TabWindowContext(browser: browser), showAll: {}, fail: { _ in })
    store.show(tab.id, in: .trailing)
    func busyIDs() -> Set<String> { store.busyIDs(session: session, browser: browser) }
    #expect(busyIDs() == [tab.id])
    #expect(busyIDs() == routes.state(store).busyIDs)
    let read = { _ = busyIDs() }
    #expect(!observationNotifies(read) { store.select(primary) })
    browser.statuses[page]?.isLoading = false
    #expect(busyIDs().isEmpty)
  }

  @Test("A background tab whose work settles is unread until it is shown")
  func settlesWhileHidden() {
    let store = TabStore()
    let shell = store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    let chat = store.open(.chat(sessionID: "s1"))
    store.noteBusy([shell.id])
    #expect(store.unread.isEmpty, "still busy")
    store.noteBusy([])
    #expect(store.unread == [shell.id])
    store.select(chat.id)
    #expect(store.unread == [shell.id], "selecting another tab keeps it")
    store.select(shell.id)
    #expect(store.unread.isEmpty, "showing it reads it")
  }

  @Test("Unread shows only when nothing more urgent does")
  func statusPriority() {
    #expect(TabAdapter.status(.none, isUnread: true) == .unread)
    #expect(TabAdapter.status(.exited, isUnread: true) == .unread)
    #expect(TabAdapter.status(.needsYou, isUnread: true) == .needsYou)
    #expect(TabAdapter.status(.running, isUnread: true) == .running)
    #expect(TabAdapter.status(.none, isUnread: false) == .none)
  }
}
