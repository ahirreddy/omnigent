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
    private let layoutLabel = UILabel()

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
        UIAction { [weak toggle] _ in
          tally.isOn = toggle?.isOn == true
        }, for: .valueChanged)
      let progress = UIProgressView(progressViewStyle: .default)
      progress.progress = 0.25
      progress.accessibilityIdentifier = "controls.progress"
      for view in [layoutLabel, count, press, toggle, progress] as [UIView] {
        addArrangedSubview(view)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layoutSubviews() {
      let text = traitCollection.horizontalSizeClass == .compact ? "Phone layout" : "Tablet layout"
      if layoutLabel.text != text { layoutLabel.text = text }
      super.layoutSubviews()
    }
  }

  private final class KeyTaker: UIView, UIKeyInput {
    var typed = ""
    var hasText: Bool { !typed.isEmpty }
    override var canBecomeFirstResponder: Bool { true }
    func insertText(_ text: String) { typed += text }
    func deleteBackward() { typed.removeLast() }
  }

  @MainActor
  @Suite("A window in the test process", .serialized)
  struct InProcessWindowTests {
    @Test("activating a button by identifier or label runs its action and redraws")
    func activation() async throws {
      let tally = Tally()
      let screen = try InProcessWindow(view: Controls(tally: tally))
      defer { screen.close() }
      await screen.settle()
      #expect(screen.identifiers.contains("controls.press"))
      #expect(screen.labels.contains("Pressed 0"))
      try await screen.activate("controls.press")
      try await screen.activate("Press")
      #expect(tally.presses == 2)
      #expect(screen.shows("Pressed 2"))
      #expect(!screen.shows("Pressed 0"))
    }

    @Test("a toggle flips its binding and reports its value")
    func toggle() async throws {
      let tally = Tally()
      let screen = try InProcessWindow(view: Controls(tally: tally))
      defer { screen.close() }
      await screen.settle()
      #expect(try screen.value(of: "Loud") == "0")
      try await screen.activate("Loud")
      #expect(tally.isOn)
      #expect(try screen.value(of: "Loud") == "1")
      #expect(try screen.value(of: "controls.progress") == "25%")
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
      cell.accessibilityElementsHidden = false
      #expect(screen.shows("cell-action"))
    }

    @Test("a disabled control is on screen, reads as disabled and takes no press")
    func disabled() async throws {
      let tally = Tally()
      let screen = try InProcessWindow(view: Controls(tally: tally, canPress: false))
      defer { screen.close() }
      await screen.settle()
      #expect(try !screen.isEnabled("controls.press"))
      await #expect(throws: InProcessWindowError.notActivated("controls.press")) {
        try await screen.activate("controls.press")
      }
      #expect(tally.presses == 0)
    }

    @Test("a name nothing has is an error, never a silent pass")
    func missing() async throws {
      let screen = try InProcessWindow(view: Controls(tally: Tally()))
      defer { screen.close() }
      await screen.settle()
      #expect(!screen.shows("controls.absent"))
      #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try screen.element("controls.absent")
      }
      #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try screen.isEnabled("controls.absent")
      }
      await #expect(throws: InProcessWindowError.notFound("controls.absent")) {
        try await screen.activate("controls.absent")
      }
    }

    @Test("the size class chooses the layout: compact unless the test asks for regular")
    func sizeClass() async throws {
      let phone = try InProcessWindow(view: Controls(tally: Tally()))
      await phone.settle()
      #expect(phone.shows("Phone layout"))
      #expect(phone.window.bounds.size == CGSize(width: 393, height: 852))
      phone.close()
      let tablet = try InProcessWindow(
        view: Controls(tally: Tally()), width: 1024, height: 768, horizontalSizeClass: .regular)
      defer { tablet.close() }
      await tablet.settle()
      #expect(tablet.shows("Tablet layout"))
      #expect(tablet.window.traitCollection.userInterfaceStyle == .dark)
    }

    @Test("a UIKit view fills the window, takes the keyboard, and is found by type")
    func hostedView() throws {
      let taker = KeyTaker()
      let screen = try InProcessWindow(view: taker, width: 300, height: 200)
      defer { screen.close() }
      #expect(taker.frame == CGRect(x: 0, y: 0, width: 300, height: 200))
      #expect(screen.window.isKeyWindow)
      #expect(taker.becomeFirstResponder())
      taker.insertText("hi")
      #expect(taker.isFirstResponder)
      #expect(screen.views(KeyTaker.self).map(\.typed) == ["hi"])
    }

    @Test("a closed window shows nothing")
    func closed() async throws {
      let screen = try InProcessWindow(view: Controls(tally: Tally()))
      await screen.settle()
      screen.close()
      #expect(screen.window.isHidden)
      #expect(!screen.shows("controls.press"))
    }

    @Test("settling waits about as long as asked")
    func settleWaits() async throws {
      let screen = try InProcessWindow(view: Controls(tally: Tally()))
      defer { screen.close() }
      let clock = ContinuousClock()
      let waited = await clock.measure { await screen.settle(.milliseconds(250)) }
      #expect(waited >= .milliseconds(240))
      #expect(waited < .seconds(5))
    }

    @Test("each failure says what was missing")
    func descriptions() {
      #expect(
        InProcessWindowError.unavailable("a window").description
          == "Not available in this process: a window.")
      #expect(InProcessWindowError.notFound("go").description == "Nothing is named go.")
      #expect(
        InProcessWindowError.notActivated("go").description
          == "go is disabled or took no activation.")
    }

    @Test("a missing accessibility library is reported, not skipped")
    func missingLibrary() {
      let path = "/usr/lib/no-such-accessibility.dylib"
      #expect(throws: InProcessWindowError.unavailable("the accessibility library at \(path)")) {
        try AccessibilityAutomation.enable(library: path)
      }
      // A library without the switch: the C library has no such symbol.
      #expect(throws: InProcessWindowError.unavailable("the accessibility automation switch")) {
        try AccessibilityAutomation.enable(library: "/usr/lib/libSystem.B.dylib")
      }
    }
  }
#endif
