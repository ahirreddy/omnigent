import SwiftUI

struct SessionRowAccessibilityText {
  let summary: String
  let updated: Date

  func label(at date: Date) -> String {
    "\(summary), updated \(RelativeTime.short(updated, now: date)) ago"
  }
}

extension SessionRow {
  /// How the row's parts read: as one element, or each on its own while the title is edited.
  static func accessibilityChildren(isRenaming: Bool) -> AccessibilityChildBehavior {
    isRenaming ? .contain : .combine
  }

  func accessibilityText(for metadata: [Detail]) -> String {
    accessibilityDescription(for: metadata).label(at: now ?? Date())
  }

  func accessibilityDescription(for metadata: [Detail]) -> SessionRowAccessibilityText {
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
    return .init(summary: parts.joined(separator: ", "), updated: session.updatedDate)
  }

  var activityMarker: SidebarMarker? {
    SidebarMarker.activity(
      session.attention, backgroundOnly: info.backgroundOnly, unread: isUnread, requests: attention)
  }

  func help(for marker: SidebarMarker) -> String {
    switch marker {
    case .needsYou(let count): NeedsYouCapsule.help(requests: count)
    case .failed: session.failureMessage.map { "Failed: \($0)" } ?? marker.accessibilityText
    default: marker.accessibilityText
    }
  }

  private var accessibilityStatus: String? {
    if let marker = activityMarker { return marker.accessibilityText }
    if session.attention == .unread { return SessionAttentionState.unread.label }
    return info.hasDraft && !info.isDisconnected ? "Draft" : nil
  }
}
