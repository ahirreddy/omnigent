#if os(iOS)
  import UIKit

  extension MobileInboxTable {
    func updateFocus(_ request: Int) {
      if feed?.focusRequest != request, request > 0, view.window != nil {
        becomeFirstResponder()
      }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard isFirstResponder, let feed, let key = presses.first?.key else {
        super.pressesBegan(presses, with: event)
        return
      }
      if key.keyCode == .keyboardReturnOrEnter, key.modifierFlags == .command,
        let id = feed.selection, feed.expanded.contains(id), let item = item(id),
        item.inlineApproval != nil, item.approvesDirectly, let decision = item.decision,
        let respond = feed.actions.respond
      {
        respond(decision, .approve)
        return
      }
      let shortcuts: [UIKeyboardHIDUsage: InboxNavigationKey] = [
        .keyboardJ: .next, .keyboardDownArrow: .next, .keyboardK: .previous,
        .keyboardUpArrow: .previous,
        .keyboardSlash: .search, .keyboardE: .primary, .keyboardReturnOrEnter: .open,
      ]
      if key.modifierFlags.isEmpty, let command = shortcuts[key.keyCode] {
        feed.navigate?(command)
      } else {
        super.pressesBegan(presses, with: event)
      }
    }

  }
#endif
