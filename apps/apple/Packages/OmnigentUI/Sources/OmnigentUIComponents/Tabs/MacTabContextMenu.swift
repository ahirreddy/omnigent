#if os(macOS)
  import AppKit

  extension TabContextMenu {
    func macMenu(copy: CopyAction) -> NSMenu {
      let menu = NSMenu()
      MacTabMenu.append(commands(copy: copy), to: menu)
      return menu
    }
  }

  extension NSPopUpButton {
    func configureTabMenuFace(_ symbol: String, size: CGFloat, weight: NSFont.Weight, id: String) {
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      addItem(withTitle: "")
      item(at: 0)?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      imagePosition = .imageOnly
      symbolConfiguration = .init(pointSize: size, weight: weight)
      contentTintColor = .secondaryLabelColor
      synchronizeTitleAndSelectedItem()
      menu?.autoenablesItems = false
      setAccessibilityIdentifier(id)
      cell?.setAccessibilityIdentifier(id)
    }
  }

  enum MacTabMenu {
    static func append(_ entries: [TabMenuEntry], to menu: NSMenu) {
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider:
          menu.addItem(.separator())
        case .submenu(let title, let children, let symbol, let identifier):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          let submenu = NSMenu(title: title)
          append(children, to: submenu)
          item.submenu = submenu
          item.image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
          }
          if let identifier { item.setAccessibilityIdentifier(identifier) }
          item.isEnabled = !children.isEmpty
        case .action(let command):
          let target = TranscriptMenuAction(command.run)
          let item = menu.addItem(
            withTitle: command.title, action: #selector(TranscriptMenuAction.performAction(_:)),
            keyEquivalent: "")
          item.target = target
          item.representedObject = target
          item.toolTip = command.help
          item.isEnabled = command.enabled
          if let symbol = command.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
          }
          if let identifier = command.identifier {
            item.setAccessibilityIdentifier(identifier)
          }
        }
      }
    }
  }
#endif
