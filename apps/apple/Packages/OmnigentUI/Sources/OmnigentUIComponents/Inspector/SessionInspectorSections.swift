import Foundation

/// The same grouping and ordering for the Mac form and the mobile table.
struct SessionInspectorSections: Equatable {
  let sessionID: String
  let facts: [SessionInspectorFact]
  let lifecycle: [Row]
  private(set) var usage: SectionReading.Usage?
  private(set) var todos: [SectionReading.Todo] = []
  private(set) var viewers: [SectionReading.Viewer] = []
  private(set) var files: [EventSection] = []
  private(set) var children: [EventSection] = []
  private(set) var environment: [EventSection] = []
  private(set) var others: [EventSection] = []

  init(_ state: ConversationViewState) {
    sessionID = state.header.id
    facts = SessionInspectorFact.rows(state)
    lifecycle = state.lifecycleRows
    for section in state.sections {
      switch section.id {
      case "status", "collaboration", "permission", "approval", "superseded", "startup":
        continue
      case "usage": usage = SectionReading.usage(section)
      case "todos": todos = SectionReading.todos(section)
      case "presence": viewers = SectionReading.viewers(section)
      case "sandbox", "mcp", "terminal-pending": environment.append(section)
      default:
        if section.id.hasPrefix("files-") {
          files.append(section)
        } else if section.id.hasPrefix("child-") {
          children.append(section)
        } else if section.id.hasPrefix("resource-") {
          environment.append(section)
        } else {
          others.append(section)
        }
      }
    }
  }
}

extension SectionReading.Usage {
  var contextLabel: String {
    "\(contextTokens?.formatted() ?? "?") of \(contextWindow?.formatted() ?? "?") context tokens"
  }

  var costLabel: String? { totalCost?.formatted(.currency(code: "USD")) }
}

/// Session resources and recorded activities share the same native disclosure and details.
struct SessionInspectorResource: Equatable {
  let section: EventSection
  let activitySymbol: String?

  init(_ section: EventSection) {
    self.section = section
    activitySymbol = nil
  }

  init(activity row: Row, expanded: Bool) {
    let activity = row.activity ?? Activity(kind: .unknown, title: "", summary: row.text)
    var lines = [activity.summary]
    if activity.isFailure {
      lines.append(String(localized: "Failed"))
    } else if let status = activity.status, !status.isEmpty {
      lines.append(status.replacingOccurrences(of: "_", with: " ").capitalized)
    } else if row.isStreaming {
      lines.append(String(localized: "Running"))
    }
    var summary = lines.filter { !$0.isEmpty }.joined(separator: " · ")
    if expanded, !activity.details.isEmpty, [.browser, .clientTask].contains(activity.kind) {
      if !summary.isEmpty { summary += "\n" }
      summary += String(localized: "Recorded activity only. Nothing runs on this device.")
    }
    section = EventSection(
      id: row.id, title: activity.title.isEmpty ? activity.kind.displayName : activity.title,
      summary: summary, details: activity.details)
    activitySymbol = activity.kind.systemImage
  }
}
