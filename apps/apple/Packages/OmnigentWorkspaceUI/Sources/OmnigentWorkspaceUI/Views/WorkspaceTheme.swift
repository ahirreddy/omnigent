public import Foundation
public import OmnigentPlatform

/// Colors and metrics for the workspace views, matching the web UI's diff and file panels.
public enum WorkspaceTheme {
  /// The monospaced body font, sized by Settings › Appearance › Code typography.
  public static var code: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  /// The line-number gutter font.
  public static var gutter: NativeFont { CodeTypography.shared.nativeFont(size: 11) }
  /// Row height for one code line.
  public static var lineHeight: CGFloat { (17 * CodeTypography.shared.scale).rounded() }

  /// Whether the workspace views animate: off when launched with
  /// `-OmnigentDisableAnimations YES`, as test processes are, so views change at once.
  static var animates = !UserDefaults.standard.bool(forKey: "OmnigentDisableAnimations")

}

extension WorkspaceFailure {
  var presentationTitle: String {
    switch kind {
    case .notConnected: "Not Connected"
    case .invalidInput: "Invalid Request"
    case .notFound: "Not Found"
    case .notChanged: "No Changes"
    case .unavailable: "No Workspace"
    case .forbidden: "No Access"
    case .runnerOffline: "Agent Is Asleep"
    case .searchDisabled: "Search Unavailable"
    case .searchFailed: "Search Failed"
    case .server: "Could Not Load"
    }
  }
}

/// The path context menu shared by tree rows, search results and changed files.
struct PathMenu {
  let path: String
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  /// A file, which can be shared and previewed; folders cannot.
  var isFile = true
  var leadingCommands: [Command] = []

}
