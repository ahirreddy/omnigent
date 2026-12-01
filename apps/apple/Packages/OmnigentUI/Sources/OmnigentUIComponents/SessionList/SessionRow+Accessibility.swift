import SwiftUI

extension SessionRow {
  /// How the row's parts read: as one element, or each on its own while the title is edited.
  static func accessibilityChildren(isRenaming: Bool) -> AccessibilityChildBehavior {
    isRenaming ? .contain : .combine
  }

  func accessibilityText(for metadata: [Detail]) -> String {
    var parts = [session.title]
    if let project { parts.append(project.name) }
    let status = accessibilityStatus
    if let status { parts.append(status) }
    if isUnread, status != SessionAttentionState.unread.label {
      parts.append(SessionAttentionState.unread.label)
    }
    if let goal = info.goal { parts.append(goal.detail) }
    if info.isDisconnected { parts.append(info.disconnectedLabel) }
    if session.isPinned { parts.append("Pinned") }
    if session.isMuted { parts.append("Muted") }
    if info.isShared { parts.append("Shared") }
    parts.append(contentsOf: metadata.map { "\($0.kind.title) \($0.value)" })
    parts.append("updated \(RelativeTime.short(session.updatedDate, now: now ?? Date())) ago")
    return parts.joined(separator: ", ")
  }

  var workMarker: SidebarMarker {
    .work(backgroundOnly: info.backgroundOnly, unread: isUnread)
  }

  private var accessibilityStatus: String? {
    switch session.attention {
    case .needsYou: attention > 1 ? "Needs you, \(attention) requests" : "Needs you"
    case .failed, .unread: session.attention.label
    case .working: workMarker.accessibilityText
    case .idle: info.hasDraft && !info.isDisconnected ? "Draft" : nil
    }
  }
}
