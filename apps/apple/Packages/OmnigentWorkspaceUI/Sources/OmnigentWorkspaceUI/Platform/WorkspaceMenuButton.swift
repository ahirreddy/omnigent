/// A menu command is built when the user opens the menu so it reads the current selection.
struct WorkspaceCommand {
  let title: String
  var symbol: String?
  var identifier: String?
  var enabled = true
  var selected = false
  var help: String?
  var group: String?
  let perform: @MainActor () -> Void
}

#if os(macOS)
  import AppKit

  final class WorkspaceMenuButton: NSPopUpButton, NSMenuDelegate {
    var commands: () -> [WorkspaceCommand] = { [] }

    init() {
      super.init(frame: .zero, pullsDown: true)
      autoenablesItems = false
      addItem(withTitle: "")
      menu?.delegate = self
      lineBreakMode = .byTruncatingMiddle
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil
    ) {
      isBordered = !iconOnly
      imagePosition = iconOnly ? .imageOnly : .imageLeading
      (cell as? NSPopUpButtonCell)?.arrowPosition = iconOnly ? .noArrow : .arrowAtBottom
      item(at: 0)?.title = iconOnly ? "" : label
      item(at: 0)?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      toolTip = help ?? label
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
      var current: String?
      for command in commands() {
        if current != command.group {
          current = command.group
          if let group = command.group { menu.addItem(.sectionHeader(title: group)) }
        }
        let item = WorkspaceMenuItem(
          title: command.title, symbol: command.symbol, identifier: command.identifier,
          perform: command.perform)
        item.toolTip = command.help
        item.setAccessibilityHelp(command.help)
        item.isEnabled = command.enabled
        item.state = command.selected ? .on : .off
        menu.addItem(item)
      }
    }
  }
#else
  import UIKit

  final class WorkspaceMenuButton: UIButton {
    var commands: () -> [WorkspaceCommand] = { [] }

    override init(frame: CGRect) {
      super.init(frame: frame)
      showsMenuAsPrimaryAction = true
      menu = UIMenu(children: [
        UIDeferredMenuElement.uncached { [weak self] complete in
          complete(self?.groupedActions() ?? [])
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

    func show(
      _ label: String, symbol: String, iconOnly: Bool = false, help: String? = nil
    ) {
      var presentation = UIButton.Configuration.plain()
      presentation.title = iconOnly ? nil : label
      presentation.image = UIImage(systemName: symbol)
      presentation.imagePadding = 4
      presentation.titleLineBreakMode = .byTruncatingMiddle
      presentation.contentInsets = .init(top: 2, leading: 2, bottom: 2, trailing: 2)
      configuration = presentation
      accessibilityLabel = label
      accessibilityHint = help
    }

    func menuActions() -> [UIAction] { actions(commands()) }

    private func groupedActions() -> [UIMenuElement] {
      let entries = commands()
      guard entries.contains(where: { $0.group != nil }) else { return actions(entries) }
      var result: [UIMenuElement] = []
      for entry in entries {
        if let last = result.last as? UIMenu, last.title == entry.group { continue }
        if let group = entry.group {
          result.append(
            UIMenu(
              title: group, options: .displayInline,
              children: actions(entries.filter { $0.group == group })))
        } else {
          result.append(contentsOf: actions([entry]))
        }
      }
      return result
    }

    private func actions(_ entries: [WorkspaceCommand]) -> [UIAction] {
      entries.map { command in
        UIAction(
          title: command.title, subtitle: command.help,
          image: command.symbol.flatMap(UIImage.init(systemName:)),
          attributes: command.enabled ? [] : .disabled, state: command.selected ? .on : .off
        ) { _ in command.perform() }
      }
    }

    required init?(coder: NSCoder) { nil }
  }
#endif
