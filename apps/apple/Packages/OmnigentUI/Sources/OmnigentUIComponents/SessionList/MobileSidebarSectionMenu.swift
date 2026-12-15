#if os(iOS)
  import UIKit

  /// UIKit menus are immutable, so collect the same choices as AppKit and resolve them on demand.
  final class SidebarHeadingMenu {
    var title = ""
    private var items: [(@escaping () -> Bool) -> UIMenuElement] = []

    static func sidebarMenu() -> SidebarHeadingMenu { SidebarHeadingMenu() }

    func sidebarSubmenu(_ title: String, enabled: Bool = true) -> SidebarHeadingMenu {
      let submenu = SidebarHeadingMenu()
      items.append { valid in
        UIMenu(title: title, children: submenu.elements { enabled && valid() })
      }
      return submenu
    }

    func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      perform: @escaping @MainActor () -> Void
    ) {
      items.append { valid in
        UIAction(
          title: title, image: symbol.flatMap { UIImage(systemName: $0) },
          attributes: enabled ? [] : .disabled, state: checked ? .on : .off
        ) { _ in
          if enabled && valid() { perform() }
        }
      }
    }

    func elements(_ valid: @escaping () -> Bool) -> [UIMenuElement] {
      let children = items.map { $0(valid) }
      guard !title.isEmpty else { return children }
      return [UIMenu(title: title, options: .displayInline, children: children)]
    }
  }
#endif
