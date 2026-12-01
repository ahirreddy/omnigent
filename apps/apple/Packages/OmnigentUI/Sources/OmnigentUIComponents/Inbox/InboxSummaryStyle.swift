import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct InboxSummaryStyle: Equatable {
  let caption: PlatformFont
  let kind: PlatformFont
  let body: PlatformFont
  let headline: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let attention: PlatformColor
  let unread: PlatformColor
  let rtl: Bool

  init(_ environment: EnvironmentValues) {
    #if os(macOS)
      body = .preferredFont(forTextStyle: .callout)
      caption = .preferredFont(forTextStyle: .caption1)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      body = .preferredFont(forTextStyle: .callout, compatibleWith: traits)
      caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
    #endif
    headline = .systemFont(ofSize: body.pointSize, weight: .medium)
    kind = .systemFont(ofSize: caption.pointSize, weight: .semibold)
    primary = PlatformColor(ThemeColor.primary.resolve(in: environment))
    secondary = PlatformColor(Theme.secondary.resolve(in: environment))
    attention = PlatformColor(Theme.brandAccent.resolve(in: environment))
    unread = PlatformColor(Theme.unread.resolve(in: environment))
    rtl = environment.layoutDirection == .rightToLeft
  }

  func text(_ value: String, font: PlatformFont, color: PlatformColor) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = rtl ? .right : .left
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.lineBreakMode = .byWordWrapping
    return NSAttributedString(
      string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func markers(_ summary: InboxSummary) -> NSAttributedString {
    let result = NSMutableAttributedString(
      attributedString: text(
        summary.kind, font: kind, color: summary.unresolved ? attention : secondary))
    if summary.pinned {
      result.append(text("  ", font: caption, color: secondary))
      let attachment = NSTextAttachment()
      #if os(macOS)
        let config = NSImage.SymbolConfiguration(paletteColors: [secondary])
        attachment.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
      #else
        attachment.image = UIImage(systemName: "pin.fill")?.withTintColor(
          secondary, renderingMode: .alwaysOriginal)
      #endif
      attachment.bounds = CGRect(x: 0, y: 0, width: caption.capHeight, height: caption.capHeight)
      result.append(NSAttributedString(attachment: attachment))
      result.append(text(" Pinned", font: caption, color: secondary))
    }
    if summary.unread {
      result.append(text("  ● ", font: caption, color: unread))
      result.append(text("Unread", font: caption, color: secondary))
    }
    return result
  }
}
