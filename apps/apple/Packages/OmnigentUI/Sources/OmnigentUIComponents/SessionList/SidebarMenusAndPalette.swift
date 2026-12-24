import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

/// The sidebar header: the Omnigent wordmark (which starts a new session, as the web's brand
/// link), the server switcher, and the web's Search and Settings buttons.
struct SidebarHeader {
  let state: SidebarViewState
  let actions: SidebarActions
  var phoneStyle = false
  #if os(macOS)
    typealias Content = MacSidebarHeader
  #else
    typealias Content = MobileSidebarHeader
  #endif

  var insets: ContentInsets {
    .init(
      top: Theme.Spacing.small, leading: phoneStyle ? 28 : Theme.Spacing.large,
      bottom: Theme.Spacing.small, trailing: phoneStyle ? Theme.Spacing.small : Theme.Spacing.large)
  }

  func content(in context: NativeViewContext) -> Content {
    let name = context.appBranding?.name ?? AppBranding.defaultAppName
    let search = context.openCommandPalette.map { action in { action() } }
    #if os(macOS)
      return MacSidebarHeader(
        state: state, actions: actions, brand: name, openSearch: search,
        openSettings: context.openSettingsPage.map { action in { action() } })
    #else
      return MobileSidebarHeader(
        state: state, actions: actions, brand: name, openSearch: search)
    #endif
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeStack {
    NativeStack(insets: insets, views: [content(in: context).makeView(in: context)])
  }
}

/// The web's filter menu: Grouping, Display (which sessions), Ordering, then Show (the row's
/// fields). Shared sessions is offered only on a server with sharing.
struct DisplayMenu {
  let options: SessionDisplayOptions
  var showsShared = true
  var savedViews: SidebarSavedViewMenu?
  let set: @MainActor (SessionDisplayOptions) -> Void

  var displayItems: DisplayMenuItems {
    DisplayMenuItems(options: options, showsShared: showsShared, set: set)
  }

}

/// The display menu's items, for the sidebar's menu and the menu bar's.
struct DisplayMenuItems {
  let options: SessionDisplayOptions
  let showsShared: Bool
  let set: @MainActor (SessionDisplayOptions) -> Void

  var scopes: [SessionShowScope] {
    SessionShowScope.allCases.filter { showsShared || $0 != .shared }
  }

  func detailBinding(_ detail: SessionRowDetail) -> NativeValue<Bool> {
    NativeValue(
      get: { options.details.contains(detail) },
      set: { isOn in
        var copy = options
        if isOn { copy.details.insert(detail) } else { copy.details.remove(detail) }
        set(copy)
      })
  }

  func binding<Value>(_ keyPath: WritableKeyPath<SessionDisplayOptions, Value>) -> NativeValue<
    Value
  > {
    NativeValue(
      get: { options[keyPath: keyPath] },
      set: { value in
        var copy = options
        copy[keyPath: keyPath] = value
        set(copy)
      })
  }
}

struct UndoBar {
  let banner: UndoBanner
  let actions: SidebarActions

  var bar: SidebarNativeBar {
    SidebarNativeBar(.undo, message: banner.message, note: banner.note, controls: controls)
  }

  private var controls: [SidebarBarAction] {
    var result: [SidebarBarAction] = []
    if case .archived = banner.kind, let viewArchived = actions.viewArchived {
      result.append(
        .init(
          id: "undo-view-archived", title: String(localized: "View archived"), run: viewArchived))
    }
    if let undo = actions.undo {
      result.append(
        .init(
          id: "undo-action", title: String(localized: "Undo"), run: { undo(banner) }))
    }
    if let dismiss = actions.dismissUndo {
      result.append(
        .init(
          id: "undo-dismiss", title: String(localized: "Dismiss"), symbol: "xmark", run: dismiss))
    }
    return result
  }
}

// MARK: - SidebarGroupSortMenu

/// A group's sort choices as a picker: a submenu in a menu, with a checkmark on the current one.
struct GroupSortPicker {
  var title = "Sort sessions by"
  let sort: SessionGroupSort
  let set: @MainActor (SessionGroupSort) -> Void

  var selection: NativeValue<SessionGroupSort> {
    NativeValue(get: { sort }, set: { if $0 != sort { set($0) } })
  }

}

/// A Move submenu (up, down, top, bottom) for one of `items`; a move that would leave it where
/// it is shows disabled.
struct MoveMenu<Item: Identifiable> {
  var title = "Move"
  /// The items in order, read when the menu opens.
  let items: () -> [Item]
  let id: Item.ID
  let save: @MainActor ([Item]) -> Void

}

/// A session row's place among its group's rows (Pinned, or a project), for its Reorder menu.
struct SessionRowMove {
  /// The group's rows top to bottom.
  let rows: () -> [SessionSummary]
  /// Saves the rows in a new order.
  let save: @MainActor ([SessionSummary]) -> Void
}

/// One group's sort as the menu bar offers it.
nonisolated struct GroupSortChoice: Hashable, Identifiable {
  let group: SessionGroup
  /// The project's name; Pinned needs none.
  let title: String
  let sort: SessionGroupSort

  var id: SessionGroup { group }

  /// The groups `state` shows: Pinned while something is pinned, then each project.
  static func choices(_ state: SidebarViewState) -> [Self] {
    let pinned = Self(group: .pinned, title: "Pinned", sort: state.sort(of: .pinned))
    return (state.pinnedCount > 0 ? [pinned] : [])
      + state.projects.map { project in
        let group = SessionGroup.project(project.id)
        return Self(group: group, title: project.name, sort: state.sort(of: group))
      }
  }
}

// MARK: - SidebarServerMenu

/// The server and settings choices shown by both sidebar headers.
@MainActor
struct SidebarServerMenu {
  struct Item: Identifiable {
    let id: String
    let title: String
    var symbol: String?
    var checked = false
    var enabled = true
    var identifier: String?
    let perform: @MainActor (SidebarServerMenu) -> Void
  }

  enum SectionID { case organization, recents, account, settings }

  struct Group: Identifiable {
    let id: SectionID
    let title: String?
    let items: [Item]
  }

  let state: SidebarViewState
  let actions: SidebarActions
  let locale: Locale
  let openSettingsScreen: OpenSettingsScreenAction?
  let openAppearanceSettings: OpenAppearanceSettingsAction?
  let openNotificationSettings: OpenNotificationSettingsAction?

  var groups: [Group] {
    let current = state.currentServerID
    var account: [Item] = []
    if actions.addServer != nil {
      account.append(
        Item(
          id: "connect", title: String(localized: "Connect to New Server…", locale: locale),
          symbol: "plus"
        ) {
          $0.actions.addServer?()
        })
    }
    if actions.signOut != nil {
      let name = state.currentServer?.name ?? "none"
      account.append(
        Item(
          id: "sign-out", title: String(localized: "Sign Out of \(name)", locale: locale),
          symbol: "rectangle.portrait.and.arrow.right", identifier: "sidebar-sign-out"
        ) {
          if $0.state.currentServerID == current { $0.actions.signOut?() }
        })
    }

    var settings: [Item] = []
    if actions.openServerSettings != nil {
      settings.append(
        Item(
          id: "server-settings", title: String(localized: "Server Settings…", locale: locale),
          symbol: "gearshape"
        ) {
          if $0.state.currentServerID == current { $0.actions.openServerSettings?() }
        })
    }
    if openSettingsScreen != nil {
      settings.append(
        Item(
          id: "settings", title: String(localized: "Settings…", locale: locale),
          symbol: "gearshape", identifier: "sidebar-settings-screen"
        ) {
          $0.openSettingsScreen?()
        })
    } else {
      if openAppearanceSettings != nil {
        settings.append(
          Item(
            id: "appearance", title: String(localized: "Appearance…", locale: locale),
            symbol: "paintpalette", identifier: "sidebar-appearance"
          ) {
            if $0.openSettingsScreen == nil { $0.openAppearanceSettings?() }
          })
      }
      if openNotificationSettings != nil {
        settings.append(
          Item(
            id: "notifications", title: String(localized: "Notifications…", locale: locale),
            symbol: "bell.badge", identifier: "sidebar-notifications"
          ) {
            if $0.openSettingsScreen == nil { $0.openNotificationSettings?() }
          })
      }
    }

    return [
      Group(
        id: .organization,
        title: String(localized: "Provided by your organization", locale: locale),
        items: state.servers.filter(\.isOrganization).map(serverItem)),
      Group(
        id: .recents, title: String(localized: "Recents", locale: locale),
        items: state.servers.filter { !$0.isOrganization }.map(serverItem)),
      Group(id: .account, title: nil, items: account),
      Group(id: .settings, title: nil, items: settings),
    ]
  }

  private func serverItem(_ server: ServerChoice) -> Item {
    let id = server.id
    let selected = id == state.currentServerID
    return Item(
      id: id, title: server.name, checked: selected,
      enabled: !selected && actions.switchServer != nil
    ) { latest in
      guard latest.state.currentServerID != id,
        let choice = latest.state.servers.first(where: { $0.id == id })
      else { return }
      latest.actions.switchServer?(choice)
    }
  }
}

// MARK: - SidebarGadgets

/// A failed refresh keeps the last successful pins for this viewer only.
struct SidebarGadgets {
  struct Snapshot: Equatable {
    var account: String?
    var pins: [GadgetPin] = []
    var failure: String?

    func forViewer(_ account: String) -> Self {
      self.account == account ? self : Self(account: account)
    }

    func refreshed(using action: OpenGadgetsAction) async -> Self {
      var next = forViewer(action.shelfID.account)
      do {
        next.pins = try await action.loadPins()
        next.failure = nil
      } catch {
        next.failure = error.localizedDescription
      }
      return next
    }
  }

  static var refreshTitle: String { String(localized: "Refresh Pinned Gadgets") }

  let action: OpenGadgetsAction
  let snapshot: Snapshot

  init(_ action: OpenGadgetsAction, snapshot: Snapshot) {
    self.action = action
    self.snapshot = snapshot.forViewer(action.shelfID.account)
  }
}

// MARK: - SidebarPaletteActions

/// The folder menus and palette share the same dialog bindings and selection.
struct SidebarPaletteControls {
  let state: SidebarViewState
  let actions: SidebarActions
  let selection: SidebarDestination?
  @NativeValue var bulk: SidebarBulkSelection
  @NativeValue var projectName: String
  @NativeValue var projectPrompt: ProjectPrompt?
  @NativeValue var confirmingProjectDelete: SessionProject?
  let visibleSessionIDs: () -> [String]
  let expandedProjects: Set<String>
  let setExpandedProjects: (Set<String>) -> Void

  func beginNewProject() {
    projectName = ""
    projectPrompt = .create(moving: nil)
  }

  var projectsMenu: ProjectsHeaderMenu {
    ProjectsHeaderMenu(
      state: state, actions: actions, expanded: expandedProjects,
      setExpanded: setExpandedProjects, selectSessions: { bulk.begin() })
  }

  func projectMenu(_ project: SessionProject) -> ProjectMenu {
    ProjectMenu(
      project: project, projects: state.filingProjects, sort: state.sort(of: .project(project.id)),
      actions: actions,
      rename: {
        projectName = project.name
        projectPrompt = .rename(project)
      }, confirmDelete: { confirmingProjectDelete = project })
  }

  var sidebarCommands: [PagePaletteAction] {
    var entries = projectsMenu.paletteActions
    if actions.createProject != nil {
      entries.append(
        PagePaletteAction(
          "new-project", "New project…", symbol: "folder.badge.plus", detail: "Sidebar",
          run: beginNewProject))
    }
    if bulk.isActive {
      let ids = Set(visibleSessionIDs())
      entries += [
        PagePaletteAction(
          "select-all", "Select all sessions", symbol: "checklist", detail: "Sidebar",
          enabled: !ids.isEmpty && !ids.isSubset(of: bulk.ids)
        ) { bulk.ids.formUnion(ids) },
        PagePaletteAction(
          "clear-selection", "Deselect all sessions", symbol: "square", detail: "Sidebar",
          enabled: !bulk.ids.isEmpty
        ) { bulk.clear() },
      ]
    } else if !state.list.sessions.isEmpty {
      entries.append(
        PagePaletteAction("select", "Select Sessions", symbol: "checklist", detail: "Sidebar") {
          bulk.begin()
        })
    }
    if let set = actions.setDisplay {
      entries +=
        DisplayMenuItems(options: state.display, showsShared: state.showsSharedScope, set: set)
        .paletteActions
    }
    if let project = ProjectMenu.inView(selection, state: state) {
      let menu = projectMenu(project)
      if case .project = selection {
        entries += menu.orderCommands
      } else {
        entries += menu.paletteActions(newSession: selection != .newSession)
      }
    }
    return entries
  }

}

extension ProjectsHeaderMenu {
  var paletteActions: [PagePaletteAction] {
    let ids = Set(state.projects.map(\.id))
    guard !ids.isEmpty else { return [] }
    var commands = [
      PagePaletteAction(
        "expand-projects", "Expand all projects", symbol: "arrow.down.right.and.arrow.up.left",
        detail: "Sidebar", enabled: !ids.isSubset(of: expanded)
      ) { setExpanded(expanded.union(ids)) },
      PagePaletteAction(
        "collapse-projects", "Collapse all projects", symbol: "arrow.up.left.and.arrow.down.right",
        detail: "Sidebar", enabled: !ids.isDisjoint(with: expanded)
      ) { setExpanded(expanded.subtracting(ids)) },
    ]
    if let sort = actions.setProjectSort {
      commands += ProjectSort.allCases.map { choice in
        PagePaletteAction(
          "project-sort-\(choice.rawValue)", "Sort projects: \(choice.title)",
          symbol: "arrow.up.arrow.down", detail: "Sidebar", enabled: state.projectSort != nil
        ) {
          if choice != state.projectSort { sort(choice) }
        }
      }
    }
    return commands
  }
}

extension ProjectMenu {
  static func inView(_ selection: SidebarDestination?, state: SidebarViewState) -> SessionProject? {
    switch selection {
    case .project(let id): state.filingProjects.first { $0.id == id }
    case .newSession: state.filingProjects.first { $0.id == state.composingFolderID }
    case .session(let id): state.filingProjects.first { $0.sessionIds.contains(id) }
    default: nil
    }
  }

  func paletteActions(newSession: Bool) -> [PagePaletteAction] {
    let start = newSession ? actions.newSessionInProject : nil
    return Self.managementActions(
      for: project, actions: actions,
      start: start.map { start in { @MainActor in start(project) } },
      rename: { rename() }, confirmDelete: { confirmDelete() }) + orderCommands
  }

  var orderCommands: [PagePaletteAction] {
    let name = project.name
    if let reorder = actions.reorderProjects, projects.count > 1 {
      return ProjectMove.allCases.map { move in
        let order = projects.moved(project.id, move)
        return PagePaletteAction(
          "move-\(project.id)-\(move.id)", "\(move.title): \(name)", symbol: "arrow.up.arrow.down",
          detail: "Project", enabled: !order.isEmpty
        ) { reorder(order) }
      }
    }
    return []
  }

  static func managementActions(
    for project: SessionProject, actions: SidebarActions, start: (@MainActor () -> Void)?,
    rename: @escaping @MainActor () -> Void, confirmDelete: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    let name = project.name
    var commands: [PagePaletteAction] = []
    if let start {
      commands.append(
        PagePaletteAction(
          "new-session-\(project.id)", "New session in \(name)", symbol: "plus.bubble",
          detail: "Project"
        ) { start() })
    }
    if let settings = actions.openProjectSettings {
      commands.append(
        PagePaletteAction(
          "settings-\(project.id)", "Project settings for \(name)…", symbol: "slider.horizontal.3",
          detail: "Project"
        ) { settings(project) })
    }
    if actions.renameProject != nil {
      commands.append(
        PagePaletteAction(
          "rename-\(project.id)", "Rename project \(name)…", symbol: "pencil", detail: "Project"
        ) { rename() })
    }
    if actions.deleteProject != nil {
      commands.append(
        PagePaletteAction(
          "delete-\(project.id)", "Delete project \(name)…", symbol: "trash", detail: "Project"
        ) { confirmDelete() })
    }
    return commands
  }
}

extension DisplayMenuItems {
  var paletteActions: [PagePaletteAction] {
    let scope = scopes.map { choice in
      PagePaletteAction(
        "show-\(choice.rawValue)", "Session list: \(choice.title)",
        symbol: "line.3.horizontal.decrease", detail: "Display"
      ) { binding(\.show).wrappedValue = choice }
    }
    let grouping = SessionGrouping.allCases.map { choice in
      PagePaletteAction(
        "group-\(choice.rawValue)", "Group sessions: \(choice.title)", symbol: "rectangle.3.group",
        detail: "Sidebar"
      ) { binding(\.groupBy).wrappedValue = choice }
    }
    let ordering = SessionSort.allCases.map { choice in
      PagePaletteAction(
        "sort-\(choice.rawValue)", "Order sessions: \(choice.title)", symbol: "arrow.up.arrow.down",
        detail: "Sidebar"
      ) { binding(\.sortBy).wrappedValue = choice }
    }
    let details = SessionRowDetail.allCases.map { detail in
      let selected = options.details.contains(detail)
      return PagePaletteAction(
        "detail-\(detail.rawValue)-\(selected)",
        "Session list: \(selected ? "Hide" : "Show") \(detail.title)", symbol: "list.bullet",
        detail: "Sidebar"
      ) { detailBinding(detail).wrappedValue = !selected }
    }
    return scope + grouping + ordering + details
  }
}

// MARK: - SidebarBulkSelection

/// The web's "Select sessions" mode: which rows are checked, and the anchor a Shift-click
/// extends from.
nonisolated struct SidebarBulkSelection: Hashable {
  /// Selection mode is on.
  var isActive = false
  /// The checked session ids.
  var ids: Set<String> = []
  /// The last row toggled without Shift.
  var anchor: String?

  /// Turns selection mode on with nothing checked.
  mutating func begin() {
    self = Self(isActive: true)
  }

  /// Leaves selection mode.
  mutating func end() {
    self = Self()
  }

  /// Unchecks everything, staying in selection mode.
  mutating func clear() {
    ids = []
    anchor = nil
  }

  /// Toggles `id`, or with `extending` checks every row from the anchor to `id` in `order` (the
  /// rows on screen), as the web's `computeShiftSelectRange`.
  mutating func toggle(_ id: String, extending: Bool, order: [String]) {
    if extending, let anchor, let from = order.firstIndex(of: anchor),
      let to = order.firstIndex(of: id)
    {
      ids.formUnion(order[min(from, to)...max(from, to)])
      return
    }
    if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    anchor = id
  }

  /// Whether Shift is held, for a click that extends the selection.
  @MainActor static var isExtending: Bool {
    #if os(macOS)
      NSEvent.modifierFlags.contains(.shift)
    #else
      false
    #endif
  }
}

/// The bars under the sidebar's list: the bulk actions while selecting, Undo, and a load failure.
struct SidebarBottomBars {
  let state: SidebarViewState
  let actions: SidebarActions
  @NativeValue var bulk: SidebarBulkSelection
  let confirmDelete: ([SessionSummary]) -> Void

  var selection: BulkActionBar? {
    guard bulk.isActive else { return nil }
    return BulkActionBar(
      selected: state.list.sessions.filter { bulk.ids.contains($0.id) }, state: state,
      actions: actions, exit: { bulk.end() }, clear: { bulk.clear() }, confirmDelete: confirmDelete)
  }

  var notice: SidebarNativeBar? {
    switch state.savedListNotice {
    case .offline(let message):
      return SidebarNativeBar(.offline, message: message, retry: actions.sessions.retry)
    case .refreshing(let message):
      return SidebarNativeBar(.refreshing, message: message)
    case nil:
      guard case .failed(let message) = state.list.phase else { return nil }
      return SidebarNativeBar(.error, message: message, retry: actions.sessions.retry)
    }
  }
}

/// Actions for the selected sessions, including Archive,
/// Unarchive, Move to project and Delete, as the web's `BulkActionBar`. Ownership gates
/// Archive, Move and Delete; read state is per viewer, so it applies to every row.
struct BulkActionBar {
  let selected: [SessionSummary]
  let state: SidebarViewState
  let actions: SidebarActions
  let exit: () -> Void
  let clear: () -> Void
  let confirmDelete: ([SessionSummary]) -> Void

  /// The selected rows as they are now: a row read or shared since the list was drawn counts.
  var rows: [SidebarRowContent] {
    selected.map { actions.live?.row($0.id, false) ?? state.rowContent($0) }
  }
  var owned: [SessionSummary] {
    rows.filter { !$0.info.isShared }.map(\.session)
  }
  /// The selected rows Mark as read applies to: unread, or muted with unseen activity.
  var unread: [SessionSummary] { unreadRows(from: rows) }
  private func unreadRows(from rows: [SidebarRowContent]) -> [SessionSummary] {
    let mutedUnseen = actions.sessions.hasUnseenWhileMuted
    return rows.filter { row in
      row.isUnread || (row.session.isMuted && mutedUnseen?(row.session.id) == true)
    }
    .map(\.session)
  }
  var archived: [SessionSummary] { owned.filter(\.isArchived) }
  var active: [SessionSummary] { owned.filter { !$0.isArchived } }

  var bar: SidebarNativeBar {
    SidebarNativeBar(
      .bulk, message: String(localized: "\(selected.count) selected"), controls: controls
    )
  }

  var controls: [SidebarBarAction] {
    var result = [
      SidebarBarAction(
        id: "bulk-exit", title: String(localized: "Exit selection"), symbol: "xmark", run: exit)
    ]
    let rows = rows
    let owned = rows.filter { !$0.info.isShared }.map(\.session)
    if let set = actions.sessions.setUnread, !rows.isEmpty {
      let read = unreadRows(from: rows)
      if !read.isEmpty {
        result.append(
          .init(
            id: "bulk-mark-read", title: String(localized: "Mark as read"), symbol: "envelope.open",
            run: { mark(unread, false, using: set) }))
      } else {
        let flaggable = rows.map(\.session).filter { !$0.isMuted }
        result.append(
          .init(
            id: "bulk-mark-unread", title: String(localized: "Mark as unread"),
            symbol: "envelope.badge", enabled: !flaggable.isEmpty,
            run: { mark(flaggable, true, using: set) }))
      }
    }
    guard !owned.isEmpty else { return result }
    if let set = actions.setArchivedMany, let first = owned.first,
      owned.allSatisfy({ $0.isArchived == first.isArchived })
    {
      let restore = first.isArchived
      result.append(
        .init(
          id: restore ? "bulk-unarchive" : "bulk-archive",
          title: restore ? String(localized: "Unarchive") : String(localized: "Archive"),
          symbol: restore ? "tray.and.arrow.up" : "archivebox",
          run: { archive(restore ? archived : active, !restore, using: set) }))
    }
    if let move = moveControl(owned) { result.append(move) }
    if actions.sessions.delete != nil {
      let title = owned.count == selected.count ? "Delete" : "Delete \(owned.count)"
      result.append(
        .init(
          id: "bulk-delete", title: title, symbol: "trash", run: { confirmDelete(self.owned) }))
    }
    return result
  }

  private func moveControl(_ sessions: [SessionSummary]) -> SidebarBarAction? {
    guard let move = actions.moveMany, !state.filingProjects.isEmpty else { return nil }
    let allowed = actions.canMoveTogether(sessions)
    var choices = state.filingProjects.map { project in
      SidebarBarAction.Choice(id: project.id, title: project.name) {
        file(in: project, using: move)
      }
    }
    choices.append(
      .init(id: nil, title: String(localized: "Remove from project")) {
        file(in: nil, using: move)
      })
    return SidebarBarAction(
      id: "bulk-move-to-project", title: String(localized: "Move to project"), symbol: "folder",
      enabled: allowed,
      hint: allowed ? nil : "A nested agent moves with its parent session; select that too",
      choices: choices)
  }

  func archive(
    _ sessions: [SessionSummary], _ value: Bool, using set: ([SessionSummary], Bool) -> Void
  ) {
    set(sessions, value)
    clear()
  }

  func mark(_ sessions: [SessionSummary], _ value: Bool, using set: (SessionSummary, Bool) -> Void)
  {
    for session in sessions { set(session, value) }
    exit()
  }

  func file(in project: SessionProject?, using move: ([SessionSummary], SessionProject?) -> Void) {
    move(owned, project)
    exit()
  }

}

// MARK: - SidebarBulkPaletteActions

extension BulkActionBar {
  var paletteActions: [PagePaletteAction] {
    let key = selected.map(\.id).sorted().map { "\($0.utf8.count):\($0)" }.joined()
    func action(
      _ id: String, _ label: String, _ icon: String, enabled: Bool = true,
      run: @escaping @MainActor () -> Void
    ) -> PagePaletteAction {
      PagePaletteAction(
        "\(id)/\(key)", label, symbol: icon, detail: "\(selected.count) selected", enabled: enabled,
        run: run)
    }
    var commands = [action("exit", "Exit selection", "xmark") { exit() }]
    if let set = actions.sessions.setUnread, !selected.isEmpty {
      if unread.isEmpty {
        let rows = selected.filter { !$0.isMuted }
        commands.append(
          action("unread", "Mark selected as unread", "envelope.badge", enabled: !rows.isEmpty) {
            mark(rows, true, using: set)
          })
      } else {
        commands.append(
          action("read", "Mark selected as read", "envelope.open") {
            mark(unread, false, using: set)
          })
      }
    }
    if let set = actions.setArchivedMany {
      commands.append(
        action(
          "archive", "Archive selected", "archivebox", enabled: !active.isEmpty && archived.isEmpty
        ) { archive(active, true, using: set) })
      commands.append(
        action(
          "restore", "Unarchive selected", "tray.and.arrow.up",
          enabled: !archived.isEmpty && active.isEmpty
        ) { archive(archived, false, using: set) })
    }
    if let move = actions.moveMany, !owned.isEmpty, !state.filingProjects.isEmpty {
      let allowed = actions.canMoveTogether(owned)
      commands += state.filingProjects.map { project in
        action(
          "move-\(project.id)", "Move selected to project: \(project.name)", "folder",
          enabled: allowed
        ) { file(in: project, using: move) }
      }
      commands.append(
        action("remove", "Remove selected from project", "folder", enabled: allowed) {
          file(in: nil, using: move)
        })
    }
    if actions.sessions.delete != nil {
      commands.append(
        action("delete", "Delete selected…", "trash", enabled: !owned.isEmpty) {
          confirmDelete(owned)
        })
    }
    return commands
  }
}

// MARK: - SidebarSelection

/// The session whose title is edited in place, and the text.
struct SidebarInlineEdit {
  var session: SessionSummary?
  var text = ""

  mutating func begin(_ session: SessionSummary) {
    text = session.title
    self.session = session
  }

  /// The field's hooks for the edit in `edit`.
  static func field(
    _ edit: NativeValue<Self>, rename: ((SessionSummary, String) -> Void)?
  ) -> InlineRename {
    let id = edit.wrappedValue.session?.id
    let text = NativeValue(
      get: { edit.wrappedValue.text },
      set: { value in
        if id == edit.wrappedValue.session?.id { edit.wrappedValue.text = value }
      })
    return InlineRename(
      text: text,
      commit: {
        guard id == edit.wrappedValue.session?.id,
          let (session, title) = edit.wrappedValue.finish()
        else { return }
        rename?(session, title)
      },
      cancel: {
        if id == edit.wrappedValue.session?.id { edit.wrappedValue.session = nil }
      })
  }

  /// Ends the edit. Returns the session and its new title, trimmed; `nil` when there's nothing to
  /// save (no edit, or a title that is empty, unchanged or too long).
  mutating func finish() -> (session: SessionSummary, title: String)? {
    guard let session else { return nil }
    self.session = nil
    let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title != session.title, title.count <= SessionDialogs.maxTitleLength
    else { return nil }
    return (session, title)
  }
}
