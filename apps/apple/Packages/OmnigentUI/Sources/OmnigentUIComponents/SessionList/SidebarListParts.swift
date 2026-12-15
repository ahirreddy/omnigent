import Foundation
import OmnigentPlatform

/// What the list shows with no sessions and no projects: loading, no matches, or none.
enum SidebarEmptyState {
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
      case .running:
        return .filteredOut(
          state.paging.hasMore ? "No loaded sessions are running" : "Nothing is running")
      case .needsResponse:
        return .filteredOut(
          state.paging.hasMore ? "No loaded sessions need you" : "Nothing needs you")
      case .all, .archived, .none: break
      }
    }
    let showsArchived = state.display.show == .archived
    guard state.projects.isEmpty || !searchText.isEmpty || showsArchived else { return .nothing }
    if case .loading = state.list.phase { return .loading }
    if !searchText.isEmpty { return .noMatches(searchText) }
    return .empty(showsArchived ? "No archived sessions" : "No sessions")
  }

}

/// The line under the sidebar while the list is this device's saved copy.
nonisolated public enum SidebarSavedListNotice: Hashable, Sendable {
  /// The server cannot be reached.
  case offline(String)
  /// The app is connecting, and the server's list replaces the saved one once it arrives.
  case refreshing(String)
}

#if os(iOS)
  import UIKit
  /// A row's iPhone and iPad swipe actions: read state and pin leading, archive trailing.
  extension SessionRowMenu {
    struct Swipe {
      let title: String
      let symbol: String
      let tint: ThemeColor
      let perform: @MainActor () -> Void
    }

    func swipes(leading: Bool) -> [Swipe] {
      var items: [Swipe] = []
      if leading {
        if let setUnread = actions.setUnread, isUnread || !session.isMuted {
          items.append(
            .init(
              title: isUnread ? String(localized: "Read") : String(localized: "Unread"),
              symbol: isUnread ? "envelope.open" : "envelope.badge", tint: Theme.unread
            ) { setUnread(session, !isUnread) })
        }
        if offersPin {
          items.append(
            .init(
              title: session.isPinned ? String(localized: "Unpin") : String(localized: "Pin"),
              symbol: "pin", tint: .system(.systemOrange), perform: togglePin))
        }
      } else if let setArchived = actions.setArchived, session.canArchive {
        items.append(
          .init(
            title: session.isArchived
              ? String(localized: "Unarchive") : String(localized: "Archive"),
            symbol: "archivebox", tint: .system(.systemIndigo)
          ) { setArchived(session, !session.isArchived) })
      }
      return items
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

/// The sidebar's latest search binding, behind a reference that stays the same between renders.
@MainActor
final class SearchTextRelay {
  var latest: NativeValue<String>

  init(_ latest: NativeValue<String>) {
    self.latest = latest
  }

  /// Reads and writes through whichever binding is the latest when it is used.
  var binding: NativeValue<String> {
    NativeValue(get: { self.latest.wrappedValue }, set: { self.latest.wrappedValue = $0 })
  }
}

extension NativeViewContext {
  /// The sidebar is peeking over the content, outside the split view (Mac).
  var isSidebarPeek: Bool {
    get { self[IsSidebarPeekOption.self] }
    set { self[IsSidebarPeekOption.self] = newValue }
  }

  private enum IsSidebarPeekOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}
