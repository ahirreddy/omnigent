import OmnigentPlatform

#if os(macOS)
  import AppKit

  extension SessionRowMenu {
    func nativeMenu(in environment: NativeViewContext, includesGadgets: Bool = true) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      let entries = entries(
        locale: environment.locale, copy: environment.copyWithConfirmation,
        gadgets: includesGadgets ? environment.openGadgets : nil)
      Self.append(entries, to: menu, enabled: environment.isEnabled)
      return menu
    }

    private static func append(_ entries: [Entry], to menu: NSMenu, enabled: Bool) {
      for entry in entries {
        switch entry {
        case .divider:
          menu.addItem(.separator())
        case .label(let title):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          item.isEnabled = false
        case .submenu(let title, let symbol, let children):
          let submenu = menu.sidebarSubmenu(title, symbol: symbol, enabled: enabled)
          append(children(), to: submenu, enabled: enabled)
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          let item = menu.sidebarAction(
            title, symbol: symbol, enabled: enabled && available, perform: perform)
          item.subtitle = reason
          item.toolTip = help ?? reason
          if destructive {
            item.attributedTitle = NSAttributedString(
              string: title, attributes: [.foregroundColor: NSColor.systemRed])
          }
        }
      }
    }
  }
#endif
