import OmnigentPlatform
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: Project boards

extension ConnectedServerView {
  /// A project's board, keyed by its folder so each project starts unfiltered with its composer
  /// closed.
  func projectBoard(_ folderID: String) -> ProjectBoardContainer {
    ProjectBoardContainer(
      session: session, folderID: folderID, sidebarActions: sidebarActions,
      details: sidebarModel.display.details, open: { selectionBinding.wrappedValue = .session($0) },
      newSession: { newSession(in: $0) }, chat: quickViewChat
    )
  }

  /// The Canvas: a card's session opens beside the board, and New session starts in the
  /// board's project.
  var canvasPage: CanvasAdapter {
    CanvasAdapter(
      connection: connection, open: { selectionBinding.wrappedValue = .session($0) },
      newSession: { project in
        if let project {
          newSession(in: project)
        } else {
          selectionBinding.wrappedValue = .newSession
        }
      },
      tabs: session.tabs, chat: quickViewChat, projectActions: sidebarActions)
  }

  /// A session's chat in a board's or the Canvas's quick view, once its conversation is open.
  func quickViewChat(_ id: String) -> NativeView {
    QuickViewConversation(context: context) { chat(id) }
  }
}

/// The quick view stays mounted when its session opens or its conversation state changes.
private final class QuickViewConversation: NativeSlot {
  private let observation = NativeObservation()

  init(context: NativeViewContext, chat: @escaping () -> ConversationContainer?) {
    super.init(frame: .zero)
    var context = context
    context.presentationAnchor = self
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      guard attached else {
        observation.cancel()
        return
      }
      observation.observe { [weak self] in
        guard let self else { return }
        guard let model = chat() else {
          if !(content is LoadingCaptionView) {
            content = LoadingCaptionView(title: "Opening the session\u{2026}")
          }
          return
        }
        if let content, !(content is LoadingCaptionView) {
          model.update(content, in: context)
        } else {
          content = model.makeView(in: context)
        }
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
}
