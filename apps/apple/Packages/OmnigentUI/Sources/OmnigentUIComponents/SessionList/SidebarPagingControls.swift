import SwiftUI

/// Older matching sessions and the server-backed title and message search.
struct SidebarPagingControls: View {
  let state: SidebarViewState
  let searchText: String
  let autoLoads: SidebarAutoLoads
  let hasOpenSection: Bool
  let load: (@MainActor () -> Void)?
  @Environment(\.openCommandPalette) private var palette

  func showsSearch(hasPalette: Bool) -> Bool {
    hasPalette && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var showsLoadMore: Bool {
    state.paging.hasMore && load != nil
      && (!searchText.isEmpty || state.quickFilter != nil || hasOpenSection)
  }

  func commands(palette: OpenCommandPaletteAction?) -> SidebarPagingCommands {
    var commands = SidebarPagingCommands()
    if let palette, showsSearch(hasPalette: true) {
      commands.search = { palette.searchSessions(searchText) }
    }
    if showsLoadMore, let load {
      commands.nextPage = SidebarNextPage(
        isLoading: state.paging.isLoading, loaded: state.paging.loadedCount,
        autoLoads: autoLoads, scope: loadMoreScope, quickFilter: state.quickFilter,
        hasMatches: !state.list.sessions.isEmpty, load: load)
    }
    return commands
  }

  var body: some View {
    let commands = commands(palette: palette)
    if let search = commands.search {
      Button("Search all sessions", systemImage: "magnifyingglass", action: search)
        .accessibilityIdentifier("sidebar-search-all")
    }
    if let nextPage = commands.nextPage { SidebarLoadMoreRow(page: nextPage) }
  }

  /// What the list shows; each choice gets its own automatic Load more budget, as the web's tabs.
  private var loadMoreScope: String {
    "\(state.display.show)-\(state.quickFilter.map { "\($0)" } ?? "")-\(searchText)"
  }

}

/// How many pages the Load more row read by itself in the current scope: the web loads up to
/// three as the row scrolls into view, then waits for a click.
@MainActor
final class SidebarAutoLoads {
  static let limit = 3
  private var scope = ""
  private var count = 0

  /// Counts one automatic load in `scope`; `false` once the scope used its three.
  func take(in scope: String) -> Bool {
    if scope != self.scope {
      self.scope = scope
      count = 0
    }
    guard count < Self.limit else { return false }
    count += 1
    return true
  }
}

/// The web's "Load more" under the sidebar's sessions: it reads the next page as it scrolls
/// into view (up to three times per scope), and on a click.
struct SidebarPagingCommands {
  var search: (@MainActor () -> Void)?
  var nextPage: SidebarNextPage?
}

struct SidebarNextPage {
  let isLoading: Bool
  /// Sessions loaded so far, read out to VoiceOver.
  let loaded: Int
  let autoLoads: SidebarAutoLoads
  let scope: String
  let quickFilter: SessionFilter?
  let hasMatches: Bool
  let load: @MainActor () -> Void

  var title: String {
    switch quickFilter {
    case .running: "Find older running sessions"
    case .needsResponse: "Find older sessions that need you"
    default: "Load more"
    }
  }

  var accessibilityLabel: String { isLoading ? "Loading more sessions" : title }
  var accessibilityValue: String { "\(loaded) sessions loaded" }

  func shouldContinue(wasLoading: Bool, lastRead: Int?) -> Bool {
    wasLoading && !isLoading && quickFilter != nil && !hasMatches && lastRead != loaded
  }

  @MainActor func takeAutomaticRead() -> Bool { !isLoading && autoLoads.take(in: scope) }
}

private struct SidebarLoadMoreRow: View {
  let page: SidebarNextPage
  @State private var lastReadCount: Int?

  var body: some View {
    Button {
      lastReadCount = page.loaded
      page.load()
    } label: {
      HStack(spacing: Theme.Spacing.small) {
        Spacer(minLength: 0)
        if page.isLoading {
          ProgressView().controlSize(.small)
          Text("Loading\u{2026}")
        } else {
          Text(page.title)
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .disabled(page.isLoading)
    .onAppear { loadAutomatically() }
    .onChange(of: page.isLoading) { wasLoading, _ in
      if page.shouldContinue(wasLoading: wasLoading, lastRead: lastReadCount) {
        loadAutomatically()
      }
    }
    .accessibilityLabel(page.accessibilityLabel)
    .accessibilityValue(page.accessibilityValue)
    .accessibilityIdentifier("sidebar-load-more")
  }

  private func loadAutomatically() {
    guard page.takeAutomaticRead() else { return }
    lastReadCount = page.loaded
    page.load()
  }
}
