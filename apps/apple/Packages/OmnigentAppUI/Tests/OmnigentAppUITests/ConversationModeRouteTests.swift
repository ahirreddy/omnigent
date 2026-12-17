import Foundation
import OmnigentPlatform
import OmnigentUIComponents
import Testing

@testable import OmnigentAppUI

@MainActor
struct ConversationModeRouteTests {
  @Test func withoutTabsTheModeIsStored() {
    let route = ConversationModeRoute()
    #expect(route.mode == .chat)
    route.mode = .terminal
    #expect(route.mode == .terminal)
    route.mode = .chat
    #expect(route.mode == .chat)
  }

  @Test func withTabsTheWindowKeepsTheMode() {
    let groups = SessionTabGroups()
    let route = ConversationModeRoute()
    route.remembered = groups.viewChoice("s")
    #expect(route.mode == .chat)
    route.mode = .terminal
    #expect(route.mode == .terminal)
    #expect(groups.viewMode("s") == .terminal)
    #expect(groups.viewMode("other") == .chat)

    // Another view of the same chat (rebuilt after its tab was let go) shows the same mode.
    let rebuilt = ConversationModeRoute()
    rebuilt.remembered = groups.viewChoice("s")
    #expect(rebuilt.mode == .terminal)
    rebuilt.mode = .chat
    #expect(route.mode == .chat)
  }

  @Test func modeBindingUsesTheWindowsChoice() {
    let groups = SessionTabGroups()
    let route = ConversationModeRoute()
    let binding = route.mode(groups.viewChoice("s"), .constant(route))
    binding.value = .terminal
    #expect(binding.value == .terminal)
    #expect(groups.viewMode("s") == .terminal)

    // Without tabs the route keeps the mode itself.
    let alone = ConversationModeRoute()
    let own = alone.mode(nil, .constant(alone))
    own.value = .terminal
    #expect(own.value == .terminal)
  }

  @Test func panelFollowsTheDefaultUntilTheChatChooses() {
    let route = ConversationPanelRoute()
    let shown = route.isShown(default: .open, isSheet: false, .constant(route))
    #expect(shown.value)
    // A sheet (compact width) starts closed.
    #expect(!route.isShown(default: .open, isSheet: true, .constant(route)).value)
    route.isShown = true
    #expect(route.choice == .open)
    #expect(route.isShown(default: .collapsed, isSheet: true, .constant(route)).value)
    route.isShown = false
    #expect(route.choice == .collapsed)
    #expect(!route.isShown(default: .open, isSheet: false, .constant(route)).value)

    // A presentation syncing its binding writes what shows already: no choice is made.
    let untouched = ConversationPanelRoute()
    untouched.isShown = false
    #expect(untouched.choice == nil)
  }

  @Test func panelRestoresVisibilityAndWidthPerSessionAndAccount() throws {
    let defaults = try scratchDefaults()
    func panel(_ id: String, viewer: String = "viewer", server: String = "https://example.com")
      -> ConversationPanelRoute
    {
      let route = ConversationPanelRoute()
      route.remember(
        sessionID: id,
        account: .init(server: server, viewerID: viewer, confirmedSingleUser: false),
        defaults: defaults)
      return route
    }

    let first = panel("first")
    #expect(first.choice == nil)
    first.isShown = true
    first.preferredWidth = 730.5
    let second = panel("second")
    second.isShown = true
    second.preferredWidth = 215
    second.isShown = false

    let reopened = panel("first", server: "https://example.com/")
    #expect(reopened.isShown)
    #expect(reopened.preferredWidth == 730.5)
    let hidden = panel("second")
    hidden.startsShown(true)
    #expect(!hidden.isShown)
    #expect(hidden.preferredWidth == 215)
    #expect(panel("first", viewer: "someone-else").preferredWidth == nil)
    #expect(!panel("first", server: "https://other.example.com").isShown)
  }

  @Test func forkSheetBindingCancelsOnlyOnDismiss() {
    let flow = ForkFlow()
    #expect(flow.sheet == nil)
    // Dismissing with nothing shown writes no state.
    flow.sheet = nil
    #expect(flow.sheet == nil)
  }
}
