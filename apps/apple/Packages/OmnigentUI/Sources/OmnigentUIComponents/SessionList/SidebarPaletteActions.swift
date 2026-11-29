import SwiftUI

/// The folder menus and palette share the same dialog bindings and selection.
struct SidebarPaletteControls {
  let state: SidebarViewState
  let actions: SidebarActions
  let selection: SidebarDestination?
  @Binding var bulk: SidebarBulkSelection
  @Binding var projectName: String
  @Binding var projectPrompt: ProjectPrompt?
  @Binding var confirmingProjectDelete: SessionProject?
  let visibleSessionIDs: () -> [String]
  let expandedProjects: Set<String>
  let setExpandedProjects: (Set<String>) -> Void

  func beginNewProject() {
    projectName = ""
    projectPrompt = .create(moving: nil)
  }

  var projectsMenu: ProjectsHeaderMenu {
    ProjectsHeaderMenu(
      state: state, actions: actions, expanded: expandedProjects,
      setExpanded: setExpandedProjects, selectSessions: { bulk.begin() })
  }

  func projectMenu(_ project: SessionProject) -> ProjectMenu {
    ProjectMenu(
      project: project, projects: state.filingProjects, sort: state.sort(of: .project(project.id)),
      actions: actions,
      rename: {
        projectName = project.name
        projectPrompt = .rename(project)
      }, confirmDelete: { confirmingProjectDelete = project })
  }

  var sidebarCommands: [PagePaletteAction] {
    var entries = projectsMenu.paletteActions
    if actions.createProject != nil {
      entries.append(
        PagePaletteAction(
          "new-project", "New project…", symbol: "folder.badge.plus", detail: "Sidebar",
          run: beginNewProject))
    }
    if bulk.isActive {
      let ids = Set(visibleSessionIDs())
      entries += [
        PagePaletteAction(
          "select-all", "Select all sessions", symbol: "checklist", detail: "Sidebar",
          enabled: !ids.isEmpty && !ids.isSubset(of: bulk.ids)
        ) { bulk.ids.formUnion(ids) },
        PagePaletteAction(
          "clear-selection", "Deselect all sessions", symbol: "square", detail: "Sidebar",
          enabled: !bulk.ids.isEmpty
        ) { bulk.clear() },
      ]
    } else if !state.list.sessions.isEmpty {
      entries.append(
        PagePaletteAction("select", "Select Sessions", symbol: "checklist", detail: "Sidebar") {
          bulk.begin()
        })
    }
    if let set = actions.setDisplay {
      entries +=
        DisplayMenuItems(options: state.display, showsShared: state.showsSharedScope, set: set)
        .paletteActions
    }
    if let project = ProjectMenu.inView(selection, state: state) {
      let menu = projectMenu(project)
      if case .project = selection {
        entries += menu.orderCommands
      } else {
        entries += menu.paletteActions(newSession: selection != .newSession)
      }
    }
    return entries
  }

}

extension ProjectsHeaderMenu {
  var paletteActions: [PagePaletteAction] {
    let ids = Set(state.projects.map(\.id))
    guard !ids.isEmpty else { return [] }
    var commands = [
      PagePaletteAction(
        "expand-projects", "Expand all projects", symbol: "arrow.down.right.and.arrow.up.left",
        detail: "Sidebar", enabled: !ids.isSubset(of: expanded)
      ) { setExpanded(expanded.union(ids)) },
      PagePaletteAction(
        "collapse-projects", "Collapse all projects", symbol: "arrow.up.left.and.arrow.down.right",
        detail: "Sidebar", enabled: !ids.isDisjoint(with: expanded)
      ) { setExpanded(expanded.subtracting(ids)) },
    ]
    if let sort = actions.setProjectSort {
      commands += ProjectSort.allCases.map { choice in
        PagePaletteAction(
          "project-sort-\(choice.rawValue)", "Sort projects: \(choice.title)",
          symbol: "arrow.up.arrow.down", detail: "Sidebar", enabled: state.projectSort != nil
        ) {
          if choice != state.projectSort { sort(choice) }
        }
      }
    }
    return commands
  }
}

extension ProjectMenu {
  static func inView(_ selection: SidebarDestination?, state: SidebarViewState) -> SessionProject? {
    switch selection {
    case .project(let id): state.filingProjects.first { $0.id == id }
    case .newSession: state.filingProjects.first { $0.id == state.composingFolderID }
    case .session(let id): state.filingProjects.first { $0.sessionIds.contains(id) }
    default: nil
    }
  }

  func paletteActions(newSession: Bool) -> [PagePaletteAction] {
    let start = newSession ? actions.newSessionInProject : nil
    return Self.managementActions(
      for: project, actions: actions,
      start: start.map { start in { @MainActor in start(project) } },
      rename: { rename() }, confirmDelete: { confirmDelete() }) + orderCommands
  }

  var orderCommands: [PagePaletteAction] {
    let name = project.name
    if let reorder = actions.reorderProjects, projects.count > 1 {
      return ProjectMove.allCases.map { move in
        let order = projects.moved(project.id, move)
        return PagePaletteAction(
          "move-\(project.id)-\(move.id)", "\(move.title): \(name)", symbol: "arrow.up.arrow.down",
          detail: "Project", enabled: !order.isEmpty
        ) { reorder(order) }
      }
    }
    return []
  }

  static func managementActions(
    for project: SessionProject, actions: SidebarActions, start: (@MainActor () -> Void)?,
    rename: @escaping @MainActor () -> Void, confirmDelete: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    let name = project.name
    var commands: [PagePaletteAction] = []
    if let start {
      commands.append(
        PagePaletteAction(
          "new-session-\(project.id)", "New session in \(name)", symbol: "plus.bubble",
          detail: "Project"
        ) { start() })
    }
    if let settings = actions.openProjectSettings {
      commands.append(
        PagePaletteAction(
          "settings-\(project.id)", "Project settings for \(name)…", symbol: "slider.horizontal.3",
          detail: "Project"
        ) { settings(project) })
    }
    if actions.renameProject != nil {
      commands.append(
        PagePaletteAction(
          "rename-\(project.id)", "Rename project \(name)…", symbol: "pencil", detail: "Project"
        ) { rename() })
    }
    if actions.deleteProject != nil {
      commands.append(
        PagePaletteAction(
          "delete-\(project.id)", "Delete project \(name)…", symbol: "trash", detail: "Project"
        ) { confirmDelete() })
    }
    return commands
  }
}

extension DisplayMenuItems {
  var paletteActions: [PagePaletteAction] {
    let shows = SessionShowScope.allCases.filter { showsShared || $0 != .shared }
    let scope = shows.map { choice in
      PagePaletteAction(
        "show-\(choice.rawValue)", "Session list: \(choice.title)",
        symbol: "line.3.horizontal.decrease", detail: "Display"
      ) { binding(\.show).wrappedValue = choice }
    }
    let grouping = SessionGrouping.allCases.map { choice in
      PagePaletteAction(
        "group-\(choice.rawValue)", "Group sessions: \(choice.title)", symbol: "rectangle.3.group",
        detail: "Sidebar"
      ) { binding(\.groupBy).wrappedValue = choice }
    }
    let ordering = SessionSort.allCases.map { choice in
      PagePaletteAction(
        "sort-\(choice.rawValue)", "Order sessions: \(choice.title)", symbol: "arrow.up.arrow.down",
        detail: "Sidebar"
      ) { binding(\.sortBy).wrappedValue = choice }
    }
    let details = SessionRowDetail.allCases.map { detail in
      let selected = options.details.contains(detail)
      return PagePaletteAction(
        "detail-\(detail.rawValue)-\(selected)",
        "Session list: \(selected ? "Hide" : "Show") \(detail.title)", symbol: "list.bullet",
        detail: "Sidebar"
      ) { detailBinding(detail).wrappedValue = !selected }
    }
    return scope + grouping + ordering + details
  }
}
