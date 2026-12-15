import CoreGraphics

enum TabMetrics {
  #if os(macOS)
    static let height: CGFloat = 30
    static let stripHeight: CGFloat = 38
  #else
    static let height: CGFloat = 34
    static let stripHeight: CGFloat = 44
  #endif
  static let pinnedWidth: CGFloat = 38

  static func pinnedGroupWidth(count: Int) -> CGFloat {
    CGFloat(count) * Self.pinnedWidth + CGFloat(max(0, count - 1)) * Self.spacing
  }

  /// A background tab's narrowest: its icon, a status mark and about fourteen characters. Below
  /// this the strip scrolls.
  static let minWidth: CGFloat = 140
  /// Room for an icon and a short title in the phone navigation bar.
  static let compactMinWidth: CGFloat = 96
  /// A split strip section's narrowest, so the pane's tab keeps a readable title.
  static let sectionMinWidth: CGFloat = 180
  /// The close button's glyph frame: the Mac's 20 pt minimum. Touch extends its hit area to
  /// ``touchTarget`` without changing the layout.
  static let closeSize: CGFloat = 20
  /// The smallest touch target (HIG).
  static let touchTarget: CGFloat = 44
  static let maxWidth: CGFloat = 224
  /// The selected tab's width once the others shrink below it.
  static let selectedWidth: CGFloat = 200
  static let spacing: CGFloat = 2
}

/// Accessibility metadata shared by the desktop and touch controls.
enum TabItemView {
  /// The tab's name for VoiceOver: its title, then the agent's badge, so the badge is heard
  /// with the tab.
  /// - Parameter tab: The tab.
  /// - Returns: The text.
  static func accessibilityLabel(_ tab: TabItemState) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.insert("Pane \(number)", at: 0) }
    if let agent = tab.agentControl { parts.append(agent.label) }
    return parts.joined(separator: ", ")
  }

  /// What VoiceOver reads after the title.
  /// - Parameters:
  ///   - tab: The tab.
  ///   - isVisibleInOtherPane: The split window's other pane shows it.
  /// - Returns: The text.
  static func accessibilityValue(_ tab: TabItemState, isVisibleInOtherPane: Bool) -> String {
    var parts = [tab.kind.label]
    if tab.paneNumber == nil, let pane = tab.pane {
      parts.append("\(pane.label) pane")
    }
    if isVisibleInOtherPane { parts.append("Shown") }
    if let status = tab.status.label { parts.append(status) }
    if tab.isPinned { parts.append("Pinned") }
    if tab.isReadOnly { parts.append("Read only") }
    if tab.isPlayingAudio { parts.append("Playing audio") }
    return parts.joined(separator: ", ")
  }
}

/// Pin, Duplicate, Move to New Window, the split view, Copy Link and the Close commands. A tab
/// that cannot close keeps the items, disabled, as menus do on the Mac.
struct TabContextMenu {
  let tab: TabItemState
  let actions: TabActions
  let canCloseToRight: Bool
  var isSplit = false
  var numberedPanes: [TabItemState] = []
}
