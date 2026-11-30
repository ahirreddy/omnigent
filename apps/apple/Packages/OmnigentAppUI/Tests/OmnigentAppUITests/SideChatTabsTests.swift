import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

@MainActor
@Suite("Side chat tabs")
struct SideChatTabsTests {
  @Test(
    "New server-side side chats open behind the parent; dismissed ones stay closed across launches")
  func discovery() throws {
    let store = TabStore()
    let parent = store.open(.chat(sessionID: "p"))
    store.open(.subagent(parentID: "p", childID: "worker"), select: false)
    store.restoreSideChats(["new", "worker", "new", "later"], ownerID: "p")
    #expect(store.tabs.compactMap(\.content.conversationID) == ["p", "worker", "new", "later"])
    #expect(store.selectedID == parent.id)
    let side = try #require(store.tabs.first { $0.content.conversationID == "new" })
    store.close(side.id)
    for id in 0...TabStore.closedLimit {
      store.close(store.open(.sideChat(sessionID: "p", rowID: "row-\(id)")).id)
    }
    #expect(!store.closed.contains(side))
    let data = try JSONEncoder().encode(store.snapshot)
    let decoder = JSONDecoder()
    let restored = TabStore(try decoder.decode(TabWindowSnapshot.self, from: data))
    restored.restoreSideChats(["new", "later"] + (0..<30).map { "discovered-\($0)" }, ownerID: "p")
    #expect(!restored.tabs.contains { $0.content.conversationID == "new" })
    #expect(restored.tabs.filter { $0.content.kind == .sideChat }.count == 20)
  }

  @Test("A failed stop keeps its chat open; only a real side chat is stopped")
  func closingStopsOnlySideChats() async throws {
    let store = TabStore()
    store.open(.chat(sessionID: "p"))
    var stopped = [String]()
    store.stopSideChat = { child in
      stopped.append(child)
      return stopped.count > 1
    }
    let side = store.open(.sideChatSession(parentID: "p", childID: "side"))
    let worker = store.open(.subagent(parentID: "p", childID: "worker"))
    let pending = store.open(.sideChatSession(parentID: "p", childID: nil))
    store.requestClose(worker.id)
    store.requestClose(pending.id)
    store.requestClose(side.id)
    store.requestClose(side.id)
    try await eventually("the refused stop") {
      stopped.count == 1 && store.stoppingSideChats.isEmpty
    }
    #expect(store.tab(side.id) != nil)
    #expect(stopped == ["side"])
    let shell = store.open(.terminal(sessionID: "p", terminalID: "one"))
    store.closeOthers(store.tabs[0].id)
    try await eventually("the confirmed stop") { store.tab(side.id) == nil }
    #expect(stopped == ["side", "side"])
    #expect(store.closingShell == shell.id && store.tab(shell.id) != nil)
  }

  @Test("Each new side chat is its own tab with its draft, grouped under its session")
  func pendingTabs() throws {
    let session = try ServerSession.demo()
    let tabs = WindowTabs(
      session: session, context: TabWindowContext(), showAll: {}, fail: { _ in })
    session.tabs.open(.chat(sessionID: "s1"))
    tabs.openPendingSideChat("s1", draft: "> why?\n\n", sendNow: false)
    let first = try #require(session.tabs.selected)
    tabs.openPendingSideChat("s1", draft: "", sendNow: false)
    let second = try #require(session.tabs.selected)
    #expect(first.id != second.id)
    #expect(first.content == .sideChatSession(parentID: "s1", childID: nil))
    #expect(session.sideChatDrafts.draft(first.id).text == "> why?\n\n")
    #expect(!session.sideChatDrafts.draft(first.id).isStarting)
    let group = try #require(session.tabs.current)
    let strip = TabAdapter.state(group, session: session, browser: nil, issue: nil).tabs
    #expect(strip.map(\.title).suffix(2) == ["Side chat 1", "Side chat 2"])
    let numbers = SideChatNumbers(group.tabs)
    for tab in [first, second] {
      let pane = TabAdapter.item(tab, session: session, browser: nil, sideChats: numbers)
      #expect(pane.displayTitle == strip.first { $0.id == tab.id }?.displayTitle)
    }
    #expect(strip.suffix(2).allSatisfy { $0.isClosable && $0.groupID == "s1" })
    #expect(strip.suffix(2).allSatisfy { $0.kind == .sideChat })
  }

  @Test("A started side chat keeps its tab and keeps its own session open")
  func startedTab() {
    let store = TabStore()
    store.open(.chat(sessionID: "s1"))
    let pending = store.open(.sideChatSession(parentID: "s1", childID: nil))
    #expect(store.liveSessionIDs == ["s1"])
    store.replace(pending.id, with: .sideChatSession(parentID: "s1", childID: "side"))
    #expect(store.selectedID == pending.id)
    #expect(store.liveSessionIDs == ["s1", "side"])
    // Opening a started side chat again focuses its tab.
    store.open(.chat(sessionID: "s1"))
    let again = store.open(.sideChatSession(parentID: "s1", childID: "side"))
    #expect(again.id == pending.id)
    // The side chat leaves with its session.
    store.removeSessions(["s1"])
    #expect(store.tabs.isEmpty)
  }

  @Test("A started side chat groups under its parent and keeps its own session open")
  func liveWithParent() throws {
    let groups = SessionTabGroups()
    groups.showChat("s1")
    let pending = try #require(groups.open(.sideChatSession(parentID: "s1", childID: nil)))
    groups.replace(pending.id, with: .sideChatSession(parentID: "s1", childID: "side"))
    #expect(groups.currentSessionID == "s1")
    #expect(groups.current?.selectedID == pending.id)
    #expect(groups.liveSessionIDs == ["s1", "side"])
  }
}
