import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// Observes transcript changes independently of the rest of the screen until a PR reference appears.
struct ChatPullRequestInfoReader {
  let conversation: ConversationStore
  let panel: SessionPanelStore?

  var needsInfo: Bool {
    guard let panel, panel.referenceInfo == nil else { return false }
    if ComposerAdapter.quickAnswer(conversation)?.answer.contains("#") == true { return true }
    return conversation.displayRows.reversed().contains {
      ($0.role == .assistant || $0.role == .user) && $0.text.contains("#")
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

final class ChatPullRequestEnvironment {
  private let changes = NativeObservation()
  private let loading = ConversationRead<ObjectIdentifier>()

  func update(panel: SessionPanelStore?, conversation: ConversationStore) {
    let reader = ChatPullRequestInfoReader(conversation: conversation, panel: panel)
    changes.bind {
      reader.needsInfo
    } update: { [weak self] needed in
      self?.loading.update(needed ? panel.map(ObjectIdentifier.init) : nil) { _ in
        await panel?.loadChatReferenceInfo()
      }
    }
  }

  func stop() {
    changes.cancel()
    loading.stop()
  }
}
