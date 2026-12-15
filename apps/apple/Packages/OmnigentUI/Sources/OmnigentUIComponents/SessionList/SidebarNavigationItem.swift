import Foundation

enum SidebarNavigationItem: Hashable {
  static let pagesFailureText = "Couldn\u{2019}t load Automations and other pages"

  case newSession, automations, workflows, pagesFailure, inbox, gadgets, canvas, usage
  case grid(SidebarGrid)
  case gadget(GadgetPin)
  case extensionPage(SidebarExtensionEntry)
  case filter(SessionFilter)

  static func rows(_ state: SidebarViewState, gadgets: SidebarGadgets?, filters: Bool) -> [Self] {
    var rows: [Self] = [.newSession]
    if state.showsAutomations { rows.append(.automations) }
    if state.showsWorkflows { rows.append(.workflows) }
    if state.pagesFailure != nil { rows.append(.pagesFailure) }
    rows.append(.inbox)
    if let gadgets {
      rows.append(.gadgets)
      rows += gadgets.snapshot.pins.map(Self.gadget)
    }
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
    case .gadgets:
      .init(
        title: String(localized: "Gadgets"), symbol: "rectangle.3.group",
        identifier: "sidebar-gadgets")
    case .gadget(let pin):
      .init(title: pin.name, symbol: "pin", identifier: "sidebar-gadget-" + pin.id)
    case .pagesFailure: nil
    }
  }

  var indent: CGFloat {
    if case .gadget = self { return 12 }
    return 0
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
    case .pagesFailure, .gadgets, .gadget, .filter: nil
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

struct SidebarNavigationSource {
  let item: SidebarNavigationItem
  let label: SidebarNavigationItem.LabelInfo
  let selected: Bool
  var snapshotBadge: String?
  var liveBadge: (@MainActor () -> String?)?
  var refreshPins: (@MainActor () -> Void)?
  var toggle: (@MainActor () -> Void)?
  var deleteGrid: (@MainActor () -> Void)?
  var help: String?
  var hint: String?

  private mutating func bindInbox(_ counts: SidebarCounts, live: SidebarLive?) {
    snapshotBadge = counts.inboxBadge
    if let live { liveBadge = { live.inboxBadge() } }
  }

  private mutating func bindFilter(_ filter: SessionFilter, count: Int?, live: SidebarLive?) {
    snapshotBadge = Self.badgeText(count)
    if let live { liveBadge = { Self.badgeText(live.filterCount(filter)) } }
  }

  private static func badgeText(_ count: Int?) -> String? {
    guard let count, count > 0 else { return nil }
    return String(count)
  }

  init?(
    _ item: SidebarNavigationItem, state: SidebarViewState, selection: SidebarDestination?,
    actions: SidebarActions, gadgets: SidebarGadgets? = nil
  ) {
    guard let label = item.labelInfo else { return nil }
    self.item = item
    self.label = label
    selected = item.isSelected(in: state, selection: selection)
    switch item {
    case .gadgets:
      guard let gadgets else { return nil }
      toggle = { gadgets.action(nil) }
      refreshPins = gadgets.action.refresh
      help = gadgets.snapshot.failure
      hint = help
    case .gadget(let pin):
      guard let gadgets else { return nil }
      toggle = { gadgets.action.openPin(pin.id) }
    case .grid(let grid): deleteGrid = grid.deleteAction(in: actions)
    case .inbox:
      bindInbox(state.counts, live: actions.live)
    case .filter(let filter):
      guard let set = actions.setQuickFilter else { return nil }
      let active = selected
      bindFilter(filter, count: state.list.filterCounts[filter], live: actions.live)
      toggle = { set(active ? nil : filter) }
      help = filter.sidebarHelp(active: active)
      hint = filter.sidebarHint(active: active)
    default: break
    }
  }
}
