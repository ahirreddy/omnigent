#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents

  @MainActor
  @Suite("AppKit workspace arrangement sheet", .serialized)
  struct MacPaneEditorTests {
    @Observable fileprivate final class Workspace {
      var layout = PaneLayout<String>.pane("left").splitting("left", with: "right", axis: .columns)
      var focused = "left"
      var available = [TabItemState(id: "file", kind: .browser, title: "Document")]
      var placed: [String] = []
    }

    private func entry(state: Workspace) -> NSView {
      ObservedTabControl {
        PaneArrangerButton(
          layout: state.layout, focused: state.focused, title: { $0 },
          select: { state.focused = $0 },
          apply: {
            state.layout = $0
            state.focused = $1
          },
          split: { pane, axis in state.placed.append("\(pane) \(axis)") },
          available: state.available,
          insert: { tab, pane, edge in state.placed.append("\(tab) \(pane) \(edge)") },
          closeTitle: "Remove from Grid", closeTab: { state.placed.append("remove \($0)") })
      }
    }

    private func control<T: NSView>(
      _ id: String, in screen: OffscreenWindow<NSView>, as type: T.Type
    ) throws -> T {
      try #require(
        screen.drawnViews.compactMap { $0 as? T }.first { $0.accessibilityIdentifier() == id })
    }

    private func open(_ screen: OffscreenWindow<NSView>) async throws -> MacPaneEditorSheet.Panel {
      try screen.clickControl(at: 0)
      let attached = await screen.waitUntil {
        screen.window.attachedSheet is MacPaneEditorSheet.Panel
      }
      try #require(attached)
      return try #require(screen.window.attachedSheet as? MacPaneEditorSheet.Panel)
    }

    @Test("two workspaces keep independent sheets, selections, and keyboard dismissal")
    func ownershipAndDismissal() async throws {
      let one = Workspace()
      let two = Workspace()
      let first = OffscreenWindow(entry(state: one), width: 600, height: 500)
      defer { first.close() }
      let second = OffscreenWindow(entry(state: two), width: 600, height: 500)
      defer { second.close() }
      let sheet = try await open(first)
      let other = try await open(second)
      #expect(sheet !== other)
      let target = try control("arrange-pane-right", in: first, as: PanePreviewButton.self)
      #expect(target.accessibilityPerformPress())
      #expect(one.focused == "right" && two.focused == "left")
      #expect(
        try control("arrange-close-pane", in: first, as: NSButton.self).title == "Remove from Grid")
      try first.press(keyCode: 53, characters: "\u{1b}")
      #expect(await first.waitUntil { first.window.attachedSheet == nil })
      #expect(second.window.attachedSheet === other)
      try second.press(keyCode: 36, characters: "\r")
      #expect(await second.waitUntil { second.window.attachedSheet == nil })
    }

    @Test("the destination menu uses the current tabs and the current pane")
    func destinationRefresh() async throws {
      let state = Workspace()
      let screen = OffscreenWindow(entry(state: state), width: 600, height: 500)
      defer { screen.close() }
      let sheet = try await open(screen)
      let popup = try control("arrange-partner", in: screen, as: NSPopUpButton.self)
      func choices() throws -> NSMenu {
        let frame = popup.convert(popup.bounds, to: sheet.contentView)
        return try screen.openMenu(CGPoint(x: frame.midX, y: frame.midY))
      }
      #expect(popup.title == "New Tab")
      let menu = try choices()
      let stale = try #require(menu.items.first { $0.representedObject as? String == "file" })
      state.available = [TabItemState(id: "notes", kind: .browser, title: "Notes")]
      state.focused = "right"
      let map = try control("arrange-pane-right", in: screen, as: PanePreviewButton.self)
      #expect(await screen.waitUntil { map.isAccessibilitySelected() })
      #expect(popup.title == "New Tab")
      screen.settle()
      if let action = stale.action { _ = NSApp.sendAction(action, to: stale.target, from: stale) }
      let current = try choices()
      #expect(current.items.map(\.title) == ["New Tab", "Notes"])
      try screen.choose("Notes", in: current)
      #expect(popup.title == "Notes")
      try screen.click(try control("arrange-split-right", in: screen, as: NSButton.self))
      #expect(state.placed == ["notes right right"])
      try screen.click(try control("arrange-split-down", in: screen, as: NSButton.self))
      #expect(state.placed.count == 2)
    }
  }
#endif
