#if os(iOS)
  import Testing
  import UIKit

  @testable import OmnigentViewTesting

  @MainActor
  private final class Tally {
    var presses = 0
    var isOn = false
  }

  private final class Controls: UIStackView {
    init(tally: Tally, canPress: Bool = true) {
      super.init(frame: .zero)
      axis = .vertical
      distribution = .fillEqually
      let count = UILabel()
      count.text = "Pressed \(tally.presses)"
      let press = UIButton(type: .system)
      press.setTitle("Press", for: .normal)
      press.isEnabled = canPress
      press.accessibilityIdentifier = "controls.press"
      press.addAction(
        UIAction { _ in
          tally.presses += 1
          count.text = "Pressed \(tally.presses)"
        }, for: .touchUpInside)
      let toggle = UISwitch()
      toggle.accessibilityLabel = "Loud"
      toggle.isOn = tally.isOn
      toggle.addAction(
        UIAction { [weak toggle] _ in tally.isOn = toggle?.isOn == true }, for: .valueChanged)
      for view in [count, press, toggle] as [UIView] { addArrangedSubview(view) }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
  }

  @MainActor
  @Suite("A window in the test process", .serialized)
  struct InProcessWindowTests {
    @Test("activating buttons and toggles runs actions, updates values, and redraws")
    func activationAndToggle() async throws {
      let tally = Tally()
      let screen = try InProcessWindow(view: Controls(tally: tally))
      defer { screen.close() }
      await screen.settle()
      try await screen.activate("controls.press")
      try await screen.activate("Press")
      #expect(tally.presses == 2)
      #expect(screen.shows("Pressed 2"))
      #expect(try screen.value(of: "Loud") == "0")
      try await screen.activate("Loud")
      #expect(tally.isOn)
      #expect(try screen.value(of: "Loud") == "1")
    }

    @Test("Reused hidden cells do not expose their previous controls")
    func hiddenContainers() throws {
      let cell = UICollectionViewCell()
      let button = UIButton()
      button.accessibilityIdentifier = "cell-action"
      cell.contentView.addSubview(button)
      let screen = try InProcessWindow(view: cell)
      defer { screen.close() }
      #expect(screen.shows("cell-action"))
      cell.isHidden = true
      #expect(!screen.shows("cell-action"))
      cell.isHidden = false
      cell.accessibilityElementsHidden = true
      #expect(!screen.shows("cell-action"))
    }

    @Test("disabled and missing controls fail rather than passing silently")
    func disabledAndMissing() async throws {
      let tally = Tally()
      let screen = try InProcessWindow(view: Controls(tally: tally, canPress: false))
      defer { screen.close() }
      await screen.settle()
      #expect(try !screen.isEnabled("controls.press"))
      await #expect(throws: InProcessWindowError.notActivated("controls.press")) {
        try await screen.activate("controls.press")
      }
      #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try screen.element("controls.absent")
      }
      await #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try await screen.activate("controls.absent")
      }
    }

    @Test("a missing accessibility library or symbol is reported, not skipped")
    func missingLibrary() {
      let path = "/usr/lib/no-such-accessibility.dylib"
      #expect(throws: InProcessWindowError.unavailable("the accessibility library at \(path)")) {
        try AccessibilityAutomation.enable(library: path)
      }
      #expect(throws: InProcessWindowError.unavailable("the accessibility automation switch")) {
        try AccessibilityAutomation.enable(library: "/usr/lib/libSystem.B.dylib")
      }
    }
  }
#endif
