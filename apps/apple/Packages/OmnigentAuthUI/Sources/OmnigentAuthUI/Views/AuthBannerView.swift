#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A notice or a connection error above a form.
///
/// Errors show a short title, the core's message, and the server's refusal reason verbatim in its
/// own box as plain text after ``ServerText/escaped(_:limit:)``,
/// and selectable so it can be copied into a support request. Retryable errors offer Retry.
public struct AuthBannerView: AuthContent {
  private let banner: AuthBanner
  private let title: String?
  private let retry: (@MainActor () -> Void)?

  /// Creates a banner.
  /// - Parameters:
  ///   - banner: The notice or error.
  ///   - title: Replaces the error's own title, for a form that knows better (for example
  ///     "Couldn't sign in" on the password form).
  ///   - retry: Called by Retry; omit to hide Retry.
  public init(_ banner: AuthBanner, title: String? = nil, retry: (@MainActor () -> Void)? = nil) {
    self.banner = banner
    self.title = title
    self.retry = retry
  }

  /// Displays this notice or error and its available recovery action.
  public func render(in view: AuthView) { add(to: view) }

  func add(to view: AuthView, key: String = "banner") {
    #if os(macOS)
      let box = view.row(
        key, make: { MacAuthBanner.Banner(frame: .zero) },
        height: { $0.height(for: $1) })
      box.update(banner, title: title, retry: retry, environment: view.context)
    #else
      let box = view.row(
        key, make: { MobileAuthBanner(frame: .zero) }, height: { $0.height(at: $1) })
      box.show(banner, title: title, retry: retry, host: view)
    #endif
  }
}

extension SignInError {
  var symbol: String {
    switch category {
    case .transport: "wifi.exclamationmark"
    case .invalidUrl: "link.badge.plus"
    case .httpStatus, .decode, .auth, .oidc, .secureStore, .other:
      failure == .transport ? "wifi.exclamationmark" : "exclamationmark.triangle.fill"
    }
  }
}
