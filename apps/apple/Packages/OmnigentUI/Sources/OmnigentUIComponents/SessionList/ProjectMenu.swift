import Foundation
import OmnigentPlatform

/// Actions shared by the project board and its sidebar folder.
struct ProjectMenu {
  let project: SessionProject
  let projects: [SessionProject]
  let sort: SessionGroupSort
  let actions: SidebarActions
  let rename: () -> Void
  let confirmDelete: () -> Void
  var showAll: NativeValue<Bool>?

  var commands: [PagePaletteAction] {
    var commands: [PagePaletteAction] = []
    if let newSession = actions.newSessionInProject {
      commands.append(
        .init("new-session", "New session", symbol: "plus.bubble") { newSession(project) })
    }
    if actions.renameProject != nil {
      commands.append(.init("rename", "Rename project…", symbol: "pencil") { rename() })
    }
    if let mute = ProjectMuteButton(project: project, actions: actions).command {
      commands.append(mute)
    }
    if let settings = actions.openProjectSettings {
      commands.append(
        .init("settings", "Project settings…", symbol: "slider.horizontal.3") {
          settings(project)
        })
    }
    return commands
  }

  var sortPicker: GroupSortPicker? {
    actions.setGroupSort.map { setSort in
      GroupSortPicker(sort: sort) { setSort(.project(project.id), $0) }
    }
  }

  var moveMenu: MoveMenu<SessionProject>? {
    guard let reorder = actions.reorderProjects, projects.count > 1 else { return nil }
    return MoveMenu(items: { projects }, id: project.id, save: reorder)
  }

  var deleteCommand: PagePaletteAction? {
    guard actions.deleteProject != nil else { return nil }
    return .init("delete", "Delete project…", symbol: "trash") { confirmDelete() }
  }

}

/// The viewer's mute control, shared by the sidebar and the project board.
struct ProjectMuteButton {
  let project: SessionProject
  let actions: SidebarActions

  var command: PagePaletteAction? {
    actions.setProjectMuted.map { setMuted in
      .init(
        "mute", project.isMuted ? "Unmute project" : "Mute project",
        symbol: project.isMuted ? "bell" : "bell.slash"
      ) {
        setMuted(project, !project.isMuted)
      }
    }
  }

}
