import Foundation
import OmnigentPlatform
import SwiftUI

/// What the list shows with no sessions and no projects: loading, no matches, or none.
struct SidebarEmptyState: View {
  let state: SidebarViewState
  let searchText: String
  /// Turns the Running or Needs you filter off with `nil`.
  var setQuickFilter: (@MainActor (SessionFilter?) -> Void)?

  /// What the list says when there is nothing to list.
  enum Content: Equatable {
    case filteredOut(String)
    case loading
    case noMatches(String)
    case empty(String)
    case nothing
  }

  /// What to say. A search or the Archived display that finds nothing says so even beside project
  /// folders; otherwise folders alone are a list, with nothing to explain.
  static func content(state: SidebarViewState, searchText: String) -> Content {
    guard state.list.sessions.isEmpty else { return .nothing }
    if state.savedFilters != SidebarSessionFilters() {
      return .empty("No sessions match these filters")
    }
    if searchText.isEmpty {
      switch state.quickFilter {
      case .running: return .filteredOut("Nothing is running")
      case .needsResponse: return .filteredOut("Nothing needs you")
      case .all, .archived, .none: break
      }
    }
    let showsArchived = state.display.show == .archived
    guard state.projects.isEmpty || !searchText.isEmpty || showsArchived else { return .nothing }
    if case .loading = state.list.phase { return .loading }
    if !searchText.isEmpty { return .noMatches(searchText) }
    return .empty(showsArchived ? "No archived sessions" : "No sessions")
  }

  var body: some View {
    switch Self.content(state: state, searchText: searchText) {
    case .filteredOut(let title):
      VStack(alignment: .leading, spacing: Theme.Spacing.small) {
        Text(title).font(.callout).foregroundStyle(.secondary)
        if let setQuickFilter {
          Button("Show All Sessions") { setQuickFilter(nil) }
            #if os(macOS)
              .buttonStyle(.link)
            #else
              .buttonStyle(.borderless)
            #endif
            .font(.callout)
            .accessibilityIdentifier("sidebar-clear-filter")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Theme.Spacing.small)
      .listRowSeparator(.hidden)
    case .loading:
      LoadingCaption(title: "Loading sessions\u{2026}")
    case .noMatches(let query):
      ContentUnavailableView.search(text: query)
    case .empty(let title):
      ContentUnavailableView(title, systemImage: "bubble.left.and.bubble.right")
        .font(.callout)
        .listRowSeparator(.hidden)
    case .nothing:
      EmptyView()
    }
  }
}

/// The list's load failure, with Retry, under the sidebar.
struct SessionListErrorBar: View {
  let message: String
  let retry: (@MainActor () -> Void)?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(Theme.failure)
        .accessibilityHidden(true)
      Text(message).font(.caption).lineLimit(3).textSelection(.enabled)
      Spacer(minLength: 4)
      if let retry {
        Button("Retry", action: retry).controlSize(.small)
          .accessibilityIdentifier("session-list-retry")
      }
    }
    .padding(Theme.Spacing.medium)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("session-list-error")
  }
}

/// The list is this device's saved copy because the server cannot be reached: a quiet line under
/// the sidebar, with Retry.
struct SessionListOfflineBar: View {
  let message: String
  let retry: (@MainActor () -> Void)?

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
      Image(systemName: "wifi.slash")
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(3)
      Spacer(minLength: 4)
      if let retry {
        Button("Retry", action: retry).controlSize(.small)
          .accessibilityIdentifier("sidebar-offline-retry")
      }
    }
    .padding(Theme.Spacing.medium)
    .background(.bar)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar-offline")
  }
}

/// The line under the sidebar while the list is this device's saved copy.
nonisolated public enum SidebarSavedListNotice: Hashable, Sendable {
  /// The server cannot be reached.
  case offline(String)
  /// The app is connecting, and the server's list replaces the saved one once it arrives.
  case refreshing(String)
}

/// The list is this device's saved copy while the server's is on its way: a quiet line under
/// the sidebar with a spinner.
struct SessionListRefreshingBar: View {
  let message: String

  var body: some View {
    HStack(alignment: .center, spacing: Theme.Spacing.small) {
      ProgressView().controlSize(.small)
      Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      Spacer(minLength: 4)
    }
    .padding(Theme.Spacing.medium)
    .background(.bar)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("sidebar-refreshing")
  }
}

#if os(iOS)
  /// A row's iPhone and iPad swipe actions: read state and pin leading, archive trailing.
  struct SessionSwipeActions: ViewModifier {
    let session: SessionSummary
    let isUnread: Bool
    let menu: SessionRowMenu

    func body(content: Content) -> some View {
      content
        .swipeActions(edge: .leading) {
          if let setUnread = menu.actions.setUnread, isUnread || !session.isMuted {
            Button(
              isUnread ? "Read" : "Unread",
              systemImage: isUnread ? "envelope.open" : "envelope.badge"
            ) {
              setUnread(session, !isUnread)
            }
            .tint(Theme.unread)
          }
          if menu.offersPin {
            Button(session.isPinned ? "Unpin" : "Pin", systemImage: "pin") { menu.togglePin() }
              .tint(.orange)
          }
        }
        .swipeActions(edge: .trailing) {
          if let setArchived = menu.actions.setArchived, session.canArchive {
            Button(session.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox") {
              setArchived(session, !session.isArchived)
            }
            .tint(.indigo)
          }
        }
    }
  }
#endif

/// A row's hover tooltip: the title, when it was updated, its harness and environment, then
/// the web's details (its place in its family, Created by, Repo, PR, Branch).
nonisolated enum SessionRowTooltip {
  /// How long a stored PR state counts as current, as on the web.
  static let pullRequestFreshness: TimeInterval = 5 * 60

  static func text(
    _ session: SessionSummary, info: SessionRowInfo, now: Date, family: String? = nil,
    creatorTitle: String? = nil
  ) -> String {
    var lines = [session.title, "Updated \(RelativeTime.short(session.updatedDate, now: now)) ago"]
    if let goal = info.goal { lines.append(goal.detail) }
    if let harness = info.harness { lines.append(HarnessAppearance(harness: harness).label) }
    if let environment = info.environment { lines.append(environment) }
    let creator = info.creatorSessionID
    let duplicatesCreator =
      creator != nil && session.family?.representativeID == creator
      && session.id != creator
    let details = [
      duplicatesCreator ? nil : family,
      creator.map { _ in "Created by: \(creatorTitle ?? "Another session")" },
      info.createdBy.map { "\(creator == nil ? "Created by" : "Owner"): \($0)" },
      info.repo.map { "Repo: \($0)" },
      info.pullRequest.map { "PR: \(pullRequest($0, now: now))" },
      info.branch.map { "Branch: \($0)" },
    ].compactMap { $0 }
    if !details.isEmpty { lines += [""] + details }
    return lines.joined(separator: "\n")
  }

  /// "#212 · Merged (as of 2h ago)": the stored state, and how old it is once past fresh.
  static func pullRequest(_ pullRequest: SessionRowPullRequest, now: Date) -> String {
    var text = "#\(pullRequest.number)"
    guard let status = pullRequest.status else { return text }
    text += " \u{00B7} \(status)"
    if let checked = pullRequest.checkedAt,
      now.timeIntervalSince(checked) >= pullRequestFreshness
    {
      text += " (as of \(RelativeTime.short(checked, now: now)) ago)"
    }
    return text
  }
}

/// The sidebar's search field. The sidebar makes a new binding with every render and a new
/// binding never compares equal to the last, so the field is a modifier of its own that takes
/// the text and one relay: it updates when the text changes, not with every row.
struct SidebarSearchField: ViewModifier {
  @Binding private var text: String
  @State private var relay: SearchTextRelay

  init(text: Binding<String>) {
    _text = text
    _relay = State(initialValue: SearchTextRelay(text))
  }

  func body(content: Content) -> some View {
    relay.latest = $text
    return content.modifier(SidebarSearchFieldContent(text: text, relay: relay))
  }
}

/// The sidebar's latest search binding, behind a reference that stays the same between renders.
@MainActor
final class SearchTextRelay {
  var latest: Binding<String>

  init(_ latest: Binding<String>) {
    self.latest = latest
  }

  /// Reads and writes through whichever binding is the latest when it is used.
  var binding: Binding<String> {
    Binding(get: { self.latest.wrappedValue }, set: { self.latest.wrappedValue = $0 })
  }
}

/// The field itself. iPhone and iPad keep one search entry point: where the header's Search
/// opens the palette (titles and message content), the field is left out, so a compact width
/// does not also float a search button beside the list. The Mac draws its own field, under the
/// sidebar's header.
private struct SidebarSearchFieldContent: ViewModifier {
  /// What the field shows. The body reads it through the relay; a new value is what runs it.
  let text: String
  let relay: SearchTextRelay
  @Environment(\.openCommandPalette) private var openPalette

  func body(content: Content) -> some View {
    field(content).countsRenders("search field")
  }

  @ViewBuilder
  private func field(_ content: Content) -> some View {
    #if os(iOS)
      if openPalette != nil {
        content
      } else {
        content.searchable(text: relay.binding, placement: .sidebar, prompt: "Search sessions")
      }
    #else
      content.safeAreaInset(edge: .top, spacing: 0) {
        SidebarSearchBox(text: relay.binding)
          .padding(.horizontal, Theme.Spacing.medium)
          .padding(.bottom, Theme.Spacing.small)
          .background { SidebarBarBackdrop() }
      }
    #endif
  }
}

extension EnvironmentValues {
  /// The sidebar is peeking over the content, outside the split view (Mac).
  @Entry var isSidebarPeek = false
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
struct SidebarLoadMoreRow: View {
  let isLoading: Bool
  /// Sessions loaded so far, read out to VoiceOver.
  let loaded: Int
  let autoLoads: SidebarAutoLoads
  let scope: String
  let load: @MainActor () -> Void

  var body: some View {
    Button(action: load) {
      HStack(spacing: Theme.Spacing.small) {
        Spacer(minLength: 0)
        if isLoading {
          ProgressView().controlSize(.small)
          Text("Loading\u{2026}")
        } else {
          Text("Load more")
        }
        Spacer(minLength: 0)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .foregroundStyle(.secondary)
    .disabled(isLoading)
    .onAppear {
      if !isLoading, autoLoads.take(in: scope) { load() }
    }
    .accessibilityLabel(isLoading ? "Loading more sessions" : "Load more")
    .accessibilityValue("\(loaded) sessions loaded")
    .accessibilityIdentifier("sidebar-load-more")
  }
}

/// New session and Select sessions, on the Sessions header (the web's header actions).
struct SessionsHeaderButtons: View {
  let newSession: (@MainActor () -> Void)?
  let select: () -> Void

  var body: some View {
    if let newSession {
      Button("New session", systemImage: "plus.bubble", action: newSession)
        .help("New session")
        .accessibilityIdentifier("sessions-new-session")
    }
    Button("Select sessions", systemImage: "checklist", action: select)
      .help("Select sessions")
      .accessibilityIdentifier("toggle-selection-mode")
  }
}

extension View {
  /// A section header's title and controls: icon-only borderless buttons in the muted ink.
  func sidebarHeaderControls() -> some View {
    labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
  }
}
