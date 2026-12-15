#if os(macOS)
  import AppKit

  class MacInboxDetailCell: NSTableCellView {
    private let open = MacPressButton()
    private let read = MacPressButton()
    private lazy var commands = NSStackView(views: [open, read])
    private lazy var commandHeight = commands.heightAnchor.constraint(lessThanOrEqualToConstant: 0)
    private(set) var row: InboxRow?
    private var wasEnabled = false

    func installContent(_ views: [NSView], stretching fullWidthView: NSView) {
      for button in [open, read] {
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.target = self
        button.action = #selector(performCommand(_:))
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
      }
      let stack = NSStackView(views: views + [commands])
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = Theme.Spacing.small
      stack.setHuggingPriority(.defaultHigh, for: .vertical)
      stack.detachesHiddenViews = false
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Theme.Spacing.small),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Spacing.medium),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Theme.Spacing.medium),
        fullWidthView.widthAnchor.constraint(equalTo: stack.widthAnchor),
      ])
    }

    func showDetail(_ next: InboxRow, enabled: Bool) {
      let previous = row
      row = next
      if wasEnabled != enabled || previous?.item != next.item
        || (previous?.actions.open == nil) != (next.actions.open == nil)
        || (previous?.actions.markRead == nil) != (next.actions.markRead == nil)
      {
        showCommands(next, enabled: enabled)
      }
      wasEnabled = enabled
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      row = nil
      menu = nil
    }

    private func showCommands(_ row: InboxRow, enabled: Bool) {
      let options = InboxItemAction.options(for: row.item, actions: row.actions)
      let menu = NSMenu()
      menu.autoenablesItems = false
      for (option, button) in [(InboxItemAction.open, open), (.markRead, read)] {
        button.isHidden = !options.contains(option)
        guard !button.isHidden else {
          button.setAccessibilityIdentifier(nil)
          continue
        }
        button.title = option.title(for: row.item)
        button.setAccessibilityLabel(button.title)
        button.isEnabled = enabled && (option != .open || row.item.reply != .sending)
        let key = option == .open ? "open" : "mark-read"
        button.setAccessibilityIdentifier("inbox-\(key)-\(row.item.id)")
        let entry = NSMenuItem(
          title: button.title, action: #selector(menuPressed(_:)), keyEquivalent: "")
        entry.target = self
        entry.representedObject = option
        entry.isEnabled = button.isEnabled
        menu.addItem(entry)
      }
      // A flexible action strip otherwise keeps the row tall when its content shrinks.
      commandHeight.constant = max(
        open.intrinsicContentSize.height, read.intrinsicContentSize.height)
      commandHeight.isActive = !menu.items.isEmpty
      commands.isHidden = menu.items.isEmpty
      self.menu = commands.isHidden ? nil : menu
    }

    @objc private func menuPressed(_ sender: NSMenuItem) {
      guard menu?.items.contains(sender) == true,
        let option = sender.representedObject as? InboxItemAction
      else { return }
      performCommand(option == .open ? open : read)
    }

    @objc private func performCommand(_ sender: NSButton) {
      guard let row, !sender.isHidden, sender.isEnabled else { return }
      let option: InboxItemAction = sender === open ? .open : .markRead
      option.perform(on: row.item, actions: row.actions)
    }
  }
#endif
