import Foundation

/// Where a row sits: its place in its family, where a drop on it lands, and its tooltip's
/// family line.
struct SidebarRowPlace {
  let family: SessionRowFamily
  let target: SidebarDropTarget?
  let detail: String?
  var enclosingProject: SessionProject?

  func projectLabel(for info: SessionRowInfo, in state: SidebarViewState) -> SessionProject? {
    guard state.display.details.contains(.project) else { return nil }
    return SessionProject.rowLabel(
      info: info, projectsByID: state.projectsByID, enclosing: enclosingProject)
  }
}

extension SidebarView {
  /// The owner only, as the web, and never while selecting.
  func canRenameInline(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    actions.sessions.rename != nil && session.canRename && !info.isShared && !isBulkSelecting
  }

  /// How a section or folder draws its families: `rows` family-ordered, `listedCount` of them on
  /// its page, collapsed in `scope`.
  func familyLayout(
    _ rows: [SessionSummary], listedCount: Int = .max, scope: SidebarFamilyScope
  ) -> SidebarFamilyLayout {
    SidebarFamilyLayout(
      rows: rows, listedCount: listedCount, scope: scope, state: state,
      setCollapsed: actions.setFamilyCollapsed)
  }

  /// How a row of `section` sits in its family, and where a drop on it lands: a row that moves
  /// with its family stands for the section, so nothing lands inside a family.
  func rowPlace(
    _ session: SessionSummary, in section: SidebarSections.Section, layout: SidebarFamilyLayout
  ) -> SidebarRowPlace {
    let family = layout.family(of: session)
    let isNested = family.movesWithFamily(session)
    return SidebarRowPlace(
      family: family, target: dropHandler.rowTarget(session, in: section, isNested: isNested),
      detail: layout.detail(of: session))
  }

  /// How a row of `project`'s folder sits in its family, and where a drop on it lands.
  func rowPlace(
    _ session: SessionSummary, in project: SessionProject, layout: SidebarFamilyLayout
  ) -> SidebarRowPlace {
    let family = layout.family(of: session)
    let isNested = family.movesWithFamily(session)
    return SidebarRowPlace(
      family: family, target: isNested ? .project(project) : .projectSlot(project, session.id),
      detail: layout.detail(of: session), enclosingProject: project)
  }

  func sectionMarker(_ section: SidebarSections.Section) -> SidebarHiddenMarker {
    SidebarHiddenMarker(
      sessions: section.isProjects ? loadedProjectSessions : section.sessions,
      state: state, live: actions.live)
  }

  var loadedProjectSessions: [SessionSummary] {
    let index = SidebarFamilies.Index(state.list.sessions)
    return state.projects.flatMap { $0.sessionIds.compactMap { index.loaded[$0] } }
  }

  func summary(_ id: String) -> SessionSummary? {
    state.list.sessions.first { $0.id == id }
  }

  /// A session as it is now; the list's own copy can be a message behind.
  func current(_ id: String) -> SessionSummary? {
    actions.live?.row(id, false)?.session ?? summary(id)
  }

  var dropHandler: SidebarDropHandler { SidebarDropHandler(state: state, actions: actions) }

  func drop(_ item: SidebarDragItem, on target: SidebarDropTarget?) -> Bool {
    guard let target, !isBulkSelecting else { return false }
    return dropHandler.drop(item, on: target)
  }

  /// A row as a drag source and target; a row that moves with its family drags only between
  /// nests.
  func rowDrag(_ session: SessionSummary, family: SessionRowFamily) -> SidebarRowDrag {
    dropHandler.rowDrag(session, movesWithFamily: family.movesWithFamily(session))
  }

  /// The nests `session` can join, read when its menu shows.
  func nestDestinations(for session: SessionSummary) -> @MainActor () -> [SessionSummary] {
    let state = state
    return {
      SidebarFamilies.nestDestinations(for: session, among: state.list.sessions) {
        state.rowInfo[$0]?.isShared == true
      }
    }
  }
}
