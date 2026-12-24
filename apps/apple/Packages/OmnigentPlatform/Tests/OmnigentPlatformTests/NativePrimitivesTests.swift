import Foundation
import OmnigentPlatform
import Testing

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
@Suite("Native cross-platform primitives")
struct NativePrimitivesTests {
  @Test("NativeView cross-platform accessibility, surface, opacity, tooltip, and hover helpers")
  func viewCrossPlatformHelpers() {
    let view = NativeView(frame: CGRect(x: 0, y: 0, width: 80, height: 32))
    view.configureAccessibility(
      id: "demo-view", label: "Demo", value: "Active", help: "Details", role: .button,
      isElement: true, selected: true)
    view.setSurface(
      background: .surfaceFill, border: .separator, borderWidth: 1, cornerRadius: 8,
      continuous: true)
    view.setOpacity(0.5)
    view.setNeedsRedraw()
    view.setToolTip("Hint")
    #expect(!view.isAttachedToWindow)

    var hoverEvents: [Bool] = []
    #if os(macOS)
      let areasBefore = view.trackingAreas.count
    #endif
    let firstTracker = view.onHover { hoverEvents.append($0) }
    let tracker = view.onHover { hoverEvents.append($0) }
    #expect(!firstTracker.isHovered && !tracker.isHovered)
    #if os(macOS)
      #expect(view.trackingAreas.count == areasBefore + 1)
    #endif
    tracker.invalidate()
    #expect(hoverEvents.isEmpty)

    #if os(macOS)
      #expect(view.accessibilityIdentifier() == "demo-view")
      #expect(view.accessibilityLabel() == "Demo")
      #expect(view.accessibilityRole() == .button)
      #expect(view.isAccessibilitySelected())
      #expect(view.wantsLayer && view.layer?.cornerRadius == 8 && view.layer?.borderWidth == 1)
      #expect(view.alphaValue == 0.5 && view.toolTip == "Hint")
      #expect(view.trackingAreas.count == areasBefore)
    #else
      #expect(view.accessibilityIdentifier == "demo-view")
      #expect(view.accessibilityLabel == "Demo")
      #expect(view.accessibilityTraits.contains(.button))
      #expect(view.accessibilityTraits.contains(.selected))
      #expect(view.layer.cornerRadius == 8 && view.layer.borderWidth == 1 && view.alpha == 0.5)
    #endif
  }

  @Test("NativeStyling provides semantic colors, SF Symbols, and font metrics")
  func stylingPrimitives() {
    let colors: [NativeColor] = [
      .primaryLabel, .secondaryLabel, .tertiaryLabel, .separator, .surfaceFill, .quaternaryFill,
      .controlAccent,
    ]
    #expect(colors.count == 7)

    let icon = NativeImage.symbol(
      "gearshape", pointSize: 14, weight: .semibold, tint: .controlAccent)
    #expect(icon != nil)

    let mono = NativeFont.monospaced(size: 13, weight: .medium)
    let digits = NativeFont.monospacedDigit(size: 13)
    #expect(mono.lineHeight > 0 && digits.lineHeight > 0)
    #expect(mono.boldVariant().pointSize == 13)
  }

  @Test("NativeSpinner exposes positive intrinsic sizes and updates spinning state")
  func spinnerLifecycle() {
    let mini = NativeSpinner(size: .mini, spinning: true)
    let small = NativeSpinner(size: .small, spinning: false)
    let regular = NativeSpinner(size: .regular, spinning: true)
    #expect(mini.intrinsicContentSize.width > 0)
    #expect(small.intrinsicContentSize.width >= mini.intrinsicContentSize.width)
    #expect(regular.intrinsicContentSize.width >= small.intrinsicContentSize.width)
    small.isSpinning = true
    #expect(small.isSpinning)
    small.isSpinning = false
    #expect(!small.isSpinning)
  }

  @Test("NativeSearchField, NativeToggle, NativeChoicePicker, NativeStepper, and NativeBlurSurface")
  func interactiveControls() {
    let search = NativeSearchField("Filter items", id: "filter-search")
    search.value = "query"
    #expect(
      search.value == "query" && search.placeholder == "Filter items" && !search.hasMarkedText)

    let toggle = NativeToggle(isOn: true, label: "Enable", id: "enable-toggle")
    #expect(toggle.isOn && toggle.isEnabled)
    toggle.isOn = false
    #expect(!toggle.isOn)

    let picker = NativeChoicePicker(
      items: [
        NativeMenuItem(title: "Light", identifier: "light"),
        NativeMenuItem(title: "Dark", identifier: "dark", separatorBefore: true),
      ],
      selectedID: "dark", label: "Theme", id: "theme-picker")
    #expect(picker.selectedID == "dark" && picker.selectedTitle == "Dark")
    picker.selectedID = "light"
    #expect(picker.selectedTitle == "Light")

    let stepper = NativeStepper(value: 4, range: 1...10, step: 2, label: "Count", id: "count-step")
    #expect(stepper.value == 4 && stepper.range == 1...10 && stepper.step == 2)
    stepper.value = 50
    #expect(stepper.value == 10)

    let label = NativeLabel("Hello", lines: 2)
    label.attributedText = NSAttributedString(string: "Styled")
    label.maximumNumberOfLines = 1
    label.textColor = .secondaryLabel
    #expect(label.maximumNumberOfLines == 1 && label.attributedText?.string == "Styled")

    var presses = 0
    let button = NativeButton("Run", role: .link) { presses += 1 }
    #if os(macOS)
      #expect(button.accessibilityPerformPress())
    #else
      #expect(button.accessibilityActivate())
    #endif
    #expect(presses == 1)

    let blur = NativeBlurSurface(style: .hudWindow, cornerRadius: 12, content: label)
    blur.arrange(in: CGRect(x: 0, y: 0, width: 120, height: 40))
    #expect(blur.style == .hudWindow && blur.cornerRadius == 12)
  }

  @Test("NativeMenu builds separators, submenus, and dynamic context menus")
  func menuAndContextMenu() throws {
    let items = [
      NativeMenuItem(title: "Open", keyEquivalent: "o"),
      NativeMenuItem(
        title: "Share", separatorBefore: true,
        children: [NativeMenuItem(title: "Copy Link")]),
    ]
    let host = NativeView(frame: .zero)
    host.attachContextMenu { items }
    #if os(macOS)
      let built = NativeMenu.makeNSMenu(items)
      #expect(built.items.count == 3)
      #expect(built.items[0].keyEquivalent == "o")
      #expect(built.items[1].isSeparatorItem)
      #expect(built.items[2].submenu?.items.map(\.title) == ["Copy Link"])
      let contextMenu = try #require(host.menu)
      contextMenu.delegate?.menuNeedsUpdate?(contextMenu)
      #expect(contextMenu.items.count == 3)
    #else
      let built = NativeMenu.makeUIMenu(items)
      #expect(!built.children.isEmpty)
      #expect(!host.interactions.isEmpty)
    #endif
  }

  @Test("NativeListView forwards NativeListKey events to onKeyDown before defaults")
  func listViewKeyDownAndFocus() {
    var intercepted: [NativeListKey] = []
    let list = NativeListView<Int, String>(rowHeight: .fixed(24))
    list.apply(rows: ["a", "b"])
    list.onKeyDown = { key in
      intercepted.append(key)
      return key == .escape || key == .down
    }
    list.requestFocus()
    #if os(macOS)
      if let down = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: 125)
      {
        list.tableView.keyDown(with: down)
      }
      if let esc = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: false, keyCode: 53)
      {
        list.tableView.keyDown(with: esc)
      }
      #expect(intercepted == [.down, .escape])
    #endif
  }
}
