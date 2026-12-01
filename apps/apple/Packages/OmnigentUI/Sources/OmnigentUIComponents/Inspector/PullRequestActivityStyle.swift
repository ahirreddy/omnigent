import SwiftUI

#if os(macOS)
  import AppKit
  typealias ActivityPlatformView = NSView
  typealias ActivityPlatformImage = NSImage
  typealias ActivityPlatformButton = NSButton
#else
  import UIKit
  typealias ActivityPlatformView = UIView
  typealias ActivityPlatformImage = UIImage
  typealias ActivityPlatformButton = UIButton
#endif

struct PullRequestActivityStyle: Equatable {
  let caption: PlatformFont
  let author: PlatformFont
  let commentAuthor: PlatformFont
  let code: PlatformFont
  let primary: PlatformColor
  let secondary: PlatformColor
  let link: PlatformColor
  let rtl: Bool

  init(_ environment: EnvironmentValues) {
    #if os(macOS)
      caption = .preferredFont(forTextStyle: .caption1)
      let callout = PlatformFont.preferredFont(forTextStyle: .callout)
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      caption = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let callout = PlatformFont.preferredFont(forTextStyle: .callout, compatibleWith: traits)
    #endif
    author = .systemFont(ofSize: caption.pointSize, weight: .medium)
    commentAuthor = .systemFont(ofSize: callout.pointSize, weight: .semibold)
    code = .monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
    primary = PlatformColor(ThemeColor.primary.resolve(in: environment))
    secondary = PlatformColor(ThemeColor.secondary.resolve(in: environment))
    link = PlatformColor(ThemeColor.link.resolve(in: environment))
    rtl = environment.layoutDirection == .rightToLeft
  }

  func text(_ string: String, font: PlatformFont, color: PlatformColor, wrap: Bool = false)
    -> NSAttributedString
  {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = rtl ? .right : .left
    paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
    paragraph.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
    return NSAttributedString(
      string: string,
      attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
  }

  func text(for activity: PullRequestActivity) -> NSAttributedString {
    let line = NSMutableAttributedString(string: "")
    for part in activity.parts {
      let font: PlatformFont
      switch part.font {
      case .text: font = caption
      case .author: font = activity.isComment ? commentAuthor : author
      case .code: font = code
      }
      if line.length > 0 { line.append(text(" ", font: caption, color: secondary)) }
      line.append(
        text(
          part.text, font: font, color: part.font == .author ? primary : secondary,
          wrap: !activity.isComment))
    }
    return line
  }

  func symbol(_ name: String, color: PlatformColor) -> ActivityPlatformImage? {
    #if os(macOS)
      NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
        .init(paletteColors: [color]))
    #else
      UIImage(systemName: name)?.withTintColor(color, renderingMode: .alwaysOriginal)
    #endif
  }
}
