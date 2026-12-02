#if os(iOS)
  import UIKit

  final class MobileFileTreeMenuButton: UIButton {
    var commands: () -> [FileTreeToolbarCommand] = { [] }

    override init(frame: CGRect) {
      super.init(frame: frame)
      showsMenuAsPrimaryAction = true
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          complete(self?.menuActions() ?? [])
        }
      ])
      accessibilityActivateBlock = { [weak self] in
        guard let self, isEnabled, !isHidden else { return false }
        performPrimaryAction()
        return true
      }
      accessibilityCustomActionsBlock = { [weak self] in
        self?.commands().filter(\.enabled).map { command in
          UIAccessibilityCustomAction(name: command.title) { _ in
            command.perform()
            return true
          }
        } ?? []
      }
    }

    func menuActions() -> [UIAction] {
      commands().map { command in
        UIAction(
          title: command.title, image: command.symbol.flatMap(UIImage.init(systemName:)),
          attributes: command.enabled ? [] : .disabled, state: command.selected ? .on : .off
        ) { _ in command.perform() }
      }
    }

    required init?(coder: NSCoder) { nil }
  }
#endif
