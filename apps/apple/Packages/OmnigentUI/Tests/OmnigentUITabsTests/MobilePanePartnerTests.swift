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
      var available = [
        TabItemState(id: "document", kind: .browser, title: "Document"),
        TabItemState(id: "terminal", kind: .terminal, title: "Terminal"),
      ]
      var placed: [String] = []
    }

    private struct Harness: View {
      let state: Workspace

      var body: some View {
        let layout = PaneLayout<String>.pane("left").splitting(
          "left", with: "right", axis: .columns)
        let tabs =
          layout.keys.map { TabItemState(id: $0, kind: .browser, title: $0.capitalized) }
          + state.available
        var actions = TabActions(select: { state.focused = $0 })
        actions.arrangePanes = { _, _ in }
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
      try await window.activate("arrange-split-partner")
      await window.settle(.milliseconds(250))
      #expect(window.shows("Document"))
      let choices = button.choices()
      #expect(choices.map(\.title) == ["New Tab", "Document", "Terminal"])
      #expect(choices.map(\.state) == [.on, .off, .off])
      button.contextMenuInteraction?.dismissMenu()
      button.sendAction(choices[1])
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
  }
#endif
