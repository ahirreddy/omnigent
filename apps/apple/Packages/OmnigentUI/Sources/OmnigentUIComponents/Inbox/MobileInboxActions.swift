#if os(iOS)
  import UIKit

  extension MobileInboxTable {
    func options(for item: InboxItem) -> [MobileInboxAction] {
      guard let actions else { return [] }
      var options: [MobileInboxAction] = []
      if item.approvesDirectly, actions.respond != nil { options.append(.approve) }
      if actions.open != nil { options.append(.open) }
      if item.isUnread, actions.markRead != nil { options.append(.markRead) }
      return options
    }

    @discardableResult func perform(_ option: MobileInboxAction, id: String) -> Bool {
      guard let actions, let item = item(id), options(for: item).contains(option) else {
        return false
      }
      switch option {
      case .open: actions.open?(item)
      case .markRead: actions.markRead?(item)
      case .approve:
        if let card = item.decision { actions.respond?(card, .approve) }
      }
      return true
    }

    func menu(at path: IndexPath) -> UIContextMenuConfiguration? {
      guard let item = item(at: path) else { return nil }
      let id = item.id
      let options = options(for: item).filter { $0 != .approve }
      guard !options.isEmpty else { return nil }
      return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
        UIMenu(
          children: options.map { option in
            UIAction(
              title: option.title(for: item), image: UIImage(systemName: option.symbol),
              attributes: option == .open && item.reply == .sending ? .disabled : []
            ) { _ in
              self?.perform(option, id: id)
            }
          })
      })
    }

    func swipe(at path: IndexPath, leading: Bool) -> UISwipeActionsConfiguration? {
      guard let item = item(at: path) else { return nil }
      let id = item.id
      let actions = options(for: item).filter { leading ? $0 != .markRead : $0 == .markRead }
      guard !actions.isEmpty else { return nil }
      let result = UISwipeActionsConfiguration(
        actions: actions.map { option in
          let title = option.swipeTitle
          let action = UIContextualAction(style: .normal, title: title) { [weak self] _, _, done in
            done(self?.perform(option, id: id) == true)
          }
          action.image = UIImage(systemName: option.symbol)
          if option == .approve { action.backgroundColor = accent }
          return action
        })
      result.performsFirstActionWithFullSwipe = !leading
      return result
    }

  }

  enum MobileInboxAction {
    case approve, open, markRead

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
#endif
