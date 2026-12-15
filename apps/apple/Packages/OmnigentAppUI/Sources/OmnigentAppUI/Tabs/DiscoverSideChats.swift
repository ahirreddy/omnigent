import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import os

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Watches discovery without making live chat rendering depend on tab changes.
struct SessionChatPage: PageContent {
  let chat: ConversationContainer
  let session: ServerSession
  let ownerID: String
  let source: String?

  func makeView(in context: NativeViewContext) -> NativeView {
    let drop = SessionGridDropView(content: ChatSurface(frame: .zero))
    update(drop, in: context)
    return drop
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let drop = view as? SessionGridDropView, let view = drop.content as? ChatSurface else {
      return
    }
    let target = chat.conversation.sessionID
    drop.configure(account: session.tabs.gridAccount) { [tabs = session.tabs] added, edge in
      tabs.gridSplit(added, beside: target, edge: edge)
    }
    if let existing = view.content, view.conversation === chat.conversation {
      chat.update(existing, in: context)
    } else {
      view.conversation = chat.conversation
      view.content = chat.makeView(in: context)
    }
    let discovery = DiscoverSideChats(
      session: session, conversation: chat.conversation, ownerID: ownerID)
    var background = context
    if source != nil { background.isTabContentHidden = true }
    if let host = view.discovery {
      discovery.update(host, in: background)
    } else if source == nil {
      let host = discovery.makeView(in: background)
      view.addSubview(host)
      view.discovery = host
    }
  }

  private final class ChatSurface: NativeSlot {
    weak var conversation: ConversationStore?
    weak var discovery: NativeView?

    override func arrange(in rect: CGRect) {
      content?.place(in: rect)
    }
  }
}

/// Loads an eligible parent’s side chats without subscribing its entire conversation view to
/// changes in permissions or tab state.
struct DiscoverSideChats: PageAdapter {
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

  var local: Void = ()
  var identity: AnyHashable { TabPageOwner(session, conversation.sessionID, ownerID) }

  func render(in page: PageAdapterContent<Self>) {
    let scope = scope
    page.load("side chats", key: scope) {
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
