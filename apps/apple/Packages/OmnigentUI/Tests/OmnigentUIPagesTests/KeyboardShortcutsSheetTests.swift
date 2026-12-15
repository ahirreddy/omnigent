#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("Keyboard shortcuts sheet, clicked", .serialized)
  @MainActor
  struct KeyboardShortcutsSheetTests {
    private func sheet(_ isShown: EditedValue<Bool>, defaults: UserDefaults = .standard) throws
      -> OffscreenWindow<NSView>
    {
      SystemSideEffects.reset()
      let anchor = NSView()
      let screen = OffscreenWindow(anchor, width: 800, height: 800)
      KeyboardShortcutsSheet(nestedAgents: true, terminalSplit: true, defaults: defaults)
        .present(in: NativeViewContext(view: anchor)) { isShown.value = false }
      try #require(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      return screen
    }

    @Test("Done closes the sheet")
    func done() throws {
      let isShown = EditedValue(true)
      let screen = try sheet(isShown)
      defer { screen.close() }
      #expect(try screen.shows("Keyboard shortcuts"))
      let panel = try #require(screen.window.attachedSheet as? MacShortcutPanel)
      #expect(panel.sheetParent === screen.window)
      try screen.click(panel.guide.done)
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(!isShown.value)
    }

    @Test("Changing the send preference updates the open panel in place")
    func sendPreference() throws {
      let store = try #require(UserDefaults(suiteName: "shortcuts-\(UUID())"))
      store.set(false, forKey: ComposerPreferences.submitWithCommandReturnKey)
      let isShown = EditedValue(true)
      let screen = try sheet(isShown, defaults: store)
      defer { screen.close() }
      try #require(MainLoop.settle(until: { screen.window.attachedSheet != nil }))
      let panel = try #require(screen.window.attachedSheet as? MacShortcutPanel)
      #expect(try screen.shows("⇧Return or ⌥Return"))
      store.set(true, forKey: ComposerPreferences.submitWithCommandReturnKey)
      #expect(try MainLoop.settle(until: { try !screen.shows("⇧Return or ⌥Return") }))
      #expect(try screen.shows("New line in message"))
      #expect(screen.window.attachedSheet === panel)
    }

    @Test("The attached guide scrolls through enabled shortcuts and closes with Escape")
    func scrollAndDismiss() throws {
      let isShown = EditedValue(true)
      let screen = try sheet(isShown)
      defer { screen.close() }
      let panel = try #require(screen.window.attachedSheet as? MacShortcutPanel)
      let table = panel.guide.table
      #expect(try screen.shows("Add a nested agent to the current session"))
      let last = try #require(
        ShortcutGuide.groups(
          submitWithCommandReturn: false, isMac: true, nestedAgents: true, terminalSplit: true
        ).last?.rows.last)
      table.scrollRowToVisible(table.numberOfRows - 1)
      screen.settle()
      #expect(try screen.shows(last.title))
      #expect(try screen.shows(last.keys))
      let cell = try #require(
        table.view(atColumn: 0, row: table.numberOfRows - 1, makeIfNecessary: false))
      #expect(cell.accessibilityLabel() == last.title)
      #expect(cell.accessibilityValue() as? String == last.keys)
      try screen.press(keyCode: 53, characters: "\u{1b}")
      #expect(MainLoop.settle(until: { screen.window.attachedSheet == nil }))
      #expect(!isShown.value)
    }
  }
#endif
