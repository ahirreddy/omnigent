public import SwiftUI

extension View {
  /// Offers session actions in the whole window, including when its sidebar is hidden.
  public func sessionPaletteActions(
    state: @escaping @MainActor () -> SidebarViewState,
    actions: SidebarActions, row: @escaping @MainActor (String) -> SidebarRowContent?
  ) -> some View {
    modifier(SessionPaletteHost(state: state, actions: actions, row: row))
  }
}

private struct SessionPaletteHost: ViewModifier {
  let state: @MainActor () -> SidebarViewState
  let actions: SidebarActions
  let row: @MainActor (String) -> SidebarRowContent?
  @State private var renaming: SessionSummary?
  @State private var renameText = ""
  @State private var deleting: SessionSummary?
  @State private var leaving: SessionSummary?
  @State private var stopping: SessionSummary?
  @State private var projectPrompt: ProjectPrompt?
  @State private var projectName = ""

  func body(content: Content) -> some View {
    let info = [deleting, stopping].compactMap { $0 }.reduce(into: [String: SessionRowInfo]()) {
      $0[$1.id] = row($1.id)?.info
    }
    return content.sessionPaletteSource(commands)
      .modifier(
        SessionDialogs(
          renaming: $renaming, renameText: $renameText, confirmingDelete: $deleting,
          confirmingBulkDelete: .constant([]), confirmingLeave: $leaving, confirmingStop: $stopping,
          rowInfo: info, actions: actions.sessions, deletedMany: {})
      )
      .modifier(
        ProjectDialogs(
          prompt: $projectPrompt, name: $projectName,
          confirmingDelete: .constant(nil), actions: actions))
  }

  private func commands(_ id: String) -> [PagePaletteAction] {
    guard let row = row(id) else { return [] }
    let state = state()
    guard state.nestedDrafts[id] == nil else { return [] }
    let session = row.session
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: state.pinnedCount >= state.pinLimit, projects: state.filingProjects,
      actions: actions.sessions,
      rename: {
        renameText = session.title
        renaming = session
      },
      confirmDelete: { deleting = session }, confirmLeave: { leaving = session },
      confirmStop: { stopping = session },
      project: state.filingProjects.first {
        $0.sessionIds.contains(id)
          || (row.info.projectID != nil && row.info.projectID == $0.projectID)
          || (row.info.projectID == nil && row.info.projectLabel == $0.name)
      },
      newProject: actions.createProject.map { _ in
        {
          projectName = ""
          projectPrompt = .create(moving: session)
        }
      },
      shareUnavailableReason: actions.sessions.shareUnavailableReason)
    return menu.paletteActions(ownerIsUnknown: row.info.ownerIsUnknown)
  }
}
