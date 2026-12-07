import SwiftUI

extension SidebarView {
  /// A session's row; a nested member drags only between nests, its family moving with its head.
  func row(
    _ session: SessionSummary, place: SidebarRowPlace, box: SidebarBoxPart? = nil
  ) -> some View {
    let destination = state.destination(of: session)
    let isOpen = selection == destination || state.gridSessions.contains(session.id)
    let family = place.family
    return SidebarLiveRow(
      snapshot: state.rowContent(session), live: actions.live, showsDraft: !isOpen
    ) { row in
      let view = sessionRow(row, place: place)
      #if os(iOS)
        view.modifier(
          SessionSwipeActions(session: row.session, isUnread: row.isUnread, menu: view.menu))
      #else
        view
      #endif
    }
    .tag(destination)
    .sidebarSelection(
      rowIsSelected(session), indent: family.indent, box: box
    )
    .sidebarRowDragDrop(rowDrag(session, family: family)) { item, zone in
      !isBulkSelecting && dropHandler.rowDrop(item, on: session, zone: zone, target: place.target)
    }
  }

  @ViewBuilder var listHeader: some View {
    #if os(iOS)
      if let phoneSection {
        phoneHeader(section: phoneSection)
      } else {
        SidebarHeader(state: state, actions: actions)
      }
    #else
      SidebarHeader(state: state, actions: actions)
    #endif
  }

  /// New project and the project list's menu, on the Projects header.
  @ViewBuilder var projectsHeaderButtons: some View {
    if actions.createProject != nil {
      Button("New project", systemImage: "plus", action: paletteControls.beginNewProject)
        .help("New project")
        .accessibilityIdentifier("sidebar-new-project")
    }
    paletteControls.projectsMenu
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
