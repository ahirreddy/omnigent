#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where the sign-in UI is shown.
public enum AuthPresentation: Hashable, Sendable {
  /// Centered in a window or a full-screen view.
  case window
  /// In a sheet: a fixed card width on the Mac, the sheet's width elsewhere.
  case sheet
}

enum AuthMetrics {
  static let cardWidth: CGFloat = 440
  static let cardPadding: CGFloat = 28
  static let compactPadding: CGFloat = 20
  static let sectionSpacing: CGFloat = 18
  static let radius: CGFloat = 12
  static let fieldSpacing: CGFloat = 6
}

extension AuthView {
  func heading(
    _ title: String, icon: String, subtitle: String? = nil, progress: Bool = false,
    identifier: String? = nil
  ) {
    let badge = row("badge", make: { AuthBadge() }, height: { _, _ in 36 })
    badge.show(title, icon: icon, progress: progress, rtl: context.rtl)
    label("heading", title, style: .title2, weight: .semibold, gap: 10)
    if let subtitle {
      label("subtitle", subtitle, secondary: true, gap: 10)
    }
    identify(identifier)
  }

  @discardableResult
  func label(
    _ key: String, _ text: String, style: AuthFont.TextStyle = .callout,
    weight: AuthFont.Weight = .regular, secondary: Bool = false,
    gap: CGFloat = AuthMetrics.sectionSpacing
  ) -> AuthLabel {
    let label = row(
      key, gap: gap, make: { AuthLabel.authText() }, height: { $0.authHeight(at: $1) })
    label.authConfigure(
      text, font: authFont(style, weight: weight), secondary: secondary, rtl: context.rtl)
    if style == .title2 {
      #if os(macOS)
        label.setAccessibilityRole(.init(rawValue: "AXHeading"))
        label.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
      #else
        label.accessibilityTraits.insert(.header)
      #endif
    }
    return label
  }

  func authFont(_ style: AuthFont.TextStyle, weight: AuthFont.Weight = .regular) -> AuthFont {
    #if os(macOS)
      let font = NSFont.preferredFont(forTextStyle: style)
    #else
      let font = UIFont.preferredFont(forTextStyle: style, compatibleWith: traitCollection)
    #endif
    return weight == .regular ? font : .systemFont(ofSize: font.pointSize, weight: weight)
  }

  func selectable(
    _ key: String, _ text: String, font: AuthFont, label: String? = nil,
    gap: CGFloat = AuthMetrics.fieldSpacing
  ) {
    #if os(macOS)
      let control = self.label(key, text, gap: gap)
      control.font = font
      control.isSelectable = true
      control.setAccessibilityLabel(label)
      control.cell?.setAccessibilityIdentifier(key)
    #else
      let control = row(
        key, gap: gap, make: { UITextView() },
        height: { $0.sizeThatFits(CGSize(width: $1, height: .greatestFiniteMagnitude)).height })
      control.font = font
      control.isScrollEnabled = false
      control.isEditable = false
      control.isSelectable = true
      control.backgroundColor = .clear
      control.textContainer.lineFragmentPadding = 0
      control.textContainerInset = .zero
      if control.text != text { control.text = text }
      control.accessibilityLabel = label
      control.textAlignment = context.rtl ? .right : .left
    #endif
    control.identify(key)
  }

  func serverSummary(_ server: ServerIdentity) {
    let summary = row(
      "summary", make: { ServerSummary(frame: .zero) }, height: { view, _ in view.height })
    summary.show(server, in: self)
  }
}

extension AuthPlatformView {
  func identify(_ name: String?) {
    #if os(macOS)
      setAccessibilityIdentifier(name ?? "")
    #else
      accessibilityIdentifier = name
    #endif
  }

  func requestLayout() {
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }
}

extension AuthLabel {
  static func authText() -> AuthLabel {
    #if os(macOS)
      NSTextField(wrappingLabelWithString: "")
    #else
      let label = UILabel()
      label.numberOfLines = 0
      return label
    #endif
  }

  #if os(iOS)
    func authHeight(at width: CGFloat) -> CGFloat {
      ceil(sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height)
    }
  #endif

  func authConfigure(_ text: String, font: AuthFont, secondary: Bool = false, rtl: Bool) {
    self.font = font
    #if os(macOS)
      if stringValue != text { stringValue = text }
      textColor = secondary ? .secondaryLabelColor : .labelColor
      alignment = rtl ? .right : .left
    #else
      if self.text != text { self.text = text }
      textColor = secondary ? .secondaryLabel : .label
      textAlignment = rtl ? .right : .left
    #endif
  }
}

private final class AuthBadge: AuthSurface {
  private let symbol = AuthImageView()
  #if os(macOS)
    private let spinner = NSProgressIndicator()
  #else
    private let spinner = UIActivityIndicatorView(style: .large)
  #endif
  private var rtl = false

  func show(_ title: String, icon: String, progress: Bool, rtl: Bool) {
    self.rtl = rtl
    if subviews.isEmpty {
      addSubview(spinner)
      addSubview(symbol)
    }
    symbol.isHidden = progress
    spinner.isHidden = !progress
    #if os(macOS)
      symbol.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
      symbol.symbolConfiguration = .init(pointSize: 30, weight: .regular)
      symbol.contentTintColor = .secondaryLabelColor
      symbol.setAccessibilityElement(false)
      spinner.style = .spinning
      spinner.controlSize = .large
      spinner.setAccessibilityLabel(title)
      if progress { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    #else
      symbol.image = UIImage(
        systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 30))
      symbol.contentMode = .scaleAspectFit
      symbol.tintColor = .secondaryLabel
      spinner.accessibilityLabel = title
      spinner.isAccessibilityElement = progress
      if progress { spinner.startAnimating() } else { spinner.stopAnimating() }
    #endif
    requestLayout()
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      position()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      position()
    }
  #endif

  private func position() {
    let frame = CGRect(x: rtl ? bounds.width - 36 : 0, y: 0, width: 36, height: 36)
    symbol.frame = frame
    spinner.frame = frame
  }
}
