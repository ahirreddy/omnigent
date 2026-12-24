#if os(macOS)
  import AppKit
  import Foundation
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import Testing

  @testable import OmnigentTerminalUI

  @Suite("Surface in a never-shown window", .serialized)
  struct OffscreenSurfaceTests {
    @Test("buffers output arriving before first size, supports queue peeking, and enforces hold limit")
    func preSizeOutputAndQueue() async throws {
      let held = try TerminalSurfaceController(connection: EchoTerminalConnection())
      held.render(.resetScreen)
      held.render(.bytes(Array("\u{1b}[H\u{1b}[2Jseeded screen\r\n".utf8)))
      #expect(held.gridSize == nil && !held.visibleText().contains("seeded screen"))
      held.resize(points: CGSize(width: 640, height: 360), scale: 2)
      #expect(await eventually { held.visibleText().contains("seeded screen") })

      let connection = EchoTerminalConnection(prompt: "ready")
      let queued = try TerminalSurfaceController(connection: connection)
      queued.render(.resetScreen)
      queued.render(.bytes(Array("\u{1b}[18;1H❯ queued input\r\nctrl+x ctrl+s to send now".utf8)))
      #expect(queued.styledScreenTail() == nil)
      let screen = try #require(queued.styledScreenTailForQueue())
      #expect(screen.contains("queued input") && connection.sizes.isEmpty)
      queued.resize(points: CGSize(width: 960, height: 640), scale: 2)
      let grid = try #require(queued.gridSize)
      #expect(queued.styledScreenTailForQueue() == queued.styledScreenTail() && connection.sizes == [grid])
      connection.simulateDrop()
      #expect(queued.styledScreenTailForQueue() == nil)

      let bounded = try TerminalSurfaceController(connection: EchoTerminalConnection())
      bounded.heldOutputLimit = 16
      bounded.render(.bytes(Array("held".utf8)))
      #expect(bounded.visibleText().isEmpty)
      bounded.render(.bytes(Array(" then parsed past the limit".utf8)))
      #expect(bounded.visibleText().contains("held then parsed past the limit"))
    }

    @Test("tracks connection state transitions, read-only drops, odd sizes, and live config updates")
    func stateTransitionsSizesAndConfigUpdates() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      surface.connection.simulateDrop()
      #expect(await eventually { !controller.state.acceptsInput })
      surface.connection.simulateFailure(TerminalFailure(message: "nope"))
      #expect(await eventually { controller.state == .failed(TerminalFailure(message: "nope")) })
      surface.connection.simulateExit()
      #expect(await eventually { controller.visibleText().contains("process exited") })
      surface.connection.start()
      #expect(await eventually { controller.state == .attached(readOnly: false) })

      let readOnly = try NeverShownSurface(
        connection: EchoTerminalConnection(prompt: "$ ", banner: "ready", readOnly: true))
      #expect(await readOnly.ready())
      readOnly.controller.type("x")
      #expect(await eventually { readOnly.connection.received == [0x78] })
      #expect(!readOnly.controller.visibleText().contains("x\n$"))

      let before = controller.gridSize
      for (points, scale): (CGSize, CGFloat) in [
        (.zero, 2), (CGSize(width: -5, height: 10), 2), (CGSize(width: CGFloat.nan, height: 10), 2),
        (CGSize(width: 100, height: 100), 0), (CGSize(width: -480, height: -240), -2),
      ] {
        controller.resize(points: points, scale: scale)
        #expect(controller.gridSize == before)
      }
      controller.resize(points: CGSize(width: 1, height: 1), scale: 1)
      #expect(await surface.survives(Array("wrap".utf8), marker: "x"))
      controller.resize(points: CGSize(width: 480, height: 240), scale: 2)
      #expect(await surface.survives([], marker: "back"))

      let runtime = controller.runtime
      let original = runtime.appearance
      var edited = original
      edited.customConfig = "font-size = 12"
      try runtime.update(appearance: edited)
      let small = try #require(controller.gridSize)
      edited.customConfig = "font-size = 24"
      try runtime.update(appearance: edited)
      #expect(
        await eventually {
          guard let large = controller.gridSize else { return false }
          return large.columns < small.columns && large.rows < small.rows
            && surface.connection.sizes.last == large
        })
      try runtime.update(appearance: original)
    }
  }

  @Suite("Terminal commands on a never-shown surface", .serialized)
  struct OffscreenCommandTests {
    @Test("search finds matches, seeds from selection, navigates, and clears; unknown actions fail")
    func searchAndUnknownActions() async throws {
      let surface = try NeverShownSurface()
      let controller = surface.controller
      #expect(await surface.ready())
      for bad in ["", "nonsense", "\u{0}", "::::"] {
        #expect(!controller.perform(bad))
      }

      controller.feed(Array("needle one\r\nneedle two\r\nneedle three\r\n".utf8))
      controller.startSearch()
      controller.updateSearch("needle")
      #expect(await eventually { controller.search?.total == 3 })
      controller.searchNext()
      #expect(await eventually { controller.search?.selected != nil })
      controller.searchNext(backwards: true)
      controller.endSearch()
      #expect(await eventually { controller.search == nil })

      controller.selectAll()
      #expect(await eventually { controller.hasSelection })
      controller.startSearch()
      #expect(await eventually { controller.search?.needle.contains("needle") == true })
      controller.endSearch()
    }

    @Test("remote clipboard write asks or blocks according to policy and clears errors")
    func remoteClipboard() throws {
      let controller = try NeverShownSurface().controller
      try #require(TerminalClipboardPolicy.current(UserDefaults.standard) == .ask)
      controller.render(.clipboardWrite(""))
      let first = controller.pendingClipboard?.id
      controller.render(.clipboardWrite("\u{0}\n👩‍👩‍👧‍👦"))
      #expect(controller.pendingClipboard?.text == "\u{0}\n👩‍👩‍👧‍👦" && controller.pendingClipboard?.id != first)
      controller.declinePendingClipboard()
      #expect(controller.pendingClipboard == nil)
      controller.remoteCopied("x", policy: .block)
      #expect(controller.pendingClipboard == nil && controller.lastError != nil)
      controller.clearError()
      #expect(controller.lastError == nil)
    }
  }

  private struct Chord {
    let characters: String
    let keyCode: UInt16
    let flags: NSEvent.ModifierFlags

    init(_ characters: String, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = .command) {
      self.characters = characters
      self.keyCode = keyCode
      self.flags = flags
    }

    func event() throws -> NSEvent {
      try Events.key(characters: characters, keyCode: keyCode, flags: flags)
    }
  }

  enum Events {
    static func key(
      _ type: NSEvent.EventType = .keyDown, characters: String = "a", keyCode: UInt16 = 0,
      flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
    }

    static func mouse(
      _ type: NSEvent.EventType, at location: CGPoint = CGPoint(x: 5, y: 5),
      flags: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
      try #require(
        NSEvent.mouseEvent(
          with: type, location: location, modifierFlags: flags, timestamp: 0, windowNumber: 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    static func flags(keyCode: UInt16, flags: CGEventFlags) throws -> NSEvent {
      let event = try #require(
        CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true))
      event.type = .flagsChanged
      event.flags = flags
      return try #require(NSEvent(cgEvent: event))
    }

    static func scroll(_ deltaY: Int32, _ deltaX: Int32 = 0) throws -> NSEvent {
      let event = try #require(
        CGEvent(
          scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: deltaY,
          wheel2: deltaX, wheel3: 0))
      return try #require(NSEvent(cgEvent: event))
    }
  }

  @Suite("Surface keyboard and mouse input, offscreen", .serialized)
  struct SurfaceInputTests {
    @Test("encodes typed, function, and control keys, and maps modifier flags")
    func keyboardInputAndMapping() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      surface.view.keyDown(with: try Events.key())
      #expect(await eventually { surface.connection.received == [0x61] })
      surface.view.keyUp(with: try Events.key(.keyUp))
      #expect(surface.connection.received == [0x61])

      let upArrow = String(UnicodeScalar(0xF700 as UInt32).map(Character.init) ?? " ")
      surface.view.keyDown(with: try Events.key(characters: upArrow, keyCode: 0x7E))
      #expect(await eventually { surface.connection.received.suffix(3) == Array("\u{1b}[A".utf8) })
      surface.view.keyDown(with: try Events.key(characters: "\u{3}", keyCode: 8, flags: .control))
      #expect(await eventually { surface.connection.received.last == 0x03 })

      #expect(ghosttyMods([]).rawValue == GHOSTTY_MODS_NONE.rawValue)
      let flags: NSEvent.ModifierFlags = [.shift, .control, .option, .command, .capsLock]
      let key = unsafe try Events.key(flags: flags).ghosttyKeyEvent(GHOSTTY_ACTION_PRESS)
      let mods = unsafe key.mods
      #expect(mods.rawValue != 0)
      let pua = String(UnicodeScalar(0xF8FF as UInt32).map(Character.init) ?? " ")
      #expect(try Events.key(characters: pua).ghosttyCharacters == nil)
    }

    @Test("runs Ghostty bindings when focused while letting app menu shortcuts pass through")
    func keyEquivalentsAndMenuShortcuts() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      let selectAll = try Events.key(characters: "a", keyCode: 0, flags: .command)
      #expect(!surface.view.performKeyEquivalent(with: selectAll))
      #expect(surface.window.makeFirstResponder(surface.view))
      #expect(surface.view.performKeyEquivalent(with: selectAll))
      #expect(await eventually { surface.controller.hasSelection })

      let appChords = try [
        Chord("q", 12), Chord("n", 45), Chord("t", 17), Chord("w", 13), Chord("k", 40),
        Chord(",", 43), Chord("n", 45, [.command, .shift]), Chord("f", 3, [.command, .shift]),
      ].map { try $0.event() }
      for chord in appChords {
        #expect(!surface.view.performKeyEquivalent(with: chord), "\(chord)")
      }
      let terminalChords = try [
        Chord("c", 8), Chord("v", 9), Chord("a", 0), Chord("f", 3), Chord("g", 5),
        Chord("=", 24), Chord("-", 27), Chord("0", 29),
      ].map { try $0.event() }
      for chord in terminalChords {
        #expect(surface.view.isBinding(chord), "\(chord)")
      }
    }

    @Test("IME insertText and marked text preview, report ranges, and clear safely")
    func imeTextInput() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      let view = surface.view
      let none = NSRange(location: NSNotFound, length: 0)
      let range = NSRange(location: 0, length: 1)

      view.insertText("a", replacementRange: none)
      view.insertText(NSAttributedString(string: "b"), replacementRange: none)
      view.insertText(7, replacementRange: none)
      #expect(await eventually { surface.connection.received == Array("ab".utf8) })

      #expect(!view.hasMarkedText() && view.markedRange().location == NSNotFound)
      view.setMarkedText("かな", selectedRange: range, replacementRange: none)
      #expect(view.hasMarkedText() && view.markedRange() == NSRange(location: 0, length: 2))
      view.setMarkedText(7, selectedRange: range, replacementRange: none)
      #expect(view.markedText.string == "かな")
      let rect = unsafe view.firstRect(forCharacterRange: range, actualRange: nil)
      #expect(rect.height >= 1)
      view.unmarkText()
      #expect(!view.hasMarkedText() && view.selectedRange().location == NSNotFound)
    }

    @Test("reports mouse buttons in SGR mode and survives out-of-bounds, NaN, and extreme scroll")
    func mouseReportingAndBoundaries() async throws {
      let surface = try NeverShownSurface()
      #expect(await surface.ready())
      surface.controller.feed(Array("\u{1b}[?1000h\u{1b}[?1003h\u{1b}[?1006h".utf8))
      try await Task.sleep(for: .milliseconds(100))
      surface.view.mouseDown(with: try Events.mouse(.leftMouseDown))
      surface.view.mouseUp(with: try Events.mouse(.leftMouseUp))
      surface.view.rightMouseDown(with: try Events.mouse(.rightMouseDown))
      surface.view.rightMouseUp(with: try Events.mouse(.rightMouseUp))
      #expect(await eventually { lossyUTF8(surface.connection.received).contains("[<0;") })
      #expect(await eventually { lossyUTF8(surface.connection.received).contains("[<2;") })

      for point in [CGPoint(x: -1, y: -1), CGPoint(x: 1e15, y: 1e15), CGPoint(x: CGFloat.nan, y: .nan)] {
        surface.view.mouseMoved(with: try Events.mouse(.mouseMoved, at: point))
      }
      for delta in [Int32(1), -1, 100_000, .max, .min] {
        surface.view.scrollWheel(with: try Events.scroll(delta, delta))
      }
      #expect(await surface.survives([], marker: "after-mouse"))
    }
  }
#endif
