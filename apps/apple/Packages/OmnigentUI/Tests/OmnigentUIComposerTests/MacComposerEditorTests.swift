#if os(macOS)
  import AppKit
  import OmnigentViewTesting
  import OmnigentPlatform
  import Testing

  @testable import OmnigentUIComponents
  @testable import OmnigentUITestSupport

  @Suite("AppKit chat composer", .serialized)
  @MainActor
  struct MacComposerEditorTests {
    @Test("Narrow panes keep the queue intent visible without partial key hints")
    func compactPrompt() throws {
      let model = ComposerScreenModel(draft: "", state: ComposerSamples.running)
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: ComposerActionLog().actions))
      defer { screen.close() }
      let input = try #require(screen.textView as? MacComposerTextEditor.Input)
      let full = try #require(input.placeholder)
      #expect(full.string.contains("Esc to stop"))
      #expect(input.prompt(fitting: 250)?.string == "Send a follow-up (queued)…")
      #expect(input.prompt(fitting: ceil(full.size().width)) == full)
    }

    @Test("Editing preserves selection and replacing the draft clears its undo history")
    func draftReplacement() async throws {
      let model = ComposerScreenModel(draft: "abc", state: ComposerSamples.idle)
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: ComposerActionLog().actions))
      defer { screen.close() }
      screen.focusEditor()
      let input = try #require(screen.textView as? MacComposerTextEditor.Input)
      input.setSelectedRange(NSRange(location: 1, length: 1))
      try screen.type("🙂")
      #expect(model.draft == "a🙂c")
      #expect(model.draft.isContiguousUTF8)
      #expect(input.selectedRange() == NSRange(location: 3, length: 0))
      #expect(input.undoManager?.canUndo == true)
      input.undoManager?.undo()
      await screen.settleTasks()
      #expect(model.draft == "abc")
      model.draft = "restored\nline"
      await screen.settleTasks()
      #expect(input.string == model.draft)
      #expect(input.selectedRange() == NSRange(location: model.draft.utf16.count, length: 0))
      #expect(input.undoManager?.canUndo == false)
      model.state.availability = .unavailable(reason: "Archived")
      await screen.settleTasks()
      #expect(!input.isEditable)
    }

    @Test("Marked text and a held Return cannot send another message")
    func queueAndSteer() async throws {
      var state = ComposerSamples.idle
      state.isRunning = true
      state.canSteer = true
      state.queue = [QueuedMessage(id: "first", text: "queued")]
      let log = ComposerActionLog()
      let model = ComposerScreenModel(draft: "more", state: state)
      var actions = log.actions
      actions.extras.startHarnessQueue = { log.events.append("promote:\($0)") }
      let screen = OffscreenWindow(
        ComposerScreen(model: model, actions: actions))
      defer { screen.close() }
      screen.focusEditor()
      let input = try #require(screen.textView as? MacComposerTextEditor.Input)
      input.setMarkedText(
        "文", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      let caret = input.selectedRange()
      model.state.queue.append(QueuedMessage(id: "next", text: "review this"))
      let receipt = HarnessQueuedPrompt(id: "receipt", text: "from the harness", action: "start")
      model.state.harnessQueue = [receipt]
      await screen.settleTasks()
      let send = try #require(
        screen.allViews.compactMap { $0 as? MacDecisionButton }.first {
          $0.accessibilityIdentifier() == "queued-send-now-next"
        })
      #expect(send.accessibilityPerformPress())
      try screen.clickElement("harness-queue-start")
      #expect(log.events == ["sendNow:next", "promote:start"])
      model.state.queue.removeLast()
      model.state.activePrompt = receipt.text
      model.state.harnessQueue = []
      await screen.settleTasks()
      #expect(screen.window.firstResponder === input)
      #expect(input.hasMarkedText())
      #expect(input.selectedRange() == caret)

      let first = try returnEvent(in: screen.window, repeating: false)
      #expect(input.owner?.handle(first) == false)
      #expect(model.draft == "more")
      input.unmarkText()
      #expect(model.draft == "more文")
      try screen.pressReturn()
      input.keyDown(with: try returnEvent(in: screen.window, repeating: true))
      #expect(log.events == ["sendNow:next", "promote:start", "queueDraft"])
      try screen.pressReturn([.command, .option])
      #expect(log.events == ["sendNow:next", "promote:start", "queueDraft", "send"])
    }

    private func returnEvent(in window: NSWindow, repeating: Bool) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil, characters: "\r",
          charactersIgnoringModifiers: "\r", isARepeat: repeating, keyCode: ComposerKey.returnKey)
      )
    }

    @Test("Sizing tracks CLI font changes, available width, bounds and the final caret line")
    func cliSizing() {
      let sizing = ComposerDraftMeasurement()
      let prose = ComposerDraftStyle(fontSize: 16, leading: 3, lineHeight: 23)
      var cli = prose
      cli.cli = .init(text: .white, placeholder: .black)
      func size(
        _ draft: String, _ width: CGFloat?, _ style: ComposerDraftStyle,
        min: Int = 1, max: Int = 8
      ) -> CGSize {
        sizing.size(of: draft, proposedWidth: width, style: style, minLines: min, maxLines: max)
      }
      let draft = String(repeating: "i", count: 30)
      let narrow = size(draft, 115, cli)
      #expect(narrow.width == 115)
      #expect(narrow.height > size(draft, 115, prose).height)
      #expect(narrow.height > size(draft, 600, cli).height)
      #expect(size(draft, 115, cli) == narrow)
      #expect(size("x\n", 115, cli).height > size("x", 115, cli).height)
      #expect(size("", nil, cli, min: 3) == CGSize(width: 320, height: 69))
      #expect(size("", .infinity, cli, min: 3) == CGSize(width: 320, height: 69))
      #expect(size(String(repeating: "line\n", count: 2000), 90, cli, max: 3).height == 69)
    }

    @Test("The CLI band uses its text color and font size while editing and sending")
    func cliInput() async throws {
      let defaults = try #require(UserDefaults(suiteName: "cli-composer-\(UUID().uuidString)"))
      let preferences = TranscriptPreferences(defaults: defaults)
      preferences.fontSize = 18
      let log = ComposerActionLog()
      var palette = CLIPalette.fallback
      palette.userText = SRGB(hex: 0xAACCEE)
      palette.placeholder = SRGB(hex: 0x998877)
      let screen = transcriptScreen(
        { context in
          CLIComposerHost(
            state: ComposerSamples.idle, actions: log.actions, layoutStyle: .card,
            preferences: preferences, draft: ""
          )
          .makeView(in: context.setting(\.cliPalette, palette))
        }, width: 320)
      defer { screen.close() }
      screen.focusEditor()
      let input = try #require(screen.textView as? MacComposerTextEditor.Input)
      #expect(input.font == NSFont.monospacedSystemFont(ofSize: 18, weight: .regular))
      #expect(input.textColor == palette.userText.platformColor)
      let hint = try #require(input.placeholder)
      #expect(!hint.string.isEmpty)
      let color = unsafe hint.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
      #expect(color == palette.placeholder.platformColor)
      try screen.type("typed")
      preferences.fontSize = 12
      await screen.settleTasks()
      #expect(input.font == NSFont.monospacedSystemFont(ofSize: 12, weight: .regular))
      #expect(input.string == "typed")
      try screen.pressReturn()
      #expect(log.events == ["send"])
    }

    @Test("Native shortcuts preserve modifiers and only suppress repeats of handled commands")
    func shortcutDelivery() {
      var shortcuts = MacComposerShortcuts()
      var events: [ShortcutModifiers] = []
      func press(
        _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false,
        accepts: Bool = true
      ) -> Bool {
        shortcuts.handle(
          code: code, flags: flags, isRepeat: repeatKey, acceptsCommands: accepts
        ) { key, modifiers in
          guard key == .return, !modifiers.contains(.shift) else { return .ignored }
          events.append(modifiers)
          return .handled
        }
      }
      #expect(!press(36, accepts: false))
      #expect(press(36, [.option, .command]))
      #expect(press(36, [.option, .command], repeatKey: true))
      #expect(!press(36, .shift))
      #expect(!press(36, .shift, repeatKey: true))
      #expect(!press(0))
      #expect(press(76, .control))
      #expect(events == [[.option, .command], .control])
    }

    @Test("Tint follows Unicode character boundaries and preserves unrelated attributes")
    func tokenColors() throws {
      let draft = "👩🏽‍💻 @résumé, ok"
      let source = ComposerTokenSource(mentions: ["résumé"])
      let storage = NSMutableAttributedString(string: draft, attributes: [.kern: 2])
      func attribute(_ key: NSAttributedString.Key, at index: Int) -> Any? {
        unsafe storage.attribute(key, at: index, effectiveRange: nil)
      }
      let range = NSRange(try #require(draft.range(of: "@résumé")), in: draft)
      let accent = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.9, alpha: 1)
      let base = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1)
      let tokens = ComposerTokens(draft: draft, source: source).tokens
      ComposerTextTint.apply(tokens, to: storage, accent: accent, base: base)
      #expect(attribute(.backgroundColor, at: 0) == nil)
      #expect(attribute(.foregroundColor, at: range.location) as? NSColor == accent)
      #expect(
        attribute(.backgroundColor, at: NSMaxRange(range) - 1) as? NSColor
          == accent.withAlphaComponent(0.12))
      #expect(attribute(.backgroundColor, at: NSMaxRange(range)) == nil)
      ComposerTextTint.apply([], to: storage, accent: accent, base: base)
      #expect(attribute(.backgroundColor, at: range.location) == nil)
      #expect(attribute(.foregroundColor, at: range.location) as? NSColor == base)
      #expect(attribute(.kern, at: range.location) as? Int == 2)
      #expect(storage.string == draft)
    }
  }
#endif
