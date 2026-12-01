import SwiftUI

extension SidebarView {
  func displayedSections(holding behavior: SidebarBehavior) -> [SidebarSections.Section] {
    #if os(macOS)
      if usesAppKitSidebarRows && state.display.groupBy == .default {
        return projectSections.sections
      }
    #endif
    return SidebarSections.sections(behavior.holding(state))
  }

  func deleteSelection() {
    guard !isBulkSelecting, let id = selection?.sessionID, let session = current(id),
      session.canArchive, let setArchived = actions.sessions.setArchived
    else { return }
    setArchived(session, !session.isArchived)
  }

  func composing(in project: SessionProject) -> Bool {
    selection == .newSession && state.composingFolderID == project.id
  }

  func opensBoard(_ project: SessionProject) -> Bool {
    allowsProjectBoards && !project.isPlaceholder
  }

  func standardList(
    _ sections: [SidebarSections.Section], listed: Binding<SidebarDestination?>
  ) -> some View {
    List(selection: listed) {
      SidebarNavigationRows(state: state, selection: selection, actions: actions)
      gridSection
      ForEach(sections) { section in
        sessionSection(section)
      }
      pagingControls(sections)
      SidebarEmptyState(
        state: state, searchText: searchText, setQuickFilter: actions.setQuickFilter)
    }
  }

  @ViewBuilder
  private func sessionSection(_ section: SidebarSections.Section) -> some View {
    Section(isExpanded: expansion(of: section.title)) {
      if section.isProjects {
        let index = SidebarFamilies.Index(state.list.sessions)
        #if os(iOS)
          let expanded = expandedProjects
          ForEach(state.projects) { project in
            mobileProjectRows(project, index: index, expanded: expanded.contains(project.id))
          }
        #else
          ForEach(state.projects) { project in
            projectGroup(project, index: index)
          }
        #endif
        if state.projects.isEmpty {
          Text("No projects").foregroundStyle(.secondary)
        }
      } else {
        let layout = familyLayout(section.sessions, scope: .section(section.title))
        ForEach(layout.visible) { session in
          let place = rowPlace(session, in: section, layout: layout)
          row(session, place: place)
        }
      }
    } header: {
      sectionHeader(section)
    }
  }

}
