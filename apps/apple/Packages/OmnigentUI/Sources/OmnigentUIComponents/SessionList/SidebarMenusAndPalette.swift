import CoreGraphics
import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif
nonisolated func sloc(_ key: String.LocalizationValue) -> String { String(localized: key) }
extension Array where Element == PagePaletteAction {
  @MainActor mutating func add(
    _ id: String, _ title: String, _ sym: String, detail: String? = "Sidebar",
    enabled: Bool = true, _ run: @escaping @MainActor () -> Void
  ) { append(.init(id, title, symbol: sym, detail: detail ?? "", enabled: enabled, run: run)) }
}
struct DisplayMenu {
  let options: SessionDisplayOptions
  var showsShared = true
  var savedViews: SidebarSavedViewMenu?
  let set: @MainActor (SessionDisplayOptions) -> Void
  var scopes: [SessionShowScope] {
    SessionShowScope.allCases.filter { showsShared || $0 != .shared }
  }
  private func mutate(_ edit: (inout SessionDisplayOptions) -> Void) {
    var copy = options
    edit(&copy)
    set(copy)
  }
  func detailBinding(_ det: SessionRowDetail) -> NativeValue<Bool> {
    NativeValue({ options.details.contains(det) }, { val in mutate { $0.details.set(det, val) } })
  }
  func binding<Value>(_ path: WritableKeyPath<SessionDisplayOptions, Value>) -> NativeValue<Value> {
    NativeValue({ options[keyPath: path] }, { val in mutate { $0[keyPath: path] = val } })
  }
  var paletteActions: [PagePaletteAction] {
    var out: [PagePaletteAction] = []
    for item in scopes {
      out.add(
        "show-\(item.rawValue)", "Session list: \(item.title)", "line.3.horizontal.decrease",
        detail: "Display"
      ) { binding(\.show).value = item }
    }
    for item in SessionGrouping.allCases {
      out.add("group-\(item.rawValue)", "Group sessions: \(item.title)", "rectangle.3.group") {
        binding(\.groupBy).value = item
      }
    }
    for item in SessionSort.allCases {
      out.add("sort-\(item.rawValue)", "Order sessions: \(item.title)", "arrow.up.arrow.down") {
        binding(\.sortBy).value = item
      }
    }
    for det in SessionRowDetail.allCases {
      let has = options.details.contains(det)
      let act = has ? "Hide" : "Show"
      out.add("detail-\(det.rawValue)-\(has)", "Session list: \(act) \(det.title)", "list.bullet") {
        detailBinding(det).value.toggle()
      }
    }
    return out
  }
}
struct UndoBar {
  let banner: UndoBanner
  let actions: SidebarActions
  var bar: SidebarNativeBar {
    var items: [SidebarBarAction] = []
    if case .archived = banner.kind, let view = actions.viewArchived {
      items.append(.init(id: "undo-view-archived", title: sloc("View archived"), run: view))
    }
    if let undo = actions.undo {
      items.append(.init(id: "undo-action", title: sloc("Undo")) { undo(banner) })
    }
    if let dismiss = actions.dismissUndo {
      items.append(.init(id: "undo-dismiss", title: sloc("Dismiss"), symbol: "xmark", run: dismiss))
    }
    return .init(.undo, message: banner.message, note: banner.note, controls: items)
  }
}
struct GroupSortPicker {
  var title = "Sort sessions by"
  let sort: SessionGroupSort
  let set: @MainActor (SessionGroupSort) -> Void
  var selection: NativeValue<SessionGroupSort> {
    NativeValue({ sort }, { if $0 != sort { set($0) } })
  }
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
    let pin: [Self] =
      state.pinnedCount > 0
      ? [.init(group: .pinned, title: "Pinned", sort: state.sort(of: .pinned))] : []
    return pin
      + state.projects.map {
        .init(group: .project($0.id), title: $0.name, sort: state.sort(of: .project($0.id)))
      }
  }
}
@MainActor struct SidebarServerMenu {
  struct Item: Identifiable {
    let id: String
    let title: String
    var symbol: String?
    var checked = false
    var enabled = true
    var identifier: String?
    let perform: @MainActor (SidebarServerMenu) -> Void
  }
  struct Group {
    let title: String?
    let items: [Item]
  }
  let (state, actions, locale): (SidebarViewState, SidebarActions, Locale)
  let (openSettingsScreen, openAppearanceSettings, openNotificationSettings):
    (
      OpenSettingsScreenAction?, OpenAppearanceSettingsAction?, OpenNotificationSettingsAction?
    )
  var groups: [Group] {
    let (cur, name) = (state.currentServerID, state.currentServer?.name ?? "none")
    func item(
      _ ok: Bool, _ id: String, _ title: String.LocalizationValue, _ sym: String,
      _ acc: String? = nil, _ run: @escaping @MainActor (Self) -> Void
    ) -> Item? {
      ok ? Item(id: id, title: locale.loc(title), symbol: sym, identifier: acc, perform: run) : nil
    }
    let outSym = "rectangle.portrait.and.arrow.right"
    let account = [
      item(actions.addServer != nil, "connect", "Connect to New Server…", "plus") {
        $0.actions.addServer?()
      },
      item(actions.signOut != nil, "sign-out", "Sign Out of \(name)", outSym, "sidebar-sign-out") {
        if $0.state.currentServerID == cur { $0.actions.signOut?() }
      },
    ].compactMap(\.self)
    let hasScreen = openSettingsScreen != nil
    let settings = [
      item(actions.openServerSettings != nil, "server-settings", "Server Settings…", "gearshape") {
        if $0.state.currentServerID == cur { $0.actions.openServerSettings?() }
      },
      item(hasScreen, "settings", "Settings…", "gearshape", "sidebar-settings-screen") {
        $0.openSettingsScreen?()
      },
      item(
        !hasScreen && openAppearanceSettings != nil, "appearance", "Appearance…", "paintpalette",
        "sidebar-appearance"
      ) { if $0.openSettingsScreen == nil { $0.openAppearanceSettings?() } },
      item(
        !hasScreen && openNotificationSettings != nil, "notifications", "Notifications…",
        "bell.badge", "sidebar-notifications"
      ) { if $0.openSettingsScreen == nil { $0.openNotificationSettings?() } },
    ].compactMap(\.self)
    return [
      Group(
        title: locale.loc("Provided by your organization"),
        items: state.servers.filter(\.isOrganization).map(serverItem)),
      Group(
        title: locale.loc("Recents"),
        items: state.servers.filter { !$0.isOrganization }.map(serverItem)),
      Group(title: nil, items: account), Group(title: nil, items: settings),
    ]
  }
  private func serverItem(_ server: ServerChoice) -> Item {
    let (id, sel) = (server.id, server.id == state.currentServerID)
    let enabled = !sel && actions.switchServer != nil
    return Item(id: id, title: server.name, checked: sel, enabled: enabled) { latest in
      guard latest.state.currentServerID != id,
        let choice = latest.state.servers.first(where: { $0.id == id })
      else { return }
      latest.actions.switchServer?(choice)
    }
  }
  func menuItems(run: @escaping @MainActor (Item) -> Void) -> [NativeMenuItem] {
    var result: [NativeMenuItem] = []
    for group in groups where !group.items.isEmpty {
      let sep = group.title == nil && !result.isEmpty
      for (idx, item) in group.items.enumerated() {
        result.append(
          NativeMenuItem(
            title: item.title, symbol: item.symbol, identifier: item.identifier,
            isEnabled: item.enabled, isSelected: item.checked, group: group.title,
            separatorBefore: sep && idx == 0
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
    func forViewer(_ acc: String) -> Self { account == acc ? self : Self(account: acc) }
    func refreshed(using action: OpenGadgetsAction) async -> Self {
      var next = forViewer(action.shelfID.account)
      do { (next.pins, next.failure) = (try await action.loadPins(), nil) } catch {
        next.failure = error.localizedDescription
      }
      return next
    }
  }
  static var refreshTitle: String { sloc("Refresh Pinned Gadgets") }
  let action: OpenGadgetsAction
  let snapshot: Snapshot
  init(_ action: OpenGadgetsAction, snapshot: Snapshot) {
    (self.action, self.snapshot) = (action, snapshot.forViewer(action.shelfID.account))
  }
}
struct SidebarPaletteControls {
  let (state, actions, selection): (SidebarViewState, SidebarActions, SidebarDestination?)
  @NativeValue var bulk: SidebarBulkSelection
  @NativeValue var projectName: String
  @NativeValue var projectPrompt: ProjectPrompt?
  @NativeValue var confirmingProjectDelete: SessionProject?
  let (visibleSessionIDs, expandedProjects, setExpandedProjects):
    (
      () -> [String], Set<String>, (Set<String>) -> Void
    )
  func beginNewProject() { (projectName, projectPrompt) = ("", .create(moving: nil)) }
  var projectsMenu: ProjectsHeaderMenu {
    .init(
      state: state, actions: actions, expanded: expandedProjects, setExpanded: setExpandedProjects,
      selectSessions: { bulk.begin() })
  }
  func projectMenu(_ project: SessionProject) -> ProjectMenu {
    .init(
      project: project, projects: state.filingProjects, sort: state.sort(of: .project(project.id)),
      actions: actions, rename: { (projectName, projectPrompt) = (project.name, .rename(project)) },
      confirmDelete: { confirmingProjectDelete = project })
  }
  var sidebarCommands: [PagePaletteAction] {
    var out = projectsMenu.paletteActions
    if actions.createProject != nil {
      out.add("new-project", "New project…", "folder.badge.plus", beginNewProject)
    }
    if bulk.isActive {
      let ids = Set(visibleSessionIDs())
      let canAll = !ids.isEmpty && !ids.isSubset(of: bulk.ids)
      out.add("select-all", "Select all sessions", "checklist", enabled: canAll) {
        bulk.ids.formUnion(ids)
      }
      out.add("clear-selection", "Deselect all sessions", "square", enabled: !bulk.ids.isEmpty) {
        bulk.clear()
      }
    } else if !state.list.sessions.isEmpty {
      out.add("select", "Select Sessions", "checklist") { bulk.begin() }
    }
    if let set = actions.setDisplay {
      out +=
        DisplayMenu(options: state.display, showsShared: state.showsSharedScope, set: set)
        .paletteActions
    }
    if let proj = ProjectMenu.inView(selection, state: state) {
      let menu = projectMenu(proj)
      let isProj = if case .project = selection { true } else { false }
      out += isProj ? menu.orderCommands : menu.paletteActions(newSession: selection != .newSession)
    }
    return out
  }
}
extension ProjectsHeaderMenu {
  var paletteActions: [PagePaletteAction] {
    let ids = Set(state.projects.map(\.id))
    guard !ids.isEmpty else { return [] }
    var out: [PagePaletteAction] = []
    let (exp, col) = ("arrow.down.right.and.arrow.up.left", "arrow.up.left.and.arrow.down.right")
    out.add("expand-projects", "Expand all projects", exp, enabled: !ids.isSubset(of: expanded)) {
      setExpanded(expanded.union(ids))
    }
    out.add(
      "collapse-projects", "Collapse all projects", col, enabled: !ids.isDisjoint(with: expanded)
    ) { setExpanded(expanded.subtracting(ids)) }
    if let sort = actions.setProjectSort {
      let enabled = state.projectSort != nil
      for item in ProjectSort.allCases {
        out.add(
          "project-sort-\(item.rawValue)", "Sort projects: \(item.title)", "arrow.up.arrow.down",
          enabled: enabled
        ) { if item != state.projectSort { sort(item) } }
      }
    }
    return out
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
    let start: (@MainActor () -> Void)? =
      newSession ? actions.newSessionInProject.map { run in { @MainActor in run(project) } } : nil
    let base = Self.managementActions(
      for: project, actions: actions, start: start, rename: rename, confirmDelete: confirmDelete)
    return base + orderCommands
  }
  var orderCommands: [PagePaletteAction] {
    guard let reorder = actions.reorderProjects, projects.count > 1 else { return [] }
    return ProjectMove.allCases.map { move in
      let order = projects.moved(project.id, move)
      return PagePaletteAction(
        "move-\(project.id)-\(move.id)", "\(move.title): \(project.name)",
        symbol: "arrow.up.arrow.down", detail: "Project", enabled: !order.isEmpty
      ) { reorder(order) }
    }
  }
  static func managementActions(
    for project: SessionProject, actions: SidebarActions, start: (@MainActor () -> Void)?,
    rename: @escaping @MainActor () -> Void, confirmDelete: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    let (id, name) = (project.id, project.name)
    var out: [PagePaletteAction] = []
    if let start {
      out.add(
        "new-session-\(id)", "New session in \(name)", "plus.bubble", detail: "Project", start)
    }
    if let open = actions.openProjectSettings {
      out.add(
        "settings-\(id)", "Project settings for \(name)…", "slider.horizontal.3", detail: "Project"
      ) { open(project) }
    }
    if actions.renameProject != nil {
      out.add("rename-\(id)", "Rename project \(name)…", "pencil", detail: "Project", rename)
    }
    if actions.deleteProject != nil {
      out.add("delete-\(id)", "Delete project \(name)…", "trash", detail: "Project", confirmDelete)
    }
    return out
  }
}
nonisolated struct SidebarBulkSelection: Hashable {
  var isActive = false
  var ids: Set<String> = []
  var anchor: String?
  mutating func begin() { self = Self(isActive: true) }
  mutating func end() { self = Self() }
  mutating func clear() { (ids, anchor) = ([], nil) }
  mutating func toggle(_ id: String, extending: Bool, order: [String]) {
    if extending, let anchor, let from = order.firstIndex(of: anchor),
      let to = order.firstIndex(of: id)
    {
      ids.formUnion(order[min(from, to)...max(from, to)])
      return
    }
    ids.toggle(id)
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
struct BulkActionBar {
  let (selected, state, actions): ([SessionSummary], SidebarViewState, SidebarActions)
  let (exit, clear, confirmDelete): (@MainActor () -> Void, () -> Void, ([SessionSummary]) -> Void)
  var rows: [SidebarRowContent] {
    selected.map { actions.live?.row($0.id, false) ?? state.rowContent($0) }
  }
  var owned: [SessionSummary] { rows.filter { !$0.info.isShared }.map(\.session) }
  var unread: [SessionSummary] { unreadRows(from: rows) }
  var archived: [SessionSummary] { owned.filter(\.isArchived) }
  var active: [SessionSummary] { owned.filter { !$0.isArchived } }
  private func unreadRows(from rows: [SidebarRowContent]) -> [SessionSummary] {
    let muted = actions.sessions.hasUnseenWhileMuted
    return rows.compactMap {
      ($0.isUnread || ($0.session.isMuted && muted?($0.session.id) == true)) ? $0.session : nil
    }
  }
  var bar: SidebarNativeBar {
    .init(.bulk, message: sloc("\(selected.count) selected"), controls: controls)
  }
  private func archive(_ list: [SessionSummary], _ val: Bool) {
    actions.setArchivedMany?(list, val)
    clear()
  }
  private func mark(_ list: [SessionSummary], _ val: Bool) {
    for row in list { actions.sessions.setUnread?(row, val) }
    exit()
  }
  private func file(_ proj: SessionProject?) {
    actions.moveMany?(owned, proj)
    exit()
  }
  var controls: [SidebarBarAction] {
    var res: [SidebarBarAction] = []
    func add(
      _ id: String, _ title: String.LocalizationValue, _ sym: String, enabled: Bool = true,
      _ run: @escaping @MainActor () -> Void
    ) { res.append(.init(id: id, title: sloc(title), symbol: sym, enabled: enabled, run: run)) }
    add("bulk-exit", "Exit selection", "xmark", exit)
    let curRows = rows
    let curOwned = curRows.filter { !$0.info.isShared }.map(\.session)
    if actions.sessions.setUnread != nil, !curRows.isEmpty {
      let items = unreadRows(from: curRows)
      if !items.isEmpty {
        add("bulk-mark-read", "Mark as read", "envelope.open") { mark(items, false) }
      } else {
        let flag = curRows.map(\.session).filter { !$0.isMuted }
        add("bulk-mark-unread", "Mark as unread", "envelope.badge", enabled: !flag.isEmpty) {
          mark(flag, true)
        }
      }
    }
    guard !curOwned.isEmpty else { return res }
    if actions.setArchivedMany != nil, let first = curOwned.first,
      curOwned.allSatisfy({ $0.isArchived == first.isArchived })
    {
      let rev = first.isArchived
      let id = rev ? "bulk-unarchive" : "bulk-archive"
      let sym = rev ? "tray.and.arrow.up" : "archivebox"
      add(id, rev ? "Unarchive" : "Archive", sym) { archive(rev ? archived : active, !rev) }
    }
    if actions.moveMany != nil, !state.filingProjects.isEmpty {
      let ok = actions.canMoveTogether(curOwned)
      let rmv = SidebarBarAction.Choice(id: nil, title: sloc("Remove from project")) { file(nil) }
      let choices =
        state.filingProjects.map { proj in
          SidebarBarAction.Choice(id: proj.id, title: proj.name) { file(proj) }
        } + [rmv]
      let hint = ok ? nil : "A nested agent moves with its parent session; select that too"
      res.append(
        .init(
          id: "bulk-move-to-project", title: sloc("Move to project"), symbol: "folder",
          enabled: ok, hint: hint, choices: choices))
    }
    if actions.sessions.delete != nil {
      let label = curOwned.count == selected.count ? "Delete" : "Delete \(curOwned.count)"
      res.append(.init(id: "bulk-delete", title: label, symbol: "trash") { confirmDelete(owned) })
    }
    return res
  }
  var paletteActions: [PagePaletteAction] {
    let key = selected.map(\.id).sorted().map { "\($0.utf8.count):\($0)" }.joined()
    let det = "\(selected.count) selected"
    var out: [PagePaletteAction] = []
    func add(
      _ id: String, _ label: String, _ sym: String, enabled: Bool = true,
      _ run: @escaping @MainActor () -> Void
    ) { out.add("\(id)/\(key)", label, sym, detail: det, enabled: enabled, run) }
    add("exit", "Exit selection", "xmark", exit)
    if actions.sessions.setUnread != nil, !selected.isEmpty {
      if unread.isEmpty {
        let items = selected.filter { !$0.isMuted }
        add("unread", "Mark selected as unread", "envelope.badge", enabled: !items.isEmpty) {
          mark(items, true)
        }
      } else {
        add("read", "Mark selected as read", "envelope.open") { mark(unread, false) }
      }
    }
    if actions.setArchivedMany != nil {
      add("archive", "Archive selected", "archivebox", enabled: !active.isEmpty && archived.isEmpty)
      { archive(active, true) }
      add(
        "restore", "Unarchive selected", "tray.and.arrow.up",
        enabled: !archived.isEmpty && active.isEmpty
      ) { archive(archived, false) }
    }
    if actions.moveMany != nil, !owned.isEmpty, !state.filingProjects.isEmpty {
      let ok = actions.canMoveTogether(owned)
      for proj in state.filingProjects {
        add("move-\(proj.id)", "Move selected to project: \(proj.name)", "folder", enabled: ok) {
          file(proj)
        }
      }
      add("remove", "Remove selected from project", "folder", enabled: ok) { file(nil) }
    }
    if actions.sessions.delete != nil {
      add("delete", "Delete selected…", "trash", enabled: !owned.isEmpty) { confirmDelete(owned) }
    }
    return out
  }
}
struct SidebarInlineEdit {
  var session: SessionSummary?
  var text = ""
  mutating func begin(_ session: SessionSummary) { (text, self.session) = (session.title, session) }
  static func field(_ val: NativeValue<Self>, rename: ((SessionSummary, String) -> Void)?)
    -> InlineRename
  {
    let id = val.value.session?.id
    let text = NativeValue(
      { val.value.text }, { if id == val.value.session?.id { val.value.text = $0 } })
    let commit: () -> Void = {
      guard id == val.value.session?.id, let (session, title) = val.value.finish() else { return }
      rename?(session, title)
    }
    return InlineRename(
      text: text, commit: commit,
      cancel: { if id == val.value.session?.id { val.value.session = nil } })
  }
  mutating func finish() -> (session: SessionSummary, title: String)? {
    guard let session else { return nil }
    self.session = nil
    let title = text.trimmed
    guard !title.isEmpty, title != session.title, title.count <= SessionDialogs.maxTitleLength
    else { return nil }
    return (session, title)
  }
}
