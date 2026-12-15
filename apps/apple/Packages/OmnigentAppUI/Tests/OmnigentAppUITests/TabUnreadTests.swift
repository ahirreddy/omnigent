import Foundation
import OmnigentCoreFFI
import OmnigentTestSupport
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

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

  @Test(
    "Tab context uses the session's workspace name, including relative paths and missing folders")
  func contextFolder() throws {
    var summary = try #require(SidebarBenchmarks.sessions(1).first)
    summary.agentName = "codex"
    for path in ["", "/", "////"] {
      summary.workspace = path
      #expect(TabAdapter.context(summary) == "Codex")
    }
    for path in ["/work/a b/", "~/projects/a b", "relative/a b", "a b"] {
      summary.workspace = path
      #expect(TabAdapter.context(summary) == "Codex · a b")
    }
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

  @Test("Work that settles in view, or in the other pane, is already read")
  func settlesInView() {
    let store = TabStore()
    let left = store.open(.chat(sessionID: "s1"))
    let right = store.open(.chat(sessionID: "s2"))
    store.noteBusy([left.id, right.id])
    store.noteBusy([])
    #expect(store.unread == [left.id], "only the hidden one")
    store.show(left.id, in: .leading)
    #expect(store.unread.isEmpty, "the split shows it")
    store.noteBusy([right.id])
    store.noteBusy([])
    #expect(store.unread.isEmpty, "the other pane's tab is on screen")
  }

  @Test("A closed tab drops its mark")
  func closedTab() {
    let store = TabStore()
    let shell = store.open(.terminal(sessionID: "s1", terminalID: "t1"))
    store.open(.newTab)
    store.noteBusy([shell.id])
    store.noteBusy([])
    store.close(shell.id)
    #expect(store.unread.isEmpty)
  }

  @Test("Unread shows only when nothing more urgent does")
  func statusPriority() {
    #expect(TabAdapter.status(.none, isUnread: true) == .unread)
    #expect(TabAdapter.status(.exited, isUnread: true) == .unread)
    #expect(TabAdapter.status(.needsYou, isUnread: true) == .needsYou)
    #expect(TabAdapter.status(.running, isUnread: true) == .running)
    #expect(TabAdapter.status(.none, isUnread: false) == .none)
  }

  @Test("Agent names read as display names, never raw ids")
  func agentNames() {
    #expect(TabAdapter.agentDisplayName("tabs_fixture_agent") == "Tabs fixture agent")
    #expect(TabAdapter.agentDisplayName("codex-native") == "Codex")
    #expect(TabAdapter.agentDisplayName("claude") == "Claude Code")
    #expect(TabAdapter.agentDisplayName("Release Bot") == "Release Bot")
    #expect(TabAdapter.agentDisplayName("  ").isEmpty)
  }
}
