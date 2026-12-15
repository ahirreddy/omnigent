import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI
@testable import OmnigentStores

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

}

extension TabRestorationTests {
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
