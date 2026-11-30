import Foundation
public import Observation
public import OmnigentCoreFFI

/// A short-lived index of archived project memberships. The archive pane owns the scanning task.
@Observable
public final class ArchivedProjectsStore {
  /// Last successful scan, including legacy label projects.
  public private(set) var choices: CreationLoad<[ProjectSummary]> = .idle
  /// A discovery failure has its own Retry while the archive's sessions remain available.
  public private(set) var error: CoreError?
  /// Changes when a successful write may have removed a project's last archived session.
  public private(set) var revision = 0
  private let core: ClientCore
  private var completed: ContinuousClock.Instant?
  private var scan = UUID()

  init(core: ClientCore) { self.core = core }

  func invalidate() {
    completed = nil
    scan = UUID()
    revision += 1
  }

  /// Reads pages only while the archive is displayed. Each page contributes distinct names and IDs.
  func refresh() async -> Bool {
    if let completed, completed.duration(to: .now) < .seconds(60) { return true }
    let request = UUID()
    scan = request
    error = nil
    do {
      var ids = Set<String>()
      var labels = Set<String>()
      var cursors = Set<String>()
      var cursor: String?
      repeat {
        guard scan == request, !Task.isCancelled else { return false }
        let page = try await core.archivedProjectMemberships(after: cursor, limit: 100)
        ids.formUnion(page.ids)
        labels.formUnion(page.labels)
        cursor = page.nextCursor
        if let cursor, !cursors.insert(cursor).inserted {
          throw CoreError.Decode(message: "The archived project list repeated a page.")
        }
      } while cursor != nil
      guard scan == request, !Task.isCancelled else { return false }
      let directory = ids.isEmpty ? [] : try await core.projects()
      guard scan == request, !Task.isCancelled else { return false }
      var projects = directory.filter { $0.id.map(ids.contains) == true }
      labels.subtract(projects.map(\.name))
      projects += labels.map { ProjectSummary(id: nil, name: $0, icon: nil) }
      choices = .loaded(
        projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
      completed = .now
      return true
    } catch {
      if scan == request, !Task.isCancelled { self.error = coreError(error) }
      return false
    }
  }
}

extension ServerSettingsStore {
  /// Reads the first page of the current archive filter.
  public func loadArchived() async { await loadArchived(project: archivedProject) }

  /// Changes the filter and replaces the list with the first server page for this project.
  public func selectArchiveProject(_ project: ProjectSummary?) async {
    guard project != archivedProject else { return }
    await loadArchived(project: project)
  }

  /// Discovers the options independently from the displayed pages, resetting a vanished selection.
  public func discoverArchivedProjects() async {
    guard await archiveProjects.refresh(), let project = archivedProject,
      archiveProjects.choices.value?.contains(where: { $0.name == project.name }) == false
    else { return }
    await selectArchiveProject(nil)
  }
}
