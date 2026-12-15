import OmnigentUIComponents

/// Control-Command-1 through 9 and 0 open the first ten sessions in sidebar order.
struct SidebarSessionShortcuts {
  static let keys = (0..<10).map { AppShortcuts.sidebarSession($0) }
  let open: @MainActor (Int) -> Void

  func perform(_ shortcut: AppShortcut) -> Bool {
    guard let index = Self.keys.firstIndex(of: shortcut) else { return false }
    open(index)
    return true
  }
}

#if os(macOS)
  import AppKit

  /// These shortcuts belong to the window even when its current page isn't a chat.
  final class SidebarSessionKeyView: NSView {
    var numbered: SidebarSessionShortcuts?
    var step: ((Int) -> Bool)?
    var resign: (() -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      let notifications = NotificationCenter.default
      notifications.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
      if let window = unsafe window {
        notifications.addObserver(
          self, selector: #selector(cancelSwitch),
          name: NSWindow.didResignKeyNotification, object: window)
      } else {
        cancelSwitch()
      }
    }

    @objc private func cancelSwitch() { resign?() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      let input = event.charactersIgnoringModifiers
      if flags == .control, input == "[" || input == "]", step?(input == "]" ? 1 : -1) == true {
        return true
      }
      if flags == [.command, .control], let key = input?.first, input?.count == 1,
        numbered?.perform(AppShortcut(ShortcutKey(key), modifiers: flags)) == true
      {
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
#endif
