#if os(iOS)
  import OmnigentPlatform
  import UIKit

  extension ProjectMenu {
    func nativeMenu(in environment: NativeViewContext, isCurrent: @escaping @MainActor () -> Bool)
      -> UIMenu
    {
      func localized(_ title: String) -> String {
        String(localized: String.LocalizationValue(title), locale: environment.locale)
      }
      func action(_ command: PagePaletteAction, destructive: Bool = false) -> UIAction {
        UIAction(
          title: localized(command.title), image: UIImage(systemName: command.symbol),
          attributes: destructive ? .destructive : []
        ) { _ in if isCurrent() { command.run() } }
      }
      var children: [UIMenuElement] = commands.map { action($0) }
      if let sortPicker {
        let choices = SessionGroupSort.allCases.map { sort in
          UIAction(title: localized(sort.title), state: sort == sortPicker.sort ? .on : .off) { _ in
            if isCurrent() { sortPicker.selection.wrappedValue = sort }
          }
        }
        children.append(UIMenu(title: localized(sortPicker.title), children: choices))
      }
      if let showAll {
        children.append(
          UIAction(title: localized("Show All Sessions"), state: showAll.wrappedValue ? .on : .off)
          { _ in
            if isCurrent() { showAll.wrappedValue.toggle() }
          })
      }
      if let moveMenu {
        let projects = moveMenu.items()
        let choices = ProjectMove.allCases.map { move in
          let moved = projects.moved(moveMenu.id, move)
          return UIAction(title: localized(move.title), attributes: moved.isEmpty ? .disabled : [])
          { _ in
            if isCurrent(), !moved.isEmpty { moveMenu.save(moved) }
          }
        }
        children.append(
          UIMenu(
            title: localized(moveMenu.title), image: UIImage(systemName: "arrow.up.arrow.down"),
            children: choices))
      }
      if let deleteCommand { children.append(action(deleteCommand, destructive: true)) }
      return UIMenu(children: children)
    }
  }
#endif
