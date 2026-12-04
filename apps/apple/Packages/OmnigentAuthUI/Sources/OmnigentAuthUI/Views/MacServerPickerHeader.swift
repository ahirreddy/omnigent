#if os(macOS)
  import AppKit
  import SwiftUI

  /// The heading and optional connection notice above the URL field.
  final class MacServerPickerHeader: NSView {
    private let icon = NSImageView()
    private let heading = NSTextField(wrappingLabelWithString: ServerPickerView.heading)
    private let subtitle = NSTextField(wrappingLabelWithString: ServerPickerView.subtitle)
    private var bannerView: MacAuthBanner.Banner?
    private struct Heights {
      let width: CGFloat
      let heading: CGFloat
      let subtitle: CGFloat
      let banner: CGFloat
    }

    private var measured: Heights?
    private var banner: AuthBanner?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: nil)
      icon.symbolConfiguration = .init(pointSize: 30, weight: .regular)
      icon.contentTintColor = .secondaryLabelColor
      icon.setAccessibilityElement(false)
      heading.font = .systemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .semibold)
      heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
      heading.cell?.setAccessibilityRole(.init(rawValue: "AXHeading"))
      subtitle.font = .preferredFont(forTextStyle: .callout)
      subtitle.textColor = .secondaryLabelColor
      for view in [icon, heading, subtitle] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(
      banner value: AuthBanner?, retry: @escaping @MainActor () -> Void,
      environment: EnvironmentValues
    ) {
      let direction: NSUserInterfaceLayoutDirection =
        environment.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
      if direction != userInterfaceLayoutDirection || banner != value {
        measured = nil
        needsLayout = true
      }
      userInterfaceLayoutDirection = direction
      heading.alignment = direction == .rightToLeft ? .right : .left
      subtitle.alignment = heading.alignment
      banner = value
      if let value {
        let view = bannerView ?? MacAuthBanner.Banner(frame: .zero)
        if bannerView == nil {
          bannerView = view
          addSubview(view)
        }
        view.update(value, title: nil, retry: retry, environment: environment)
      } else {
        bannerView?.removeFromSuperview()
        bannerView = nil
      }
    }

    private func heights(at width: CGFloat) -> Heights {
      if let measured, measured.width == width { return measured }
      let result = Heights(
        width: width, heading: heading.authHeight(at: width),
        subtitle: subtitle.authHeight(at: width),
        banner: bannerView?.height(for: width) ?? 0
      )
      measured = result
      return result
    }

    func height(for width: CGFloat) -> CGFloat {
      let sizes = heights(at: width)
      return 36 + 10 + sizes.heading + 10 + sizes.subtitle
        + (bannerView == nil ? 0 : AuthMetrics.sectionSpacing + sizes.banner)
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      let sizes = heights(at: width)
      let iconWidth = min(width, max(0, icon.intrinsicContentSize.width))
      icon.frame = NSRect(
        x: userInterfaceLayoutDirection == .rightToLeft ? width - iconWidth : 0, y: 0,
        width: iconWidth, height: 36)
      heading.frame = NSRect(x: 0, y: 46, width: width, height: sizes.heading)
      subtitle.frame = NSRect(
        x: 0, y: heading.frame.maxY + 10, width: width, height: sizes.subtitle)
      bannerView?.frame = NSRect(
        x: 0, y: subtitle.frame.maxY + AuthMetrics.sectionSpacing, width: width,
        height: sizes.banner)
    }
  }
#endif
