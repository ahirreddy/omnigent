#if os(iOS)
  import Testing
  import UIKit

  @testable import OmnigentViewTesting

  @MainActor
  private final class Controls: UIStackView {
    var presses = 0
    var isOn = false
    init(canPress: Bool = true) {
      super.init(frame: .zero)
      axis = .vertical
      distribution = .fillEqually
      let count = UILabel()
      count.text = "Pressed 0"
      let press = UIButton(type: .system)
      press.setTitle("Press", for: .normal)
      press.isEnabled = canPress
      press.accessibilityIdentifier = "controls.press"
      press.addAction(
        UIAction { [weak self] _ in
          guard let self else { return }
          self.presses += 1
          count.text = "Pressed \(self.presses)"
        }, for: .touchUpInside)
      let toggle = UISwitch()
      toggle.accessibilityLabel = "Loud"
      toggle.addAction(
        UIAction { [weak self, weak toggle] _ in self?.isOn = toggle?.isOn == true },
        for: .valueChanged)
      for view in [count, press, toggle] as [UIView] { addArrangedSubview(view) }
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError("unused") }
  }

  @MainActor
  private final class PanReader: NSObject {
    var states: [UIGestureRecognizer.State] = []
    var travelled = CGPoint.zero
    var lastSpeed = CGPoint.zero
    var fingers = 0
    @objc func panned(_ rec: UIPanGestureRecognizer) {
      states.append(rec.state)
      let step = rec.translation(in: nil)
      travelled = CGPoint(x: travelled.x + step.x, y: travelled.y + step.y)
      rec.setTranslation(.zero, in: nil)
      lastSpeed = rec.velocity(in: nil)
      fingers = rec.numberOfTouches
    }
  }

  @MainActor
  @Suite("iOS in-process window and scripted touches", .serialized)
  struct IOSViewTestingTests {
    @Test func activationHiddenCellsErrorsAndScriptedInput() async throws {
      let controls = Controls()
      let screen = try InProcessWindow(view: controls)
      defer { screen.close() }
      await screen.settle()
      try await screen.activate("controls.press")
      try await screen.activate("Press")
      let beforeVal = try screen.value(of: "Loud")
      try await screen.activate("Loud")
      let afterVal = try screen.value(of: "Loud")
      #expect(
        controls.presses == 2 && screen.shows("Pressed 2") && beforeVal == "0" && controls.isOn
          && afterVal == "1")
      let cell = UICollectionViewCell()
      let btn = UIButton()
      btn.accessibilityIdentifier = "cell-action"
      cell.contentView.addSubview(btn)
      let cellWin = try InProcessWindow(view: cell)
      defer { cellWin.close() }
      #expect(cellWin.shows("cell-action"))
      cell.isHidden = true
      #expect(!cellWin.shows("cell-action"))
      cell.isHidden = false
      cell.accessibilityElementsHidden = true
      #expect(!cellWin.shows("cell-action"))
      let disabled = try InProcessWindow(view: Controls(canPress: false))
      defer { disabled.close() }
      await disabled.settle()
      let enabled = try disabled.isEnabled("controls.press")
      #expect(!enabled)
      await #expect(throws: InProcessWindowError.notActivated("controls.press")) {
        try await disabled.activate("controls.press")
      }
      #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try disabled.element("controls.absent")
      }
      await #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try await disabled.activate("controls.absent")
      }
      let path = "/usr/lib/no-such-accessibility.dylib"
      #expect(throws: InProcessWindowError.unavailable("the accessibility library at \(path)")) {
        try AccessibilityAutomation.enable(library: path)
      }
      #expect(throws: InProcessWindowError.unavailable("the accessibility automation switch")) {
        try AccessibilityAutomation.enable(library: "/usr/lib/libSystem.B.dylib")
      }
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
      pan.state = .ended
      #expect(reader.states == [.began, .changed] && reader.travelled == CGPoint(x: 3, y: 30))
      #expect(
        reader.lastSpeed == CGPoint(x: 0, y: 400) && reader.fingers == 2 && pan.phase == .ended)
      let key = ScriptedKey("A", .keyboardA, [.shift, .command])
      let press = try #require(key.pressed.first)
      #expect(key.keyCode == .keyboardA && key.characters == "A" && press.key === key)
      #expect(ScriptedPress(key: nil).key == nil)
    }
  }
#endif
