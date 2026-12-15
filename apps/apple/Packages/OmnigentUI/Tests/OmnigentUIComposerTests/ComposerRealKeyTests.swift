#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  /// Keys as a keyboard and the menu bar deliver them, which differ from the named key alone.
  @Suite("Composer: keys as a keyboard sends them", .serialized)
  @MainActor
  struct ComposerRealKeyTests {
    private let log = ComposerActionLog()

    @Test("Shift-Tab from a keyboard, which sends the backtab character, moves to the next mode")
    func keyboardShiftTabCycles() throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      try screen.pressShiftTab()
      #expect(log.events == ["mode:full-access"])
    }

    private func tabKey(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
        characters: "\u{19}", charactersIgnoringModifiers: "\u{19}", isARepeat: false,
        keyCode: ComposerKey.tab)
      return try #require(event)
    }

    @Test("Only an unmodified Shift-Tab with a mode to choose takes over focus navigation")
    func shiftTabAheadOfFocusNavigation() async throws {
      let model = ComposerScreenModel(state: ComposerSamples.idle)
      let screen = openComposer(model, log.actions)
      defer { screen.close() }
      let input = try #require(screen.textView as? MacComposerTextEditor.Input)
      let owner = try #require(input.owner)
      #expect(try !owner.handle(tabKey([])))
      #expect(try !owner.handle(tabKey([.shift, .command])))
      #expect(try owner.handle(tabKey(.shift)))
      #expect(log.events == ["mode:full-access"])
      #expect(screen.window.firstResponder === input)
      model.state.approvalModes = nil
      await screen.settleTasks()
      #expect(try !owner.handle(tabKey(.shift)))
      #expect(log.events == ["mode:full-access"])
    }

    @Test("A Command shortcut that shows a composer gives it the keyboard; an arrow key does not")
    func showingKeys() {
      #expect(ComposerShowingKey.keepsFocusElsewhere(isKeyDown: true, hasCommand: false))
      #expect(!ComposerShowingKey.keepsFocusElsewhere(isKeyDown: true, hasCommand: true))
      #expect(!ComposerShowingKey.keepsFocusElsewhere(isKeyDown: false, hasCommand: false))
    }
  }
#endif
