import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The row's kind at a glance, as the web's tiles: a raised hand for requests, the author's
/// initials for comments, and a check or an alert for finished sessions.
struct InboxKindTile {
  let item: InboxItem

  var symbol: String {
    switch item.kind {
    case .approval, .question: "hand.raised"
    case .comment: "text.bubble"
    case .unread: item.isError ? "exclamationmark.circle" : "checkmark.circle"
    case .suggestion: "lightbulb"
    case .automationFailure: "exclamationmark.triangle"
    }
  }

  var tone: ThemeColor {
    switch item.kind {
    case .approval, .question: Theme.warning
    case .automationFailure: Theme.failure
    case .comment, .unread, .suggestion: item.isError ? Theme.failure : Theme.secondary
    }
  }
}

/// The full reply uses the same Markdown view as the conversation.
struct FullInboxReply {
  let text: String
  let itemID: String

  func makeView(in context: NativeViewContext) -> NativeView {
    let body = NativeStack(
      insets: .init(Theme.Spacing.medium),
      views: [MarkdownView(text).makeView(in: context)])
    return NativeScrollPane(content: body).named("inbox-full-reply-text-\(itemID)")
  }
}
