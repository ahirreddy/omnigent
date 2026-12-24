#if os(iOS)
  import Foundation
  import OmnigentGhosttyKit
  import OmnigentViewTesting
  import Testing
  import UIKit

  @testable import OmnigentTerminalUI

  @MainActor
  struct TouchSurface {
    let connection: EchoTerminalConnection
    let controller: TerminalSurfaceController
    let screen: InProcessWindow
    let editMenu: RecordingEditMenu

    var view: TerminalSurfaceUIView { controller.view }

    init(
      connection: EchoTerminalConnection = EchoTerminalConnection(prompt: "$ ", banner: "ready"),
      width: CGFloat = 480, height: CGFloat = 240
    ) throws {
      self.connection = connection
      controller = try TerminalSurfaceController(connection: connection)
      editMenu = RecordingEditMenu(delegate: controller.view)
      controller.view.editMenu = editMenu
      screen = try InProcessWindow(view: controller.view, width: width, height: height)
    }

    func close() {
      view.stopMomentum()
      screen.close()
    }

    func ready() async -> Bool {
      await eventually { controller.visibleText().contains("ready") }
    }

    var sent: String { lossyUTF8(connection.received) }

    func receives(_ text: String) async -> Bool {
      await eventually { connection.received == Array(text.utf8) }
    }

    func programPrints(_ text: String) async throws {
      connection.emit(Array(text.utf8))
      try await Task.sleep(for: .milliseconds(120))
    }

    func accessoryButton(_ label: String) -> UIButton? {
      var pending: [UIView] = [view.accessoryBar]
      while let next = pending.popLast() {
        if let button = next as? UIButton, button.accessibilityLabel == label { return button }
        pending.append(contentsOf: next.subviews)
      }
      return nil
    }

    func pressAccessory(_ label: String) -> Bool {
      guard let button = accessoryButton(label) else { return false }
      button.sendActions(for: .touchUpInside)
      return true
    }
  }

  private let trackMouse = "\u{1b}[?1000h\u{1b}[?1006h"

  @Suite("Terminal on iOS: touch, hardware keys, accessory bar, and IME", .serialized)
  struct MobileTerminalTests {
    @Test("encodes hardware Control/Option/special chords and releases held keys")
    func hardwareKeys() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())
      let view = surface.view

      let ctrlC = ScriptedKey("c", .keyboardC, .control)
      view.pressesBegan(ctrlC.pressed, with: nil)
      #expect(await surface.receives("\u{3}") && view.heldKeys[.keyboardC] == 0x08)
      view.pressesEnded(ctrlC.pressed, with: nil)
      #expect(view.heldKeys.isEmpty)

      let arrow = String(UnicodeScalar(0xF700 as UInt32).map(Character.init) ?? " ")
      view.pressesBegan(ScriptedKey(arrow, .keyboardUpArrow).pressed, with: nil)
      view.pressesBegan(ScriptedKey("", .keyboardEscape).pressed, with: nil)
      #expect(await surface.receives("\u{3}\u{1b}[A\u{1b}"))

      view.pressesBegan(ScriptedKey("a", .keyboardA, .alternate).pressed, with: nil)
      #expect(await eventually { surface.connection.received.last == 0x61 })
      view.pressesCancelled(ctrlC.pressed, with: nil)
    }

    @Test("tap focuses/clicks TUI, drag and flick scroll with momentum, and long press selects")
    func touchGesturesAndEditMenu() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())

      surface.view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      #expect(surface.view.isFirstResponder)
      surface.controller.selectAll()
      #expect(await eventually { surface.controller.hasSelection })
      surface.view.tapped(ScriptedTap(at: CGPoint(x: 20, y: 20)))
      #expect(!surface.controller.hasSelection)

      try await surface.programPrints(trackMouse)
      surface.view.tapped(ScriptedTap(at: CGPoint(x: 4, y: 4)))
      #expect(await surface.receives("\u{1b}[<0;1;1M\u{1b}[<0;1;1m"))

      let pan = ScriptedPan()
      pan.phase = .began
      surface.view.panned(pan)
      pan.phase = .changed
      pan.moved = CGPoint(x: 0, y: 90)
      surface.view.panned(pan)
      #expect(await eventually { surface.sent.contains("\u{1b}[<64;") })
      pan.phase = .ended
      pan.speed = CGPoint(x: 0, y: 900)
      surface.view.panned(pan)
      #expect(surface.view.momentum != nil)
      pan.phase = .began
      surface.view.panned(pan)
      #expect(surface.view.momentum == nil)

      let press = ScriptedLongPress()
      press.phase = .began
      press.point = CGPoint(x: 4, y: 8)
      surface.view.longPressed(press)
      press.phase = .changed
      press.point = CGPoint(x: 200, y: 8)
      surface.view.longPressed(press)
      #expect(await eventually { surface.controller.hasSelection })
      press.phase = .ended
      surface.view.longPressed(press)
      #expect(surface.editMenu.presentedAt == [CGPoint(x: 200, y: 8)])
      #expect(surface.view.canPerformAction(#selector(UIResponder.copy(_:)), withSender: nil))
    }

    @Test("software keyboard, sticky Control/Option modifiers, and accessory keys encode properly")
    func softwareKeyboardAndAccessoryBar() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())

      surface.view.insertText("ls")
      surface.view.insertText("\n")
      surface.view.deleteBackward()
      #expect(await surface.receives("ls\r\u{7f}"))

      let control = try #require(surface.accessoryButton("Control"))
      #expect(control.accessibilityValue == "Off" && surface.pressAccessory("Control"))
      #expect(control.accessibilityValue == "On")
      surface.view.insertText("c")
      #expect(await surface.receives("ls\r\u{7f}\u{3}") && control.accessibilityValue == "Off")

      #expect(surface.pressAccessory("Option") && surface.pressAccessory("Left"))
      #expect(await eventually { surface.sent.count > 4 })

      #expect(surface.pressAccessory("Escape") && surface.pressAccessory("Tab"))
      #expect(await eventually { surface.sent.hasSuffix("\u{1b}\t") })

      #expect(surface.view.becomeFirstResponder())
      #expect(surface.pressAccessory("Hide keyboard") && !surface.view.isFirstResponder)
    }

    @Test("IME composing text holds input until committed and suppresses hardware keys while active")
    func markedTextComposition() async throws {
      let surface = try TouchSurface()
      defer { surface.close() }
      #expect(await surface.ready())
      let view = surface.view

      view.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0))
      #expect(view.markedText == "にほ" && view.text(in: TerminalTextRange(0, 1)) == "に")
      view.pressesBegan(ScriptedKey("c", .keyboardC, .control).pressed, with: nil)
      #expect(view.heldKeys.isEmpty)

      view.unmarkText()
      #expect(view.markedText.isEmpty && view.markedTextRange == nil)
      #expect(await surface.receives("にほ"))
    }
  }
#endif
