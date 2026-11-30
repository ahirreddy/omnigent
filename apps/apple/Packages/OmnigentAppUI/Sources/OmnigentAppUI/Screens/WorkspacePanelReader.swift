import OmnigentCoreFFI
import OmnigentStores
import OmnigentWorkspaceUI
import SwiftUI

extension ConversationContainer {
  var showsWorkspaceFiles: Bool {
    conversation.header?.workspaceFilesAllowed == true
      && workspaceStore?.environmentIsAbsent != true
  }

  fileprivate var workspaceStore: WorkspaceStore? { workspace?.source as? WorkspaceStore }
}

/// Discovers the current session's workspace once permissions have loaded, in either panel placement.
struct WorkspacePanelReader: ViewModifier {
  var chat: ConversationContainer?
  var kept: SessionChromeState?

  private struct Read: Equatable {
    let session: ObjectIdentifier
    let reconnections: Int
  }

  func body(content: Content) -> some View {
    let read: Read? = chat.flatMap { chat in
      guard chat.conversation.header?.workspaceFilesAllowed == true,
        chat.connectionHealth?.reachability.isDisrupted != true
      else { return nil }
      return Read(
        session: ObjectIdentifier(chat.conversation),
        reconnections: chat.connectionHealth?.reconnections ?? 0)
    }
    return content.task(id: read) {
      guard let read, let chat else { return }
      await chat.workspaceStore?.checkPanelEnvironment(reconnections: read.reconnections)
      guard !Task.isCancelled, chat.showsWorkspaceFiles, kept?.hasReadPullRequests != true else {
        return
      }
      kept?.hasReadPullRequests = true
      await chat.panel?.reloadPullRequests()
    }
  }
}
