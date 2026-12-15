public import AppKit

/// A menu whose items depend on the focused pane or local service state.
nonisolated public final class DesktopMenu: NSMenu, NSMenuDelegate {
  private let populate: @MainActor (NSMenu) -> Void

  /// Builds the menu immediately for shortcuts and again when AppKit asks to validate it.
  @MainActor public init(_ title: String, populate: @escaping @MainActor (NSMenu) -> Void) {
    self.populate = populate
    super.init(title: title)
    delegate = self
    menuNeedsUpdate(self)
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  /// Rebuilds the menu using the current window’s actions.
  @MainActor public func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    populate(menu)
  }
}

/// Keeps a disabled action disabled during AppKit's automatic menu validation.
nonisolated private final class DesktopMenuItem: NSMenuItem, NSMenuItemValidation {
  @MainActor private var perform: (() -> Void)?

  @MainActor init(_ title: String, key: String, perform: (() -> Void)?) {
    self.perform = perform
    super.init(title: title, action: #selector(invoke), keyEquivalent: key)
    target = self
    isEnabled = perform != nil
  }

  @available(*, unavailable)
  required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { perform != nil }
  @MainActor @objc private func invoke() { perform?() }
}

extension NSMenu {
  /// Appends an action with the matching shortcut, disabled when the window lacks the action.
  @MainActor public func desktopAction(
    _ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
    perform: (() -> Void)?
  ) {
    let item = DesktopMenuItem(title, key: key, perform: perform)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
    addItem(item)
  }

  @MainActor func addSubmenu(_ menu: NSMenu) {
    addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
  }

  @MainActor @discardableResult func standard(
    _ title: String, _ selector: Selector, key: String = "",
    modifiers: NSEvent.ModifierFlags = .command
  ) -> NSMenuItem {
    let item = addItem(withTitle: title, action: selector, keyEquivalent: key)
    item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
    return item
  }
}
