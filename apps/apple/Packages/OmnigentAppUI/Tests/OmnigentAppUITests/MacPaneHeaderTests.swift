#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentUIComponents
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentAppUI

  @MainActor
  @Suite("Native tiled pane headers")
  struct MacPaneHeaderTests {
    @Test("A pane resolves its tab menu on demand and preserves terminal close confirmation")
    func choosePaneTab() throws {
      let store = TabStore(tilingEnabled: true)
      let chat = store.open(.chat(sessionID: "parent"), title: "Conversation")
      let shell = store.open(
        .terminal(sessionID: "parent", terminalID: "shell"), select: false, title: "Editor")
      store.movePane(shell.id, beside: chat.id, edge: .right)
      var resolved: [String] = []
      func controls(_ tab: AppTab, number: Int) -> PaneHeaderControls {
        let state = PaneHeaderState(
          id: tab.id, number: number, title: tab.title ?? "", symbol: tab.content.kind.systemImage,
          focused: store.selectedID == tab.id, canClose: store.canClose(tab.id))
        return PaneHeaderControls(state: state, store: store) { candidate, numbers in
          resolved.append(candidate.id)
          return TabItemState(
            id: candidate.id, kind: candidate.content.kind,
            title: numbers?[candidate.id] ?? candidate.title ?? "")
        }
      }
      let header = controls(shell, number: 2)
      let screen = OffscreenWindow(header.makeView(in: .init()), width: 380, height: 27)
      defer { screen.close() }
      let bar = try #require(screen.allViews.compactMap { $0 as? MacPaneHeaderBar }.first)
      let picker = try button("workspace-pane-tab-\(shell.id)", in: bar)
      #expect(resolved.isEmpty && picker.isAccessibilitySelected())
      let hidden = store.open(.sideChatSession(parentID: "parent", childID: "child"), select: false)
      let menu = try #require(try screen.contextMenu(of: picker))
      #expect(resolved == store.tabs.map(\.id))
      #expect(menu.item(withTitle: "Pane 2 · Editor")?.state == .on)
      #expect(menu.item(withTitle: "Pane 1 · Conversation") != nil)
      let close = try button("workspace-pane-close-\(shell.id)", in: bar)
      #expect(close.accessibilityLabel() == "Close Editor")
      #expect(close.accessibilityPerformPress())
      #expect(store.closingShell == shell.id)
      store.closingShell = nil
      bar.show(controls(chat, number: 1), mirrored: true, enabled: false)
      bar.layoutSubtreeIfNeeded()
      #expect(picker.frame.midX > close.frame.midX)
      #expect(!picker.isEnabled && !picker.accessibilityPerformShowMenu())
      bar.show(controls(chat, number: 1), mirrored: true, enabled: true)
      try screen.choose("Side chat 1", in: menu)
      #expect(store.splitLayout?.keys == [chat.id, shell.id])
      bar.show(header, mirrored: false, enabled: true)
      SystemSideEffects.chooseFromMenus("Side chat 1")
      defer { SystemSideEffects.reset() }
      #expect(picker.accessibilityPerformShowMenu())
      #expect(store.splitLayout?.keys == [chat.id, hidden.id])
      #expect(store.selectedID == hidden.id && store.tab(shell.id) != nil)
    }

    private func button(_ identifier: String, in bar: MacPaneHeaderBar) throws -> NSButton {
      try #require(
        bar.subviews.compactMap { $0 as? NSButton }.first {
          $0.accessibilityIdentifier() == identifier
        })
    }
  }
#endif
