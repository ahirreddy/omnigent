import Foundation
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

extension WindowTabsActionsTests {
  @Test(
    "A link from a chat opens beside it: the window splits, the chat stays on its side",
    arguments: [false, true])
  func linkOpensBesideTheChat(tiling: Bool) async throws {
    let window = try await window()
    window.session.tabs.setTilingEnabled(tiling)
    window.session.tabs.open(.chat(sessionID: "conv_a"))
    let group = window.session.tabs.group("conv_a")
    let chat = try #require(group.selected)
    let address = try #require(URL(string: "https://example.com/a"))
    window.tabs.openLinkBeside(address, in: "conv_a")
    #expect(window.browser.madeURLs == [address])
    let page = try #require(group.selected)
    #expect(page.id != chat.id)
    #expect(group.pane(of: page.id) == .trailing)
    #expect(group.pane(of: chat.id) == .leading)
    #expect(group.split?.otherSelectedID == chat.id, "the chat still shows in its pane")
    // A second link joins the first in the same pane; the chat's pane is untouched.
    group.select(chat.id)
    let before = group.tabs.map(\.id)
    let next = try #require(URL(string: "https://example.com/b"))
    window.tabs.openLinkBeside(next, in: "conv_a")
    let second = try #require(group.selected)
    #expect(group.tabs.map(\.id) == before + [second.id])
    #expect(group.pane(of: second.id) == .trailing)
    #expect(group.split?.otherSelectedID == chat.id)
    // A link from the right pane keeps both existing panes visible.
    group.show(chat.id, in: .trailing)
    let leading = try #require(group.splitState?.leadingID)
    let previous = group.tabs.map(\.id)
    window.tabs.openLinkBeside(address, in: "conv_a")
    let third = try #require(group.selected)
    #expect(group.tabs.map(\.id) == previous + [third.id])
    if tiling {
      #expect(group.layout?.keys == [leading, chat.id, third.id])
    } else {
      #expect(group.visibleIDs == [leading, third.id])
      #expect(group.pane(of: chat.id) == .trailing && group.layout == nil)
    }
  }

  @Test("Links from a middle tab append on compact windows", arguments: [false, true])
  func linkOpensInATabWithoutSplit(fromTerminal: Bool) async throws {
    var window = try await window()
    window.tabs.supportsSplit = false
    window.session.tabs.open(.chat(sessionID: "conv_a"))
    let group = window.session.tabs.group("conv_a")
    let source = group.open(
      fromTerminal
        ? .terminal(sessionID: "conv_a", terminalID: "term_1")
        : .subagent(parentID: "conv_a", childID: "conv_child"))
    _ = group.open(.newTab)
    group.select(source.id)
    let previous = group.tabs.map(\.id)
    let opener = window.tabs.linkOpener(
      .system, inApp: true, from: fromTerminal ? .tab(source.id) : .conversation("conv_child"),
      in: "conv_a")
    let address = try #require(URL(string: "https://example.com/a"))
    #expect(await opener.open(address))
    let page = try #require(group.selected)
    #expect(page.content.kind == .browser)
    #expect(group.tabs.map(\.id) == previous + [page.id])
    #expect(group.split == nil)
    #expect(window.browser.madeURLs == [address])
  }
}
