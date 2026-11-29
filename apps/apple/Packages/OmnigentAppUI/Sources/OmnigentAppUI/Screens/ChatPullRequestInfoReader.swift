import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents
import SwiftUI

/// Observes transcript changes independently of the rest of the screen until a PR reference appears.
struct ChatPullRequestInfoReader: View {
  let conversation: ConversationStore
  let panel: SessionPanelStore?

  private var needsInfo: Bool {
    guard let panel, panel.referenceInfo == nil else { return false }
    if ComposerAdapter.quickAnswer(conversation)?.answer.contains("#") == true { return true }
    return conversation.displayRows.reversed().contains {
      ($0.role == .assistant || $0.role == .user) && $0.text.contains("#")
    }
  }

  var body: some View {
    let needed = needsInfo
    Color.clear.frame(width: 0, height: 0).task(id: needed) {
      if needed { await panel?.loadChatReferenceInfo() }
    }
  }
}

extension PullRequestAdapter {
  static func chatReferences(_ panel: SessionPanelStore?) -> ChatPullRequestReferences {
    let linked = panel?.pullRequests.value?.pullRequests ?? panel?.referenceInfo?.linked ?? []
    return ChatPullRequestReferences(
      workspaceHost: panel?.referenceInfo?.workspaceHost,
      links: linked.filter(\.hashReferences).map { ($0.number, $0.url) })
  }
}

struct ChatPullRequestEnvironment: ViewModifier {
  let panel: SessionPanelStore?
  var conversation: ConversationStore?

  func body(content: Content) -> some View {
    content.environment(\.chatPullRequestScope, PullRequestAdapter.chatReferences(panel))
      .background {
        if let conversation { ChatPullRequestInfoReader(conversation: conversation, panel: panel) }
      }
  }
}
