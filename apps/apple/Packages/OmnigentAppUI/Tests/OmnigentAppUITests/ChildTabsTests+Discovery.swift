import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTestSupport
import OmnigentUIComponents
import OmnigentViewTesting
import Testing

@testable import OmnigentAppUI

extension ChildTabsTests {
  @Test("A mounted parent discovers server forks without changing the selected tab")
  func discoversServerForks() async throws {
    let window = try await window()
    let group = window.group
    let selected = group.selectedID
    window.server.route("/v1/sessions/conv_a/side_chats", .json(#"{"data":[{"id":"conv_side"}]}"#))
    let screen = OffscreenWindow(
      DiscoverSideChats(
        session: window.session, conversation: window.conversation, ownerID: "conv_a"
      ).makeView(in: .init()),
      width: 200, height: 100)
    defer { screen.close() }
    try await eventually("the server's side chat") { group.tabs.count == 2 }
    #expect(group.selectedID == selected)
    #expect(group.tabs.last?.content == .sideChatSession(parentID: "conv_a", childID: "conv_side"))
    window.session.tabs.show(.session("conv_b"))
    screen.settle()
    await Task.yield()
    window.server.route(
      "/v1/sessions/conv_a/side_chats", .json(#"{"data":[{"id":"conv_side"},{"id":"conv_next"}]}"#))
    window.session.tabs.show(.session("conv_a"))
    try await eventually("a side chat created on another device before returning") {
      group.tabs.count == 3
    }
    #expect(group.selectedID == selected)
    #expect(await window.session.showLinkedSession("conv_side") == .session("conv_a"))
    #expect(group.selected?.content == .sideChatSession(parentID: "conv_a", childID: "conv_side"))
  }

  @Test("Closing a side chat blocks the queue until a stop succeeds, preserving it after a refusal")
  func stopPreservesUnsentOnFailure() async throws {
    let window = try await window()
    let composer = window.conversation.composer
    composer.text = "follow up"
    composer.queueDraft()
    composer.text = "unsent"
    let stopped = await composer.stopSideChat {
      await composer.drainQueue(isRunning: false)
      return false
    }
    #expect(!stopped)
    #expect(composer.queue.items.map(\.text) == ["follow up"])
    #expect(composer.text == "unsent")
    #expect(try window.server.posted("/v1/sessions/conv_a/events").isEmpty)
    #expect(await composer.stopSideChat { true })
    #expect(composer.queue.items.isEmpty)
    #expect(composer.text.isEmpty)
  }

  @Test("The header of a Codex side chat never offers another side chat")
  func codexForkHeader() async throws {
    let window = try await window(labels: #"{"omnigent.codex_native.agent_nickname":"Side chat"}"#)
    #expect(window.conversation.header?.settings?.isSideChat == true)
    #expect(window.conversation.header?.settings?.sideChatSourceId == nil)
    #expect(!SessionToolsAdapter.offersSideChat(window.conversation))
  }
}
