#if os(iOS)
  import OmnigentViewTesting
  import SwiftUI
  import Testing
  import UIKit

  @testable import OmnigentUIComponents

  @Suite("Choose a tab for a split on iPhone and iPad", .serialized)
  @MainActor
  struct MobilePanePartnerTests {
    @Observable
    fileprivate final class Workspace {
      var focused = "left"
      var layout = PaneLayout<String>.pane("left").splitting("left", with: "right", axis: .columns)
      var onClose: (String) -> Void = { _ in }
      var hidden: [String] = []
      var available = [
        TabItemState(id: "document", kind: .browser, title: "Document"),
        TabItemState(id: "terminal", kind: .terminal, title: "Terminal"),
      ]
      var placed: [String] = []
    }

    private struct Harness: View {
      let state: Workspace

      var body: some View {
        let layout = state.layout
        let tabs =
          layout.keys.map { TabItemState(id: $0, kind: .browser, title: $0.capitalized) }
          + state.available
        var actions = TabActions(select: { state.focused = $0 }, close: { state.onClose($0) })
        actions.arrangePanes = {
          state.layout = $0
          state.focused = $1
        }
        actions.hidePane = { state.hidden.append($0) }
        actions.splitPane = { id, _ in state.placed.append("new \(id)") }
        actions.movePane = { tab, pane, edge in
          state.placed.append("\(tab) \(pane) \(edge.rawValue)")
        }
        return TabStripControls(
          state: TabsState(tabs: tabs, selectedID: state.focused, paneLayout: layout),
          actions: actions)
      }
    }

    private func screen(_ state: Workspace, width: CGFloat, rtl: Bool = false) throws
      -> InProcessWindow
    {
      let window = try InProcessWindow(
        Harness(state: state).environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight),
        width: width, height: 900,
        horizontalSizeClass: width < 500 ? .compact : .regular)
      window.window.traitOverrides.layoutDirection = rtl ? .rightToLeft : .leftToRight
      return window
    }

    private func editor(in view: UIView) throws -> MobilePaneEditorController {
      let responders = sequence(first: view as UIResponder, next: { $0.next })
      return try #require(responders.compactMap { $0 as? MobilePaneEditorController }.first)
    }

    private func waitForShortcuts(
      _ controller: MobilePaneEditorController, in window: InProcessWindow
    ) async {
      for _ in 0..<50 where !controller.isFirstResponder { await window.settle(.milliseconds(75)) }
      #expect(controller.isFirstResponder)
    }

    @Test(
      "Choose an existing tab, split against the focused pane, then choose a new tab",
      arguments: [393, 834])
    func splitIntoFocusedPane(width: Int) async throws {
      let state = Workspace()
      let window = try screen(state, width: CGFloat(width))
      defer { window.close() }
      await window.settle()
      try await window.activate("arrange-panes")
      await window.settle(.milliseconds(350))
      let button = try #require(window.views(MobilePanePartnerMenu.Button.self).first)
      #expect(button.bounds.height >= 44 && button.showsMenuAsPrimaryAction)
      #expect(button.accessibilityLabel == "Open in split")
      #expect(button.accessibilityValue == "New Tab")
      #expect(button.menu?.children.first is UIDeferredMenuElement)
      let controller = try editor(in: button)
      await waitForShortcuts(controller, in: window)
      try await window.activate("arrange-split-partner")
      await window.settle(.milliseconds(500))
      #expect(window.shows("Document"))
      #expect(!controller.isFirstResponder)
      let choices = button.choices()
      #expect(choices.map(\.title) == ["New Tab", "Document", "Terminal"])
      #expect(choices.map(\.state) == [.on, .off, .off])
      button.sendAction(choices[1])
      button.contextMenuInteraction?.dismissMenu()
      await waitForShortcuts(controller, in: window)
      await window.settle()
      #expect(button.accessibilityValue == "Document")
      let preview = try #require(window.views(PanePreviewView.self).first)
      let right = try #require(preview.buttons["right"])
      right.sendActions(for: .primaryActionTriggered)
      await window.settle()
      try await window.activate("Split Right")
      #expect(state.placed == ["document right \(TabPaneEdge.right.rawValue)"])
      #expect(button.accessibilityValue == "New Tab")
      try await window.activate("Split Down")
      #expect(state.placed.last == "new right")
    }

    @Test("An unavailable destination disappears and a stale menu action cannot select it")
    func refreshedDestinations() async throws {
      let state = Workspace()
      let window = try screen(state, width: 393, rtl: true)
      defer { window.close() }
      await window.settle()
      try await window.activate("arrange-panes")
      await window.settle(.milliseconds(350))
      let button = try #require(window.views(MobilePanePartnerMenu.Button.self).first)
      #expect(button.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      let removed = try #require(button.choices().last)
      button.sendAction(removed)
      await window.settle()
      #expect(button.accessibilityValue == "Terminal")
      let fontSize = try #require(button.titleLabel?.font.pointSize)
      window.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
      await window.settle()
      let largeSize = try #require(button.titleLabel?.font.pointSize)
      #expect(largeSize > fontSize)
      let bounds = button.convert(button.bounds, to: window.window)
      #expect(bounds.minX >= 0 && bounds.maxX <= window.window.bounds.width)
      state.available.removeLast()
      state.available[0].title = "Renamed"
      await window.settle()
      button.sendAction(removed)
      #expect(button.choices().map(\.title) == ["New Tab", "Renamed"])
      #expect(button.accessibilityValue == "New Tab")
      try await window.activate("Split Down")
      #expect(state.placed == ["new left"])
    }

    @Test("Pane presets, move destinations and hiding preserve the selected tab")
    func arrangeAndHide() async throws {
      let state = Workspace()
      state.layout = state.layout.splitting("right", with: "bottom", axis: .rows)
      let window = try screen(state, width: 834)
      defer { window.close() }
      await window.settle()
      try await window.activate("arrange-panes")
      await window.settle(.milliseconds(350))
      let original = state.layout
      try await window.activate("arrange-preset-Grid")
      #expect(state.layout == original.arranged(.grid))
      try await window.activate("arrange-preset-Rows")
      let rows = original.arranged(.rows)
      #expect(state.layout == rows)
      try await window.activate("arrange-move")
      try await window.activate("arrange-cancel-move")
      #expect(state.layout == rows)
      let content = try #require(window.views(MobilePaneEditorContent.self).first)
      #expect(content.moving.isHidden && content.moving.accessibilityElementsHidden)
      try await window.activate("arrange-move")
      let placement = try #require(try window.element("arrange-placement") as? UIButton)
      #expect(placement.accessibilityValue == "Swap positions")
      let above = try #require(
        placement.menu?.children.compactMap { $0 as? UIAction }
          .first { $0.title == "Above" })
      placement.sendAction(above)
      try await window.activate("arrange-pane-left")
      #expect(state.layout == rows && window.shows("arrange-placement"))
      try await window.activate("arrange-pane-bottom")
      #expect(state.layout == rows.moving("left", to: "bottom", edge: .above))
      #expect(state.focused == "left")
      try await window.activate("arrange-pane-right")
      try await window.activate("arrange-hide")
      #expect(state.hidden == ["right"])
    }

    @Test("Closing defers to the next presentation, including in an accessibility-size sheet")
    func deferredClose() async throws {
      let state = Workspace()
      let window = try screen(state, width: 393, rtl: true)
      defer { window.close() }
      var closed: [String] = []
      state.onClose = { id in
        #expect(window.controller.presentedViewController == nil)
        closed.append(id)
      }
      window.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
      await window.settle()
      try await window.activate("arrange-panes")
      await window.settle(.milliseconds(350))
      let content = try #require(window.views(MobilePaneEditorContent.self).first)
      #expect(content.map.bounds.height >= 110)
      #expect(content.effectiveUserInterfaceLayoutDirection == .rightToLeft)
      #expect(content.operations.axis == .vertical)
      #expect(content.scroll.contentSize.height > content.scroll.bounds.height)
      let button = try #require(try window.element("arrange-close-pane") as? UIButton)
      content.scroll.scrollRectToVisible(
        button.convert(button.bounds, to: content.scroll), animated: false)
      #expect(content.scroll.bounds.intersects(button.convert(button.bounds, to: content.scroll)))
      try await window.activate("arrange-close-pane")
      for _ in 0..<20 where closed.isEmpty { await window.settle(.milliseconds(75)) }
      #expect(closed == ["left"])
      #expect(window.controller.presentedViewController == nil)
    }

    @Test("Grid close titles, SwiftUI-localized keys and keyboard dismissal remain available")
    func localizedTitleAndKeyboard() async throws {
      let key: LocalizedStringKey = "Close \("Example")"
      let labels = [
        AnyView(
          PaneArrangerButton(
            layout: .pane("only"), focused: "only", title: { $0 },
            select: { _ in }, apply: { _, _ in }, closeTitle: "Remove from Grid", closeTab: { _ in }
          )),
        AnyView(
          PaneArrangerButton(
            layout: .pane("only"), focused: "only", title: { $0 },
            select: { _ in }, apply: { _, _ in }, closeLabel: key, closeTab: { _ in })),
      ]
      for (index, label) in labels.enumerated() {
        let window = try InProcessWindow(label)
        defer { window.close() }
        await window.settle()
        try await window.activate("arrange-panes")
        await window.settle(.milliseconds(350))
        let close = try window.element("arrange-close-pane")
        #expect(close.accessibilityLabel == (index == 0 ? "Remove from Grid" : "Close Example"))
        if index == 0 {
          let content = try #require(window.views(MobilePaneEditorContent.self).first)
          let controller = try editor(in: content)
          await waitForShortcuts(controller, in: window)
          #expect(controller.keyCommands?.compactMap(\.input) == [UIKeyCommand.inputEscape, "\r"])
          let escape = try #require(controller.keyCommands?.first)
          let action = try #require(escape.action)
          #expect(UIApplication.shared.sendAction(action, to: nil, from: escape, for: nil))
        } else {
          try await window.activate("Done")
        }
        for _ in 0..<20 where window.controller.presentedViewController != nil {
          await window.settle(.milliseconds(75))
        }
        #expect(window.controller.presentedViewController == nil)
      }
    }
  }
#endif
