import CoreGraphics
import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif

struct SidebarHeader: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = SidebarHeaderView
  let state: SidebarViewState
  let actions: SidebarActions
  var phoneStyle = false

  var insets: ContentInsets {
    .init(
      top: Theme.Spacing.small, leading: phoneStyle ? 28 : Theme.Spacing.large,
      bottom: Theme.Spacing.small, trailing: phoneStyle ? Theme.Spacing.small : Theme.Spacing.large)
  }

  func makeControl(context: Context) -> SidebarHeaderView { SidebarHeaderView() }
  func refresh(_ view: SidebarHeaderView, context: Context) {
    view.show(state: state, actions: actions, in: context.environment)
  }
  func measure(_ proposal: ControlSizeLimit, control view: SidebarHeaderView, context: Context)
    -> CGSize?
  {
    view.frames(width: proposal.width).size
  }
}

struct DisplayMenu {
  let options: SessionDisplayOptions
  var showsShared = true
  var savedViews: SidebarSavedViewMenu?
  let set: @MainActor (SessionDisplayOptions) -> Void
  var displayItems: DisplayMenuItems {
    DisplayMenuItems(options: options, showsShared: showsShared, set: set)
  }
}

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

  var paletteActions: [PagePaletteAction] {
    scopes.map { choice in
      PagePaletteAction(
        "show-\(choice.rawValue)", "Session list: \(choice.title)",
        symbol: "line.3.horizontal.decrease", detail: "Display"
      ) {
        binding(\.show).wrappedValue = choice
      }
    }
      + SessionGrouping.allCases.map { choice in
        PagePaletteAction(
          "group-\(choice.rawValue)", "Group sessions: \(choice.title)",
          symbol: "rectangle.3.group", detail: "Sidebar"
        ) {
          binding(\.groupBy).wrappedValue = choice
        }
      }
      + SessionSort.allCases.map { choice in
        PagePaletteAction(
          "sort-\(choice.rawValue)", "Order sessions: \(choice.title)",
          symbol: "arrow.up.arrow.down", detail: "Sidebar"
        ) {
          binding(\.sortBy).wrappedValue = choice
        }
      }
      + SessionRowDetail.allCases.map { detail in
        let selected = options.details.contains(detail)
        return PagePaletteAction(
          "detail-\(detail.rawValue)-\(selected)",
          "Session list: \(selected ? "Hide" : "Show") \(detail.title)",
          symbol: "list.bullet", detail: "Sidebar"
        ) { detailBinding(detail).wrappedValue = !selected }
      }
  }
}

struct UndoBar {
  let banner: UndoBanner
  let actions: SidebarActions

  var bar: SidebarNativeBar {
    var result: [SidebarBarAction] = []
    if case .archived = banner.kind, let viewArchived = actions.viewArchived {
      result.append(
        .init(
          id: "undo-view-archived", title: String(localized: "View archived"), run: viewArchived))
    }
    if let undo = actions.undo {
      result.append(
        .init(id: "undo-action", title: String(localized: "Undo"), run: { undo(banner) }))
    }
    if let dismiss = actions.dismissUndo {
      result.append(
        .init(
          id: "undo-dismiss", title: String(localized: "Dismiss"), symbol: "xmark", run: dismiss))
    }
    return SidebarNativeBar(.undo, message: banner.message, note: banner.note, controls: result)
  }
}

struct GroupSortPicker {
  var title = "Sort sessions by"
  let sort: SessionGroupSort
  let set: @MainActor (SessionGroupSort) -> Void
  var selection: NativeValue<SessionGroupSort> {
    NativeValue(get: { sort }, set: { if $0 != sort { set($0) } })
  }
}

struct MoveMenu<Item: Identifiable> {
  var title = "Move"
  let items: () -> [Item]
  let id: Item.ID
  let save: @MainActor ([Item]) -> Void
}

struct SessionRowMove {
  let rows: () -> [SessionSummary]
  let save: @MainActor ([SessionSummary]) -> Void
}

nonisolated struct GroupSortChoice: Hashable, Identifiable {
  let group: SessionGroup
  let title: String
  let sort: SessionGroupSort
  var id: SessionGroup { group }

  static func choices(_ state: SidebarViewState) -> [Self] {
    (state.pinnedCount > 0
      ? [Self(group: .pinned, title: "Pinned", sort: state.sort(of: .pinned))] : [])
      + state.projects.map {
        let group = SessionGroup.project($0.id)
        return Self(group: group, title: $0.name, sort: state.sort(of: group))
      }
  }
}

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
        ) { if $0.state.currentServerID == current { $0.actions.signOut?() } })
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
        ) { $0.openSettingsScreen?() })
    } else {
      if openAppearanceSettings != nil {
        settings.append(
          Item(
            id: "appearance", title: String(localized: "Appearance…", locale: locale),
            symbol: "paintpalette", identifier: "sidebar-appearance"
          ) { if $0.openSettingsScreen == nil { $0.openAppearanceSettings?() } })
      }
      if openNotificationSettings != nil {
        settings.append(
          Item(
            id: "notifications", title: String(localized: "Notifications…", locale: locale),
            symbol: "bell.badge", identifier: "sidebar-notifications"
          ) { if $0.openSettingsScreen == nil { $0.openNotificationSettings?() } })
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

  func menuItems(run: @escaping @MainActor (Item) -> Void) -> [NativeMenuItem] {
    var result: [NativeMenuItem] = []
    for group in groups where !group.items.isEmpty {
      let needsDivider = group.title == nil && !result.isEmpty
      for (index, item) in group.items.enumerated() {
        result.append(
          NativeMenuItem(
            title: item.title, symbol: item.symbol, identifier: item.identifier,
            isEnabled: item.enabled, isSelected: item.checked, group: group.title,
            separatorBefore: needsDivider && index == 0
          ) { run(item) })
      }
    }
    return result
  }
}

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
      } catch { next.failure = error.localizedDescription }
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
      },
      confirmDelete: { confirmingProjectDelete = project })
  }

  var sidebarCommands: [PagePaletteAction] {
    var entries = projectsMenu.paletteActions
    if actions.createProject != nil {
      entries.append(
        .init(
          "new-project", "New project…", symbol: "folder.badge.plus", detail: "Sidebar",
          run: beginNewProject))
    }
    if bulk.isActive {
      let ids = Set(visibleSessionIDs())
      entries += [
        .init(
          "select-all", "Select all sessions", symbol: "checklist", detail: "Sidebar",
          enabled: !ids.isEmpty && !ids.isSubset(of: bulk.ids)
        ) {
          bulk.ids.formUnion(ids)
        },
        .init(
          "clear-selection", "Deselect all sessions", symbol: "square", detail: "Sidebar",
          enabled: !bulk.ids.isEmpty
        ) {
          bulk.clear()
        },
      ]
    } else if !state.list.sessions.isEmpty {
      entries.append(
        .init("select", "Select Sessions", symbol: "checklist", detail: "Sidebar") { bulk.begin() })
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
      ) {
        setExpanded(expanded.union(ids))
      },
      PagePaletteAction(
        "collapse-projects", "Collapse all projects", symbol: "arrow.up.left.and.arrow.down.right",
        detail: "Sidebar", enabled: !ids.isDisjoint(with: expanded)
      ) {
        setExpanded(expanded.subtracting(ids))
      },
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
    var startAction: (@MainActor () -> Void)?
    if newSession, let start = actions.newSessionInProject { startAction = { start(project) } }
    return Self.managementActions(
      for: project, actions: actions, start: startAction, rename: { rename() },
      confirmDelete: { confirmDelete() }
    ) + orderCommands
  }

  var orderCommands: [PagePaletteAction] {
    guard let reorder = actions.reorderProjects, projects.count > 1 else { return [] }
    return ProjectMove.allCases.map { move in
      let order = projects.moved(project.id, move)
      return PagePaletteAction(
        "move-\(project.id)-\(move.id)", "\(move.title): \(project.name)",
        symbol: "arrow.up.arrow.down", detail: "Project", enabled: !order.isEmpty
      ) {
        reorder(order)
      }
    }
  }

  static func managementActions(
    for project: SessionProject, actions: SidebarActions, start: (@MainActor () -> Void)?,
    rename: @escaping @MainActor () -> Void, confirmDelete: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    let name = project.name
    var commands: [PagePaletteAction] = []
    if let start {
      commands.append(
        .init(
          "new-session-\(project.id)", "New session in \(name)", symbol: "plus.bubble",
          detail: "Project", run: start))
    }
    if let settings = actions.openProjectSettings {
      commands.append(
        .init(
          "settings-\(project.id)", "Project settings for \(name)…", symbol: "slider.horizontal.3",
          detail: "Project"
        ) { settings(project) })
    }
    if actions.renameProject != nil {
      commands.append(
        .init(
          "rename-\(project.id)", "Rename project \(name)…", symbol: "pencil", detail: "Project",
          run: rename))
    }
    if actions.deleteProject != nil {
      commands.append(
        .init(
          "delete-\(project.id)", "Delete project \(name)…", symbol: "trash", detail: "Project",
          run: confirmDelete))
    }
    return commands
  }
}

nonisolated struct SidebarBulkSelection: Hashable {
  var isActive = false
  var ids: Set<String> = []
  var anchor: String?

  mutating func begin() { self = Self(isActive: true) }
  mutating func end() { self = Self() }
  mutating func clear() {
    ids = []
    anchor = nil
  }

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

  @MainActor static var isExtending: Bool {
    #if os(macOS)
      NSEvent.modifierFlags.contains(.shift)
    #else
      false
    #endif
  }
}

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
      SidebarNativeBar(.offline, message: message, retry: actions.sessions.retry)
    case .refreshing(let message): SidebarNativeBar(.refreshing, message: message)
    case nil:
      if case .failed(let message) = state.list.phase {
        SidebarNativeBar(.error, message: message, retry: actions.sessions.retry)
      } else {
        nil
      }
    }
  }
}

struct BulkActionBar {
  let selected: [SessionSummary]
  let state: SidebarViewState
  let actions: SidebarActions
  let exit: () -> Void
  let clear: () -> Void
  let confirmDelete: ([SessionSummary]) -> Void

  var rows: [SidebarRowContent] {
    selected.map { actions.live?.row($0.id, false) ?? state.rowContent($0) }
  }
  var owned: [SessionSummary] { rows.filter { !$0.info.isShared }.map(\.session) }
  var unread: [SessionSummary] { unreadRows(from: rows) }
  var archived: [SessionSummary] { owned.filter(\.isArchived) }
  var active: [SessionSummary] { owned.filter { !$0.isArchived } }

  private func unreadRows(from rows: [SidebarRowContent]) -> [SessionSummary] {
    let mutedUnseen = actions.sessions.hasUnseenWhileMuted
    return rows.filter {
      $0.isUnread || ($0.session.isMuted && mutedUnseen?($0.session.id) == true)
    }.map(\.session)
  }

  var bar: SidebarNativeBar {
    SidebarNativeBar(
      .bulk, message: String(localized: "\(selected.count) selected"), controls: controls)
  }

  var controls: [SidebarBarAction] {
    var result = [
      SidebarBarAction(
        id: "bulk-exit", title: String(localized: "Exit selection"), symbol: "xmark", run: exit)
    ]
    let rows = rows
    let owned = rows.filter { !$0.info.isShared }.map(\.session)
    if let set = actions.sessions.setUnread, !rows.isEmpty {
      if !unreadRows(from: rows).isEmpty {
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
    if let move = actions.moveMany, !state.filingProjects.isEmpty {
      let allowed = actions.canMoveTogether(owned)
      let choices =
        state.filingProjects.map { project in
          SidebarBarAction.Choice(id: project.id, title: project.name) {
            file(in: project, using: move)
          }
        } + [
          .init(id: nil, title: String(localized: "Remove from project")) {
            file(in: nil, using: move)
          }
        ]
      result.append(
        SidebarBarAction(
          id: "bulk-move-to-project", title: String(localized: "Move to project"), symbol: "folder",
          enabled: allowed,
          hint: allowed ? nil : "A nested agent moves with its parent session; select that too",
          choices: choices))
    }
    if actions.sessions.delete != nil {
      result.append(
        .init(
          id: "bulk-delete",
          title: owned.count == selected.count ? "Delete" : "Delete \(owned.count)",
          symbol: "trash", run: { confirmDelete(self.owned) }))
    }
    return result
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

struct SidebarInlineEdit {
  var session: SessionSummary?
  var text = ""

  mutating func begin(_ session: SessionSummary) {
    text = session.title
    self.session = session
  }

  static func field(_ edit: NativeValue<Self>, rename: ((SessionSummary, String) -> Void)?)
    -> InlineRename
  {
    let id = edit.wrappedValue.session?.id
    let text = NativeValue(
      get: { edit.wrappedValue.text },
      set: { if id == edit.wrappedValue.session?.id { edit.wrappedValue.text = $0 } })
    return InlineRename(
      text: text,
      commit: {
        guard id == edit.wrappedValue.session?.id, let (session, title) = edit.wrappedValue.finish()
        else { return }
        rename?(session, title)
      },
      cancel: { if id == edit.wrappedValue.session?.id { edit.wrappedValue.session = nil } })
  }

  mutating func finish() -> (session: SessionSummary, title: String)? {
    guard let session else { return nil }
    self.session = nil
    let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title != session.title, title.count <= SessionDialogs.maxTitleLength
    else { return nil }
    return (session, title)
  }
}
