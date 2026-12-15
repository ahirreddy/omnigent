import OmnigentPlatform
import Testing

@testable import OmnigentUIComponents

#if os(macOS)
  import AppKit

  @Suite("Commands: the menu bar's groups")
  @MainActor
  struct CommandsBodyTests {
    @Test("A menu follows the key window and its approval shortcut")
    func followsCurrentWindow() throws {
      var sends = 0
      var current: NativeViewContext?
      let commands = OmnigentCommands(context: { current })
      let menu = commands.menu("Conversation", groups: [.conversation])
      #expect(menu.item(withTitle: "Send Message")?.isEnabled == false)
      var actions = SessionCommandActions(send: { sends += 1 })
      current = NativeViewContext().setting(\.sessionCommands, actions)
      menu.update()
      let send = try #require(menu.item(withTitle: "Send Message"))
      #expect(send.isEnabled && send.keyEquivalent == "\r")
      menu.performActionForItem(at: menu.index(of: send))
      #expect(sends == 1)
      actions.approveOwnsCommandReturn = true
      current?.sessionCommands = actions
      menu.update()
      #expect(menu.item(withTitle: "Send Message")?.keyEquivalent.isEmpty == true)
      current = nil
      menu.performActionForItem(at: menu.indexOfItem(withTitle: "Send Message"))
      #expect(sends == 1)
    }

    @Test("No commands require focus to construct")
    func buildsWithNothingFocused() {
      for close in [nil, {}] as [(@MainActor () -> Void)?] {
        let commands = OmnigentCommands(context: { nil }, closeWindow: close)
        let menu = commands.menu("All", groups: OmnigentCommands.Group.allCases)
        #expect(menu.item(withTitle: "New Tab")?.isEnabled == false)
        #expect((menu.item(withTitle: "Close Window") != nil) == (close != nil))
      }
    }
  }
#else
  import UIKit

  @MainActor
  @Suite("Keyboard commands for the focused scene")
  struct CommandsBodyTests {
    @Test("Command-Return follows the active pane and yields to approval")
    func sendsToCurrentPane() throws {
      let host = OmnigentCommandController()
      var sent = ""
      var actions = SessionCommandActions(send: { sent = "first" })
      host.commandContext = { NativeViewContext().setting(\.sessionCommands, actions) }
      let key = try #require(host.keyCommands.first { $0.title == "Send Message" })
      let selector = try #require(key.action)
      #expect(key.input == "\r" && key.modifierFlags == .command)
      actions.send = { sent = "next" }
      #expect(UIApplication.shared.sendAction(selector, to: host, from: key, for: nil))
      #expect(sent == "next")
      actions.approveOwnsCommandReturn = true
      #expect(host.keyCommands.contains { $0.title == "Send Message" } == false)
      #expect(!host.canPerformAction(selector, withSender: key))
    }
  }
#endif
