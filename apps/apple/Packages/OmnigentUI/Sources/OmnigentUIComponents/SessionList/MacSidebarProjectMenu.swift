#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension ProjectMenu {
    func nativeMenu(in environment: NativeViewContext) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      let enabled = environment.isEnabled
      func localized(_ title: String) -> String {
        String(localized: String.LocalizationValue(title), locale: environment.locale)
      }
      for command in commands {
        menu.sidebarAction(
          localized(command.title), symbol: command.symbol, enabled: enabled,
          perform: command.run)
      }
      if let sortPicker {
        menu.sidebarSubmenu(localized(sortPicker.title), enabled: enabled).addSidebarChoices(
          SessionGroupSort.allCases.map { ($0, $0.title) }, selection: sortPicker.selection,
          enabled: enabled)
      }
      if let showAll {
        menu.sidebarAction(
          localized("Show All Sessions"), checked: showAll.wrappedValue,
          enabled: enabled
        ) { showAll.wrappedValue.toggle() }
      }
      if let moveMenu {
        let move = menu.sidebarSubmenu(
          localized(moveMenu.title), symbol: "arrow.up.arrow.down",
          enabled: enabled)
        let items = moveMenu.items()
        for choice in ProjectMove.allCases {
          let moved = items.moved(moveMenu.id, choice)
          move.sidebarAction(choice.title, enabled: enabled && !moved.isEmpty) {
            moveMenu.save(moved)
          }
        }
      }
      if let deleteCommand {
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        let title = localized(deleteCommand.title)
        let item = menu.sidebarAction(
          title, symbol: deleteCommand.symbol, enabled: enabled,
          perform: deleteCommand.run)
        item.attributedTitle = NSAttributedString(
          string: title,
          attributes: [.foregroundColor: NSColor.systemRed])
      }
      return menu
    }
  }
#endif
