public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The server operator's branding, as the web's `useBranding`: the name the app calls itself, the
/// logo in place of the mascot, and whether "Powered by Omnigent" shows.
nonisolated public struct AppBranding: Hashable, Sendable {
  /// The built-in name.
  public static let defaultAppName = "Omnigent"

  /// The operator's name for the app, when set.
  public var appName: String?
  /// The main logo's image bytes, once read.
  public var logo: Data?
  /// "Powered by Omnigent" shows under the new-session page.
  public var poweredBy: Bool

  /// Creates branding.
  public init(appName: String? = nil, logo: Data? = nil, poweredBy: Bool = false) {
    self.appName = appName
    self.logo = logo
    self.poweredBy = poweredBy
  }

  /// The name to show: the operator's, else "Omnigent".
  public var name: String { appName ?? Self.defaultAppName }

  /// The logo as an image; `nil` when there is none or it doesn't decode, and the mascot shows.
  public var logoImage: NativeImage? {
    guard let logo else { return nil }
    return NativeImage(data: logo)
  }
}

extension NativeViewContext {
  /// The connected server's branding; `nil` for the built-in look.
  public var appBranding: AppBranding? {
    get { self[AppBrandingOption.self] }
    set { self[AppBrandingOption.self] = newValue }
  }

  private enum AppBrandingOption: NativeContextKey {
    static let defaultValue: AppBranding? = nil
  }
}

/// "Powered by [Otto] Omnigent", under a branded new-session page, as the web's footer.
struct PoweredByFooter {
  func makeView(in context: NativeViewContext) -> NativeView {
    let footer = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall, alignment: .center)
    footer.append(context.formDetail("Powered by"))
    let mark = OttoView().makeView(in: context)
    #if os(macOS)
      mark.setAccessibilityElement(false)
    #else
      mark.isAccessibilityElement = false
    #endif
    footer.append(SizedContent(mark, width: 16, height: 16))
    footer.append(
      contentLabel(
        AppBranding.defaultAppName, font: context.font(.caption1, weight: .medium),
        color: .secondaryText))
    return footer.named("new-session-powered-by")
  }
}
