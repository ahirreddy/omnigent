import Foundation

/// A verb-first command lets the user find the session and review its action before running it.
nonisolated struct PaletteSessionVerb: Hashable {
  let id: String
  let label: String
  let symbol: String

  var includesArchived: Bool { id == "unarchive" || id == "delete" }
  var question: String {
    label.replacingOccurrences(of: "a session", with: "which session", options: .caseInsensitive)
      + "?"
  }

  var entry: PaletteEntry {
    PaletteEntry(
      id: "pick-\(id)", title: "\(label)…", detail: "Any session", symbol: symbol,
      keywords: ["other session", "sidebar"], target: .pickSession(id))
  }

  static let all = [
    Self(
      id: "add-sibling", label: "Add a nested agent to a session", symbol: "plus.square.on.square"),
    Self(id: "pin", label: "Pin a session", symbol: "pin"),
    Self(id: "unpin", label: "Unpin a session", symbol: "pin.slash"),
    Self(id: "share", label: "Share a session", symbol: "person.badge.plus"),
    Self(id: "fork", label: "Fork a session", symbol: "arrow.triangle.branch"),
    Self(id: "rename", label: "Rename a session", symbol: "pencil"),
    Self(id: "mark-unread", label: "Mark a session as unread", symbol: "envelope.badge"),
    Self(id: "mark-read", label: "Mark a session as read", symbol: "envelope.open"),
    Self(
      id: "create-automation", label: "Create an automation from a session",
      symbol: "clock.arrow.circlepath"),
    Self(id: "move-to-project", label: "Add a session to a project", symbol: "folder"),
    Self(id: "move-to-nest", label: "Move a session to a nest", symbol: "square.on.square"),
    Self(id: "stop", label: "Stop a session", symbol: "stop.circle"),
    Self(id: "archive", label: "Archive a session", symbol: "archivebox"),
    Self(id: "unarchive", label: "Unarchive a session", symbol: "tray.and.arrow.up"),
    Self(id: "delete", label: "Delete a session", symbol: "trash"),
    Self(id: "leave", label: "Leave a session", symbol: "rectangle.portrait.and.arrow.right"),
  ]

  func matches(_ entry: PaletteEntry) -> Bool {
    guard case .sessionCommand(_, _, let action) = entry.target else { return false }
    return action == id || action.hasPrefix(id + ":")
  }
}

nonisolated enum PaletteSessionPage: Hashable {
  case root
  case picker(PaletteSessionVerb)
  case actions(id: String, title: String, verb: PaletteSessionVerb?)
}

nonisolated struct PaletteReturnPoint {
  let page: PaletteSessionPage
  let query: String
  let selection: String?
  let matches: PaletteSearchResults
  let limit: Int
}
