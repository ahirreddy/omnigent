#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentInput

  /// Records what the composer sends, including replacement and selection ranges.
  private final class RecordingSink: TextInputSink {
    var calls: [String] = []

    func forwardKeyEvent(_ event: NSEvent) { calls.append("key \(event.keyCode)") }
    func commitText(_ text: String, replacementRange: NSRange) {
      calls.append("commit \(text) \(replacementRange.location)")
    }
    func setComposition(_ text: String, selectedRange: NSRange, replacementRange: NSRange) {
      calls.append("compose \(text) \(selectedRange.location) \(replacementRange.location)")
    }
    func finishComposing(keepSelection: Bool) { calls.append("finish \(keepSelection)") }
    func cancelComposition() { calls.append("cancel") }
  }

  /// An input context whose "input method" is the test so every IME path runs deterministically.
  nonisolated private final class ScriptedInputContext: NSTextInputContext {
    var inputMethod: @MainActor () -> Void = {}

    override func handleEvent(_ event: NSEvent) -> Bool {
      let inputMethod = inputMethod
      MainActor.assumeIsolated { inputMethod() }
      return true
    }
  }

  @MainActor
  @Suite("Text input composer")
  struct TextInputComposerTests {
    private let nowhere = NSRange(location: NSNotFound, length: 0)
    private let replaced = NSRange(location: 3, length: 1)
    private let caret = NSRange(location: 1, length: 0)

    private func keyDown(code: UInt16 = 0) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false,
          keyCode: code))
    }

    private func context(_ inputMethod: @escaping @MainActor () -> Void) -> ScriptedInputContext {
      let context = ScriptedInputContext(client: NSTextView())
      context.inputMethod = inputMethod
      return context
    }

    /// A composer already holding marked text "ni", with prior sink calls cleared.
    private func composing() -> (TextInputComposer, RecordingSink) {
      let sink = RecordingSink()
      let composer = TextInputComposer(sink: sink)
      composer.setMarkedText("ni", selectedRange: caret, replacementRange: nowhere)
      sink.calls = []
      return (composer, sink)
    }

    @Test("Callbacks outside keyDown go directly to the sink and nil context forwards plain keys")
    func directCallbacksAndNilContext() throws {
      let sink = RecordingSink()
      let composer = TextInputComposer(sink: sink)
      composer.setMarkedText(
        "ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: nowhere)
      #expect(composer.hasMarkedText && composer.markedRange == NSRange(location: 0, length: 2))
      composer.insertText("你", replacementRange: nowhere)
      #expect(!composer.hasMarkedText)
      composer.setMarkedText("x", selectedRange: caret, replacementRange: nowhere)
      composer.unmarkText()
      composer.setMarkedText(
        "", selectedRange: NSRange(location: 0, length: 0), replacementRange: nowhere)
      composer.keyDown(try keyDown(code: 0), context: nil)
      #expect(
        sink.calls == [
          "compose ni 2 \(NSNotFound)", "commit 你 \(NSNotFound)",
          "compose x 1 \(NSNotFound)", "finish false", "cancel", "key 0",
        ])
    }

    @Test("Plain keys forward; multi-unit and surrogate-pair inserts commit once")
    func plainKeysAndMultiUnitCommits() throws {
      let sink = RecordingSink()
      let composer = TextInputComposer(sink: sink)
      composer.keyDown(
        try keyDown(code: 7),
        context: context { composer.insertText("a", replacementRange: nowhere) })
      composer.keyDown(try keyDown(code: 123), context: context {})
      composer.keyDown(
        try keyDown(),
        context: context {
          composer.insertText("a", replacementRange: nowhere)
          composer.insertText("b", replacementRange: replaced)
        })
      composer.keyDown(
        try keyDown(),
        context: context { composer.insertText("😀", replacementRange: nowhere) })
      #expect(sink.calls == ["key 7", "key 123", "commit ab 3", "commit 😀 \(NSNotFound)"])
    }

    @Test("Starting, committing, and chaining compositions flush once when keyDown finishes")
    func compositionLifecycleAndChaining() throws {
      let sink = RecordingSink()
      let composer = TextInputComposer(sink: sink)
      composer.keyDown(
        try keyDown(),
        context: context {
          composer.setMarkedText("n", selectedRange: caret, replacementRange: nowhere)
          #expect(sink.calls.isEmpty)
          composer.setMarkedText("ni", selectedRange: caret, replacementRange: replaced)
        })
      #expect(sink.calls == ["compose ni 1 3"] && composer.markedText == "ni")

      sink.calls = []
      composer.keyDown(
        try keyDown(),
        context: context {
          composer.insertText("한", replacementRange: nowhere)
          composer.setMarkedText("ㄱ", selectedRange: caret, replacementRange: nowhere)
        })
      #expect(sink.calls == ["commit 한 \(NSNotFound)", "compose ㄱ 1 \(NSNotFound)"])
      #expect(composer.hasMarkedText && composer.markedRange == NSRange(location: 0, length: 1))

      sink.calls = []
      composer.keyDown(
        try keyDown(),
        context: context {
          composer.unmarkText()
          composer.insertText("你", replacementRange: nowhere)
        })
      #expect(sink.calls == ["commit 你 \(NSNotFound)"] && !composer.hasMarkedText)
    }

    @Test("Unmarking finishes, emptying cancels without carryover, and untouched keys resend")
    func unmarkCancelAndResend() throws {
      let (composer, sink) = composing()
      composer.keyDown(try keyDown(), context: context { composer.unmarkText() })
      #expect(sink.calls == ["finish false"] && composer.markedRange.location == NSNotFound)

      composer.setMarkedText("n", selectedRange: caret, replacementRange: nowhere)
      sink.calls = []
      composer.keyDown(
        try keyDown(),
        context: context {
          composer.setMarkedText("", selectedRange: caret, replacementRange: nowhere)
        })
      #expect(sink.calls == ["cancel"])

      let (idleComposing, resendSink) = composing()
      idleComposing.keyDown(try keyDown(), context: context {})
      idleComposing.keyDown(try keyDown(), context: nil)
      #expect(
        resendSink.calls == ["compose ni 1 \(NSNotFound)", "compose ni 1 \(NSNotFound)"])

      let (ending, endingSink) = composing()
      ending.keyDown(
        try keyDown(),
        context: context { ending.insertText("你", replacementRange: nowhere) })
      #expect(endingSink.calls == ["commit 你 \(NSNotFound)"] && !ending.hasMarkedText)
    }

    @Test("No sink, attributed or non-string payloads, and UTF-16 marked ranges work cleanly")
    func edgePayloadsAndRanges() throws {
      let detached = TextInputComposer()
      #expect(detached.markedRange == nowhere)
      detached.keyDown(
        try keyDown(),
        context: context {
          detached.setMarkedText("😀", selectedRange: caret, replacementRange: nowhere)
        })
      #expect(detached.markedRange == NSRange(location: 0, length: 2))
      #expect(TextInputComposer.validAttributesForMarkedText.contains(.underlineStyle))
      detached.unmarkText()
      detached.insertText("x", replacementRange: nowhere)
      detached.setMarkedText("", selectedRange: caret, replacementRange: nowhere)
      #expect(!detached.hasMarkedText)

      let sink = RecordingSink()
      let composer = TextInputComposer(sink: sink)
      composer.setMarkedText(
        NSAttributedString(string: "ni", attributes: [.underlineStyle: 1]),
        selectedRange: caret, replacementRange: nowhere)
      composer.insertText(NSAttributedString(string: "你"), replacementRange: replaced)
      composer.setMarkedText(42, selectedRange: caret, replacementRange: nowhere)
      #expect(!composer.hasMarkedText)
      #expect(sink.calls == ["compose ni 1 \(NSNotFound)", "commit 你 3", "cancel"])
    }
  }
#endif
