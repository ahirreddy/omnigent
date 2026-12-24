#if os(macOS)
  import AppKit
  import Testing

  @testable import OmnigentInput

  /// A key event that produced no characters, which AppKit's factory methods can't build.
  nonisolated private final class CharacterlessKeyEvent: NSEvent {
    private let eventType: NSEvent.EventType
    init(_ eventType: NSEvent.EventType) {
      self.eventType = eventType
      super.init()
    }
    required init?(coder: NSCoder) { nil }
    override var type: NSEvent.EventType { eventType }
    override var keyCode: UInt16 { 9 }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var isARepeat: Bool { false }
    override var characters: String? { nil }
    override var charactersIgnoringModifiers: String? { nil }
  }

  /// Every kind of event the translator takes. Events are built by hand and never posted.
  @MainActor
  @Suite("Input translation")
  struct InputTranslatorTests {
    private func key(
      _ type: NSEvent.EventType, code: UInt16 = 0, characters: String = "",
      unmodified: String? = nil, flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters,
          charactersIgnoringModifiers: unmodified ?? characters, isARepeat: isRepeat,
          keyCode: code))
    }

    private func mouse(
      _ type: NSEvent.EventType, clicks: Int = 1, flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: clicks, pressure: 0))
    }

    private func scroll(precise: Bool, deltaX: Int32, deltaY: Int32) throws -> NSEvent {
      let wheel = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2,
          wheel1: deltaY, wheel2: deltaX, wheel3: 0))
      return try #require(NSEvent(cgEvent: wheel))
    }

    @Test(
      "Text is what isn't a function key or control character",
      arguments: [
        (UInt16(0x0D), true), (0x20, true), (0x41, true), (0xF6FF, true), (0xF900, true),
        (0xFFFF, true), (0x00, false), (0x09, false), (0x1F, false), (0x7F, false),
        (0xF700, false), (0xF8FF, false),
      ])
    func textUnits(unit: UInt16, inserts: Bool) {
      #expect(InputTranslator.insertsText(unit) == inserts)
    }

    @Test("Every modifier and held button maps; unknown button bits don't")
    func modifiers() {
      let all: NSEvent.ModifierFlags = [
        .capsLock, .shift, .control, .option, .command, .numericPad,
      ]
      #expect(
        InputTranslator.modifiers(all, pressedButtons: 0b111) == [
          .capsLock, .shift, .control, .alt, .command, .isKeyPad,
          .leftMouse, .rightMouse, .middleMouse,
        ])
      #expect(InputTranslator.modifiers([], pressedButtons: 0).isEmpty)
      #expect(InputTranslator.modifiers([], pressedButtons: 0b1000).isEmpty)
      #expect(
        InputTranslator.modifiers([], pressedButtons: -1)
          == [.leftMouse, .rightMouse, .middleMouse])
    }

    @Test(
      "Key downs translate letters, return, chords, function keys, repeats, and surrogate pairs")
    func keyDowns() throws {
      let letter = InputTranslator.keyInputs(for: try key(.keyDown, code: 0, characters: "a"))
      #expect(letter.map(\.kind) == [.rawKeyDown, .char])
      #expect(letter.allSatisfy { $0.nativeKeyCode == 0 && $0.character == 97 })

      let chord = InputTranslator.keyInputs(
        for: try key(.keyDown, code: 8, characters: "c", flags: .command))
      #expect(chord.map(\.kind) == [.rawKeyDown] && chord[0].modifiers.contains(.command))

      let fnKey = InputTranslator.keyInputs(
        for: try key(.keyDown, code: 123, characters: "\u{F702}"))
      #expect(fnKey.map(\.kind) == [.rawKeyDown])

      let cr = InputTranslator.keyInputs(for: try key(.keyDown, code: 36, characters: "\r"))
      #expect(cr.map(\.kind) == [.rawKeyDown, .char] && cr[1].character == 0x0D)

      let repeated = InputTranslator.keyInputs(
        for: try key(.keyDown, characters: "a", isRepeat: true))
      #expect(repeated.allSatisfy { $0.modifiers.contains(.isRepeat) })

      let emoji = InputTranslator.keyInputs(for: try key(.keyDown, characters: "\u{1F600}"))
      #expect(emoji.map(\.kind) == [.rawKeyDown, .char, .char])
      #expect(emoji.dropFirst().map(\.character) == Array("\u{1F600}".utf16))

      let empty = InputTranslator.keyInputs(for: try key(.keyDown))
      #expect(empty.map(\.kind) == [.rawKeyDown] && empty.first?.character == 0)

      let mixed = InputTranslator.keyInputs(
        for: try key(.keyDown, characters: "a", unmodified: ""))
      #expect(mixed.last?.unmodifiedCharacter == 97)
    }

    @Test("Key ups, modifier flagsChanged, and characterless keys map accurately")
    func keyUpsAndModifiers() throws {
      let released = InputTranslator.keyInputs(
        for: try key(.keyUp, code: 12, characters: "é", unmodified: "e", flags: .option))
      #expect(released.map(\.kind) == [.keyUp] && released.first?.nativeKeyCode == 12)
      #expect(released.first?.character == Array("é".utf16).first)
      #expect(released.first?.unmodifiedCharacter == Array("e".utf16).first)
      #expect(released.first?.modifiers == [.alt])
      #expect(InputTranslator.keyInputs(for: try key(.keyUp)).first?.character == 0)

      #expect(
        InputTranslator.keyInputs(for: try key(.flagsChanged, code: 56, flags: .shift)).map(\.kind)
          == [.rawKeyDown])
      #expect(
        InputTranslator.keyInputs(for: try key(.flagsChanged, code: 56)).map(\.kind) == [.keyUp])
      #expect(InputTranslator.keyInputs(for: try key(.flagsChanged, code: 0)).isEmpty)

      let table: [(UInt16, NSEvent.ModifierFlags)] = [
        (56, .shift), (60, .shift), (59, .control), (62, .control), (58, .option), (61, .option),
        (55, .command), (54, .command), (57, .capsLock),
      ]
      for (code, flag) in table {
        #expect(InputTranslator.modifierFlag(forKeyCode: code) == flag)
      }
      #expect(InputTranslator.modifierFlag(forKeyCode: 0) == nil)
      #expect(InputTranslator.modifierFlag(forKeyCode: .max) == nil)

      #expect(
        InputTranslator.keyInputs(for: CharacterlessKeyEvent(.keyDown))
          == [NativeKeyInput(kind: .rawKeyDown, nativeKeyCode: 9)])
      #expect(
        InputTranslator.keyInputs(for: CharacterlessKeyEvent(.keyUp))
          == [NativeKeyInput(kind: .keyUp, nativeKeyCode: 9)])
    }

    @Test("Pointer events map buttons, drags, enter/exit, wheels, and reject wrong event kinds")
    func pointerAndWheelEvents() throws {
      #expect(InputTranslator.keyInputs(for: try mouse(.leftMouseDown)).isEmpty)
      #expect(InputTranslator.pointerInput(for: try key(.keyDown), location: .zero) == nil)

      // swiftlint:disable:next large_tuple
      let buttons: [(NSEvent.EventType, PointerEventKind, PointerButton)] = [
        (.leftMouseDown, .press, .left), (.leftMouseUp, .release, .left),
        (.rightMouseDown, .press, .right), (.rightMouseUp, .release, .right),
        (.otherMouseDown, .press, .middle), (.otherMouseUp, .release, .middle),
      ]
      for (type, kind, button) in buttons {
        let input = try #require(
          InputTranslator.pointerInput(for: try mouse(type, clicks: 0), location: .zero))
        #expect(input.kind == kind && input.button == button && input.clickCount == 1)
      }
      let triple = InputTranslator.pointerInput(
        for: try mouse(.leftMouseDown, clicks: 3), location: CGPoint(x: -1, y: CGFloat.nan))
      #expect(triple?.clickCount == 3 && triple?.location.x == -1)

      // swiftlint:disable:next large_tuple
      let drags: [(NSEvent.EventType, Int, InputModifiers)] = [
        (.leftMouseDragged, 1, .leftMouse), (.rightMouseDragged, 2, .rightMouse),
        (.otherMouseDragged, 4, .middleMouse),
      ]
      for (type, bit, held) in drags {
        let event = try mouse(type)
        #expect(InputTranslator.impliedButtons(event) == bit)
        let input = InputTranslator.pointerInput(for: event, location: .zero)
        #expect(input?.kind == .move && input?.modifiers.contains(held) == true)
      }
      #expect(
        InputTranslator.pointerInput(for: try mouse(.mouseMoved), location: .zero)?.kind == .move)
      #expect(InputTranslator.impliedButtons(try mouse(.mouseMoved)) == 0)
      #expect(InputTranslator.impliedButtons(try mouse(.leftMouseUp)) == 0)
      #expect(InputTranslator.impliedButtons(try mouse(.rightMouseDown)) == 2)
      #expect(InputTranslator.impliedButtons(try mouse(.otherMouseDown)) == 4)

      func enterExit(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(
          unsafe NSEvent.enterExitEvent(
            with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
      }
      #expect(
        InputTranslator.pointerInput(for: try enterExit(.mouseEntered), location: .zero)?.kind
          == .move)
      #expect(
        InputTranslator.pointerInput(for: try enterExit(.mouseExited), location: .zero)?.kind
          == .leave)

      let line = try #require(
        InputTranslator.pointerInput(
          for: try scroll(precise: false, deltaX: 2, deltaY: -3), location: .zero))
      #expect(line.kind == .wheel && line.deltaX == 2 * InputTranslator.lineScrollPoints)
      #expect(line.deltaY == -3 * InputTranslator.lineScrollPoints)

      let pixel = try #require(
        InputTranslator.pointerInput(
          for: try scroll(precise: true, deltaX: 0, deltaY: 7), location: .zero))
      #expect(pixel.deltaY == 7)

      let extreme = try #require(
        InputTranslator.pointerInput(
          for: try scroll(precise: false, deltaX: .max, deltaY: .min), location: .zero))
      #expect(extreme.deltaX.isFinite && extreme.deltaY.isFinite)
    }

    @Test("Every page cursor maps to its expected system cursor")
    func cursors() {
      _ = NSApplication.shared
      let table: [(PageCursor, NSCursor)] = [
        (.pointer, .arrow), (.wait, .arrow), (.none, .arrow), (.help, .arrow),
        (.hand, .pointingHand), (.iBeam, .iBeam), (.crosshair, .crosshair),
        (.resizeLeftRight, .resizeLeftRight), (.resizeUpDown, .resizeUpDown),
        (.notAllowed, .operationNotAllowed), (.grab, .openHand), (.grabbing, .closedHand),
      ]
      #expect(table.count == PageCursor.allCases.count)
      for (cursor, expected) in table {
        let matches = cursor.nsCursor === expected
        #expect(matches, "\(cursor)")
      }
      let handIsNotArrow = PageCursor.hand.nsCursor !== PageCursor.pointer.nsCursor
      #expect(handIsNotArrow)
    }
  }
#endif
