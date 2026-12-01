import Foundation

enum InboxItemAction {
  case approve, open, markRead

  static func options(for item: InboxItem, actions: InboxActions) -> [Self] {
    var options: [Self] = []
    if item.approvesDirectly, actions.respond != nil { options.append(.approve) }
    if actions.open != nil { options.append(.open) }
    if item.isUnread, actions.markRead != nil { options.append(.markRead) }
    return options
  }

  @MainActor func perform(on item: InboxItem, actions: InboxActions) {
    switch self {
    case .open: actions.open?(item)
    case .markRead: actions.markRead?(item)
    case .approve:
      if let card = item.decision { actions.respond?(card, .approve) }
    }
  }

  var symbol: String {
    switch self {
    case .approve: "checkmark"
    case .open: "arrow.up.forward.app"
    case .markRead: "envelope.open"
    }
  }
  var swipeTitle: String {
    switch self {
    case .approve: String(localized: "Approve")
    case .open: String(localized: "Open")
    case .markRead: String(localized: "Mark read")
    }
  }
  func title(for item: InboxItem) -> String {
    switch self {
    case .approve: swipeTitle
    case .open:
      if item.comment == nil {
        String(localized: "Open session")
      } else {
        String(localized: "Open file")
      }
    case .markRead: String(localized: "Mark as read")
    }
  }
}
