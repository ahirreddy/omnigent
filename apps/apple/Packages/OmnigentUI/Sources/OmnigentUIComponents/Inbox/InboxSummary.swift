import Foundation

/// The visible and spoken strings of an Inbox summary, independent of the expanded detail.
struct InboxSummary: Equatable {
  let kind: String
  let headline: String
  let source: String
  let execution: String
  let age: String
  let pinned: Bool
  let unread: Bool
  let unresolved: Bool

  init(_ item: InboxItem, now: Date) {
    if item.isUnresolved {
      kind = "Needs you"
    } else if let suggestion = item.suggestion {
      kind = suggestion.kindLabel
    } else if !item.isUnread {
      kind = "Read"
    } else if item.kind == .unread {
      kind = item.isError ? "Error" : "Done"
    } else {
      kind = item.kind.title
    }
    let preview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = item.decision?.title ?? ""
    headline = preview.isEmpty ? (fallback.isEmpty ? item.kind.title : fallback) : preview
    source = [item.sessionTitle, item.agentName].filter { !$0.isEmpty }.joined(separator: " · ")
    execution = item.executionContext
    if item.isUnresolved, let since = item.waitingSince {
      age = "Waiting \(RelativeTime.short(since, now: now))"
    } else if item.kind == .suggestion || item.kind == .automationFailure {
      age = RelativeTime.short(item.date, now: now)
    } else {
      age = "Last activity \(RelativeTime.short(item.date, now: now))"
    }
    pinned = item.isPinned
    unread = item.isUnread
    unresolved = item.isUnresolved
  }

  var lines: [String] {
    [kind, pinned ? "Pinned" : "", unread ? "Unread" : "", age, headline, source, execution]
      .filter { !$0.isEmpty }
  }
}
