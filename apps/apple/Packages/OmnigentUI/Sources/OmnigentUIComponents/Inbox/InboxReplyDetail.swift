import Foundation

extension InboxItem {
  var hasReplyDetail: Bool {
    kind == .unread && decision == nil && comment == nil && suggestion == nil
      && automationFailure == nil
  }
}

extension InboxRow {
  struct ReplyNotice {
    let text: String
    let identifier: String
    let failed: Bool
  }

  var showsReplyEditor: Bool {
    item.reply != .sent && item.canReply && actions.reply != nil
  }

  var fullReplyText: String? { item.reply == .sent ? nil : item.fullText }

  var replyNotice: ReplyNotice? {
    switch item.reply {
    case .sent:
      ReplyNotice(
        text: String(localized: "Reply sent. The agent\u{2019}s answer will show up here."),
        identifier: "inbox-reply-sent-\(item.id)", failed: false)
    case .failed(let message) where showsReplyEditor:
      ReplyNotice(text: message, identifier: "inbox-reply-error-\(item.id)", failed: true)
    default: nil
    }
  }

  func editDraft(_ text: String) {
    guard showsReplyEditor, item.reply != .sending, reply != text else { return }
    reply = text
    if case .failed = item.reply { actions.editReply?(item) }
  }

  func canSend(_ text: String) -> Bool {
    showsReplyEditor && item.reply != .sending
      && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func submitDraft(_ text: String) {
    guard canSend(text) else { return }
    actions.reply?(item, text)
  }
}
