public import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Opens a URL in the user's default browser, outside the app.
public struct ExternalURLOpener {
  /// Opens `url`; returns whether the system accepted it.
  public var open: @MainActor (URL) async -> Bool

  /// Creates an opener.
  /// - Parameter open: Opens a URL; returns whether the system accepted it.
  public init(open: @escaping @MainActor (URL) async -> Bool) {
    self.open = open
  }

  /// Uses the supplied in-app browser for web pages when the preference is enabled.
  public func preferringInApp(_ enabled: Bool, openPage: @escaping @MainActor (URL) -> Void)
    -> Self
  {
    guard enabled else { return self }
    return Self { url in
      guard Self.opensInApp(url) else { return await open(url) }
      openPage(url)
      return true
    }
  }

  static func opensInApp(_ url: URL) -> Bool {
    ["http", "https"].contains(url.scheme?.lowercased() ?? "")
  }

  /// The system browser.
  public static let system = Self { url in
    #if os(macOS)
      NSWorkspace.shared.open(url)
    #else
      await UIApplication.shared.open(url)
    #endif
  }
}
