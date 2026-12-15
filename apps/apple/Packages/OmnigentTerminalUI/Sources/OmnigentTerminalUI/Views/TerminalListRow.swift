public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  typealias TerminalText = NSTextField
  private typealias SymbolView = NSImageView
#else
  public import UIKit
  typealias TerminalText = UILabel
  private typealias SymbolView = UIImageView
#endif

extension TerminalText {
  static func terminalLabel(_ text: String = "") -> TerminalText {
    #if os(macOS)
      let label = NSTextField(wrappingLabelWithString: text)
    #else
      let label = UILabel()
      label.text = text
      label.numberOfLines = 0
      label.adjustsFontForContentSizeCategory = true
    #endif
    label.font = .preferredFont(forTextStyle: .body)
    return label
  }

  func setTerminalText(_ value: String) {
    #if os(macOS)
      if stringValue != value { stringValue = value }
    #else
      if text != value { text = value }
    #endif
  }

  func height(for width: CGFloat) -> CGFloat {
    let size = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
    #if os(macOS)
      return ceil(cell?.cellSize(forBounds: CGRect(origin: .zero, size: size)).height ?? 0)
    #else
      return ceil(sizeThatFits(size).height)
    #endif
  }
}

extension TerminalListStatus {
  fileprivate var title: String {
    switch self {
    case .active: "Active"
    case .idle: "Idle"
    case .exited: "Exited"
    case .unknown: "Unknown"
    }
  }

  fileprivate var color: NativeColor {
    switch self {
    case .active: .systemGreen
    case .idle: .systemBlue
    case .exited:
      #if os(macOS)
        .secondaryLabelColor
      #else
        .secondaryLabel
      #endif
    case .unknown: .systemOrange
    }
  }
}

/// A colored status capsule with a text equivalent.
public final class TerminalStatusBadge: NativeView {
  private let dot = NativeView(frame: .zero)
  private let name = TerminalText.terminalLabel()
  private var status: TerminalListStatus

  /// Creates the badge for this status.
  public init(status: TerminalListStatus) {
    self.status = status
    super.init(frame: .zero)
    addSubview(dot)
    addSubview(name)
    #if os(macOS)
      wantsLayer = true
      dot.wantsLayer = true
      dot.layer?.cornerRadius = 3.5
      setAccessibilityRole(.staticText)
      setAccessibilityElement(true)
      name.setAccessibilityElement(false)
    #else
      dot.layer.cornerRadius = 3.5
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (badge: Self, _) in
        badge.update(badge.status)
      }
    #endif
    update(status)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Updates the text and tint without replacing the row.
  public func update(_ value: TerminalListStatus) {
    status = value
    name.setTerminalText(value.title)
    name.font = .systemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .caption1).pointSize,
      weight: .medium)
    let label = "Status: \(value.title)"
    #if os(macOS)
      setAccessibilityLabel(label)
      applyTint()
      needsLayout = true
    #else
      accessibilityLabel = label
      dot.backgroundColor = value.color
      backgroundColor = value.color.withAlphaComponent(0.12)
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  public override var intrinsicContentSize: CGSize {
    let size = name.intrinsicContentSize
    return CGSize(width: ceil(size.width) + 25, height: ceil(size.height) + 6)
  }

  #if os(macOS)
    private func applyTint() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        dot.layer?.backgroundColor = status.color.cgColor
        layer?.backgroundColor = status.color.withAlphaComponent(0.12).cgColor
      }
    }

    public override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyTint()
    }

    public override func layout() {
      super.layout()
      layer?.cornerRadius = bounds.midY
      arrange(userInterfaceLayoutDirection == .rightToLeft)
    }
  #else
    public override func layoutSubviews() {
      super.layoutSubviews()
      layer.cornerRadius = bounds.midY
      arrange(effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  #endif

  private func arrange(_ mirrored: Bool) {
    dot.frame = CGRect(
      x: mirrored ? bounds.width - 14 : 7, y: bounds.midY - 3.5, width: 7, height: 7)
    name.frame = CGRect(
      x: mirrored ? 7 : 18, y: 3, width: max(0, bounds.width - 25),
      height: max(0, bounds.height - 6))
  }
}

/// Shared row content for reusable AppKit and UIKit cells.
final class TerminalListRow: NativeView {
  private let name = TerminalText.terminalLabel()
  private let detail = TerminalText.terminalLabel("Agent terminal")
  private let symbol = SymbolView()
  private let badge = TerminalStatusBadge(status: .unknown)

  override init(frame: CGRect) {
    super.init(frame: frame)
    detail.font = .preferredFont(forTextStyle: .caption1)
    name.lineBreakMode = .byTruncatingTail
    #if os(macOS)
      name.maximumNumberOfLines = 1
      detail.textColor = .secondaryLabelColor
      symbol.contentTintColor = .secondaryLabelColor
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    #else
      name.numberOfLines = 1
      detail.textColor = .secondaryLabel
      symbol.tintColor = .secondaryLabel
      symbol.contentMode = .scaleAspectFit
      isAccessibilityElement = true
      accessibilityTraits = .button
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (row: Self, _) in
        row.refreshFont()
      }
    #endif
    refreshFont()
    for child in [name, detail, symbol, badge] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func refreshFont() {
    name.font = .monospacedSystemFont(
      ofSize: NativeFont.preferredFont(forTextStyle: .body).pointSize,
      weight: .regular)
    invalidateIntrinsicContentSize()
  }

  func show(_ item: TerminalListItem) {
    name.setTerminalText(item.title)
    detail.isHidden = !item.isAgentTerminal
    badge.update(item.status)
    let icon = item.isAgentTerminal ? "sparkles.rectangle.stack" : "terminal"
    let label = [item.title, item.isAgentTerminal ? "Agent terminal" : nil, item.status.title]
      .compactMap { $0 }.joined(separator: ", ")
    #if os(macOS)
      symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      setAccessibilityLabel(label)
      needsLayout = true
    #else
      symbol.image = UIImage(systemName: icon)
      accessibilityLabel = label
      setNeedsLayout()
    #endif
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: CGSize {
    let height =
      ceil(name.intrinsicContentSize.height)
      + (detail.isHidden ? 0 : detail.intrinsicContentSize.height + 2)
    return CGSize(width: NativeView.noIntrinsicMetric, height: max(44, height + 14))
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      arrange(userInterfaceLayoutDirection == .rightToLeft)
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      arrange(effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  #endif

  private func arrange(_ mirrored: Bool) {
    let size = badge.intrinsicContentSize
    let width = min(size.width, max(0, bounds.width * 0.42))
    let textWidth = max(0, bounds.width - 60 - width)
    let left = mirrored ? 20 + width : 40
    let height = ceil(name.intrinsicContentSize.height)
    let detailHeight = detail.isHidden ? 0 : ceil(detail.intrinsicContentSize.height)
    let top = (bounds.height - height - detailHeight) / 2
    symbol.frame = CGRect(
      x: mirrored ? bounds.width - 30 : 10, y: bounds.midY - 10, width: 20, height: 20)
    name.frame = CGRect(x: left, y: top, width: textWidth, height: height)
    detail.frame = CGRect(x: left, y: name.frame.maxY, width: textWidth, height: detailHeight)
    badge.frame = CGRect(
      x: mirrored ? 12 : bounds.width - width - 12, y: bounds.midY - size.height / 2,
      width: width, height: size.height)
  }
}
