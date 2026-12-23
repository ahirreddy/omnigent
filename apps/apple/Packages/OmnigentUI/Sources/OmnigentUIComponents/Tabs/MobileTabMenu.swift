#if os(iOS)
  import CoreTransferable
  import UIKit

  extension TabReorderDrag {
    @MainActor func dragItem() -> UIDragItem {
      let provider = NSItemProvider()
      provider.register(self)
      let item = UIDragItem(itemProvider: provider)
      item.localObject = self
      return item
    }
  }

  @MainActor enum MobileTabMenu {
    static func menu(_ entries: [TabMenuEntry]) -> UIMenu? {
      entries.isEmpty ? nil : UIMenu(children: elements(entries))
    }
    static func accessible(_ entries: [TabMenuEntry]) -> [TabMenuEntry.Item] {
      func actions(_ entries: [TabMenuEntry], prefix: String) -> [TabMenuEntry.Item] {
        entries.flatMap { entry -> [TabMenuEntry.Item] in
          switch entry {
          case .action(let item):
            guard item.enabled else { return [] }
            return [.init(title: prefix + item.title, run: item.run)]
          case .submenu(let title, let children, _, _):
            return actions(children, prefix: prefix + title + ", ")
          case .divider: return []
          }
        }
      }
      return actions(entries, prefix: "")
    }

    static func elements(_ entries: [TabMenuEntry]) -> [UIMenuElement] {
      let sections = entries.split { if case .divider = $0 { true } else { false } }
      let children: [[UIMenuElement]] = sections.map { section in
        section.compactMap { entry in
          switch entry {
          case .action(let item):
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : [.disabled]
            ) { _ in item.run() }
            action.subtitle = item.subtitle
            action.accessibilityHint = item.help
            action.accessibilityIdentifier = item.identifier
            return action
          case .submenu(let title, let children, let symbol, let identifier):
            let menu = UIMenu(
              title: title, image: symbol.flatMap { UIImage(systemName: $0) },
              children: elements(children))
            menu.accessibilityIdentifier = identifier
            return menu
          case .divider: return nil
          }
        }
      }
      return children.count == 1
        ? children[0] : children.map { UIMenu(options: .displayInline, children: $0) }
    }
  }
#endif
