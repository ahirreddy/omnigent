#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentInput

  private typealias Trans = InputTranslator
  private typealias Evt = NSEvent
  nonisolated private final class CharacterlessKeyEvent: Evt {
    override var type: Evt.EventType { .keyDown }
    override var keyCode: UInt16 { 9 }
    override var modifierFlags: Evt.ModifierFlags { [] }
    override var isARepeat: Bool { false }
    override var characters: String? { nil }
    override var charactersIgnoringModifiers: String? { nil }
  }
  private final class RecordingSink: TextInputSink {
    var calls: [String] = []
    func forwardKeyEvent(_ event: Evt) { calls.append("key \(event.keyCode)") }
    func commitText(_ text: String, replacementRange rep: NSRange) {
      calls.append("commit \(text) \(rep.location)")
    }
    func setComposition(_ text: String, selectedRange sel: NSRange, replacementRange rep: NSRange) {
      calls.append("compose \(text) \(sel.location) \(rep.location)")
    }
    func finishComposing(keepSelection: Bool) { calls.append("finish \(keepSelection)") }
    func cancelComposition() { calls.append("cancel") }
  }
  nonisolated private final class ScriptedInputContext: NSTextInputContext {
    var inputMethod: @MainActor () -> Void = {}
    override func handleEvent(_ event: Evt) -> Bool {
      let act = inputMethod
      MainActor.assumeIsolated { act() }
      return true
    }
  }
  @MainActor @Suite struct OmnigentInputTests {
    private func keyEvt(
      _ type: Evt.EventType = .keyDown, _ code: UInt16 = 0, _ chars: String = "",
      flags: Evt.ModifierFlags = [], extra: (String?, Bool) = (nil, false)
    ) throws -> Evt {
      try #require(
        Evt.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: extra.0 ?? chars,
          isARepeat: extra.1, keyCode: code))
    }
    private func mouseEvt(_ type: Evt.EventType, clicks: Int = 1) throws -> Evt {
      try #require(
        Evt.mouseEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: clicks, pressure: 0))
    }
    private func ptr(_ evt: Evt) -> PointerInput? { Trans.pointerInput(for: evt, location: .zero) }
    @Test func keyboardPointerWheelAndCursors() throws {
      func kbd(
        _ type: Evt.EventType = .keyDown, _ code: UInt16 = 0, _ chars: String = "",
        flags: Evt.ModifierFlags = [], extra: (String?, Bool) = (nil, false)
      ) throws -> [NativeKeyInput] {
        Trans.keyInputs(for: try keyEvt(type, code, chars, flags: flags, extra: extra))
      }
      func scroll(_ precise: Bool, _ dltX: Int32, _ dltY: Int32) throws -> PointerInput {
        let wheel = try #require(
          CGEvent(
            scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2,
            wheel1: dltY, wheel2: dltX, wheel3: 0))
        let event = try #require(Evt(cgEvent: wheel))
        return try #require(ptr(event))
      }
      let all: Evt.ModifierFlags = [.capsLock, .shift, .control, .option, .command, .numericPad]
      let expM: InputModifiers = [
        .capsLock, .shift, .control, .alt, .command, .isKeyPad, .leftMouse, .rightMouse,
        .middleMouse,
      ]
      let letter = try kbd(.keyDown, 0, "a")
      let chord = try kbd(.keyDown, 8, "c", flags: .command)
      let ret = try kbd(.keyDown, 36, "\r")
      let repKey = try kbd(.keyDown, 0, "a", extra: (nil, true))
      let emoji = try kbd(.keyDown, 0, "\u{1F600}")
      let rel = try #require(try kbd(.keyUp, 12, "é", flags: .option, extra: ("e", false)).first)
      let fDown = try kbd(.flagsChanged, 56, flags: .shift).map(\.kind)
      let fUp = try kbd(.flagsChanged, 56).map(\.kind)
      let (line, pix, ext) = (
        try scroll(false, 2, -3), try scroll(true, 0, 7), try scroll(false, .max, .min)
      )
      _ = NSApplication.shared
      let cursors: [(PageCursor, NSCursor)] = [
        (.pointer, .arrow), (.wait, .arrow), (.none, .arrow), (.help, .arrow),
        (.hand, .pointingHand), (.iBeam, .iBeam), (.crosshair, .crosshair),
        (.resizeLeftRight, .resizeLeftRight), (.resizeUpDown, .resizeUpDown),
        (.notAllowed, .operationNotAllowed), (.grab, .openHand), (.grabbing, .closedHand),
      ]
      let flags: [(UInt16, Evt.ModifierFlags?)] = [
        (56, .shift), (59, .control), (58, .option), (55, .command), (57, .capsLock), (0, nil),
      ]
      let ins: [(UInt16, Bool)] = [
        (0x0D, true), (0x20, true), (0xF900, true), (0x00, false), (0x7F, false), (0xF700, false),
      ]
      #expect(
        ins.allSatisfy { Trans.insertsText($0.0) == $0.1 }
          && Trans.modifiers(all, pressedButtons: 0b111) == expM
          && Trans.modifiers([], pressedButtons: 0).isEmpty
          && Trans.modifiers([], pressedButtons: -1) == [.leftMouse, .rightMouse, .middleMouse]
          && letter.map(\.kind) == [.rawKeyDown, .char] && letter[0].character == 97
          && chord.map(\.kind) == [.rawKeyDown] && chord[0].modifiers.contains(.command)
          && ret.map(\.kind) == [.rawKeyDown, .char] && ret[1].character == 0x0D
          && repKey[0].modifiers.contains(.isRepeat)
          && emoji.dropFirst().map(\.character) == Array("\u{1F600}".utf16)
          && rel.kind == .keyUp && rel.nativeKeyCode == 12 && rel.modifiers == [.alt]
          && rel.character == Array("é".utf16).first && rel.unmodifiedCharacter == 101
          && fDown == [.rawKeyDown] && fUp == [.keyUp]
          && flags.allSatisfy { Trans.modifierFlag(forKeyCode: $0.0) == $0.1 }
          && Trans.keyInputs(for: CharacterlessKeyEvent()) == [
            .init(kind: .rawKeyDown, nativeKeyCode: 9)
          ]
          && line.kind == .wheel && line.deltaX == 2 * Trans.lineScrollPoints && pix.deltaY == 7
          && line.deltaY == -3 * Trans.lineScrollPoints && ext.deltaX.isFinite
          && ext.deltaY.isFinite
          && cursors.count == PageCursor.allCases.count
          && cursors.allSatisfy { $0.0.nsCursor === $0.1 })
      #expect(try Trans.keyInputs(for: mouseEvt(.leftMouseDown)).isEmpty)
      #expect(try ptr(keyEvt()) == nil)
      #expect(try Trans.impliedButtons(mouseEvt(.mouseMoved)) == 0)
      for (evtType, kind, btn) in [
        (Evt.EventType.leftMouseDown, PointerEventKind.press, PointerButton.left),
        (.leftMouseUp, .release, .left), (.rightMouseDown, .press, .right),
        (.otherMouseUp, .release, .middle),
      ] {
        let inp = try #require(ptr(try mouseEvt(evtType, clicks: 0)))
        #expect(inp.kind == kind && inp.button == btn && inp.clickCount == 1)
      }
      for (idx, evtType, mod) in [
        (0, Evt.EventType.leftMouseDragged, InputModifiers.leftMouse),
        (1, .rightMouseDragged, .rightMouse), (2, .otherMouseDragged, .middleMouse),
      ] {
        let evt = try mouseEvt(evtType)
        let inp = ptr(evt)
        #expect(
          Trans.impliedButtons(evt) == (1 << idx) && inp?.kind == .move
            && inp?.modifiers.contains(mod) == true)
      }
      for (evtType, kind) in [
        (Evt.EventType.mouseEntered, PointerEventKind.move), (.mouseExited, .leave),
      ] {
        let evt = try #require(
          unsafe Evt.enterExitEvent(
            with: evtType, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        #expect(ptr(evt)?.kind == kind)
      }
    }
    @Test func composerCallbacksLifecycleResendAndPayloads() throws {
      let nsf = NSNotFound
      func rng(_ loc: Int, _ len: Int = 0) -> NSRange { NSRange(location: loc, length: len) }
      let (none, rep, sink) = (rng(nsf), rng(3, 1), RecordingSink())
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
        var ctx: NSTextInputContext?
        if withCtx {
          let input = ScriptedInputContext(client: NSTextView())
          input.inputMethod = { for act in ops { act() } }
          ctx = input
        }
        target.keyDown(try keyEvt(.keyDown, code, "a"), context: ctx)
        return sink.calls
      }
      mark("ni", loc: 2)
      let hadMark = cmp.hasMarkedText && cmp.markedRange == rng(0, 2)
      ins("你")
      mark("x")
      cmp.unmarkText()
      mark("", loc: 0)
      cmp.keyDown(try keyEvt(.keyDown, 0, "a"), context: nil)
      let direct = [
        "compose ni 2 \(nsf)", "commit 你 \(nsf)", "compose x 1 \(nsf)", "finish false", "cancel",
        "key 0",
      ]
      #expect(hadMark && !cmp.hasMarkedText && sink.calls == direct)
      for (ops, code, exp) in [
        ([{ ins("a") }] as [@MainActor () -> Void], UInt16(7), ["key 7"]), ([], 123, ["key 123"]),
        ([{ ins("a") }, { ins("b", rep: rep) }], 0, ["commit ab 3"]),
        ([{ ins("😀") }], 0, ["commit 😀 \(nsf)"]),
        ([{ mark("n") }, { mark("ni", rep: rep) }], 0, ["compose ni 1 3"]),
        ([{ ins("한") }, { mark("ㄱ") }], 0, ["commit 한 \(nsf)", "compose ㄱ 1 \(nsf)"]),
        ([{ cmp.unmarkText() }, { ins("你") }], 0, ["commit 你 \(nsf)"]),
      ] { #expect(try press(ops, code: code) == exp) }
      let noMarkAfter = !cmp.hasMarkedText
      mark("ni")
      let resend = try press() + press(withCtx: false)
      let unmarked = try press([{ cmp.unmarkText() }])
      mark("n")
      let cancelled = try press([{ mark("") }])
      sink.calls = []
      mark(NSAttributedString(string: "ni", attributes: [.underlineStyle: 1]))
      ins(NSAttributedString(string: "你"), rep: rep)
      mark(42)
      let detached = TextInputComposer()
      _ = try press(
        [{ detached.setMarkedText("😀", selectedRange: rng(1), replacementRange: none) }], detached)
      #expect(
        noMarkAfter && resend == ["compose ni 1 \(nsf)", "compose ni 1 \(nsf)"]
          && unmarked == ["finish false"] && cancelled == ["cancel"] && !cmp.hasMarkedText
          && sink.calls == ["compose ni 1 \(nsf)", "commit 你 3", "cancel"]
          && detached.markedRange == rng(0, 2)
          && TextInputComposer.validAttributesForMarkedText.contains(.underlineStyle))
    }
  }
#endif
