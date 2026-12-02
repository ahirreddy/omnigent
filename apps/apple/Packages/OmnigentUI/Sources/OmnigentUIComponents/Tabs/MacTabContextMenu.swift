#if os(macOS)
  import AppKit

  extension TabContextMenu {
    func macMenu(copy: CopyAction) -> NSMenu {
      Self.menu(commands(copy: copy))
    }

    private static func menu(_ entries: [TabMenuEntry], title: String = "") -> NSMenu {
      let menu = NSMenu(title: title)
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider:
          menu.addItem(.separator())
        case .submenu(let title, let children):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          item.submenu = Self.menu(children, title: title)
          item.isEnabled = !children.isEmpty
        case .action(let command):
          let target = TranscriptMenuAction(command.run)
          let item = menu.addItem(
            withTitle: command.title, action: #selector(TranscriptMenuAction.performAction(_:)),
            keyEquivalent: "")
          item.target = target
          item.representedObject = target
          item.isEnabled = command.enabled
          if let symbol = command.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
          }
          if let identifier = command.identifier {
            item.setAccessibilityIdentifier(identifier)
          }
        }
      }
      return menu
    }
  }
#endif
