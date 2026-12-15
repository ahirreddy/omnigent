import Foundation
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

/// The session list's display options and each group's sort as the menu bar shows and sets
/// them. The sidebar supplies the actions to its window.
struct SessionListCommandActions {
  /// What the menu shows: a new value is published only when this changes.
  nonisolated struct MenuSignature: Hashable {
    let options: SessionDisplayOptions
    let showsShared: Bool
    let groups: [GroupSortChoice]
    let saved: SidebarSavedMenuState?
  }

  /// The options in effect.
  var options: SessionDisplayOptions
  /// Whether the server shares sessions, which offers the Shared scope.
  var showsShared: Bool
  /// Pinned and each project with its sort; empty where the sidebar cannot sort them.
  var groups: [GroupSortChoice] = []
  var saved: SidebarSavedMenuState?
  var savedActions: SidebarSavedViewActions?
  /// Writes new options.
  var set: @MainActor (SessionDisplayOptions) -> Void
  /// Chooses a group's sort; `nil` where the sidebar cannot sort them.
  var setGroupSort: (@MainActor (SessionGroup, SessionGroupSort) -> Void)?
}

extension SessionListCommandActions: FocusedActions {
  var menuSignature: MenuSignature {
    MenuSignature(options: options, showsShared: showsShared, groups: groups, saved: saved)
  }

  func forwarding(to latest: @escaping @MainActor () -> Self?) -> Self {
    var copy = Self(
      options: options, showsShared: showsShared, groups: groups, set: { latest()?.set($0) })
    copy.saved = saved
    if savedActions != nil {
      copy.savedActions = SidebarSavedViewActions(
        choose: { latest()?.savedActions?.choose($0) }, save: { latest()?.savedActions?.save() },
        apply: { latest()?.savedActions?.apply($0) }, delete: { latest()?.savedActions?.delete($0) }
      )
    }
    if setGroupSort != nil { copy.setGroupSort = { latest()?.setGroupSort?($0, $1) } }
    return copy
  }
}

extension NativeViewContext {
  /// The key window's session list display options.
  var sessionListCommands: SessionListCommandActions? {
    get { self[SessionListCommandsOption.self] }
    set { self[SessionListCommandsOption.self] = newValue }
  }

  private enum SessionListCommandsOption: NativeContextKey {
    static let defaultValue: SessionListCommandActions? = nil
  }
}

extension NativeViewContext {
  /// Updates the window’s View > Session List submenu, including saved views and group ordering.
  public mutating func setSessionListCommands(_ state: SidebarViewState, actions: SidebarActions) {
    sessionListCommands = actions.setDisplay.map { setDisplay in
      SessionListCommandActions(
        options: state.display, showsShared: state.showsSharedScope,
        groups: actions.setGroupSort == nil ? [] : GroupSortChoice.choices(state),
        saved: actions.savedViews.map { _ in SidebarSavedMenuState(state) },
        savedActions: actions.savedViews,
        set: setDisplay, setGroupSort: actions.setGroupSort)
    }
  }
}

extension SessionListCommandActions {
  func menu(locale: Locale) -> SidebarHeadingMenu {
    let savedViews: SidebarSavedViewMenu?
    if let saved, let savedActions {
      savedViews = SidebarSavedViewMenu(state: saved, actions: savedActions)
    } else {
      savedViews = nil
    }
    let menu = DisplayMenu(
      options: options, showsShared: showsShared, savedViews: savedViews, set: set
    ).sectionMenu(locale: locale)
    guard let setGroupSort, !groups.isEmpty else { return menu }
    #if os(macOS)
      menu.addItem(.separator())
    #endif
    var projects: SidebarHeadingMenu?
    for choice in groups {
      let submenu: SidebarHeadingMenu
      if choice.group == .pinned {
        submenu = menu.sidebarSubmenu(String(localized: "Sort Pinned Sessions By", locale: locale))
      } else {
        let projectMenu =
          projects
          ?? menu.sidebarSubmenu(
            String(localized: "Sort Project Sessions By", locale: locale))
        projects = projectMenu
        submenu = projectMenu.sidebarSubmenu(choice.title)
      }
      let picker = GroupSortPicker(sort: choice.sort) { setGroupSort(choice.group, $0) }
      submenu.addSidebarChoices(
        SessionGroupSort.allCases.map { ($0, $0.title) }, selection: picker.selection)
    }
    return menu
  }
}
