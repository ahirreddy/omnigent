import Foundation
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

/// What each menu command, tab strip action and conversation route does to the window's tabs.
@MainActor
@Suite("Tab commands", .timeLimit(.minutes(1)))
struct TabCommandWiringTests {
  private struct Window {
    let tabs: WindowTabs
    let session: ServerSession
    let store: TabStore
  }

  private func opened() throws -> Window {
    let session = try ServerSession.demo()
    let tabs = WindowTabs(
      session: session, context: TabWindowContext(browser: FakeBrowserHost()), showAll: {},
      fail: { _ in })
    session.tabs.showChat("s1")
    return Window(tabs: tabs, session: session, store: try #require(session.tabs.current))
  }

  @Test("New Tab, Close Tab and Pin Tab act on the selected tab")
  func newCloseAndPin() throws {
    let window = try opened()
    let (tabs, store) = (window.tabs, window.store)
    tabs.commands.newTab()
    #expect(store.selected?.content == .newTab)
    let added = try #require(store.selected)

    let pin = try #require(tabs.commands.togglePinned)
    pin()
    #expect(store.tabs.first { $0.id == added.id }?.isPinned == true)
    let unpin = try #require(tabs.commands.togglePinned)
    unpin()
    #expect(store.tabs.first { $0.id == added.id }?.isPinned == false)

    let close = try #require(tabs.commands.closeTab)
    close()
    #expect(!store.tabs.contains { $0.id == added.id })
    #expect(store.tabs.map(\.content) == [.chat(sessionID: "s1")])
  }

  @Test("Next and Previous Tab go round, and appear only with a second tab")
  func cycling() throws {
    let window = try opened()
    let (tabs, store) = (window.tabs, window.store)
    #expect(tabs.commands.selectNextTab == nil)
    let first = try #require(store.selected)
    store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    let second = try #require(store.selected)
    let next = try #require(tabs.commands.selectNextTab)
    next()
    #expect(store.selected?.id == first.id, "past the last tab comes back to the first")
    let previous = try #require(tabs.commands.selectPreviousTab)
    previous()
    #expect(store.selected?.id == second.id)
  }

  @Test("Duplicate Tab copies a browser tab beside it")
  func duplicating() throws {
    let window = try opened()
    let (tabs, store) = (window.tabs, window.store)
    #expect(tabs.commands.duplicateTab == nil, "the primary chat has no copy")
    tabs.openBrowser(url: URL(string: "https://example.com"), in: "s1")
    let duplicate = try #require(tabs.commands.duplicateTab)
    duplicate()
    #expect(store.tabs.count == 3)
  }

  @Test("The split commands move the tab across, change focus and resize")
  func splitCommands() throws {
    let window = try opened()
    window.session.tabs.setTilingEnabled(false)
    #expect(window.tabs.commands.splitPane == nil)
    #expect(window.tabs.actions(window.store).arrangePanes == nil)
    #expect(window.tabs.actions(window.store).movePane == nil)
    #expect(window.tabs.actions(window.store).toggleSplit != nil)
    let (tabs, store) = (window.tabs, window.store)
    store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    let shell = try #require(store.selected)
    let move = try #require(tabs.commands.moveTabToOtherPane)
    move()
    #expect(store.split != nil)
    #expect(store.pane(of: shell.id) == .trailing)

    let focus = try #require(tabs.commands.focusPane)
    focus(.leading)
    #expect(store.split?.focused == .leading)

    let actions = tabs.actions(store)
    actions.focusPane?(.trailing)
    #expect(store.split?.focused == .trailing)
    actions.setSplitFraction?(0.6)
    #expect(store.split?.fraction == TabSplitState.clamp(0.6))
    actions.showInPane?(shell.id, .leading)
    #expect(store.pane(of: shell.id) == .leading, "the two tabs trade panes")
    #expect(store.splitState?.trailingID != nil)
    // The menu command moves it back from whichever pane it is in.
    let moveBack = try #require(tabs.commands.moveTabToOtherPane)
    moveBack()
    #expect(store.pane(of: shell.id) == .trailing)
    #expect(store.splitState?.leadingID != nil)
  }

  @Test("Numbered panes cycle and swap without changing the split or selecting a hidden tab")
  func nestedPaneCommands() throws {
    let window = try opened()
    window.session.tabs.setTilingEnabled(true)
    let (tabs, store) = (window.tabs, window.store)
    let chat = try #require(store.selectedID)
    store.open(.terminal(sessionID: "s1", terminalID: "hidden"), select: false)
    let splitChat = try #require(tabs.commands.splitPane)
    splitChat(.columns)
    let second = try #require(store.selectedID)
    let splitSecond = try #require(tabs.commands.splitPane)
    splitSecond(.rows)
    let third = try #require(store.selectedID)
    let original = try #require(store.layout)
    #expect(tabs.commands.hasNumberedLayout)
    let focus = try #require(tabs.commands.focusPane)
    focus(.trailing)
    #expect(store.selectedID == chat)
    focus(.leading)
    #expect(store.selectedID == third)
    focus(.leading)
    #expect(store.selectedID == second)
    let swap = try #require(tabs.commands.moveTabToOtherPane)
    swap()
    #expect(store.layout == original.swapping(second, third))
    #expect(store.selectedID == second)
    #expect(store.tabs.count == 4)
  }

  @Test("The strip's New Tab opens the New Tab page")
  func stripNewTab() throws {
    let window = try opened()
    let (tabs, store) = (window.tabs, window.store)
    tabs.actions(store).newTab()
    #expect(store.selected?.content == .newTab)
  }

  @Test("Show Terminal on an open terminal goes back to the chat")
  func toggleTerminal() throws {
    let window = try opened()
    let (tabs, store) = (window.tabs, window.store)
    store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    let toggle = try #require(tabs.commands.toggleTerminal)
    toggle()
    #expect(store.selected?.content == .chat(sessionID: "s1"))
  }

  @Test("Move Tab to New Window is for a sub-agent's tab, in a window that can open another")
  func moveTabToNewWindow() throws {
    final class Windows { var sessions: [String] = [] }
    let windows = Windows()
    let window = try opened()
    var tabs = window.tabs
    let store = window.store
    let child = store.open(.subagent(parentID: "s1", childID: "child"))
    #expect(tabs.commands.moveTabToNewWindow == nil, "nowhere to open a window")
    #expect(tabs.actions(store).moveToNewWindow == nil)

    tabs.openInNewWindow = { windows.sessions.append($0) }
    let shell = store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    #expect(tabs.commands.moveTabToNewWindow == nil, "a shell shows only with its session")
    tabs.actions(store).moveToNewWindow?(shell.id)
    #expect(store.tab(shell.id) != nil)
    #expect(windows.sessions.isEmpty)

    store.select(child.id)
    let move = try #require(tabs.commands.moveTabToNewWindow)
    move()
    #expect(windows.sessions == ["child"])
    #expect(store.tab(child.id) == nil)
    #expect(store.closed.isEmpty, "the tab moved; it was not closed")
    move()
    #expect(windows.sessions == ["child"], "a tab that already left opens no second window")
  }

  @Test("A conversation's routes open their tabs in that session's group")
  func routes() throws {
    let window = try opened()
    let session = window.session
    let routes = window.tabs.routes(for: "s2")
    let group = session.tabs.group("s2")

    #expect(routes.viewChoice?.mode == nil)
    routes.openHarness()
    #expect(session.tabs.viewMode("s2") == .terminal, "the agent's terminal shows in the chat")
    #expect(routes.viewChoice?.mode == .terminal)
    #expect(group.selected?.content == .chat(sessionID: "s2"))
    routes.openTerminal("t1")
    #expect(group.selected?.content == .terminal(sessionID: "s2", terminalID: "t1"))
    routes.openSideChat("row", "Why")
    #expect(group.selected?.content == .sideChat(sessionID: "s2", rowID: "row"))
    #expect(group.selected?.title == "Why")

    routes.openSession("s3")
    #expect(session.tabs.page == .session("s3"))

    routes.openNewSideChat?("Draft", false)
    #expect(group.selected?.content == .sideChatSession(parentID: "s2", childID: nil))
    let tab = try #require(group.selected)
    #expect(session.sideChatDrafts.draft(tab.id).text == "Draft")

    routes.openBrowser?()
    #expect(group.tabs.contains { if case .browser = $0.content { true } else { false } })
  }
}
