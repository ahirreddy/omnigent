import SwiftUI

/// A menu is evaluated on presentation, after the current row and its destinations are known.
struct SessionRowMenuItems: View {
  let menu: SessionRowMenu
  var includesGadgets = true
  @Environment(\.locale) private var locale
  @Environment(\.copyWithConfirmation) private var copy
  @Environment(\.openGadgets) private var gadgets

  var body: some View {
    SessionMenuEntries(
      entries: menu.entries(locale: locale, copy: copy, gadgets: includesGadgets ? gadgets : nil)
    )
    .countsRenders("session row menu")
  }
}

private struct SessionMenuEntries: View {
  let entries: [SessionRowMenu.Entry]

  var body: some View {
    ForEach(entries.indices, id: \.self) { index in
      switch entries[index] {
      case .divider:
        Divider()
      case .label(let title):
        Text(verbatim: title)
      case .submenu(let title, let symbol, let children):
        Menu {
          Self(entries: children())
        } label: {
          label(title, symbol: symbol)
        }
      case .action(
        let title, let symbol, let enabled, let reason, let help, let destructive, let perform):
        Button(role: destructive ? .destructive : nil, action: perform) {
          label(title, symbol: symbol)
          if let reason { Text(verbatim: reason) }
        }
        .disabled(!enabled)
        .help(help ?? reason ?? "")
      }
    }
  }

  @ViewBuilder private func label(_ title: String, symbol: String?) -> some View {
    if let symbol { Label(title, systemImage: symbol) } else { Text(verbatim: title) }
  }
}

#if os(macOS)
  import AppKit

  extension SessionRowMenu {
    func nativeMenu(in environment: EnvironmentValues) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      let entries = entries(
        locale: environment.locale, copy: environment.copyWithConfirmation,
        gadgets: environment.openGadgets)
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
