import Foundation
import OmnigentPlatform

/// The visible entries and shared actions for a project in either native sidebar.
struct ProjectFolder {
  let project: SessionProject
  let sessions: [SessionSummary]
  let expansion: NativeValue<Bool>
  var isExpanded: Bool { expansion.wrappedValue }
  let pages: ProjectFolderPages
  let menu: ProjectMenu
  let drop: (SidebarDragItem) -> Bool
  /// The strongest state of its sessions, while it is collapsed.
  var folderMarker: SidebarHiddenMarker?
  /// The strongest state of the sessions under Show more.
  var moreMarker: SidebarHiddenMarker?
  /// The rows its page lists, without the members of collapsed families.
  let layout: SidebarFamilyLayout
  private var listed: [SessionSummary] { layout.visible }
  /// Its New session page is open: a "New session" row leads it, collapsed or not.
  var isComposing = false

  var boardsEnabled = false

  var entries: [ProjectFolderEntry] {
    var result = ProjectFolderEntry.collapsed(isComposing: isComposing)
    guard isExpanded else { return result }
    if sessions.isEmpty, !isComposing { result.append(.notice) }
    result += listed.map(ProjectFolderEntry.session)
    if showsMore { result.append(.more) }
    return result
  }

  func boxPart(for session: SessionSummary) -> SidebarBoxPart {
    session.id == listed.last?.id && !showsMore ? .bottom : .middle
  }

  func toggle() {
    expansion.wrappedValue.toggle()
  }

  var folderMenu: ProjectMenu {
    var menu = menu
    menu.showAll = NativeValue(get: { pages.showsAll }, set: { pages.setShowsAll($0) })
    return menu
  }

  /// Show more follows the listed rows: some are left to show, here or on the server.
  private var showsMore: Bool {
    pages.visibleCount < sessions.count || (pages.hasMore && !sessions.isEmpty)
  }

  var isWaitingForMore: Bool { pages.isLoading && pages.visibleCount >= sessions.count }
  var moreTitle: String { isWaitingForMore ? "Loading\u{2026}" : "Show more" }
}

/// The Projects header's "…" menu: Sort projects by, Expand all, Collapse all and Select
/// sessions, each shown only when it would do something.
struct ProjectsHeaderMenu {
  let state: SidebarViewState
  let actions: SidebarActions
  let expanded: Set<String>
  let setExpanded: (Set<String>) -> Void
  let selectSessions: () -> Void

  var sortSelection: NativeValue<ProjectSort>? {
    actions.setProjectSort.map { setSort in
      NativeValue(
        get: { state.projectSort ?? .alphabetical },
        set: { sort in if sort != state.projectSort { setSort(sort) } })
    }
  }

  var listActions: [PagePaletteAction] {
    let ids = state.projects.map(\.id)
    var commands: [PagePaletteAction] = []
    if ids.isEmpty || !ids.allSatisfy(expanded.contains) {
      commands.append(
        .init("expand-projects", "Expand all", symbol: "arrow.up.left.and.arrow.down.right") {
          setExpanded(expanded.union(ids))
        })
    }
    if ids.contains(where: expanded.contains) {
      commands.append(
        .init("collapse-projects", "Collapse all", symbol: "arrow.down.right.and.arrow.up.left") {
          setExpanded(expanded.subtracting(ids))
        })
    }
    if state.projects.contains(where: { !$0.sessionIds.isEmpty }) {
      commands.append(
        .init("select-sessions", "Select sessions", symbol: "checklist") { selectSessions() })
    }
    return commands
  }

}
