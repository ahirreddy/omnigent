import OmnigentPlatform

#if os(macOS) || os(iOS)
  import Foundation

  #if os(macOS)
    import AppKit
    typealias SidebarHeadingMenu = NSMenu
  #endif

  extension GroupSortPicker {
    func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
      let menu = SidebarHeadingMenu.sidebarMenu()
      let title = String(localized: "Sort sessions by", locale: locale)
      #if os(macOS)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: title))
      #else
        menu.title = title
      #endif
      menu.addSidebarChoices(SessionGroupSort.allCases.map { ($0, $0.title) }, selection: selection)
      #if os(macOS)
        menu.addItem(.separator())
      #endif
      return menu
    }
  }

  extension ProjectsHeaderMenu {
    func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
      let menu = SidebarHeadingMenu.sidebarMenu()
      if let sortSelection {
        let sort = menu.sidebarSubmenu(
          String(localized: "Sort projects by", locale: locale), enabled: state.projectSort != nil)
        sort.addSidebarChoices(
          ProjectSort.allCases.map { ($0, $0.title) }, selection: sortSelection,
          enabled: state.projectSort != nil)
      }
      for command in listActions {
        menu.sidebarAction(
          String(localized: String.LocalizationValue(command.title), locale: locale),
          symbol: command.symbol, perform: command.run)
      }
      return menu
    }
  }

  extension DisplayMenu {
    func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
      let menu = SidebarHeadingMenu.sidebarMenu()
      let items = displayItems
      menu.sidebarSubmenu(String(localized: "Grouping", locale: locale)).addSidebarChoices(
        SessionGrouping.allCases.map { ($0, $0.title) }, selection: items.binding(\.groupBy))
      menu.sidebarSubmenu(String(localized: "Display", locale: locale)).addSidebarChoices(
        items.scopes.map { ($0, $0.title) }, selection: items.binding(\.show))
      menu.sidebarSubmenu(String(localized: "Ordering", locale: locale)).addSidebarChoices(
        SessionSort.allCases.map { ($0, $0.title) }, selection: items.binding(\.sortBy))
      #if os(macOS)
        menu.addItem(.separator())
      #endif
      let details = menu.sidebarSubmenu(String(localized: "Show", locale: locale))
      for detail in SessionRowDetail.allCases {
        let selected = items.detailBinding(detail)
        details.sidebarAction(detail.title, checked: selected.wrappedValue) {
          selected.wrappedValue.toggle()
        }
      }
      savedViews?.append(to: menu, locale: locale)
      return menu
    }
  }

  extension SidebarSavedViewMenu {
    fileprivate func append(to menu: SidebarHeadingMenu, locale: Locale) {
      let filters = menu.sidebarSubmenu(String(localized: "Filters", locale: locale))
      filters.sidebarSubmenu(String(localized: "Pull request", locale: locale)).addSidebarChoices(
        SidebarSessionFilters.PullRequest.allCases.map { ($0, $0.label) },
        selection: binding(\.pullRequest))
      filters.sidebarSubmenu(String(localized: "Status", locale: locale)).addSidebarChoices(
        state.statusChoices.map { ($0.id, $0.label(locale: locale)) }, selection: binding(\.status))
      filters.sidebarSubmenu(String(localized: "Harness", locale: locale)).addSidebarChoices(
        state.harnessChoices.map { ($0.id, $0.label(locale: locale)) },
        selection: binding(\.harness))
      filters.sidebarSubmenu(String(localized: "Project", locale: locale)).addSidebarChoices(
        state.projectChoices.map { ($0.id, $0.label(locale: locale)) },
        selection: binding(\.project))
      filters.sidebarAction(
        String(localized: "Clear Filters", locale: locale), enabled: state.savedFilters != .init()
      ) { actions.choose(.init()) }

      let saved = menu.sidebarSubmenu(String(localized: "Saved Views", locale: locale))
      for view in state.savedViews {
        saved.sidebarAction(view.name, checked: state.matches(view)) { actions.apply(view.id) }
      }
      saved.sidebarAction(
        String(localized: "Save Current View…", locale: locale)
      ) { actions.save() }
      if !state.savedViews.isEmpty {
        let delete = saved.sidebarSubmenu(String(localized: "Delete Saved View", locale: locale))
        for view in state.savedViews {
          delete.sidebarAction(view.name) { actions.delete(view.id) }
        }
      }
    }
  }

  extension SidebarHeadingMenu {
    func addSidebarChoices<Value: Equatable>(
      _ choices: [(Value, String)], selection: NativeValue<Value>, enabled: Bool = true
    ) {
      let current = selection.wrappedValue
      for (value, title) in choices {
        sidebarAction(title, checked: value == current, enabled: enabled) {
          if selection.wrappedValue != value { selection.wrappedValue = value }
        }
      }
    }

  }

  #if os(macOS)
    extension NSMenu {
      static func sidebarMenu(_ title: String = "") -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        return menu
      }

      func sidebarSubmenu(_ title: String, symbol: String? = nil, enabled: Bool = true) -> NSMenu {
        let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
        let submenu = Self.sidebarMenu(title)
        item.submenu = submenu
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        item.isEnabled = enabled
        return submenu
      }

      @discardableResult func sidebarAction(
        _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
        identifier: String? = nil, perform: @escaping @MainActor () -> Void
      ) -> NSMenuItem {
        let target = TranscriptMenuAction(perform)
        let item = addItem(
          withTitle: title, action: #selector(TranscriptMenuAction.performAction(_:)),
          keyEquivalent: "")
        item.representedObject = target
        item.target = target
        if let identifier { item.setAccessibilityIdentifier(identifier) }
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
      }
    }
  #endif
#endif
