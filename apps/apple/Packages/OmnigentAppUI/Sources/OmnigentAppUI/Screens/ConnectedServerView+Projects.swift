import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The sidebar's project actions: create, rename and icon, delete, order and sort, New session
/// in a project, and Project settings.
extension ConnectedServerView {
  func withProjectActions(_ actions: SidebarActions) -> SidebarActions {
    var actions = actions
    let list = connection.sessionList
    actions.repositoryProjects = repositoryProjectActions()
    actions.createProject = { name, icon, moving in
      Task {
        guard let project = await list.createProject(named: name, icon: icon), let moving else {
          return
        }
        await list.move(moving.id, to: project)
      }
    }
    actions.renameProject = { project, name, icon in
      Task { await list.editProject(ProjectSummary(project), name: name, icon: icon) }
    }
    if connection.pages?.offered?.projectMute == true {
      actions.setProjectMuted = { project, muted in
        Task { await list.setProjectMuted(ProjectSummary(project), muted) }
      }
    }
    let model = sidebarModel
    actions.deleteProject = { project in
      // As the web, a project whose agents are working asks again before it is deleted.
      Task {
        let summary = ProjectSummary(project)
        guard let working = await list.workingSessions(in: summary) else { return }
        if working > 0 {
          model.projectDeleteRunning = ProjectDeleteRunningRequest(
            project: project, runningCount: working)
        } else {
          await list.deleteProject(summary)
        }
      }
    }
    actions.reorderProjects = { projects in
      Task { await list.saveProjectOrder(projects.map(ProjectSummary.init)) }
    }
    actions.setProjectSort = { sort in
      Task {
        await list.setProjectSortMode(
          sort == .manual ? .manual : .alphabetical, projects: list.projects)
      }
    }
    actions.newSessionInProject = { project in newSession(in: project) }
    actions.openProjectSettings = { project in openProjectSettings(project) }
    return actions
  }

  /// Opens New session filed into `project`: the form reads ``CreationStore/pendingProject``.
  func newSession(in project: SessionProject) {
    connection.creation()?.pendingProject = ProjectSummary(project)
    selectionBinding.wrappedValue = .newSession
  }

  func openProjectSettings(_ project: SessionProject) {
    guard let store = connection.projectSettings(ProjectSummary(project)) else { return }
    sidebarModel.projectSettings = ProjectSettingsFlow(
      store: store,
      alwaysUseWorktree: UserDefaults.standard.bool(forKey: GitPreferences.alwaysUseWorktreeKey))
  }

  /// The open Project settings sheet; saving re-reads the projects (a label-only one gains an
  /// id) and closes it.
  func projectSettingsSheet(_ flow: ProjectSettingsFlow) -> ProjectSettingsPage {
    ProjectSettingsPage(flow: flow, makeSheet: { projectSettings(flow) })
  }

  private func projectSettings(_ flow: ProjectSettingsFlow) -> ProjectSettingsSheet {
    let model = sidebarModel
    let list = connection.sessionList
    return ProjectSettingsSheet(
      state: flow.state, draft: flow.draftBinding,
      actions: ProjectSettingsActions(
        save: {
          Task {
            guard await flow.save() else { return }
            await list.loadProjects()
            model.projectSettings = nil
          }
        },
        cancel: { model.projectSettings = nil }, browse: browseProjectFolders)
    )
  }
}

extension ProjectSettingsSheet: PageContent {}

/// Reads once per presentation and keeps the editor alive as host or model choices arrive.
struct ProjectSettingsPage: PageAdapter {
  let flow: ProjectSettingsFlow
  let makeSheet: () -> ProjectSettingsSheet
  var local: Void = ()
  var identity: AnyHashable { flow.id }

  func render(in page: PageAdapterContent<Self>) {
    page.load("settings", key: flow.id) { await flow.load() }
    page.show(makeSheet())
  }
}
