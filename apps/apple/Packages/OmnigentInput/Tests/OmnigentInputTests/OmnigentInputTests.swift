#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentInput

  private typealias Trans = InputTranslator

  nonisolated private final class CharacterlessKeyEvent: NSEvent {
    override var type: NSEvent.EventType { .keyDown }
    override var keyCode: UInt16 { 9 }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var isARepeat: Bool { false }
    override var characters: String? { nil }
    override var charactersIgnoringModifiers: String? { nil }
  }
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
  nonisolated private final class ScriptedInputContext: NSTextInputContext {
    var inputMethod: @MainActor () -> Void = {}
    override func handleEvent(_ event: NSEvent) -> Bool {
      let method = inputMethod
      MainActor.assumeIsolated { method() }
      return true
    }
  }

  @MainActor
  @Suite("Input translation and text composer")
  struct OmnigentInputTests {
    private func keyEvt(
      _ type: NSEvent.EventType = .keyDown, _ code: UInt16 = 0, _ chars: String = "",
      unmod: String? = nil, flags: NSEvent.ModifierFlags = [], rep: Bool = false
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: unmod ?? chars,
          isARepeat: rep, keyCode: code))
    }
    private func mouseEvt(_ type: NSEvent.EventType, clicks: Int = 1) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: clicks, pressure: 0))
    }

    @Test func keyboardPointerWheelAndCursors() throws {
      for (unit, ins): (UInt16, Bool) in [
        (0x0D, true), (0x20, true), (0xF900, true), (0x00, false), (0x7F, false), (0xF700, false),
      ] { #expect(Trans.insertsText(unit) == ins) }
      let all: NSEvent.ModifierFlags = [
        .capsLock, .shift, .control, .option, .command, .numericPad,
      ]
      let expM: InputModifiers = [
        .capsLock, .shift, .control, .alt, .command, .isKeyPad, .leftMouse, .rightMouse,
        .middleMouse,
      ]
      #expect(Trans.modifiers(all, pressedButtons: 0b111) == expM)
      #expect(Trans.modifiers([], pressedButtons: 0).isEmpty)
      #expect(Trans.modifiers([], pressedButtons: -1) == [.leftMouse, .rightMouse, .middleMouse])
      func kbd(
        _ type: NSEvent.EventType = .keyDown, _ code: UInt16 = 0, _ chars: String = "",
        unmod: String? = nil, flags: NSEvent.ModifierFlags = [], rep: Bool = false
      ) throws -> [NativeKeyInput] {
        Trans.keyInputs(for: try keyEvt(type, code, chars, unmod: unmod, flags: flags, rep: rep))
      }
      let (letter, chord) = (try kbd(.keyDown, 0, "a"), try kbd(.keyDown, 8, "c", flags: .command))
      let (ret, repKey) = (try kbd(.keyDown, 36, "\r"), try kbd(.keyDown, 0, "a", rep: true))
      let emoji = try kbd(.keyDown, 0, "\u{1F600}")
      #expect(letter.map(\.kind) == [.rawKeyDown, .char] && letter[0].character == 97)
      #expect(chord.map(\.kind) == [.rawKeyDown] && chord[0].modifiers.contains(.command))
      #expect(ret.map(\.kind) == [.rawKeyDown, .char] && ret[1].character == 0x0D)
      #expect(repKey[0].modifiers.contains(.isRepeat))
      #expect(emoji.dropFirst().map(\.character) == Array("\u{1F600}".utf16))
      let rel = try #require(try kbd(.keyUp, 12, "é", unmod: "e", flags: .option).first)
      #expect(rel.kind == .keyUp && rel.nativeKeyCode == 12 && rel.modifiers == [.alt])
      #expect(rel.character == Array("é".utf16).first && rel.unmodifiedCharacter == 101)
      let fDown = try kbd(.flagsChanged, 56, flags: .shift).map(\.kind)
      let fUp = try kbd(.flagsChanged, 56).map(\.kind)
      #expect(fDown == [.rawKeyDown] && fUp == [.keyUp])
      for (code, flag): (UInt16, NSEvent.ModifierFlags?) in [
        (56, .shift), (59, .control), (58, .option), (55, .command), (57, .capsLock), (0, nil),
      ] { #expect(Trans.modifierFlag(forKeyCode: code) == flag) }
      let noDown = Trans.keyInputs(for: CharacterlessKeyEvent())
      let wrongKey = Trans.keyInputs(for: try mouseEvt(.leftMouseDown))
      let wrongPtr = Trans.pointerInput(for: try keyEvt(), location: .zero)
      #expect(noDown == [NativeKeyInput(kind: .rawKeyDown, nativeKeyCode: 9)])
      #expect(wrongKey.isEmpty && wrongPtr == nil)
      let clicks: [(NSEvent.EventType, (PointerEventKind, PointerButton))] = [
        (.leftMouseDown, (.press, .left)), (.leftMouseUp, (.release, .left)),
        (.rightMouseDown, (.press, .right)), (.otherMouseUp, (.release, .middle)),
      ]
      for (evtType, exp) in clicks {
        let ptr = try #require(
          Trans.pointerInput(for: try mouseEvt(evtType, clicks: 0), location: .zero))
        #expect(ptr.kind == exp.0 && ptr.button == exp.1 && ptr.clickCount == 1)
      }
      let drags: [(NSEvent.EventType, InputModifiers)] = [
        (.leftMouseDragged, .leftMouse), (.rightMouseDragged, .rightMouse),
        (.otherMouseDragged, .middleMouse),
      ]
      for (idx, pair) in drags.enumerated() {
        let evt = try mouseEvt(pair.0)
        let ptr = Trans.pointerInput(for: evt, location: .zero)
        #expect(Trans.impliedButtons(evt) == (1 << idx) && ptr?.kind == .move)
        #expect(ptr?.modifiers.contains(pair.1) == true)
      }
      #expect(Trans.impliedButtons(try mouseEvt(.mouseMoved)) == 0)
      for (evtType, kind): (NSEvent.EventType, PointerEventKind) in [
        (.mouseEntered, .move), (.mouseExited, .leave),
      ] {
        let evt = try #require(
          unsafe NSEvent.enterExitEvent(
            with: evtType, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        #expect(Trans.pointerInput(for: evt, location: .zero)?.kind == kind)
      }
      func scroll(_ precise: Bool, _ dltX: Int32, _ dltY: Int32) throws -> PointerInput {
        let wheel = try #require(
          CGEvent(
            scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2,
            wheel1: dltY, wheel2: dltX, wheel3: 0))
        let evt = try #require(NSEvent(cgEvent: wheel))
        return try #require(Trans.pointerInput(for: evt, location: .zero))
      }
      let (line, pix) = (try scroll(false, 2, -3), try scroll(true, 0, 7))
      let ext = try scroll(false, .max, .min)
      #expect(line.kind == .wheel && line.deltaX == 2 * Trans.lineScrollPoints)
      #expect(line.deltaY == -3 * Trans.lineScrollPoints && pix.deltaY == 7)
      #expect(ext.deltaX.isFinite && ext.deltaY.isFinite)
      _ = NSApplication.shared
      let cursors: [(PageCursor, NSCursor)] = [
        (.pointer, .arrow), (.wait, .arrow), (.none, .arrow), (.help, .arrow),
        (.hand, .pointingHand), (.iBeam, .iBeam), (.crosshair, .crosshair),
        (.resizeLeftRight, .resizeLeftRight), (.resizeUpDown, .resizeUpDown),
        (.notAllowed, .operationNotAllowed), (.grab, .openHand), (.grabbing, .closedHand),
      ]
      #expect(cursors.count == PageCursor.allCases.count)
      for (cursor, expected) in cursors { #expect(cursor.nsCursor === expected, "\(cursor)") }
    }

    @Test func composerCallbacksLifecycleResendAndPayloads() throws {
      let nsf = NSNotFound
      func rng(_ loc: Int, _ len: Int = 0) -> NSRange { NSRange(location: loc, length: len) }
      let (none, rep) = (rng(nsf), rng(3, 1))
      let sink = RecordingSink()
      let cmp = TextInputComposer(sink: sink)
      func mark(_ text: Any, loc: Int = 1, rep: NSRange? = nil) {
        cmp.setMarkedText(text, selectedRange: rng(loc), replacementRange: rep ?? none)
      }
      func ins(_ text: Any, rep: NSRange? = nil) {
        cmp.insertText(text, replacementRange: rep ?? none)
      }
      func press(
        _ ops: [@MainActor () -> Void] = [], _ target: TextInputComposer = cmp, code: UInt16 = 0,
        withCtx: Bool = true
      ) throws -> [String] {
        sink.calls = []
        let ctx: NSTextInputContext? =
          withCtx
          ? {
            let input = ScriptedInputContext(client: NSTextView())
            input.inputMethod = { for act in ops { act() } }
            return input
          }() : nil
        target.keyDown(try keyEvt(.keyDown, code, "a"), context: ctx)
        return sink.calls
      }
      mark("ni", loc: 2)
      #expect(cmp.hasMarkedText && cmp.markedRange == rng(0, 2))
      ins("你")
      mark("x")
      cmp.unmarkText()
      mark("", loc: 0)
      cmp.keyDown(try keyEvt(.keyDown, 0, "a"), context: nil)
      let direct = [
        "compose ni 2 \(nsf)", "commit 你 \(nsf)", "compose x 1 \(nsf)", "finish false", "cancel",
        "key 0",
      ]
      #expect(!cmp.hasMarkedText && sink.calls == direct)
      let plain = try press([{ ins("a") }], code: 7) + (try press(code: 123))
      let multi = try press([{ ins("a") }, { ins("b", rep: rep) }])
      let pair = try press([{ ins("😀") }])
      #expect(plain + multi + pair == ["key 7", "key 123", "commit ab 3", "commit 😀 \(nsf)"])
      let upd = try press([{ mark("n") }, { mark("ni", rep: rep) }])
      let chain = try press([{ ins("한") }, { mark("ㄱ") }])
      let finish = try press([{ cmp.unmarkText() }, { ins("你") }])
      #expect(upd == ["compose ni 1 3"] && chain == ["commit 한 \(nsf)", "compose ㄱ 1 \(nsf)"])
      #expect(finish == ["commit 你 \(nsf)"] && !cmp.hasMarkedText)
      mark("ni")
      let resend = try press() + (try press(withCtx: false))
      let unmarked = try press([{ cmp.unmarkText() }])
      mark("n")
      let cancelled = try press([{ mark("") }])
      #expect(resend == ["compose ni 1 \(nsf)", "compose ni 1 \(nsf)"])
      #expect(unmarked == ["finish false"] && cancelled == ["cancel"])
      sink.calls = []
      mark(NSAttributedString(string: "ni", attributes: [.underlineStyle: 1]))
      ins(NSAttributedString(string: "你"), rep: rep)
      mark(42)
      #expect(!cmp.hasMarkedText && sink.calls == ["compose ni 1 \(nsf)", "commit 你 3", "cancel"])
      let detached = TextInputComposer()
      _ = try press(
        [{ detached.setMarkedText("😀", selectedRange: rng(1), replacementRange: none) }], detached)
      #expect(detached.markedRange == rng(0, 2))
      #expect(TextInputComposer.validAttributesForMarkedText.contains(.underlineStyle))
    }
  }
#endif
