#if os(iOS)
  import UIKit

  extension MobileInboxTable {
    func options(for item: InboxItem) -> [InboxItemAction] {
      guard let actions else { return [] }
      return InboxItemAction.options(for: item, actions: actions)
    }

    @discardableResult func perform(_ option: InboxItemAction, id: String) -> Bool {
      guard let actions, let item = item(id), options(for: item).contains(option) else {
        return false
      }
      option.perform(on: item, actions: actions)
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

#endif
