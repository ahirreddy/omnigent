#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension SessionRowMenu {
    func nativeMenu(
      in environment: NativeViewContext, includesGadgets: Bool = true,
      isCurrent: @escaping @MainActor () -> Bool
    )
      -> UIMenu
    {
      let entries = entries(
        locale: environment.locale, copy: environment.copyWithConfirmation,
        gadgets: includesGadgets ? environment.openGadgets : nil)
      return UIMenu(
        children: Self.groups(entries, enabled: environment.isEnabled, isCurrent: isCurrent))
    }

    private static func groups(
      _ entries: [Entry], enabled: Bool, isCurrent: @escaping @MainActor () -> Bool
    ) -> [UIMenuElement] {
      var groups: [UIMenuElement] = []
      var section: [UIMenuElement] = []
      func flush() {
        guard !section.isEmpty else { return }
        groups.append(UIMenu(options: .displayInline, children: section))
        section.removeAll(keepingCapacity: true)
      }
      for entry in entries {
        switch entry {
        case .divider: flush()
        case .label(let title):
          section.append(UIAction(title: title, attributes: .disabled) { _ in })
        case .submenu(let title, let symbol, let children):
          section.append(
            UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: Self.groups(children(), enabled: enabled, isCurrent: isCurrent)))
        case .action(
          let title, let symbol, let available, let reason, let help, let destructive, let perform):
          var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
          if !enabled || !available { attributes.insert(.disabled) }
          let action = UIAction(
            title: title, image: symbol.flatMap { UIImage(systemName: $0) }, attributes: attributes
          ) { _ in if isCurrent() { perform() } }
          action.subtitle = reason ?? help
          section.append(action)
        }
      }
      flush()
      return groups
    }
  }
#endif
