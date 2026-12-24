#if os(iOS)
  import Testing
  import UIKit

  @testable import OmnigentViewTesting

  @MainActor
  private final class PanReader: NSObject {
    var states: [UIGestureRecognizer.State] = []
    var travelled = CGPoint.zero
    var lastSpeed = CGPoint.zero
    var fingers = 0

    @objc func panned(_ recognizer: UIPanGestureRecognizer) {
      states.append(recognizer.state)
      let step = recognizer.translation(in: nil)
      travelled = CGPoint(x: travelled.x + step.x, y: travelled.y + step.y)
      recognizer.setTranslation(.zero, in: nil)
      lastSpeed = recognizer.velocity(in: nil)
      fingers = recognizer.numberOfTouches
    }
  }

  @MainActor
  @Suite("Scripted touches and keys")
  struct ScriptedTouchTests {
    @Test("a handler reads a scripted pan and its resets stick")
    func pan() {
      let reader = PanReader()
      let pan = ScriptedPan()
      pan.phase = .began
      pan.moved = CGPoint(x: 0, y: 10)
      reader.panned(pan)
      #expect(pan.moved == .zero)
      pan.phase = .changed
      pan.moved = CGPoint(x: 3, y: 20)
      pan.speed = CGPoint(x: 0, y: 400)
      pan.fingers = 2
      reader.panned(pan)
      #expect(reader.states == [.began, .changed])
      #expect(reader.travelled == CGPoint(x: 3, y: 30))
      #expect(reader.lastSpeed == CGPoint(x: 0, y: 400))
      #expect(reader.fingers == 2)
      pan.state = .ended
      #expect(pan.phase == .ended)
    }

    @Test("a scripted key carries usage, characters, and modifiers into a press")
    func key() throws {
      let key = ScriptedKey("A", .keyboardA, [.shift, .command])
      #expect(key.keyCode == .keyboardA)
      #expect(key.characters == "A")
      #expect(key.modifierFlags == [.shift, .command])
      let press = try #require(key.pressed.first)
      #expect(press.key === key)
      #expect(ScriptedPress(key: nil).key == nil)
    }
  }
#endif
