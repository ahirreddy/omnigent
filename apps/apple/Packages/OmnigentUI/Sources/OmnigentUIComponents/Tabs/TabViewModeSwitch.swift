import CoreGraphics

/// Metrics and accessible names shared by the native mode switches.
enum TabViewModeSwitch {
  /// One side's size: the tab's icon, with room to hit it.
  #if os(macOS)
    static let side = CGSize(width: 25, height: 22)
  #else
    static let side = CGSize(width: 22, height: 20)
  #endif

  static let label = "Chat or Terminal"
  static let groupIdentifier = "session-view-mode"
  static let shown = "Shown"
  static func identifier(_ side: SessionViewMode) -> String { "tab-view-mode-\(side.rawValue)" }
  static func help(_ side: SessionViewMode) -> String {
    "Show the session's \(side.title.lowercased()) (Option-Command-\\)"
  }

  static let radius = Theme.Radius.small - 2

}
