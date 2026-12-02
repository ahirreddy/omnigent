import Foundation
import OmnigentWorkspaceUI

/// Values displayed in the docked overview and the cost popover.
struct SessionOverviewRow: Equatable, Identifiable {
  enum ID: Hashable {
    case cost
    case model(String)
    case tokens, files, lines, agents
    case agent(String)
    case failure
  }

  let id: ID
  let title: String
  var value = ""
  var removed: String?

  var accessibilityID: String? {
    switch id {
    case .cost: "session-overview-cost"
    case .files: "session-overview-files"
    case .lines: "session-overview-lines"
    case .agent where !value.isEmpty: "subagent-cost"
    default: nil
    }
  }

  var help: String? {
    switch id {
    case .model: return title
    case .agent where !value.isEmpty:
      return value.hasPrefix("~") ? String(localized: "Estimated cost") : String(localized: "Cost")
    default: return nil
    }
  }

  var spokenValue: String {
    switch id {
    case .agent where !value.isEmpty:
      return value.hasPrefix("~")
        ? String(localized: "Estimated cost \(value)") : String(localized: "Cost \(value)")
    case .lines: return [value, removed].compactMap { $0 }.joined(separator: ", ")
    default: return value
    }
  }

  static func rows(
    usage: SessionOverviewReading, changes: ChangesList?, children: [EventSection],
    tags: [String: String], failure: String?
  ) -> [Self] {
    var rows = [
      Self(
        id: .cost, title: String(localized: "Session cost"),
        value: usage.cost ?? String(localized: "Unavailable"))
    ]
    for model in usage.models {
      rows.append(Self(id: .model(model.model), title: model.model, value: model.cost))
    }
    if let tokens = usage.tokens {
      rows.append(
        Self(
          id: .tokens, title: String(localized: "Tokens"),
          value: SessionOverviewReading.tokens(tokens)))
    }
    if let changes, !changes.files.isEmpty {
      rows.append(
        Self(
          id: .files, title: String(localized: "Files changed"),
          value: changes.files.count.formatted()))
      if changes.files.contains(where: { $0.linesAdded != nil || $0.linesRemoved != nil }) {
        rows.append(
          Self(
            id: .lines, title: String(localized: "Lines"),
            value: "+\(changes.totals.linesAdded.formatted())",
            removed: "\u{2212}\(changes.totals.linesRemoved.formatted())"))
      }
    }
    if !children.isEmpty {
      rows.append(Self(id: .agents, title: String(localized: "Sub-agents")))
      for child in children {
        rows.append(
          Self(
            id: .agent(child.id), title: child.title,
            value: child.sessionId.flatMap { tags[$0] } ?? ""))
      }
      if let failure {
        rows.append(Self(id: .failure, title: String(localized: "Costs unavailable: \(failure)")))
      }
    }
    return rows
  }
}
