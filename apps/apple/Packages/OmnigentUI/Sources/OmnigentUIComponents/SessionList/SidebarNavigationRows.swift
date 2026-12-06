import SwiftUI

/// The sidebar's top rows: New session, Automations, Workflows, Inbox, Canvas, the extensions'
/// entries, Usage, and the native quick filters (Running, Needs you). While the server's pages
/// can't be read, a quiet row says so.
struct SidebarNavigationRows: View {
  let state: SidebarViewState
  let selection: SidebarDestination?
  let actions: SidebarActions
  var showsNewSession = true
  @Environment(\.openGadgets) private var openGadgets

  var body: some View {
    ForEach(
      SidebarNavigationItem.rows(
        state, gadgets: openGadgets != nil, filters: actions.setQuickFilter != nil
      ).filter { showsNewSession || $0 != .newSession }, id: \.self
    ) { item in
      SidebarNavigationRow(item: item, state: state, selection: selection, actions: actions)
    }
  }
}

struct SidebarNavigationRow: View {
  let item: SidebarNavigationItem
  let state: SidebarViewState
  let selection: SidebarDestination?
  let actions: SidebarActions
  @Environment(\.openGadgets) private var openGadgets

  @ViewBuilder var body: some View {
    if let destination = item.destination {
      label.tag(destination)
        .sidebarSelection(item.isSelected(in: state, selection: selection))
    } else {
      label
    }
  }

  @ViewBuilder private var label: some View {
    switch item {
    case .pagesFailure:
      if let failure = state.pagesFailure {
        SidebarPagesFailureRow(failure: failure, retry: actions.retryPages)
      }
    case .inbox:
      if let info = item.labelInfo {
        SidebarInboxLabel(info: info, fallback: state.counts.inboxBadge, live: actions.live)
          .accessibilityIdentifier(info.identifier)
      }
    case .grid(let grid): grid.label(delete: grid.deleteAction(in: actions))
    case .gadgets: openGadgets?.sidebarRows()
    case .newSession, .automations, .workflows, .canvas, .extensionPage, .usage:
      if let info = item.labelInfo {
        Label(info.title, systemImage: info.symbol).neutralSidebarIcon()
          .fontWeight(item == .newSession ? .medium : nil)
          .accessibilityIdentifier(info.identifier)
      }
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
  let info: SidebarNavigationItem.LabelInfo
  let fallback: String?
  let live: SidebarLive?

  var body: some View {
    let badge = if let live { live.inboxBadge() } else { fallback }
    Label(info.title, systemImage: info.symbol).neutralSidebarIcon()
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
