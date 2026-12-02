import Foundation

enum SidebarNavigationItem: Hashable {
  case newSession, automations, workflows, pagesFailure, inbox, gadgets, canvas, usage
  case grid(SidebarGrid)
  case extensionPage(SidebarExtensionEntry)
  case filter(SessionFilter)

  static func rows(_ state: SidebarViewState, gadgets: Bool, filters: Bool) -> [Self] {
    var rows: [Self] = [.newSession]
    if state.showsAutomations { rows.append(.automations) }
    if state.showsWorkflows { rows.append(.workflows) }
    if state.pagesFailure != nil { rows.append(.pagesFailure) }
    rows.append(.inbox)
    if gadgets { rows.append(.gadgets) }
    if state.showsCanvas { rows.append(.canvas) }
    rows += state.extensionEntries.map(Self.extensionPage)
    if state.showsUsage { rows.append(.usage) }
    if filters { rows += [.filter(.running), .filter(.needsResponse)] }
    return rows
  }

  struct LabelInfo: Equatable {
    var title: String
    var symbol: String
    var identifier: String
  }

  var labelInfo: LabelInfo? {
    switch self {
    case .newSession:
      .init(
        title: String(localized: "New session"), symbol: "plus.bubble",
        identifier: "sidebar-new-session")
    case .automations:
      .init(
        title: String(localized: "Automations"), symbol: "clock", identifier: "sidebar-automations")
    case .workflows:
      .init(
        title: String(localized: "Workflows"), symbol: "flowchart", identifier: "sidebar-workflows")
    case .inbox:
      .init(title: String(localized: "Inbox"), symbol: "tray", identifier: "sidebar-inbox")
    case .canvas:
      .init(
        title: String(localized: "Canvas"), symbol: "square.grid.2x2", identifier: "sidebar-canvas")
    case .usage:
      .init(title: String(localized: "Usage"), symbol: "creditcard", identifier: "sidebar-usage")
    case .grid(let grid): grid.labelInfo
    case .extensionPage(let entry):
      .init(
        title: entry.label, symbol: entry.systemImage, identifier: "sidebar-extension-\(entry.id)")
    case .filter(let filter):
      .init(
        title: filter.title, symbol: filter.systemImage,
        identifier: "quick-filter-\(filter.rawValue)")
    case .pagesFailure, .gadgets: nil
    }
  }

  var title: String? { destination == nil ? nil : labelInfo?.title }

  func isSelected(in state: SidebarViewState, selection: SidebarDestination?) -> Bool {
    if case .filter(let filter) = self { return state.quickFilter == filter }
    return destination != nil && selection == destination
      && !(self == .newSession && state.composesInFolder)
  }

  var destination: SidebarDestination? {
    switch self {
    case .newSession: .newSession
    case .inbox: .inbox
    case .automations: .automations
    case .workflows: .workflows
    case .canvas: .canvas
    case .usage: .usage
    case .grid(let grid): .grid(grid.id)
    case .extensionPage(let entry): entry.destination
    case .pagesFailure, .gadgets, .filter: nil
    }
  }
}

extension SessionFilter {
  func sidebarHelp(active: Bool) -> String {
    active ? "Show all sessions" : "Show only: \(title)"
  }

  func sidebarHint(active: Bool) -> String {
    active ? "Shows all sessions" : "Shows only these sessions"
  }
}
