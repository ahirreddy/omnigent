import OmnigentPlatform
import OmnigentWorkspaceUI

/// File revisions refresh the workspace independently of the transcript.
final class ChangedFilesFollower {
  private let changes = NativeObservation()
  private let refresh = ConversationRead<Int>()
  private weak var current: WorkspaceBrowserModel?
  private var previous: Int?

  func update(revision: @escaping @MainActor () -> Int, workspace: WorkspaceBrowserModel?) {
    if workspace !== current { stop() }
    guard let workspace else { return }
    current = workspace
    changes.bind(revision) { [weak self] value in
      guard let self else { return }
      defer { previous = value }
      if let previous, previous != value {
        refresh.update(value) { _ in await workspace.changedFilesInvalidated() }
      }
    }
  }

  func stop() {
    changes.cancel()
    refresh.stop()
    previous = nil
    current = nil
  }
}
