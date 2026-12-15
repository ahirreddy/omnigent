import CoreGraphics
import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct HarnessInputStyle: Equatable {
  let locale: Locale
  let rtl: Bool
  let enabled: Bool
  let size: CGFloat
  let bold: Bool

  init(_ values: NativeViewContext) {
    locale = values.locale
    rtl = values.layoutDirection == .rightToLeft
    enabled = values.isEnabled
    bold = values.legibilityWeight == .bold
    #if os(macOS)
      size = NSFont.preferredFont(forTextStyle: .caption1).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: values.dynamicTypeSize.category)
      size = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize
    #endif
  }

  var font: PlatformFont { .systemFont(ofSize: size, weight: bold ? .semibold : .regular) }

  func status(_ value: HarnessInputRows.Status) -> (title: String, symbol: String) {
    switch value {
    case .active: (String(localized: "Active", locale: locale), "play.fill")
    case .queued: (String(localized: "Queued", locale: locale), "clock")
    case .submitted: (String(localized: "Submitted", locale: locale), "paperplane")
    }
  }

  func title(_ promotion: HarnessInputRows.Promotion) -> String {
    PendingSubmission.title(startsAll: promotion.startsAll, locale: locale)
  }

  func hint(_ promotion: HarnessInputRows.Promotion) -> String {
    promotion.interrupts
      ? String(
        localized: "Interrupt the current response and start this queued message.", locale: locale)
      : String(localized: "Ask the harness to start its queued input now.", locale: locale)
  }
}

/// Frames are shared by the inline rows, reusable scrolling rows and their height delegates.
struct HarnessInputLayout {
  var icon: CGRect
  var title: CGRect
  var preview: CGRect
  var button: CGRect
  let height: CGFloat

  init(
    width: CGFloat, symbolSize: CGFloat, titleSize: CGSize, previewHeight: CGFloat,
    buttonSize: CGSize, rtl: Bool
  ) {
    let gap = Theme.Spacing.small
    let tiny = Theme.Spacing.tiny
    let symbol = min(symbolSize, width)
    let titleStart = min(width, symbol + Theme.Spacing.extraSmall)
    let titleWidth = min(titleSize.width, width - titleStart)
    let labelWidth = titleStart + titleWidth
    let hasButton = buttonSize.width > 0
    let buttonWidth = min(width, buttonSize.width)
    let inline = width >= labelWidth + gap + 144 + (hasButton ? gap + buttonWidth : 0)
    let wrapButton = hasButton && !inline && labelWidth + gap + buttonWidth > width
    let topHeight = max(titleSize.height, wrapButton ? 0 : buttonSize.height, symbol)
    icon = CGRect(x: 0, y: (topHeight - symbol) / 2, width: symbol, height: symbol)
    title = CGRect(
      x: titleStart, y: (topHeight - titleSize.height) / 2, width: titleWidth,
      height: titleSize.height)
    let buttonOrigin = CGPoint(
      x: inline ? width - buttonWidth : (wrapButton ? 0 : labelWidth + gap),
      y: wrapButton ? topHeight + tiny : (topHeight - buttonSize.height) / 2)
    button = CGRect(
      origin: buttonOrigin, size: CGSize(width: buttonWidth, height: buttonSize.height))
    if inline {
      let start = labelWidth + gap
      let end = hasButton ? button.minX - gap : width
      preview = CGRect(
        x: start, y: (topHeight - titleSize.height) / 2, width: end - start,
        height: titleSize.height)
      height = topHeight
    } else {
      let top = max(topHeight, button.maxY) + tiny
      preview = CGRect(x: 0, y: top, width: width, height: previewHeight)
      height = preview.maxY
    }
    if rtl {
      icon.origin.x = width - icon.maxX
      title.origin.x = width - title.maxX
      preview.origin.x = width - preview.maxX
      button.origin.x = width - button.maxX
    }
  }
}
