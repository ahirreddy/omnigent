public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

extension BrowserProfileColor {
  /// The adaptive system color for the profile.
  @MainActor public var platformColor: NativeColor {
    switch self {
    case .blue: .systemBlue
    case .purple: .systemPurple
    case .pink: .systemPink
    case .red: .systemRed
    case .orange: .systemOrange
    case .yellow: .systemYellow
    case .green: .systemGreen
    case .teal: .systemTeal
    case .gray: .systemGray
    }
  }

  /// Display name.
  public var displayName: String { rawValue.capitalized }
}

extension BrowserProfileAvatar {
  /// The same profile portrait for toolbars, menus and the profile editor.
  @MainActor public static func image(for profile: BrowserUserProfile?, size: CGFloat = 18)
    -> NativeImage
  {
    let side = max(1, size)
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let tint = profile?.color.platformColor ?? .systemGray
    #if os(macOS)
      let image = NSImage(size: bounds.size, flipped: false) { _ in
        let circle = NSBezierPath(ovalIn: bounds)
        let light = tint.blended(withFraction: 0.22, of: .white) ?? tint
        NSGradient(starting: light, ending: tint)?.draw(in: circle, angle: -90)
        drawMark(profile, in: bounds)
        return true
      }
      image.accessibilityDescription = profile?.name ?? "Deleted profile"
      return image
    #else
      return UIGraphicsImageRenderer(size: bounds.size).image { context in
        let circle = UIBezierPath(ovalIn: bounds)
        circle.addClip()
        tint.setFill()
        circle.fill()
        let colors = [UIColor.white.withAlphaComponent(0.22).cgColor, UIColor.clear.cgColor]
        if let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil) {
          context.cgContext.drawLinearGradient(
            gradient, start: .zero,
            end: CGPoint(x: 0, y: side), options: [])
        }
        drawMark(profile, in: bounds)
      }
    #endif
  }

  @MainActor private static func drawMark(_ profile: BrowserUserProfile?, in bounds: CGRect) {
    let mark = profile?.avatar ?? .symbol("person.fill")
    let text: String
    let font: NativeFont
    switch mark {
    case .symbol(let name):
      let style = NativeImage.SymbolConfiguration(pointSize: bounds.width * 0.5, weight: .semibold)
      #if os(macOS)
        let config = style.applying(.init(paletteColors: [.white]))
        let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
      #else
        let symbol = UIImage(systemName: name, withConfiguration: style)?
          .withTintColor(.white, renderingMode: .alwaysOriginal)
      #endif
      guard let symbol else { return }
      let origin = CGPoint(
        x: bounds.midX - symbol.size.width / 2, y: bounds.midY - symbol.size.height / 2)
      symbol.draw(in: CGRect(origin: origin, size: symbol.size))
      return
    case .initials:
      text = profile?.initials ?? "?"
      font = .systemFont(ofSize: bounds.width * 0.42, weight: .semibold)
    case .emoji(let emoji):
      text = emoji
      font = .systemFont(ofSize: bounds.width * 0.6)
    }
    let label = NSAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: NativeColor.white])
    let size = label.size()
    label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
  }
}

/// Avatar and name with a tinted capsule.
final class BrowserProfileChip: NativeLayoutView {
  private let avatar = BrowserImageView()
  private let name = BrowserLabel.browserLabel("")
  private var current: BrowserUserProfile?
  private let showsName: Bool

  init(profile: BrowserUserProfile?, showsName: Bool = true) {
    self.showsName = showsName
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
    #else
      isAccessibilityElement = true
    #endif
    name.font = .preferredFont(forTextStyle: .callout)
    addSubview(avatar)
    if showsName { addSubview(name) }
    setProfile(profile)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func setProfile(_ profile: BrowserUserProfile?) {
    guard profile != current || avatar.image == nil else { return }
    current = profile
    avatar.image = BrowserProfileAvatar.image(for: profile, size: 16)
    name.browserText = profile?.name ?? "Deleted"
    let title = "Profile \(profile?.name ?? "deleted")"
    #if os(macOS)
      setAccessibilityLabel(title)
    #else
      accessibilityLabel = title
    #endif
    invalidateIntrinsicContentSize()
    requestLayout()
  }

  override var intrinsicContentSize: CGSize {
    CGSize(width: showsName ? 32 + ceil(name.intrinsicContentSize.width) : 22, height: 22)
  }

  override func arrange(in rect: CGRect) {
    let tint = (current?.color.platformColor ?? .systemGray).withAlphaComponent(0.16)
    #if os(macOS)
      layer?.backgroundColor = tint.cgColor
      layer?.cornerRadius = rect.height / 2
    #else
      backgroundColor = tint
      layer.cornerRadius = rect.height / 2
    #endif
    avatar.frame = CGRect(
      x: isLayoutRightToLeft ? rect.width - 19 : 3, y: rect.midY - 8, width: 16, height: 16)
    let height = name.intrinsicContentSize.height
    name.frame = CGRect(
      x: isLayoutRightToLeft ? 8 : 24, y: rect.midY - height / 2,
      width: max(0, rect.width - 32), height: height)
  }
}
