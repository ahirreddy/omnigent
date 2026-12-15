import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentWorkspaceUI

extension ConversationContainer {
  var showsWorkspaceFiles: Bool {
    conversation.header?.workspaceFilesAllowed == true
      && workspaceStore?.environmentIsAbsent != true
  }

  fileprivate var workspaceStore: WorkspaceStore? { workspace?.source as? WorkspaceStore }
}

/// Discovers the current session's workspace once permissions have loaded, in either panel placement.
final class WorkspacePanelReader {
  private let changes = NativeObservation()
  private let loading = ConversationRead<Read>()

  private struct Read: Equatable {
    let session: ObjectIdentifier
    let reconnections: Int
  }

  func update(chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    changes.bind { () -> Read? in
      chat.flatMap { chat in
        guard chat.conversation.header?.workspaceFilesAllowed == true,
          chat.connectionHealth?.reachability.isDisrupted != true
        else { return nil }
        return Read(
          session: ObjectIdentifier(chat.conversation),
          reconnections: chat.connectionHealth?.reconnections ?? 0)
      }
    } update: { [weak self] key in
      self?.loading.update(key) { read in
        guard let chat else { return }
        await chat.workspaceStore?.checkPanelEnvironment(reconnections: read.reconnections)
        guard !Task.isCancelled, chat.showsWorkspaceFiles, kept?.hasReadPullRequests != true else {
          return
        }
        kept?.hasReadPullRequests = true
        await chat.panel?.reloadPullRequests()
      }
    }
  }

  func stop() {
    loading.stop()
    changes.cancel()
  }
}
