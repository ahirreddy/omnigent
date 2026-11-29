import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

extension TabSplitStoreTests {
  @Test("Mixed splits, moves and resizes survive a session restore")
  func workspacePanes() throws {
    let store = TabStore()
    let first = store.open(.chat(sessionID: "session")).id
    let second = store.open(.terminal(sessionID: "session", terminalID: "shell")).id
    store.show(second, in: .trailing)
    store.splitPane(second, axis: .rows)
    let third = try #require(store.selectedID)
    #expect(Set(store.keptAlive(limit: 0).map(\.id)) == [first, second, third])
    store.movePane(first, beside: third, edge: .below)
    store.resizePane(at: [], to: 0.7)
    #expect(
      store.layout
        == .split(
          axis: .rows, ratio: 0.7, first: .pane(second),
          second: .split(axis: .rows, ratio: 0.5, first: .pane(third), second: .pane(first))))
    let record = TabGroupRecord(savedAt: .now, snapshot: store.snapshot)
    let data = try JSONEncoder().encode(record)
    let reread = try JSONDecoder().decode(TabGroupRecord.self, from: data)
    let restored = TabStore(SessionTabGroups.normalized(reread.snapshot, for: "session"))
    #expect(restored.layout == store.layout)
    #expect(restored.selectedID == first)
    let hidden = restored.open(.newTab, select: false).id
    restored.select(hidden)
    #expect(restored.visibleIDs == [second, third, hidden])
    restored.close(hidden)
    #expect(restored.visibleIDs == [second, third])
    restored.close(third)
    #expect(restored.layout == nil)
    #expect(restored.selectedID == second)
    #expect(restored.tab(first) != nil)
  }

}
