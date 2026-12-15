#if os(macOS)
  public import AppKit
  import OmnigentPlatform

  extension OmnigentCommands {
    /// Makes a menu that follows the active window as the user changes focus.
    public func menu(_ title: String, groups: [Group]) -> NSMenu {
      WorkspaceMenu(title: title, source: self, groups: groups)
    }

    /// Appends a group to a File or View menu that the desktop also populates.
    public func append(_ group: Group, to menu: NSMenu) {
      let values = context()
      if group == .sessionList {
        let item = menu.addItem(withTitle: "Session List", action: nil, keyEquivalent: "")
        if let commands = values?.sessionListCommands {
          let current = commands.forwarding { context()?.sessionListCommands }
          item.submenu = current.menu(locale: values?.locale ?? .current)
        } else {
          item.isEnabled = false
        }
        return
      }
      for command in items(group, in: values) {
        guard !command.isDivider else {
          menu.addItem(.separator())
          continue
        }
        let title = command.title
        let shortcut = command.shortcut
        let item = WorkspaceMenuItem(command) {
          items(group, in: context()).first { $0.title == title && $0.shortcut == shortcut }?.run?()
        }
        if group == .aliases {
          item.isHidden = true
          item.allowsKeyEquivalentWhenHidden = true
        }
        menu.addItem(item)
      }
    }
  }

  nonisolated private final class WorkspaceMenu: NSMenu, NSMenuDelegate {
    private let source: OmnigentCommands
    private let groups: [OmnigentCommands.Group]

    @MainActor init(title: String, source: OmnigentCommands, groups: [OmnigentCommands.Group]) {
      self.source = source
      self.groups = groups
      super.init(title: title)
      delegate = self
      autoenablesItems = false
      menuNeedsUpdate(self)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor func menuNeedsUpdate(_ menu: NSMenu) {
      menu.removeAllItems()
      for group in groups { source.append(group, to: menu) }
    }
  }

  nonisolated private final class WorkspaceMenuItem: NSMenuItem, NSMenuItemValidation {
    private let available: Bool
    private let run: @MainActor () -> Void

    @MainActor init(_ command: WindowMenuCommand, run: @escaping @MainActor () -> Void) {
      self.run = run
      available = command.run != nil
      super.init(title: command.title, action: #selector(invoke), keyEquivalent: "")
      target = self
      isEnabled = available
      keyEquivalentModifierMask = []
      command.shortcut?.apply(to: self)
      if let symbol = command.symbol {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available }

    @MainActor @objc private func invoke() {
      if isEnabled { run() }
    }
  }
#endif
