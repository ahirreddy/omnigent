import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI
import os

extension ConnectedServerView {
  func sessionChat(_ chat: ConversationContainer, ownerID: String, sideChatOf source: String?)
    -> some View
  {
    let id = chat.conversation.sessionID
    return normalGridDrop(chat.id(id), for: id)
      .background {
        if source == nil {
          DiscoverSideChats(session: session, conversation: chat.conversation, ownerID: ownerID)
        }
      }
  }
}

/// Loads an eligible parent’s side chats without subscribing its entire conversation view to
/// changes in permissions or tab state.
struct DiscoverSideChats: View {
  let session: ServerSession
  let conversation: ConversationStore
  let ownerID: String

  private struct Scope: Hashable {
    var server: ConnectedServer
    var parentID: String
    var ownerID: String
  }

  private var scope: Scope? {
    guard session.tabs.page == .session(ownerID), let server = session.connection.connectedServer,
      SessionToolsAdapter.offersSideChat(conversation)
    else { return nil }
    return Scope(server: server, parentID: conversation.sessionID, ownerID: ownerID)
  }

  var body: some View {
    let scope = scope
    Color.clear.frame(width: 0, height: 0).task(id: scope) {
      guard let scope, let group = session.tabs.groups[scope.ownerID],
        let core = session.connection.core
      else { return }
      do {
        let ids = try await core.listSideChats(sessionId: scope.parentID)
        guard !Task.isCancelled, self.scope == scope, group === session.tabs.groups[scope.ownerID]
        else { return }
        group.restoreSideChats(ids, ownerID: scope.ownerID)
      } catch {
        if !Task.isCancelled {
          Logger(subsystem: "ai.omnigent.app", category: "side-chats")
            .debug("Side chat discovery failed: \(String(describing: error), privacy: .private)")
        }
      }
    }
  }
}

extension TabStore {
  /// Restores at most one upstream page of side chats in the background. Explicitly closed tabs
  /// stay closed, regardless of how far back they are in Reopen Closed Tab.
  func restoreSideChats(_ ids: [String], ownerID: String) {
    var known = Set(tabs.compactMap(\.content.conversationID)).union(dismissedSideChats)
    var count = tabs.filter { if case .sideChatSession = $0.content { true } else { false } }.count
    for id in ids where count < 20 && known.insert(id).inserted {
      open(.sideChatSession(parentID: ownerID, childID: id), placement: .end, select: false)
      count += 1
    }
  }
}
