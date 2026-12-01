import SwiftUI

struct DraftAttachmentStyle: Equatable {
  let textSize: CGFloat
  let detailSize: CGFloat
  let bold: Bool
  let rtl: Bool
  let enabled: Bool
  let highContrast: Bool
  let reduceMotion: Bool
  let locale: Locale
  let foreground: Color.Resolved
  let secondary: Color.Resolved
  let border: Color.Resolved
  let surface: Color.Resolved
  let failure: Color.Resolved

  init(_ environment: EnvironmentValues) {
    #if os(macOS)
      textSize = NSFont.preferredFont(forTextStyle: .caption1).pointSize
      detailSize = NSFont.preferredFont(forTextStyle: .caption2).pointSize
    #else
      let traits = UITraitCollection(
        preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
      textSize = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize
      detailSize = UIFont.preferredFont(forTextStyle: .caption2, compatibleWith: traits).pointSize
    #endif
    bold = environment.legibilityWeight == .bold
    rtl = environment.layoutDirection == .rightToLeft
    enabled = environment.isEnabled
    highContrast = environment.colorSchemeContrast == .increased
    reduceMotion = environment.accessibilityReduceMotion
    locale = environment.locale
    foreground = ThemeColor.primary.resolve(in: environment).resolve(in: environment)
    secondary = ThemeColor.secondary.resolve(in: environment).resolve(in: environment)
    border = ThemeColor.border.resolve(in: environment).resolve(in: environment)
    surface = ThemeColor.surface.resolve(in: environment).resolve(in: environment)
    failure = ThemeColor.failure.resolve(in: environment).resolve(in: environment)
  }

  var titleFont: PlatformFont { .systemFont(ofSize: textSize, weight: bold ? .semibold : .regular) }
  var detailFont: PlatformFont {
    .systemFont(ofSize: detailSize, weight: bold ? .semibold : .regular)
  }
  private func lineHeight(_ font: PlatformFont) -> CGFloat {
    ceil(font.ascender - font.descender + font.leading)
  }

  var titleHeight: CGFloat { lineHeight(titleFont) }
  var detailHeight: CGFloat { lineHeight(detailFont) }
  var iconSize: CGFloat { max(Theme.Control.icon, textSize) }
  var target: CGFloat {
    #if os(macOS)
      max(20, textSize + 6)
    #else
      max(Theme.Control.target, textSize + 6)
    #endif
  }
  var height: CGFloat { max(target, titleHeight + 2 * detailHeight + 2 * Theme.Spacing.extraSmall) }
  var stripHeight: CGFloat { height + 2 * Theme.Spacing.tiny }

  func width(of file: DraftAttachment, retry: Bool, remove: Bool) -> CGFloat {
    let status: String
    if case .uploading = file.state {
      status = "Uploading 100%"
    } else {
      status = file.statusText(locale: locale)
    }
    let titleWidth = file.title.size(withAttributes: [.font: titleFont]).width
    let statusWidth = status.size(withAttributes: [.font: detailFont]).width
    let actionCount = (retry ? 1 : 0) + (remove ? 1 : 0)
    return 2 * Theme.Spacing.small + iconSize + Theme.Spacing.extraSmall
      + min(200 * max(1, textSize / 13), ceil(max(titleWidth, statusWidth)))
      + CGFloat(actionCount) * (target + Theme.Spacing.tiny)
  }
}
