import Foundation

/// The card buttons offered by the Inbox, addressed by the card and its revision.
enum InboxPaletteActions {
  static func commands(
    for item: InboxItem, actions: InboxActions, focusReply: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    guard item.kind != .suggestion else { return [] }
    let name = item.automationFailure?.name ?? item.sessionTitle
    let key = "\(item.id)/\(item.sessionId)/\(item.date.timeIntervalSinceReferenceDate)"
    let sending = item.reply == .sending
    let open = item.automationFailure == nil ? actions.open : actions.openAutomation
    var commands: [PagePaletteAction] = []
    if let open {
      commands.append(
        PagePaletteAction(
          "open-\(key)", openTitle(item, name: name), symbol: "arrow.up.forward.app",
          detail: "Inbox",
          enabled: !sending
        ) { open(item) })
    }
    if item.isUnread, let read = actions.markRead {
      commands.append(
        PagePaletteAction(
          "read-\(key)", "Mark “\(name)” as read", symbol: "envelope.open", detail: "Inbox",
          enabled: !sending
        ) { read(item) })
    }
    if item.kind == .unread, item.canReply, item.reply != .sent, actions.reply != nil {
      commands.append(
        PagePaletteAction(
          "reply-\(key)", "Reply to “\(name)”…", symbol: "arrowshape.turn.up.left", detail: "Inbox",
          enabled: !sending, run: focusReply))
    }
    return commands
  }

  private static func openTitle(_ item: InboxItem, name: String) -> String {
    switch item.kind {
    case .automationFailure: "Open automation “\(name)”"
    case .approval, .question: "Open “\(name)” to respond"
    case .comment: "Open file in “\(name)”"
    case .suggestion, .unread: "Open “\(name)”"
    }
  }
}
