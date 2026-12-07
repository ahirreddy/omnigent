import SwiftUI

/// The paging of one folder: its members are read from the server a page at a time (the web's
/// `?project=` read), and listed ten more per Show more, or all of them.
struct ProjectFolderPages {
  /// Rows listed.
  let visibleCount: Int
  /// Members left on the server.
  let hasMore: Bool
  let isLoading: Bool
  /// The first page was read.
  let isLoaded: Bool
  /// Reveal ten more rows, reading the next page when the loaded ones run out.
  let showMore: () -> Void
  /// Read the folder's first page, or its next.
  let load: (() -> Void)?
  var waitsForSessions: Bool { isLoading || (load != nil && !isLoaded) }
  /// Its board is shown.
  var isBoardShown = false
  /// Show All Sessions is on: every member is listed and every page read.
  var showsAll = false
  /// Turns Show All Sessions on or off, and keeps it.
  var setShowsAll: (Bool) -> Void = { _ in }
}

extension ProjectFolderPages {
  /// A folder's rows and pages: Show more lists ten more and reads the next server page once
  /// the loaded rows run out. `shown` is nil until Show more or the menu sets it.
  @MainActor init(
    project: SessionProject, sessions: [SessionSummary], paging: SidebarPaging, shown: Int?,
    selection: SidebarDestination?, account: String? = nil,
    load: (@MainActor (SessionProject) -> Void)?, setShown: @escaping (Int) -> Void
  ) {
    let selectedID = selection?.sessionID
    let shown = shown ?? ProjectShowAll.shown(project.id, account: account)
    let selectedIndex = selectedID.flatMap { id in sessions.firstIndex { $0.id == id } }
    let visible = ProjectFolderPaging.visibleCount(
      count: sessions.count, shown: shown, selectedIndex: selectedIndex)
    // A placeholder holds loaded rows only; the server has no project to page.
    let loadPage = project.isPlaceholder ? nil : load.map { load in { load(project) } }
    self.init(
      visibleCount: visible, hasMore: paging.projectsWithMore.contains(project.id),
      isLoading: paging.loadingProjects.contains(project.id),
      isLoaded: project.isPlaceholder || paging.loadedProjects.contains(project.id),
      showMore: {
        let next = visible + ProjectFolderPaging.pageSize
        setShown(next)
        if next > sessions.count { loadPage?() }
      },
      load: loadPage,
      isBoardShown: selection == .project(project.id),
      showsAll: shown == ProjectFolderPaging.all,
      setShowsAll: { isOn in
        ProjectShowAll.set(project.id, isOn, account: account)
        setShown(isOn ? ProjectFolderPaging.all : 0)
        if isOn, paging.projectsWithMore.contains(project.id) { loadPage?() }
      })
  }
}

struct SidebarProjectMore {
  let projectID: String
  let title: String
  let isWaiting: Bool
  let marker: SidebarHiddenMarker?
  let more: () -> Void
}

extension ProjectFolder {
  var nativeMore: SidebarProjectMore {
    SidebarProjectMore(
      projectID: project.id, title: moreTitle, isWaiting: isWaitingForMore,
      marker: moreMarker, more: pages.showMore)
  }

  @ViewBuilder var showMore: some View {
    #if os(iOS)
      MobileProjectActivity(projectID: project.id, hidden: moreMarker, more: nativeMore)
        .frame(maxWidth: .infinity, minHeight: rowHeight)
    #else
      // Keep the whole row clickable.
      let reach = rowHeight / 2
      Button(action: pages.showMore) {
        HStack {
          Text(moreTitle)
          Spacer(minLength: 4)
          // Drawn only: the button takes its clicks and says its state.
          moreMarker?.inButton()
        }
        .padding(.leading, SessionFamilyMetrics.folderNoteIndent)
        .padding(.vertical, reach)
        .contentShape(Rectangle())
      }
      .padding(.vertical, -reach)
      .help(moreMarker?.help ?? "")
      .buttonStyle(.borderless)
      .foregroundStyle(.secondary)
      .disabled(isWaitingForMore)
      .accessibilityLabel(
        [moreTitle, moreMarker?.accessibilityText].compactMap(\.self).joined(separator: ", ")
      )
      .accessibilityIdentifier("project-show-more-\(project.id)")
    #endif
  }
}
