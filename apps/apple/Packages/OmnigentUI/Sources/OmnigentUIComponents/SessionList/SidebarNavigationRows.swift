import SwiftUI

/// The sidebar's top rows: New session, Automations, Workflows, Inbox, Canvas, the extensions'
/// entries, Usage, and the native quick filters (Running, Needs you). While the server's pages
/// can't be read, a quiet row says so.
struct SidebarNavigationRows: View {
  let state: SidebarViewState
  let selection: SidebarDestination?
  let actions: SidebarActions
  @Environment(\.openGadgets) private var openGadgets

  var body: some View {
    ForEach(
      SidebarNavigationItem.rows(
        state, gadgets: openGadgets != nil, filters: actions.setQuickFilter != nil), id: \.self
    ) { item in
      SidebarNavigationRow(item: item, state: state, selection: selection, actions: actions)
    }
  }
}

enum SidebarNavigationItem: Hashable {
  case newSession, automations, workflows, pagesFailure, inbox, gadgets, canvas, usage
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

  var title: String? {
    switch self {
    case .newSession: "New session"
    case .inbox: "Inbox"
    case .automations: "Automations"
    case .workflows: "Workflows"
    case .canvas: "Canvas"
    case .usage: "Usage"
    case .extensionPage(let entry): entry.label
    case .pagesFailure, .gadgets, .filter: nil
    }
  }

  var destination: SidebarDestination? {
    switch self {
    case .newSession: .newSession
    case .inbox: .inbox
    case .automations: .automations
    case .workflows: .workflows
    case .canvas: .canvas
    case .usage: .usage
    case .extensionPage(let entry): entry.destination
    case .pagesFailure, .gadgets, .filter: nil
    }
  }
}

struct SidebarNavigationRow: View {
  let item: SidebarNavigationItem
  let state: SidebarViewState
  let selection: SidebarDestination?
  let actions: SidebarActions
  var inAppKitTable = false
  @Environment(\.openGadgets) private var openGadgets

  @ViewBuilder var body: some View {
    if let destination = item.destination {
      label.tag(destination)
        .sidebarSelection(
          selection == destination && !(item == .newSession && state.composesInFolder))
    } else {
      label
    }
  }

  @ViewBuilder private var label: some View {
    switch item {
    case .newSession:
      Label("New session", systemImage: "plus.bubble").neutralSidebarIcon().fontWeight(.medium)
        .accessibilityIdentifier("sidebar-new-session")
    case .automations:
      Label("Automations", systemImage: "clock").neutralSidebarIcon()
        .accessibilityIdentifier("sidebar-automations")
    case .workflows:
      Label("Workflows", systemImage: "flowchart").neutralSidebarIcon()
        .accessibilityIdentifier("sidebar-workflows")
    case .pagesFailure:
      if let failure = state.pagesFailure {
        SidebarPagesFailureRow(failure: failure, retry: actions.retryPages)
      }
    case .inbox:
      SidebarInboxLabel(
        fallback: state.counts.inboxBadge, live: actions.live, inAppKitTable: inAppKitTable
      )
      .accessibilityIdentifier("sidebar-inbox")
    case .gadgets: openGadgets?.sidebarRows()
    case .canvas:
      Label("Canvas", systemImage: "square.grid.2x2").neutralSidebarIcon()
        .accessibilityIdentifier("sidebar-canvas")
    case .extensionPage(let entry):
      Label(entry.label, systemImage: entry.systemImage).neutralSidebarIcon()
        .accessibilityIdentifier("sidebar-extension-\(entry.id)")
    case .usage:
      Label("Usage", systemImage: "creditcard").neutralSidebarIcon()
        .accessibilityIdentifier("sidebar-usage")
    case .filter(let filter):
      if let set = actions.setQuickFilter { quickFilter(filter, set: set) }
    }
  }

  private func quickFilter(
    _ filter: SessionFilter,
    set: @escaping @MainActor (SessionFilter?) -> Void
  ) -> some View {
    let isActive = state.quickFilter == filter
    return QuickFilterRow(
      filter: filter, isActive: isActive, count: state.list.filterCounts[filter], live: actions.live
    ) {
      set(isActive ? nil : filter)
    }
  }
}

private struct SidebarInboxLabel: View {
  let fallback: String?
  let live: SidebarLive?

  let inAppKitTable: Bool

  var body: some View {
    let badge = if let live { live.inboxBadge() } else { fallback }
    let label = Label("Inbox", systemImage: "tray").neutralSidebarIcon()
    Group {
      if inAppKitTable, let badge {
        HStack {
          label
          Spacer()
          Text(badge).font(.caption.monospacedDigit())
        }
      } else {
        label.badge(badge.map { Text($0) })
      }
    }
    .countsRenders("sidebar-inbox-count")
  }
}

/// In place of Automations, Usage and Canvas while the pages the server offers could not be
/// read: a failure, unlike a server that turned them off, which shows no row at all.
struct SidebarPagesFailureRow: View {
  let failure: String
  let retry: (@MainActor () -> Void)?

  static let text = "Couldn\u{2019}t load Automations and other pages"

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      Image(systemName: "exclamationmark.circle")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(Self.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      Spacer(minLength: 4)
      if let retry {
        Button("Retry", action: retry).controlSize(.small)
          .accessibilityIdentifier("sidebar-pages-retry")
      }
    }
    .help(failure)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar-pages-failure")
  }
}
