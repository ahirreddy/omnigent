import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

#if os(macOS)
  import OmnigentViewTesting
  import AppKit
  import OmnigentPlatform
#endif

extension TabSplitStoreTests {
  @Test(
    "Merging tab groups keeps pins first and a session's chat before its terminal",
    arguments: [false, true])
  func mergedGroupOrder(promoteToTiles: Bool) {
    let store = TabStore(tilingEnabled: promoteToTiles)
    let chat = store.open(.chat(sessionID: "s"))
    let shell = store.open(.terminal(sessionID: "s", terminalID: "term"))
    let pinned = store.open(.newTab)
    store.show(chat.id, in: .trailing)
    store.show(pinned.id, in: .trailing)
    store.setPinned(pinned.id, true)
    #expect(store.tabs.map(\.id) == [shell.id, pinned.id, chat.id])
    if promoteToTiles {
      store.splitPane(chat.id, axis: .rows)
      #expect(store.layout?.keys.count == 3)
    } else {
      store.toggleSplit()
      #expect(store.selectedID == pinned.id)
    }
    #expect(Array(store.tabs.prefix(3)).map(\.id) == [pinned.id, chat.id, shell.id])
    #expect(TabStore(store.snapshot, tilingEnabled: promoteToTiles).tabs == store.tabs)
    store.select(position: 0)
    #expect(store.selectedID == pinned.id)
  }

  @Test("Arranging a legacy split preserves hidden tabs and ignores a stale preview")
  func arrangeLegacySplit() throws {
    let store = TabStore(tilingEnabled: true)
    let first = store.open(.chat(sessionID: "session")).id
    let second = store.open(.newTab).id
    store.show(second, in: .trailing)
    let hidden = store.open(.newTab, select: false).id
    let preview = try #require(store.currentLayout)
    let swapped = preview.moving(first, to: second, edge: nil)
    store.arrangePanes(swapped, focus: first)
    #expect(store.layout == swapped && store.selectedID == first)
    #expect(store.visibleIDs == [first, second])
    #expect(store.tab(hidden) != nil)
    let stacked = swapped.moving(first, to: second, edge: .above)
    store.arrangePanes(stacked, focus: second)
    #expect(store.snapshot.layout == stacked && store.selectedID == second)
    store.select(hidden)
    store.arrangePanes(swapped, focus: first)
    #expect(store.visibleIDs == [first, hidden])
    #expect(store.selectedID == hidden)
  }

  @Test("New splits wait for a choice, and moving or hiding panes preserves every open tab")
  func editWorkspace() throws {
    let store = TabStore(tilingEnabled: true)
    let chat = store.open(.chat(sessionID: "session")).id
    let shell = store.open(.terminal(sessionID: "session", terminalID: "shell"), select: false).id
    store.splitPane(chat, axis: .columns)
    let blank = try #require(store.selected)
    #expect(blank.content == .newTab)
    #expect(store.currentLayout?.keys == [chat, blank.id])
    store.showTab(shell, inPane: blank.id)
    #expect(store.currentLayout?.keys == [chat, shell])
    store.showTab(shell, inPane: chat)
    #expect(store.currentLayout?.keys == [shell, chat])
    store.movePane(blank.id, beside: chat, edge: .below)
    #expect(store.currentLayout?.paneNumbers == [shell: 1, chat: 2, blank.id: 3])
    store.hidePane(chat)
    #expect(store.selectedID == blank.id)
    #expect(store.currentLayout?.paneNumbers == [shell: 1, blank.id: 2])
    store.hidePane(blank.id)
    #expect(store.selectedID == shell && store.layout == nil)
    #expect(store.currentLayout?.paneNumbers.isEmpty == true)
    store.hidePane(shell)
    store.showTab(chat, inPane: blank.id)
    #expect(store.selectedID == shell)
    #expect(Set(store.tabs.map(\.id)) == [chat, shell, blank.id])
    #expect(store.closed.isEmpty)
  }

  @Test("Closing pane content targets that tab and shell confirmation preserves the layout")
  func closePaneContent() throws {
    let store = TabStore(tilingEnabled: true)
    let chat = store.open(.chat(sessionID: "session")).id
    let shell = store.open(.terminal(sessionID: "session", terminalID: "shell"), select: false).id
    store.movePane(shell, beside: chat, edge: .right)
    store.splitPane(chat, axis: .rows)
    let blank = try #require(store.selectedID)
    store.requestClosePane(shell)
    #expect(store.closingShell == shell && store.currentLayout?.paneNumbers[shell] == 3)
    store.closingShell = nil
    store.requestClosePane(blank)
    #expect(store.tab(blank) == nil && store.currentLayout?.paneNumbers == [chat: 1, shell: 2])
    store.requestClosePane(chat)
    #expect(store.selectedID == shell && store.layout == nil && store.tab(chat) != nil)
    store.requestClosePane(shell)
    #expect(store.closingShell == nil)
    store.movePane(chat, beside: shell, edge: .above)
    store.requestClosePane(shell)
    #expect(store.closeShell(shell)?.terminalID == "shell")
    #expect(store.selectedID == chat && store.currentLayout?.paneNumbers.isEmpty == true)
  }

  @Test("Close and hide keep keyboard focus where the selected pane was", arguments: [false, true])
  func focusAfterClosingNestedPane(hide: Bool) throws {
    let store = TabStore(tilingEnabled: true)
    let chat = store.open(.chat(sessionID: "session")).id
    store.splitPane(chat, axis: .columns)
    let right = try #require(store.selectedID)
    store.splitPane(chat, axis: .rows)
    let lowerLeft = try #require(store.selectedID)
    store.splitPane(right, axis: .rows)
    let lowerRight = try #require(store.selectedID)

    store.select(lowerLeft)
    if hide { store.hidePane(lowerLeft) } else { store.requestClosePane(lowerLeft) }
    #expect(store.selectedID == chat)
    #expect((store.tab(lowerLeft) != nil) == hide)
    store.select(lowerRight)
    if hide { store.hidePane(lowerRight) } else { store.requestClosePane(lowerRight) }
    #expect(store.selectedID == right)
    #expect(store.visibleIDs == [chat, right])
  }

  @Test("Hiding a whole column focuses the resized pane underneath its old center")
  func focusAfterClosingColumn() throws {
    let store = TabStore(tilingEnabled: true)
    let chat = store.open(.chat(sessionID: "session")).id
    store.splitPane(chat, axis: .columns)
    let right = try #require(store.selectedID)
    store.splitPane(right, axis: .rows)
    let lower = try #require(store.selectedID)
    store.resizePane(at: [1], to: 0.25)
    store.select(chat)
    store.requestClosePane(chat)
    #expect(store.selectedID == lower)
    #expect(store.currentLayout?.keys == [right, lower])
  }

  @Test("Classic and tiled layouts keep their own assignments across switches and relaunch")
  func switchLayoutMode() throws {
    let tiled = TabStore(tilingEnabled: true)
    let chat = tiled.open(.chat(sessionID: "session")).id
    tiled.splitPane(chat, axis: .columns)
    let right = try #require(tiled.selectedID)
    tiled.splitPane(right, axis: .rows)
    let bottom = try #require(tiled.selectedID)
    let tree = try #require(tiled.layout)

    let classic = TabStore(tiled.snapshot)
    #expect(!classic.tilingEnabled && classic.currentLayout == nil)
    #expect(classic.visibleIDs == [chat, bottom])
    #expect(classic.pane(of: right) == .trailing)
    classic.select(right)
    classic.setSplitFraction(0.64)
    let state = classic.splitState
    let group = TabGroupRecord(savedAt: .now, snapshot: classic.snapshot)
    let data = try JSONEncoder().encode(group)
    var saved = try JSONDecoder().decode(TabGroupRecord.self, from: data).snapshot
    let view = try JSONEncoder().encode(TabWindowView(saved))
    let decoded = try JSONDecoder().decode(TabWindowView.self, from: view)
    decoded.restore(into: &saved)
    let relaunched = TabStore(
      SessionTabGroups.normalized(saved, for: "session"), tilingEnabled: true)
    #expect(relaunched.layout == tree && relaunched.selectedID == bottom)
    relaunched.setTilingEnabled(false)
    #expect(relaunched.splitState == state && relaunched.selectedID == right)
    relaunched.splitPane(chat, axis: .rows)
    #expect(Set(relaunched.tabs.map(\.id)) == [chat, right, bottom])
    relaunched.close(bottom)
    relaunched.toggleSplit()
    relaunched.setTilingEnabled(true)
    #expect(relaunched.visibleIDs == [chat, right] && relaunched.tab(bottom) == nil)
    relaunched.setTilingEnabled(false)
    #expect(relaunched.splitState == nil && relaunched.selectedID == right)
  }

  @Test("Restoring two groups picks a live tab when the other layout closed the left pane’s tab")
  func switchAfterClosingOtherPanesTab() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "session")).id
    let left = store.open(.newTab).id
    let right = store.open(.newTab, select: false).id
    store.show(right, in: .trailing)
    #expect(store.splitState?.leadingID == left)
    store.setTilingEnabled(true)
    store.splitPane(right, axis: .rows)
    store.close(left)
    #expect(store.tab(left) == nil)

    let relaunched = TabStore(store.snapshot)
    store.setTilingEnabled(false)
    for classic in [store, relaunched] {
      #expect(classic.splitState?.leadingID == chat)
      #expect(classic.splitState?.trailingID == right)
      #expect(classic.selectedID == right)
      classic.focus(.leading)
      #expect(classic.selected?.id == chat)
    }
  }

  @Test("A restored group keeps its visible tab when the other group closes")
  func restoreRemainingGroup() {
    let store = TabStore()
    let chat = store.open(.chat(sessionID: "session")).id
    let left = store.open(.newTab).id
    let right = store.open(.newTab, select: false).id
    store.show(right, in: .trailing)
    store.setTilingEnabled(true)
    store.close(right)

    let relaunched = TabStore(store.snapshot)
    store.setTilingEnabled(false)
    for classic in [store, relaunched] {
      #expect(classic.splitState == nil)
      #expect(classic.visibleIDs == [left])
      #expect(classic.tab(chat) != nil)
    }
  }

  @Test("A saved tile that outlives its sibling still shows when tiling is restored")
  func switchAfterClosingSelectedTile() throws {
    let store = TabStore(tilingEnabled: true)
    let chat = store.open(.chat(sessionID: "session")).id
    let surviving = store.open(.newTab).id
    store.splitPane(surviving, axis: .columns)
    let removed = try #require(store.selectedID)
    store.setTilingEnabled(false)
    store.close(removed)

    let relaunched = TabStore(store.snapshot, tilingEnabled: true)
    store.setTilingEnabled(true)
    for tiled in [store, relaunched] {
      #expect(tiled.visibleIDs == [surviving])
      #expect(tiled.selectedID == surviving)
      #expect(tiled.tab(chat) != nil)
    }
  }

  @Test("Mixed splits, moves and resizes survive a session restore")
  func workspacePanes() throws {
    let store = TabStore(tilingEnabled: true)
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
    let restored = TabStore(
      SessionTabGroups.normalized(reread.snapshot, for: "session"), tilingEnabled: true)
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

#if os(macOS)
  extension TabSplitStoreTests {
    @Test("A narrow pane keeps its tab selector and close button beside the layout menu")
    func compactPaneHeader() throws {
      let session = try ServerSession.demo()
      let store = TabStore(tilingEnabled: true)
      let chat = store.open(.chat(sessionID: "session")).id
      store.splitPane(chat, axis: .columns)
      let tab = try #require(store.selected)
      for width: CGFloat in [440, 210] {
        let pane = WorkspacePane(tab: tab, store: store, session: session, browser: nil) { _ in
          NSView()
        }
        let screen = OffscreenWindow(pane.makeView(in: .init()), width: width, height: 100)
        defer { screen.close() }
        let select = try center(of: "workspace-pane-tab-\(tab.id)", in: screen)
        let close = try center(of: "workspace-pane-close-\(tab.id)", in: screen)
        #expect(select.x > 0 && select.x < close.x && close.x < width)
        let more = "workspace-pane-actions-\(tab.id)"
        if width == 210 {
          let actions = try center(of: more, in: screen)
          #expect(select.x < actions.x && actions.x < close.x)
          let menu = try #require(try screen.contextMenu(at: actions))
          #expect(menu.item(withTitle: "Split Right") != nil)
          #expect(menu.item(withTitle: "Split Down") != nil)
          SystemSideEffects.chooseFromMenus("Hide Pane")
          defer { SystemSideEffects.reset() }
          try screen.click(actions)
          #expect(store.tab(tab.id) != nil && store.visibleIDs == [chat])
        } else {
          #expect(throws: OffscreenWindowError.notFound(more)) { try center(of: more, in: screen) }
          #expect(try center(of: "workspace-pane-hide-\(tab.id)", in: screen).x < close.x)
        }
      }
    }
  }
#endif
