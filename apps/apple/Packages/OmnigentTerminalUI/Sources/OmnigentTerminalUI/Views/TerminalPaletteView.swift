import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias ColorWell = NSColorWell
  typealias TerminalButton = NSButton
#else
  import UIKit
  private typealias ColorWell = UIColorWell
  typealias TerminalButton = UIButton
#endif

extension TerminalButton {
  static func terminalButton(_ title: String, target: AnyObject, action: Selector) -> TerminalButton
  {
    #if os(macOS)
      NSButton(title: title, target: target, action: action)
    #else
      let button = UIButton(type: .system)
      button.setTitle(title, for: .normal)
      button.addTarget(target, action: action, for: .touchUpInside)
      return button
    #endif
  }
}

extension TerminalAppearance {
  private var usesP3: Bool { preset == .nord || preset == .ghostty }

  func color(for slot: TerminalColorSlot) -> NativeColor {
    let hex = colorHex(slot)
    guard let value = UInt32(hex.dropFirst(), radix: 16) else { return .clear }
    let red = CGFloat(value >> 16 & 255) / 255
    let green = CGFloat(value >> 8 & 255) / 255
    let blue = CGFloat(value & 255) / 255
    if usesP3 {
      return NativeColor(displayP3Red: red, green: green, blue: blue, alpha: 1)
    }
    #if os(macOS)
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    #else
      return UIColor(red: red, green: green, blue: blue, alpha: 1)
    #endif
  }

  func hex(for color: NativeColor) -> String? {
    let target = usesP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
    guard let space = CGColorSpace(name: target),
      let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?
        .components, components.count >= 3
    else { return nil }
    return "#"
      + components.prefix(3).map {
        let byte = Int((min(1, max(0, $0)) * 255).rounded())
        return (byte < 16 ? "0" : "") + String(byte, radix: 16)
      }.joined()
  }
}

/// Each well edits the matching Ghostty directive. The same slots drive the reset action.
final class TerminalPaletteView: NativeView {
  private var wells: [TerminalColorSlot: ColorWell] = [:]
  private var labels: [TerminalColorSlot: TerminalText] = [:]
  private let ansi = TerminalText.terminalLabel("ANSI colors")
  private lazy var reset = TerminalButton.terminalButton(
    "Reset colors", target: self, action: #selector(resetColors))
  private static let roles: [TerminalColorSlot] = [
    .foreground, .background, .cursor, .cursorText, .selection, .selectionText,
  ]
  private var preferences: TerminalAppearance?
  private var wasEnabled = false
  var onChange: ((TerminalColorSlot, String) -> Void)?
  var onReset: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for slot in TerminalColorSlot.allCases {
      let well = ColorWell(frame: .zero)
      #if os(macOS)
        well.colorWellStyle = .minimal
        well.target = self
        well.action = #selector(changeColor(_:))
        well.isContinuous = false
        well.setAccessibilityLabel(slot.label)
      #else
        well.supportsAlpha = false
        well.title = slot.label
        well.accessibilityLabel = slot.label
        well.addTarget(self, action: #selector(changeColor(_:)), for: .valueChanged)
      #endif
      wells[slot] = well
      addSubview(well)
    }
    for slot in Self.roles {
      let caption = TerminalText.terminalLabel(slot.label)
      caption.font = .preferredFont(forTextStyle: .caption1)
      #if os(macOS)
        caption.alignment = .center
      #else
        caption.textAlignment = .center
      #endif
      labels[slot] = caption
      addSubview(caption)
    }
    ansi.font = .preferredFont(forTextStyle: .subheadline)
    addSubview(ansi)
    addSubview(reset)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func display(_ current: TerminalAppearance, enabled: Bool) {
    guard current != preferences || wasEnabled != enabled else { return }
    wasEnabled = enabled
    preferences = current
    for (slot, well) in wells {
      well.isEnabled = enabled
      let color = current.color(for: slot)
      #if os(macOS)
        if well.color != color { well.color = color }
        well.toolTip = "\(slot.label)  \(current.colorHex(slot))"
      #else
        if well.selectedColor != color { well.selectedColor = color }
        well.accessibilityValue = current.colorHex(slot)
      #endif
    }
    reset.isEnabled = enabled
  }

  @objc private func changeColor(_ sender: ColorWell) {
    guard sender.isEnabled, let slot = wells.first(where: { $0.value === sender })?.key else {
      return
    }
    #if os(macOS)
      let color = sender.color
    #else
      guard let color = sender.selectedColor else { return }
    #endif
    guard let preferences else { return }
    self.preferences = nil
    if let value = preferences.hex(for: color) {
      onChange?(slot, value)
    }
    if self.preferences == nil { display(preferences, enabled: true) }
  }

  @objc private func resetColors() { onReset?() }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      _ = height(at: bounds.width, place: true)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = height(at: bounds.width, place: true)
    }
  #endif

  func height(at width: CGFloat, place: Bool = false) -> CGFloat {
    #if os(macOS)
      let wellHeight: CGFloat = 26
    #else
      let wellHeight: CGFloat = 44
    #endif
    let gap: CGFloat = 6
    let longest = labels.values.map(\.intrinsicContentSize.width).max() ?? 75
    let columns = width >= (longest + gap) * 6 ? 6 : 3
    let stride = (width + gap) / CGFloat(columns)
    let columnWidth = max(1, stride - gap)
    let labelHeight = labels.values.map { $0.height(for: columnWidth) }.max() ?? 0
    let rowHeight = labelHeight + 3 + wellHeight + gap
    if place {
      for (index, slot) in Self.roles.enumerated() {
        let left = CGFloat(index % columns) * stride
        let top = CGFloat(index / columns) * rowHeight
        labels[slot]?.frame = CGRect(x: left, y: top, width: columnWidth, height: labelHeight)
        wells[slot]?.frame = CGRect(
          x: left, y: top + labelHeight + 3, width: columnWidth, height: wellHeight)
      }
    }
    var top = rowHeight * CGFloat(Self.roles.count / columns)
    let button = reset.intrinsicContentSize
    let line = max(button.height, wellHeight)
    if place {
      ansi.frame = CGRect(x: 0, y: top, width: max(1, width - button.width - gap), height: line)
      reset.frame = CGRect(x: width - button.width, y: top, width: button.width, height: line)
    }
    top += line + gap
    let ansiColumns = width + gap >= 8 * (wellHeight + gap) ? 8 : 4
    let ansiStride = (width + gap) / CGFloat(ansiColumns)
    if place {
      for index in 0..<16 {
        wells[.ansi(index)]?.frame = CGRect(
          x: CGFloat(index % ansiColumns) * ansiStride,
          y: top + CGFloat(index / ansiColumns) * (wellHeight + gap),
          width: max(1, ansiStride - gap), height: wellHeight)
      }
    }
    return top + CGFloat(16 / ansiColumns) * (wellHeight + gap)
  }
}
