#if os(iOS)
  import UIKit

  final class MobileInboxDetailActions: UIStackView {
    private let open = TouchPrimaryActionButton(type: .system)
    private let read = TouchPrimaryActionButton(type: .system)
    private var item: InboxItem?
    private var actions = InboxActions()

    override init(frame: CGRect) {
      super.init(frame: frame)
      spacing = Theme.Spacing.small
      for (button, action) in [(open, InboxItemAction.open), (read, .markRead)] {
        addArrangedSubview(button)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: Theme.Control.target)
          .isActive = true
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.addAction(
          UIAction { [weak self] _ in self?.perform(action) }, for: .primaryActionTriggered)
      }
      read.setTitle(String(localized: "Mark as read"), for: .normal)
      addArrangedSubview(UIView())
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ next: InboxItem, actions: InboxActions) {
      let refresh =
        item?.id != next.id || item?.isUnread != next.isUnread
        || item?.reply != next.reply || (item?.comment == nil) != (next.comment == nil)
        || (self.actions.open == nil) != (actions.open == nil)
        || (self.actions.markRead == nil) != (actions.markRead == nil)
      item = next
      self.actions = actions
      guard refresh else { return }
      let offered = InboxItemAction.options(for: next, actions: actions)
      open.isHidden = !offered.contains(.open)
      read.isHidden = !offered.contains(.markRead)
      isHidden = open.isHidden && read.isHidden
      open.setTitle(InboxItemAction.open.title(for: next), for: .normal)
      open.isEnabled = next.reply != .sending
      open.accessibilityIdentifier = open.isHidden ? nil : "inbox-open-\(next.id)"
      read.accessibilityIdentifier = read.isHidden ? nil : "inbox-mark-read-\(next.id)"
    }

    func clear() {
      item = nil
      actions = InboxActions()
      open.accessibilityIdentifier = nil
      read.accessibilityIdentifier = nil
    }

    private func perform(_ option: InboxItemAction) {
      guard let item, InboxItemAction.options(for: item, actions: actions).contains(option),
        option != .open || item.reply != .sending
      else { return }
      option.perform(on: item, actions: actions)
    }
  }
#endif
