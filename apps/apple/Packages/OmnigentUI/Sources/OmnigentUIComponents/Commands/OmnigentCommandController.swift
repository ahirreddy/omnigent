#if os(iOS)
  public import OmnigentPlatform
  public import UIKit

  /// The scene’s menu bar and hardware-keyboard responder. All actions stay in the current scene.
  open class OmnigentCommandController: UIViewController {
    /// Resolves the active pane at validation and dispatch time.
    public var commandContext: @MainActor () -> NativeViewContext? = { nil } {
      didSet {
        UIMenuSystem.main.setNeedsRebuild()
      }
    }

    private var commands: OmnigentCommands { OmnigentCommands(context: commandContext) }

    open override var keyCommands: [UIKeyCommand] {
      guard let context = commandContext() else { return super.keyCommands ?? [] }
      let keys = OmnigentCommands.Group.allCases.flatMap { group in
        commands.items(group, in: context).compactMap { item -> UIKeyCommand? in
          guard item.run != nil, let shortcut = item.shortcut else { return nil }
          return shortcut.command(item.title, action: #selector(performWorkspaceCommand(_:)))
        }
      }
      return (super.keyCommands ?? []) + keys
    }

    open override func buildMenu(with builder: any UIMenuBuilder) {
      super.buildMenu(with: builder)
      guard builder.system === UIMenuSystem.main else { return }
      let context = commandContext()
      let sections: [(OmnigentCommands.Group, UIMenu.Identifier)] = [
        (.newSession, .file), (.newTab, .file), (.close, .file), (.settings, .application),
        (.reconnect, .view), (.split, .view),
      ]
      for (group, parent) in sections {
        let children = elements(group, context)
        guard !children.isEmpty else { continue }
        builder.insertChild(
          UIMenu(options: .displayInline, children: children), atEndOfMenu: parent)
      }
      let menus: [(OmnigentCommands.Group, String)] = [
        (.server, "Server"), (.tabs, "Tab"), (.navigate, "Navigate"),
        (.conversation, "Conversation"),
      ]
      for (group, title) in menus.reversed() {
        builder.insertSibling(
          UIMenu(title: title, children: elements(group, context)), afterMenu: .view)
      }
      if let display = context?.sessionListCommands {
        let current = display.forwarding { [weak self] in
          self?.commandContext()?.sessionListCommands
        }
        let choices = current.menu(locale: context?.locale ?? .current)
        builder.insertChild(
          UIMenu(title: "Session List", children: choices.elements { true }), atEndOfMenu: .view)
      }
    }

    open override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      guard action == #selector(performWorkspaceCommand(_:)), let command = sender as? UICommand
      else { return super.canPerformAction(action, withSender: sender) }
      return currentAction(command) != nil
    }

    @objc private func performWorkspaceCommand(_ command: UICommand) {
      currentAction(command)?()
    }

    private func currentAction(_ command: UICommand) -> (@MainActor () -> Void)? {
      guard let context = commandContext() else { return nil }
      for group in OmnigentCommands.Group.allCases {
        for item in commands.items(group, in: context) where item.title == command.title {
          if let key = command as? UIKeyCommand {
            guard let shortcut = item.shortcut, key.input == shortcut.key.input,
              key.modifierFlags == shortcut.modifiers
            else { continue }
          }
          return item.run
        }
      }
      return nil
    }

    private func elements(_ group: OmnigentCommands.Group, _ context: NativeViewContext?)
      -> [UIMenuElement]
    {
      let items = commands.items(group, in: context)
      return items.split(whereSeparator: \.isDivider).map { section in
        let children = section.map { item -> UICommand in
          let action = #selector(performWorkspaceCommand(_:))
          let command: UICommand
          if let shortcut = item.shortcut {
            command = shortcut.command(item.title, action: action)
          } else {
            command = UICommand(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              action: action, propertyList: nil)
          }
          if item.run == nil { command.attributes.insert(.disabled) }
          return command
        }
        return UIMenu(options: .displayInline, children: children)
      }
    }
  }
#endif
