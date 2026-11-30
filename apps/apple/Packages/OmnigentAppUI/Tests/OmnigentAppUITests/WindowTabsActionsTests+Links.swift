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
    window.tabs.openLinkBeside(
      address.appending(queryItems: [URLQueryItem(name: "page", value: "3")]), in: "conv_a")
    let third = try #require(group.selected)
    #expect(group.tabs.map(\.id) == previous + [third.id])
    if tiling {
      #expect(group.layout?.keys == [leading, chat.id, third.id])
    } else {
      #expect(group.visibleIDs == [leading, third.id])
      #expect(group.pane(of: chat.id) == .trailing && group.layout == nil)
    }
  }

  @Test("Repeating a conversation link focuses its live tab without opening or navigating again")
  func repeatedConversationLink() async throws {
    let window = try await window()
    let store = window.session.tabs.group("conv_a")
    let url = try #require(URL(string: "https://example.com/docs?mode=read#overview"))
    let equivalent = try #require(URL(string: "https://EXAMPLE.com:443/docs?mode=read#overview"))
    window.tabs.openLinkBeside(url, in: "conv_a")
    let page = try #require(store.selected)
    let tabs = store.tabs
    store.select(try #require(store.tabs.first { $0.content == .chat(sessionID: "conv_a") }).id)
    window.tabs.openLinkBeside(equivalent, in: "conv_a")
    #expect(store.tabs == tabs && store.selectedID == page.id)
    #expect(window.browser.madeURLs == [url])
    for suffix in ["?mode=write#overview", "?mode=read#details"] {
      let next = try #require(URL(string: "https://example.com/docs" + suffix))
      window.tabs.openLinkBeside(next, in: "conv_a")
      #expect(store.selectedID != page.id)
    }
    guard case .browser(let id) = page.content else {
      Issue.record("Expected a browser tab")
      return
    }
    window.browser.statuses[id]?.url = URL(string: "https://example.com/elsewhere")
    window.tabs.openLinkBeside(url, in: "conv_a")
    #expect(store.selectedID != page.id)
    window.tabs.openBrowser(url: url, in: "conv_a")
    #expect(window.browser.madeURLs.count == 5, "An explicit new browser tab still opens")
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
