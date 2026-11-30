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
    Label("New session", systemImage: "plus.bubble")
      .neutralSidebarIcon()
      .fontWeight(.medium)
      .tag(SidebarDestination.newSession)
      // A project's New session page draws its row in that folder instead.
      .sidebarSelection(selection == .newSession && !state.composesInFolder)
      .accessibilityIdentifier("sidebar-new-session")
    if state.showsAutomations {
      Label("Automations", systemImage: "clock")
        .neutralSidebarIcon()
        .tag(SidebarDestination.automations)
        .sidebarSelection(selection == .automations)
        .accessibilityIdentifier("sidebar-automations")
    }
    if state.showsWorkflows {
      Label("Workflows", systemImage: "flowchart")
        .neutralSidebarIcon()
        .tag(SidebarDestination.workflows)
        .sidebarSelection(selection == .workflows)
        .accessibilityIdentifier("sidebar-workflows")
    }
    if let failure = state.pagesFailure {
      SidebarPagesFailureRow(failure: failure, retry: actions.retryPages)
    }
    SidebarInboxLabel(fallback: state.counts.inboxBadge, live: actions.live)
      .tag(SidebarDestination.inbox)
      .sidebarSelection(selection == .inbox)
      .accessibilityIdentifier("sidebar-inbox")
    if let openGadgets {
      openGadgets.sidebarRows()
    }
    if state.showsCanvas {
      Label("Canvas", systemImage: "square.grid.2x2")
        .neutralSidebarIcon()
        .tag(SidebarDestination.canvas)
        .sidebarSelection(selection == .canvas)
        .accessibilityIdentifier("sidebar-canvas")
    }
    ForEach(state.extensionEntries) { entry in
      Label(entry.label, systemImage: entry.systemImage)
        .neutralSidebarIcon()
        .tag(entry.destination)
        .sidebarSelection(selection == entry.destination)
        .accessibilityIdentifier("sidebar-extension-\(entry.id)")
    }
    if state.showsUsage {
      Label("Usage", systemImage: "creditcard")
        .neutralSidebarIcon()
        .tag(SidebarDestination.usage)
        .sidebarSelection(selection == .usage)
        .accessibilityIdentifier("sidebar-usage")
    }
    if let setQuickFilter = actions.setQuickFilter {
      quickFilter(.running, set: setQuickFilter)
      quickFilter(.needsResponse, set: setQuickFilter)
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

  var body: some View {
    let badge = if let live { live.inboxBadge() } else { fallback }
    Label("Inbox", systemImage: "tray")
      .neutralSidebarIcon()
      .badge(badge.map { Text($0) })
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
