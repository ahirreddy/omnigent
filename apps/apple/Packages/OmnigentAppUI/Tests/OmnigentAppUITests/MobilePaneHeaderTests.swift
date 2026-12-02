#if os(iOS)
  import OmnigentUIComponents
  import Testing
  import UIKit

  @testable import OmnigentAppUI

  @MainActor
  @Suite("Tiled workspace headers on iPad")
  struct MobilePaneHeaderTests {
    @Test("Choosing a tab uses current pane membership and keeps the shell close confirmation")
    func choosePaneTab() throws {
      let store = TabStore(tilingEnabled: true)
      let chat = store.open(.chat(sessionID: "parent"), title: "Conversation")
      let shell = store.open(
        .terminal(sessionID: "parent", terminalID: "shell"), select: false, title: "Editor")
      store.movePane(shell.id, beside: chat.id, edge: .right)
      var resolved: [String] = []
      let state = PaneHeaderState(
        id: shell.id, number: 2, title: "Editor", symbol: "terminal", focused: true, canClose: true)
      let header = PaneHeaderControls(state: state, store: store) { tab, numbers in
        resolved.append(tab.id)
        return TabItemState(
          id: tab.id, kind: tab.content.kind, title: numbers?[tab.id] ?? tab.title ?? "")
      }
      let bar = PaneHeaderBar(frame: CGRect(x: 0, y: 0, width: 420, height: 32))
      bar.show(header)
      bar.layoutIfNeeded()
      let picker = try control("workspace-pane-tab-\(shell.id)", in: bar)
      #expect(picker.menu?.children.first is UIDeferredMenuElement)
      #expect(resolved.isEmpty && picker.accessibilityTraits.contains(.selected))
      let hidden = store.open(.sideChatSession(parentID: "parent", childID: "child"), select: false)
      let choices = header.tabActions()
      #expect(resolved == store.tabs.map(\.id))
      #expect(choices.first { $0.title == "Pane 2 · Editor" }?.state == .on)
      #expect(choices.contains { $0.title == "Pane 1 · Conversation" })
      let close = try control("workspace-pane-close-\(shell.id)", in: bar)
      #expect(close.accessibilityLabel == "Close Editor")
      close.sendActions(for: .primaryActionTriggered)
      #expect(store.closingShell == shell.id)
      store.closingShell = nil
      let choice = try #require(choices.first { $0.title == "Side chat 1" })
      picker.sendAction(choice)
      #expect(store.splitLayout?.keys == [chat.id, hidden.id])
      #expect(store.selectedID == hidden.id && store.tab(shell.id) != nil)
    }

    @Test("Width, mirroring and larger type retain accessible commands for the current pane")
    func accessiblePaneActions() throws {
      let store = TabStore(tilingEnabled: true)
      let chat = store.open(.chat(sessionID: "parent"))
      let page = store.open(.newTab, select: false)
      store.movePane(page.id, beside: chat.id, edge: .right)
      let bar = PaneHeaderBar(frame: CGRect(x: 0, y: 0, width: 380, height: 32))
      let window = try mount(bar)
      defer { window.isHidden = true }
      show(page, number: 2, store: store, in: bar)
      let picker = try control("workspace-pane-tab-\(page.id)", in: bar)
      let more = try control("workspace-pane-actions-\(page.id)", in: bar)
      #expect(more.isHidden)
      let close = try control("workspace-pane-close-\(page.id)", in: bar)
      let originalPickerFrame = picker.frame
      bar.semanticContentAttribute = .forceRightToLeft
      bar.setNeedsLayout()
      bar.layoutIfNeeded()
      #expect(abs(bar.bounds.width - originalPickerFrame.minX - picker.frame.maxX) < 1)
      #expect(close.frame.midX < picker.frame.midX)
      bar.frame.size.width = 185
      bar.layoutIfNeeded()
      #expect(
        !more.isHidden
          && more.menu?.children.map(\.title) == ["Split Right", "Split Down", "Hide Pane"])
      let order = try #require(bar.accessibilityElements as? [UIView])
      #expect(order.suffix(3).elementsEqual([picker, more, close]))
      #expect(bar.hitTest(CGPoint(x: more.frame.midX, y: more.frame.midY), with: nil) === more)
      let hide = try #require(more.menu?.children.last as? UIAction)
      more.sendAction(hide)
      #expect(store.tab(page.id) != nil && store.selectedID == chat.id)
      store.movePane(page.id, beside: chat.id, edge: .right)
      show(chat, number: 1, store: store, in: bar)
      #expect(try control("workspace-pane-tab-\(chat.id)", in: bar) === picker)
      #expect(picker.accessibilityLabel == "Pane 1, Chat")
      #expect(more.menu?.children.map(\.title) == ["Split Right", "Split Down"])
      #expect(close.accessibilityLabel == "Close pane 1")
      bar.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
      bar.frame.size.width = 430
      bar.layoutIfNeeded()
      #expect(!more.isHidden)
      let split = try #require(more.menu?.children.first as? UIAction)
      more.sendAction(split)
      #expect(store.splitLayout?.keys.count == 3)
      close.sendActions(for: .primaryActionTriggered)
      #expect(store.tab(chat.id) != nil && store.splitLayout?.keys.count == 2)
    }

    private func mount(_ bar: PaneHeaderBar) throws -> UIWindow {
      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 420, height: 340)
      let controller = UIViewController()
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.addSubview(bar)
      return window
    }

    private func show(_ tab: AppTab, number: Int, store: TabStore, in bar: PaneHeaderBar) {
      let state = PaneHeaderState(
        id: tab.id, number: number, title: tab.content.kind.label,
        symbol: tab.content.kind.systemImage,
        focused: tab.id == store.selectedID, canClose: store.canClose(tab.id))
      bar.show(
        PaneHeaderControls(state: state, store: store) { _, _ in
          TabItemState(id: tab.id, kind: tab.content.kind, title: tab.content.kind.label)
        })
      bar.layoutIfNeeded()
    }

    private func control(_ identifier: String, in bar: PaneHeaderBar) throws -> UIButton {
      try #require(
        bar.subviews.compactMap { $0 as? UIButton }.first {
          $0.accessibilityIdentifier == identifier
        })
    }
  }
#endif
