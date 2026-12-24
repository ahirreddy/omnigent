import Foundation
import Observation
import OmnigentPlatform
import Testing

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor @Suite struct NativePrimitivesTests {
  @MainActor @Observable final class ObservedModel {
    var text: String?
    var selected = false
  }
  private func tick() async throws { try await Task.sleep(for: .milliseconds(20)) }

  @Test func viewsStylingMenusAndControls() throws {
    let view = NativeView(frame: CGRect(x: 0, y: 0, width: 80, height: 32))
    view.configureAccessibility(
      id: "demo", label: "Demo", value: "Active", help: "Details", role: .button, isElement: true,
      selected: true)
    view.setSurface(
      background: .surfaceFill, border: .separator, borderWidth: 1, cornerRadius: 8,
      continuous: true)
    view.setOpacity(0.5)
    view.setNeedsRedraw()
    view.setToolTip("Hint")
    var hovers: [Bool] = []
    #if os(macOS)
      let areasBefore = view.trackingAreas.count
    #endif
    let firstTrk = view.onHover { hovers.append($0) }
    let trk = view.onHover { hovers.append($0) }
    #if os(macOS)
      let addedArea = view.trackingAreas.count == areasBefore + 1
    #endif
    trk.invalidate()
    #expect(!view.isAttachedToWindow && !firstTrk.isHovered && !trk.isHovered && hovers.isEmpty)
    #if os(macOS)
      #expect(addedArea && view.trackingAreas.count == areasBefore && view.toolTip == "Hint")
      #expect(view.accessibilityIdentifier() == "demo" && view.accessibilityRole() == .button)
      #expect(
        view.isAccessibilitySelected() && view.layer?.cornerRadius == 8 && view.alphaValue == 0.5)
    #else
      #expect(
        view.accessibilityIdentifier == "demo"
          && view.accessibilityTraits.contains([.button, .selected]))
      #expect(view.layer.cornerRadius == 8 && view.alpha == 0.5)
    #endif
    let icon = NativeImage.symbol(
      "gearshape", pointSize: 14, weight: .semibold, tint: .controlAccent)
    let mono = NativeFont.monospaced(size: 13, weight: .medium)
    let digits = NativeFont.monospacedDigit(size: 13)
    #expect(icon != nil && mono.lineHeight > 0 && digits.lineHeight > 0)
    #expect(mono.boldVariant().pointSize == 13)
    let items = [
      NativeMenuItem(title: "Open", keyEquivalent: "o"),
      NativeMenuItem(title: "Share", separatorBefore: true, children: [.init(title: "Copy")]),
    ]
    let host = NativeView(frame: .zero)
    host.attachContextMenu { items }
    #if os(macOS)
      let built = NativeMenu.makeNSMenu(items)
      let menu = try #require(host.menu)
      menu.delegate?.menuNeedsUpdate?(menu)
      #expect(built.items.count == 3 && built.items[0].keyEquivalent == "o")
      #expect(built.items[1].isSeparatorItem && menu.items.count == 3)
      #expect(built.items[2].submenu?.items.map(\.title) == ["Copy"])
    #else
      #expect(!NativeMenu.makeUIMenu(items).children.isEmpty && !host.interactions.isEmpty)
    #endif
    let mini = NativeSpinner(size: .mini, spinning: true)
    let reg = NativeSpinner(size: .regular, spinning: false)
    reg.isSpinning = true
    let spinning = reg.isSpinning
    reg.isSpinning = false
    let search = NativeSearchField("Filter", id: "search")
    search.value = "query"
    let toggle = NativeToggle(isOn: true, label: "On", id: "toggle")
    let wasOn = toggle.isOn
    toggle.isOn = false
    let picker = NativeChoicePicker(
      items: [
        .init(title: "Light", identifier: "l"),
        .init(title: "Dark", identifier: "d", separatorBefore: true),
      ],
      selectedID: "d", label: "Theme", id: "picker")
    let wasDark = picker.selectedID == "d" && picker.selectedTitle == "Dark"
    picker.selectedID = "l"
    let step = NativeStepper(value: 4, range: 1...10, step: 2, label: "Count", id: "step")
    step.value = 50
    let lbl = NativeLabel("Hello", lines: 2)
    (lbl.attributedText, lbl.maximumNumberOfLines, lbl.textColor) = (
      NSAttributedString(string: "Styled"), 1, .secondaryLabel
    )
    var presses = 0
    let btn = NativeButton("Run", role: .link) { presses += 1 }
    #if os(macOS)
      #expect(btn.accessibilityPerformPress())
    #else
      #expect(btn.accessibilityActivate())
    #endif
    let blur = NativeBlurSurface(style: .hudWindow, cornerRadius: 12, content: lbl)
    blur.arrange(in: CGRect(x: 0, y: 0, width: 120, height: 40))
    #expect(mini.intrinsicContentSize.width > 0)
    #expect(reg.intrinsicContentSize.width >= mini.intrinsicContentSize.width)
    #expect(spinning && !reg.isSpinning && search.value == "query" && !search.hasMarkedText)
    #expect(wasOn && !toggle.isOn && wasDark && picker.selectedTitle == "Light" && step.value == 10)
    #expect(presses == 1 && lbl.attributedText?.string == "Styled" && blur.cornerRadius == 12)
  }

  @Test func observationAndDefaults() async throws {
    var hits = 0
    let defs = NativeDefaultsObservation(.standard) { hits += 1 }
    defer { withExtendedLifetime(defs) {} }
    let note = UserDefaults.didChangeNotification
    NotificationCenter.default.post(name: note, object: UserDefaults.standard)
    let hadMain = hits == 1
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        NotificationCenter.default.post(name: note, object: UserDefaults.standard)
        continuation.resume()
      }
    }
    let end = ContinuousClock.now + .seconds(1)
    while hits == 1 && ContinuousClock.now < end { await Task.yield() }
    #expect(hadMain && hits > 1)
    let draft = NativeValue.local("Initial")
    var updates: [String] = []
    let draftObs = NativeObservation()
    draftObs.bind({ draft.value }, update: { updates.append($0) })
    draft.value = "Edited"
    try await tick()
    #expect(updates == ["Initial", "Edited"])
    let (obs, mdl) = (NativeObservation(), ObservedModel())
    var vals: [String?] = []
    var reads = 0
    obs.bind(
      {
        reads += 1
        return mdl.text?.lowercased()
      },
      update: {
        vals.append($0)
        _ = mdl.selected
      })
    mdl.selected = true
    try await tick()
    (mdl.text, mdl.text) = ("Draft", "Final")
    try await tick()
    mdl.text = "FINAL"
    try await tick()
    mdl.text = nil
    try await tick()
    #expect(reads == 4 && vals == [nil, "final", nil])
    mdl.selected = false
    var log: [String] = []
    obs.observe { log.append(mdl.selected ? mdl.text ?? "empty" : "hidden") }
    mdl.text = "first"
    try await tick()
    mdl.selected = true
    try await tick()
    obs.observe { log.append(mdl.selected ? "selected" : "inactive") }
    try await tick()
    mdl.selected = false
    obs.cancel()
    try await tick()
    #expect(log == ["hidden", "first", "selected"])
  }
}
