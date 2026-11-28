internal import Foundation

/// What an extension may do, worded like Chrome's install dialog, so the user decides with the
/// same information Chrome gives.
nonisolated public enum BrowserExtensionPermissions {
  /// Chrome's warning for each API permission that has one, in Chrome's words where it has
  /// them. Permissions without a warning (storage, alarms, ...) are listed as they are.
  static let apiWarnings: [String: String] = [
    "bookmarks": "Read and change your bookmarks",
    "browsingData": "Delete your browsing data",
    "clipboardRead": "Read data you copy and paste",
    "clipboardWrite": "Modify data you copy and paste",
    "contentSettings":
      "Change your settings that control websites' access to features such as cookies, "
      + "JavaScript, camera and microphone",
    "debugger": "Access the page debugger backend",
    "declarativeNetRequest": "Block content on any page",
    "declarativeNetRequestFeedback": "Read your browsing history",
    "desktopCapture": "Capture content of your screen",
    "downloads": "Manage your downloads",
    "geolocation": "Detect your physical location",
    "history": "Read and change your browsing history",
    "management": "Manage your apps, extensions, and themes",
    "nativeMessaging": "Communicate with cooperating native applications",
    "notifications": "Display notifications",
    "privacy": "Change your privacy-related settings",
    "proxy": "Read and change all your data on all websites",
    "tabCapture": "Capture content of your screen",
    "tabGroups": "View and manage your tab groups",
    "tabs": "Read your browsing history",
    "topSites": "Read a list of your most frequently visited websites",
    "webNavigation": "Read your browsing history",
  ]

  /// Patterns that reach every site.
  static let everySite: Set<String> = [
    "<all_urls>", "*://*/*", "http://*/*", "https://*/*", "*://*/", "http://*/", "https://*/",
  ]

  /// The warnings to show before installing, most far-reaching first.
  /// - Parameter manifest: The extension's manifest.
  /// - Returns: One sentence per thing it may do.
  public static func warnings(for manifest: BrowserExtensionManifest) -> [String] {
    var warnings: [String] = []
    if let hosts = hostWarning(manifest.hostPatterns) { warnings.append(hosts) }
    for permission in manifest.permissions {
      if let warning = apiWarnings[permission], !warnings.contains(warning) {
        warnings.append(warning)
      }
    }
    return warnings
  }

  /// The API permissions that carry no warning of their own, for the details list.
  public static func quietPermissions(of manifest: BrowserExtensionManifest) -> [String] {
    manifest.permissions.filter { apiWarnings[$0] == nil }
  }

  /// Whether the extension can read and change every site.
  public static func readsEverySite(_ manifest: BrowserExtensionManifest) -> Bool {
    manifest.hostPatterns.contains { everySite.contains($0) || host(of: $0) == "*" }
  }

  static func hostWarning(_ patterns: [String]) -> String? {
    guard !patterns.isEmpty else { return nil }
    if patterns.contains(where: { everySite.contains($0) || host(of: $0) == "*" }) {
      return "Read and change all your data on all websites"
    }
    var hosts: [String] = []
    for pattern in patterns {
      guard let host = host(of: pattern), !hosts.contains(host) else { continue }
      hosts.append(host)
    }
    switch hosts.count {
    case 0: return nil
    case 1: return "Read and change your data on \(hosts[0])"
    case 2, 3:
      return "Read and change your data on "
        + hosts.dropLast().joined(separator: ", ") + " and \(hosts[hosts.count - 1])"
    default: return "Read and change your data on \(hosts.count) sites"
    }
  }

  /// The host of a match pattern (`*.example.com` included), or nil for a malformed one.
  static func host(of pattern: String) -> String? {
    guard let range = pattern.range(of: "://") else { return nil }
    let rest = pattern[range.upperBound...]
    let host = rest.prefix { $0 != "/" && $0 != ":" }
    return host.isEmpty ? nil : String(host)
  }
}
