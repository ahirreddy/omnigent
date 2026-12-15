public import OmnigentPlatform

/// A project delete waiting on a confirmation: some of its sessions' agents are working, and
/// archiving them stops them.
nonisolated public struct ProjectDeleteRunningRequest: Hashable, Sendable, Identifiable {
  /// The project.
  public var project: SessionProject
  /// Its sessions whose agents are working.
  public var runningCount: Int

  /// The project, as the dialog's identity.
  public var id: String { project.id }

  /// Creates a request.
  public init(project: SessionProject, runningCount: Int) {
    self.project = project
    self.runningCount = runningCount
  }

  /// The dialog's message, as the web words it.
  public var message: String {
    runningCount == 1
      ? "1 session in \(project.name) has an agent still working. Deleting the project archives "
        + "it, which stops its agent."
      : "\(runningCount) sessions in \(project.name) have agents still working. Deleting the "
        + "project archives them, which stops their agents."
  }
}

extension NativeViewContext {
  /// Asks again before deleting a project whose agents are working.
  @discardableResult
  public func projectDeleteRunningPrompt(
    _ request: NativeValue<ProjectDeleteRunningRequest?>,
    delete: @escaping @MainActor (SessionProject) -> Void
  ) -> Bool {
    guard let pending = request.value else { return false }
    return confirm(
      "Delete project?", message: pending.message, accept: "Delete Anyway",
      identifier: "project-delete-anyway", destructive: true, onCancel: { request.value = nil },
      action: {
        request.value = nil
        delete(pending.project)
      })
  }
}
