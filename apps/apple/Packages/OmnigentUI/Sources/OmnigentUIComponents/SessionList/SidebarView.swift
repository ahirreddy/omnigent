import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct SidebarView {
  let state: SidebarViewState
  private let pinLimitReached: Bool
  @NativeValue var selection: SidebarDestination?
  @NativeValue var searchText: String
  let actions: SidebarActions
  #if os(iOS)
    var phoneSection: NativeValue<PhoneSidebarSection>?
    var closePhoneSidebar: (() -> Void)?
  #endif
  var memory: SidebarMemory
  var openCommandPalette: OpenCommandPaletteAction?
  var openGadgets: OpenGadgetsAction?
  var gadgets: SidebarGadgets? { openGadgets.map { SidebarGadgets($0, snapshot: memory.pins) } }
  var isBulkSelecting: Bool { memory.bulk.isActive }
  var allowsProjectBoards: Bool { state.projectBoards && memory.boardsEnabled.value }
  var expandedProjects: Set<String> {
    SidebarNavigationOrder.lines(memory.expandedProjectIDs.value)
  }
  var dropHandler: SidebarDropHandler { SidebarDropHandler(state: state, actions: actions) }
  init(
    state: SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: NativeValue<String>, actions: SidebarActions
  ) {
    (self.state, self.actions) = (state, actions)
    memory = SidebarMemory(account: state.disclosureAccount)
    pinLimitReached = state.pinnedCount >= state.pinLimit
    (_selection, _searchText) = (selection, searchText)
  }
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = SidebarPane()
    update(pane, in: context)
    return pane
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SidebarPane)?.apply(self, in: context)
  }
  var selectionBar: BulkActionBar? {
    guard memory.bulk.isActive else { return nil }
    let chosen = state.list.sessions.filter { memory.bulk.ids.contains($0.id) }
    return BulkActionBar(
      selected: chosen, state: state, actions: actions, exit: { memory.bulk.end() },
      clear: { memory.bulk.clear() }, confirmDelete: { memory.dialogs.confirmingBulkDelete = $0 })
  }
  var noticeBar: SidebarNativeBar? {
    switch (state.savedListNotice, state.list.phase) {
    case (.offline(let msg), _): .init(.offline, message: msg, retry: actions.sessions.retry)
    case (.refreshing(let msg), _): .init(.refreshing, message: msg)
    case (nil, .failed(let msg)): .init(.error, message: msg, retry: actions.sessions.retry)
    case (nil, _): nil
    }
  }
  func presentDialogs(in ctx: NativeViewContext, presenter: ProjectFormPresenter) {
    memory.dialogs.show(
      in: ctx, presenter: presenter, rowInfo: state.rowInfo, sessions: actions.sessions,
      projects: actions, choices: state.projectRunChoices, deletedMany: { memory.bulk.clear() })
  }
  func pagingControls(_ sections: [SidebarSections.Section]) -> SidebarPagingControls {
    let open = sections.contains { !$0.isProjects && !collapsedTitles.contains($0.title) }
    return SidebarPagingControls(
      state: state, searchText: searchText, autoLoads: memory.autoLoads, hasOpenSection: open,
      load: actions.loadMoreSessions)
  }
  func cancelSelection() { if memory.bulk.isActive { memory.bulk.end() } }
  struct PinSnapshot: Equatable {
    var account: String?
    var sessions: [SessionSummary]
  }
  var livePins: PinSnapshot {
    let live = state.list.phase == .loaded && state.savedListNotice == nil
    return PinSnapshot(account: state.disclosureAccount, sessions: live ? state.list.sessions : [])
  }
  func expandNewPins(from previous: PinSnapshot, to current: PinSnapshot) {
    let pinned = expansion(of: "Pinned")
    guard !pinned.wrappedValue, previous.account == current.account,
      SidebarBehavior.addsPin(previous.sessions, current.sessions)
    else { return }
    pinned.wrappedValue = true
  }
  func select(_ destination: SidebarDestination?) {
    #if os(iOS)
      if phoneSection != nil && destination == nil { return }
    #endif
    guard memory.bulk.isActive else {
      selection = destination
      return
    }
    if let id = destination?.sessionID {
      memory.bulk.toggle(id, extending: SidebarBulkSelection.isExtending, order: visibleSessionIDs)
    } else if let destination {
      memory.bulk.end()
      selection = destination
    }
  }
  private var visibleSessionIDs: [String] {
    SidebarNavigationOrder.sessionIDs(
      memory.behavior.holding(state), collapsed: collapsedTitles,
      expandedProjects: expandedProjects, shownInProject: memory.shownInProject)
  }
  func beginSessionSelection() { memory.bulk.begin() }
  var paletteControls: SidebarPaletteControls {
    SidebarPaletteControls(
      state: state, actions: actions, selection: selection, bulk: memory.value(\.bulk),
      projectName: memory.dialogs.value(\.projectName),
      projectPrompt: memory.dialogs.value(\.projectPrompt),
      confirmingProjectDelete: memory.dialogs.value(\.confirmingProjectDelete),
      visibleSessionIDs: { visibleSessionIDs }, expandedProjects: expandedProjects,
      setExpandedProjects: setExpandedProjects)
  }
  private var collapsedTitles: Set<String> {
    searchText.isEmpty
      ? SidebarNavigationOrder.lines(memory.collapsedSections.value)
      : memory.behavior.searchCollapsed
  }
  func expansion(of title: String) -> NativeValue<Bool> {
    NativeValue({ !collapsedTitles.contains(title) }, { setSectionExpanded(title, $0) })
  }
  private func setSectionExpanded(_ title: String, _ expanded: Bool) {
    guard searchText.isEmpty else {
      memory.behavior.searchCollapsed.set(title, !expanded)
      return
    }
    var titles = memory.collapsedSections.value.split(separator: "\n").map(String.init)
    titles.removeAll { $0 == title }
    if !expanded { titles.append(title) }
    memory.collapsedSections.value = titles.joined(separator: "\n")
  }
  private func setExpandedProjects(_ ids: Set<String>) {
    let text = ids.sorted().joined(separator: "\n")
    if text != memory.expandedProjectIDs.value { memory.expandedProjectIDs.value = text }
  }
  func projectExpansion(_ id: String) -> NativeValue<Bool> {
    NativeValue({ expandedProjects.contains(id) }, { setProjectExpanded(id, $0) })
  }
  private func setProjectExpanded(_ id: String, _ expanded: Bool) {
    var ids = expandedProjects
    ids.set(id, expanded)
    setExpandedProjects(ids)
    if !expanded { memory.shownInProject[id] = nil }
  }
  func projectGroup(_ project: SessionProject, index: SidebarFamilies.Index) -> ProjectFolder {
    #if DEBUG
      FrameMonitor.count("project folder model")
      RenderTally.count("project folder model")
    #endif
    let expanded = expandedProjects.contains(project.id)
    let sessions = SidebarSections.sessions(of: project, in: state, index: index, ordered: expanded)
    func marker(_ rows: ArraySlice<SessionSummary>) -> SidebarHiddenMarker {
      SidebarHiddenMarker(sessions: Array(rows), state: state, live: actions.live)
    }
    let pages = ProjectFolderPages(
      project: project, sessions: sessions, paging: state.paging,
      shown: memory.shownInProject[project.id], selection: selection,
      account: state.disclosureAccount, load: actions.loadProjectPage,
      setShown: { memory.shownInProject[project.id] = $0 })
    let vis = pages.visibleCount
    let layout = familyLayout(
      expanded ? sessions : [], listedCount: vis, scope: .project(project.id))
    let moreMark = expanded && vis < sessions.count ? marker(sessions.dropFirst(vis)) : nil
    return ProjectFolder(
      project: project, sessions: sessions, expansion: projectExpansion(project.id), pages: pages,
      menu: paletteControls.projectMenu(project), drop: { drop($0, on: .project(project)) },
      folderMarker: expanded ? nil : marker(sessions[...]), moreMarker: moreMark, layout: layout,
      isComposing: composing(in: project), boardsEnabled: opensBoard(project))
  }
  func rowIsSelected(_ session: SessionSummary) -> Bool {
    memory.bulk.isActive
      ? memory.bulk.ids.contains(session.id)
      : selection == state.destination(of: session) || state.gridSessions.contains(session.id)
  }
  func sessionRow(_ row: SidebarRowContent, place: SidebarRowPlace) -> SessionRow {
    #if DEBUG
      FrameMonitor.count("session row")
      RenderTally.count("session row")
    #endif
    let session = row.session
    var sessActs = state.rowActions(session, actions.sessions)
    if let move = sessActs.moveToProject {
      sessActs.moveToProject = { item, proj in
        move(item, proj)
        if let proj { setExpandedProjects(expandedProjects.union([proj.id])) }
      }
    }
    let newProj: (@MainActor () -> Void)? =
      actions.createProject == nil
      ? nil
      : { @MainActor in
        (memory.dialogs.projectName, memory.dialogs.projectPrompt) = ("", .create(moving: session))
      }
    let beginRename: (() -> Void)? =
      canRenameInline(session, info: row.info) ? { memory.inlineEdit.begin(session) } : nil
    let owner =
      place.enclosingProject ?? state.projects.first { $0.sessionIds.contains(session.id) }
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: pinLimitReached, projects: state.filingProjects, actions: sessActs,
      rename: { (memory.dialogs.renameText, memory.dialogs.renaming) = (session.title, session) },
      confirmDelete: { memory.dialogs.confirmingDelete = session },
      confirmLeave: { memory.dialogs.confirmingLeave = session },
      confirmStop: { memory.dialogs.confirmingStop = session }, project: owner, newProject: newProj,
      shareUnavailableReason: sessActs.shareUnavailableReason,
      move: { dropHandler.move(in: place.target?.group) }, nests: nestDestinations(for: session))
    let editVal = memory.value(\.inlineEdit)
    let inline =
      memory.inlineEdit.session?.id == session.id
      ? SidebarInlineEdit.field(editVal, rename: actions.sessions.rename) : nil
    return SessionRow(
      session: session, info: row.info, isUnread: row.isUnread, attention: row.requests ?? 0,
      details: state.display.details, project: place.projectLabel(for: row.info, in: state),
      harnessIcon: memory.harnessIcon.value, now: state.list.now, menu: menu,
      creatorLookup: actions.creatorLookup, isSelecting: memory.bulk.isActive,
      isChecked: memory.bulk.ids.contains(session.id), inlineRename: inline,
      beginInlineRename: beginRename, family: place.family, familyDetail: place.detail)
  }
  func renameOnDoubleClick(_ destinations: Set<SidebarDestination>) {
    guard destinations.count == 1, let id = destinations.first?.sessionID, let row = current(id),
      canRenameInline(row, info: state.rowInfo[id] ?? SessionRowInfo())
    else { return }
    memory.inlineEdit.begin(row)
  }
  func canRenameInline(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    actions.sessions.rename != nil && session.canRename && !info.isShared && !isBulkSelecting
  }
  func familyLayout(_ rows: [SessionSummary], listedCount: Int = .max, scope: SidebarFamilyScope)
    -> SidebarFamilyLayout
  {
    SidebarFamilyLayout(
      rows: rows, listedCount: listedCount, scope: scope, state: state,
      setCollapsed: actions.setFamilyCollapsed)
  }
  func rowPlace(
    _ session: SessionSummary, in section: SidebarSections.Section, layout: SidebarFamilyLayout
  ) -> SidebarRowPlace {
    let fam = layout.family(of: session)
    let target = dropHandler.rowTarget(session, in: section, isNested: fam.movesWithFamily(session))
    return SidebarRowPlace(family: fam, target: target, detail: layout.detail(of: session))
  }
  func rowPlace(_ session: SessionSummary, in project: SessionProject, layout: SidebarFamilyLayout)
    -> SidebarRowPlace
  {
    let fam = layout.family(of: session)
    let target: SidebarDropTarget =
      fam.movesWithFamily(session) ? .project(project) : .projectSlot(project, session.id)
    return SidebarRowPlace(
      family: fam, target: target, detail: layout.detail(of: session), enclosingProject: project)
  }
  func sectionMarker(_ section: SidebarSections.Section) -> SidebarHiddenMarker {
    let rows = section.isProjects ? loadedProjectSessions : section.sessions
    return SidebarHiddenMarker(sessions: rows, state: state, live: actions.live)
  }
  var loadedProjectSessions: [SessionSummary] {
    let idx = SidebarFamilies.Index(state.list.sessions)
    return state.projects.flatMap { $0.sessionIds.compactMap { idx.loaded[$0] } }
  }
  func summary(_ id: String) -> SessionSummary? { state.list.sessions.first { $0.id == id } }
  func current(_ id: String) -> SessionSummary? {
    actions.live?.row(id, false)?.session ?? summary(id)
  }
  func drop(_ item: SidebarDragItem, on target: SidebarDropTarget?) -> Bool {
    target.map { !isBulkSelecting && dropHandler.drop(item, on: $0) } ?? false
  }
  func rowDrag(_ session: SessionSummary, family: SessionRowFamily) -> SidebarRowDrag {
    dropHandler.rowDrag(session, movesWithFamily: family.movesWithFamily(session))
  }
  func nestDestinations(for session: SessionSummary) -> @MainActor () -> [SessionSummary] {
    let cur = state
    return {
      SidebarFamilies.nestDestinations(for: session, among: cur.list.sessions) {
        cur.rowInfo[$0]?.isShared == true
      }
    }
  }
  func deleteSelection() {
    guard !isBulkSelecting, let id = selection?.sessionID, let row = current(id), row.canArchive,
      let setArchived = actions.sessions.setArchived
    else { return }
    setArchived(row, !row.isArchived)
  }
  func composing(in project: SessionProject) -> Bool {
    selection == .newSession && state.composingFolderID == project.id
  }
  func opensBoard(_ project: SessionProject) -> Bool {
    allowsProjectBoards && !project.isPlaceholder
  }
}
struct SidebarRowPlace {
  let family: SessionRowFamily
  let target: SidebarDropTarget?
  let detail: String?
  var enclosingProject: SessionProject?
  func projectLabel(for info: SessionRowInfo, in state: SidebarViewState) -> SessionProject? {
    state.display.details.contains(.project)
      ? SessionProject.rowLabel(
        info: info, projectsByID: state.projectsByID, enclosing: enclosingProject) : nil
  }
}
#if os(macOS)
  extension SidebarView {
    var table: MacSidebarTable {
      let inputs = MacSidebarSessionInputs(
        state: state, selection: selection, actions: .init(actions), bulk: memory.bulk,
        editingID: memory.inlineEdit.session?.id, harness: memory.harnessIcon.value,
        search: searchText)
      let gridsExpanded = expansion(of: "Grids")
      let sel = NativeValue({ memory.bulk.isActive ? nil : selection }, select)
      return MacSidebarTable(
        quickActions: memory.quickActions.value,
        makeOutline: { layouts in
          let snap = layouts.groups.snapshot(state, behavior: memory.behavior)
          return tableOutline(snap, gridsExpanded: gridsExpanded, layouts: layouts)
        }, selection: sel, rename: renameOnDoubleClick, delete: deleteSelection,
        cancel: cancelSelection, sessionInputs: inputs)
    }
    private func tableOutline(
      _ groups: SidebarGroups.Snapshot, gridsExpanded: NativeValue<Bool>,
      layouts: SidebarSectionLayouts
    ) -> MacSidebarOutline {
      layouts.update(state, setCollapsed: actions.setFamilyCollapsed)
      var rows = MacSidebarOutline()
      rows.append(navigationTableRows)
      appendGrids(to: &rows, expanded: gridsExpanded)
      for section in groups.sections {
        let expanded = expansion(of: section.title)
        let hdr = MacSidebarTable.Row(
          id: .heading(section.title), kind: .heading { heading(section, expanded: expanded) })
        rows.append([hdr])
        guard expanded.wrappedValue else { continue }
        if section.isProjects {
          rows.append(projectTableRows(index: groups.projectIndex))
          continue
        }
        let layout = layouts.layout(section, state: state)
        rows.append(
          layout.visible, id: { .session($0.id) }, destination: state.destination(of:),
          row: { row in
            let dest = state.destination(of: row)
            return .init(
              id: .session(row.id), destination: dest, title: row.title,
              kind: .session {
                tableSession(row, place: rowPlace(row, in: section, layout: layout))
              }
            )
          })
      }
      let cmds = pagingControls(groups.sections).commands(palette: openCommandPalette)
      if cmds.search != nil || cmds.nextPage != nil {
        rows.append([.init(id: .paging, kind: .paging(cmds))])
      }
      let empty = SidebarEmptyState.content(state: state, searchText: searchText)
      let holder = MacSidebarPlaceholderCell.Source.empty(
        empty, setQuickFilter: actions.setQuickFilter)
      if let holder { rows.append([.init(id: .empty, kind: .placeholder(holder))]) }
      return rows
    }
    private func projectTableRows(index: SidebarFamilies.Index) -> [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else {
        return [.init(id: .noProjects, kind: .notice(.noProjects))]
      }
      let (expanded, selected) = (expandedProjects, selection)
      return state.projects.flatMap { project in
        let listed = listedProject(project, index: index, expanded: expanded.contains(project.id))
        let (board, folder) = (opensBoard(project), listed.folder)
        return listed.entries.compactMap { entry -> MacSidebarTable.Row? in
          let rowID = MacSidebarTable.RowID.projectEntry(project.id, entry.id)
          switch entry {
          case .folder:
            let closed =
              folder == nil
              ? MacSidebarProjectCell.Closed(
                id: project.id, composes: composing(in: project), opensBoard: board,
                selected: selected == .project(project.id)) : nil
            return .init(
              id: rowID, destination: board ? .project(project.id) : nil, title: project.name,
              kind: .projectFolder(closed: closed) { listed.resolve() })
          case .composing:
            let part: SidebarBoxPart = listed.entries.count > 2 ? .middle : .bottom
            return .init(
              id: rowID, destination: .newSession, title: "New session",
              kind: .notice(.composing(project.id, part)))
          case .notice:
            return folder.map {
              let kind: MacSidebarNoticeCell.Notice =
                $0.pages.waitsForSessions ? .loadingSessions : .noSessions
              return .init(id: rowID, kind: .notice(kind))
            }
          case .more: return folder.map { .init(id: rowID, kind: .more($0.nativeMore)) }
          case .session(let row):
            return folder.map { folder in
              .init(
                id: rowID, destination: state.destination(of: row), title: row.title,
                kind: .session {
                  let place = rowPlace(row, in: project, layout: folder.layout)
                  return tableSession(row, place: place, box: folder.boxPart(for: row))
                })
            }
          }
        }
      }
    }
    private func appendGrids(to rows: inout MacSidebarOutline, expanded: NativeValue<Bool>) {
      guard !state.grids.isEmpty else { return }
      let hdr = MacSidebarTable.Row(
        id: .gridsHeading,
        kind: .heading { SidebarHeadingSource(title: "Grids", expansion: expanded) })
      rows.append([hdr])
      guard expanded.wrappedValue else { return }
      rows.append(
        state.grids, id: { .grid($0.id) }, destination: { .grid($0.id) },
        row: { grid in
          let nav = SidebarNavigationSource(
            .grid(grid), state: state, selection: selection, actions: actions)
          let kind = nav.map(MacSidebarTable.Row.Kind.navigation) ?? .notice(.noSessions)
          return .init(
            id: .grid(grid.id), destination: .grid(grid.id), title: grid.title, kind: kind)
        })
    }
    private var navigationTableRows: [MacSidebarTable.Row] {
      let items = SidebarNavigationItem.rows(
        state, gadgets: gadgets, filters: actions.setQuickFilter != nil)
      return items.compactMap { item in
        if item == .pagesFailure, let failure = state.pagesFailure {
          let src = MacSidebarPlaceholderCell.Source(
            message: .pagesFailure(failure), action: actions.retryPages)
          return .init(id: .navigation(item), kind: .placeholder(src))
        }
        let nav = SidebarNavigationSource(
          item, state: state, selection: selection, actions: actions, gadgets: gadgets)
        return nav.map {
          .init(
            id: .navigation(item), destination: item.destination, title: item.title,
            kind: .navigation($0))
        }
      }
    }
  }
#else
  enum PhoneSidebarSection { case home, projects, allSessions }
  extension NativeViewContext {
    var isPhoneRecentSession: Bool {
      get { self[IsPhoneRecentSessionOption.self] }
      set { self[IsPhoneRecentSessionOption.self] = newValue }
    }
    private enum IsPhoneRecentSessionOption: NativeContextKey { static let defaultValue = false }
  }
  enum PhoneSidebarStyle {
    static let surface = UIColor {
      $0.userInterfaceStyle == .dark
        ? .secondarySystemBackground : UIColor(white: 246 / 255, alpha: 1)
    }
    static let divider = UIColor.separator.withAlphaComponent(0.45)
    private static func shade(_ dark: UIColor, _ white: CGFloat) -> UIColor {
      UIColor {
        $0.userInterfaceStyle == .dark || $0.accessibilityContrast == .high
          ? dark : UIColor(white: white / 255, alpha: 1)
      }
    }
    static let (ink, caption) = (shade(.label, 24), shade(.secondaryLabel, 98))
  }
  extension SidebarView {
    var mobileSessionList: MobileAllSessions {
      _ = (
        selection, memory.bulk, memory.harnessIcon.value, memory.boardsEnabled.value,
        memory.shownInProject, memory.inlineEdit.session
      )
      return MobileAllSessions(
        sidebar: self, behavior: memory.behavior, layouts: memory.mobileLayouts)
    }
    func phoneNavigation(_ section: NativeValue<PhoneSidebarSection>, close: (() -> Void)? = nil)
      -> Self
    {
      var view = self
      (view.phoneSection, view.closePhoneSidebar) = (section, close)
      return view
    }
  }
  extension SessionRowMenu {
    struct Swipe {
      let title: String
      let symbol: String
      let tint: ThemeColor
      let perform: @MainActor () -> Void
    }
    func swipes(leading: Bool) -> [Swipe] {
      var items: [Swipe] = []
      if leading {
        if let setUnread = actions.setUnread, isUnread || !session.isMuted {
          let title = sloc(isUnread ? "Read" : "Unread")
          items.append(
            .init(title: title, symbol: unreadSym, tint: Theme.unread) {
              setUnread(session, !isUnread)
            })
        }
        if offersPin {
          items.append(
            .init(
              title: sloc(.init(pinTitle)), symbol: "pin", tint: .system(.systemOrange),
              perform: togglePin))
        }
      } else if let setArchived = actions.setArchived, session.canArchive {
        items.append(
          .init(
            title: sloc(.init(archiveTitle)), symbol: "archivebox", tint: .system(.systemIndigo)
          ) { setArchived(session, !session.isArchived) })
      }
      return items
    }
  }
#endif
enum SidebarEmptyState {
  enum Content: Equatable {
    case filteredOut(String)
    case loading, nothing
    case noMatches(String)
    case empty(String)
  }
  static func content(state: SidebarViewState, searchText: String) -> Content {
    guard state.list.sessions.isEmpty else { return .nothing }
    if state.savedFilters != SidebarSessionFilters() {
      return .empty("No sessions match these filters")
    }
    if searchText.isEmpty {
      let more = state.paging.hasMore
      switch state.quickFilter {
      case .running:
        return .filteredOut(more ? "No loaded sessions are running" : "Nothing is running")
      case .needsResponse:
        return .filteredOut(more ? "No loaded sessions need you" : "Nothing needs you")
      case .all, .archived, .none: break
      }
    }
    let archived = state.display.show == .archived
    guard state.projects.isEmpty || !searchText.isEmpty || archived else { return .nothing }
    if case .loading = state.list.phase { return .loading }
    return searchText.isEmpty
      ? .empty(archived ? "No archived sessions" : "No sessions") : .noMatches(searchText)
  }
}
/// Banner state shown under the sidebar when displaying a cached session list.
nonisolated public enum SidebarSavedListNotice: Hashable, Sendable {
  /// The server cannot be reached.
  case offline(String)
  /// The app is connecting and will replace the saved list when ready.
  case refreshing(String)
}
nonisolated enum SessionRowTooltip {
  static let pullRequestFreshness: TimeInterval = 5 * 60
  static func text(
    _ session: SessionSummary, info: SessionRowInfo, now: Date, family: String? = nil,
    creatorTitle: String? = nil
  ) -> String {
    var lines = [
      session.title, "Updated \(RelativeTime.short(session.updatedDate, now: now)) ago",
      info.goal?.detail, info.harness.map { HarnessAppearance(harness: $0).label },
      info.environment,
    ].compactMap(\.self)
    let creator = info.creatorSessionID
    let dup = creator != nil && session.family?.representativeID == creator && session.id != creator
    let details = [
      dup ? nil : family, creator.map { _ in "Created by: \(creatorTitle ?? "Another session")" },
      info.createdBy.map { "\(creator == nil ? "Created by" : "Owner"): \($0)" },
      info.repo.map { "Repo: \($0)" }, info.pullRequest.map { "PR: \(pullRequest($0, now: now))" },
      info.branch.map { "Branch: \($0)" },
    ].compactMap(\.self)
    if !details.isEmpty { lines += [""] + details }
    return lines.joined(separator: "\n")
  }
  static func pullRequest(_ prInfo: SessionRowPullRequest, now: Date) -> String {
    var text = "#\(prInfo.number)"
    guard let status = prInfo.status else { return text }
    text += " \u{00B7} \(status)"
    if let checked = prInfo.checkedAt, now.timeIntervalSince(checked) >= pullRequestFreshness {
      text += " (as of \(RelativeTime.short(checked, now: now)) ago)"
    }
    return text
  }
}
@MainActor final class SearchTextRelay {
  var latest: NativeValue<String>
  init(_ latest: NativeValue<String>) { self.latest = latest }
  var binding: NativeValue<String> {
    NativeValue({ self.latest.wrappedValue }, { self.latest.wrappedValue = $0 })
  }
}
extension NativeViewContext {
  var isSidebarPeek: Bool {
    get { self[IsSidebarPeekOption.self] }
    set { self[IsSidebarPeekOption.self] = newValue }
  }
  private enum IsSidebarPeekOption: NativeContextKey { static let defaultValue = false }
}
private struct SidebarInputs: Equatable {
  let (selection, search, bulk): (SidebarDestination?, String, SidebarBulkSelection)
  let (editing, pages, held): (String?, [String: Int], [String: Int])
  let (searchCollapsed, projects, collapsed): (Set<String>, String, String)
  let (harnessIcon, boardsEnabled): (HarnessIconStyle, Bool)
  let (pins, platform): (SidebarGadgets.Snapshot, SidebarPane.PlatformInputs)
  init(_ sidebar: SidebarView) {
    let mem = sidebar.memory
    (selection, search, bulk) = (sidebar.selection, sidebar.searchText, mem.bulk)
    editing = mem.inlineEdit.session?.id
    (pages, held) = (mem.shownInProject, mem.behavior.heldOrder)
    (searchCollapsed, projects) = (mem.behavior.searchCollapsed, mem.expandedProjectIDs.value)
    (collapsed, harnessIcon) = (mem.collapsedSections.value, mem.harnessIcon.value)
    (boardsEnabled, pins, platform) = (mem.boardsEnabled.value, mem.pins, .init(sidebar))
  }
}
final class SidebarPane: NativeLayoutView {
  private static let headerInsets = ContentInsets(horizontal: Space.large, vertical: Space.small)
  private let (observation, stack, headerArea) = (NativeObservation(), NativeStack(), NativeStack())
  private let (header, search) = (NativeSlot(), NativeSlot())
  private let (list, selection) = (NativeSlot(), NativeSlot())
  private let (undo, notice, footer) = (NativeSlot(), NativeSlot(), NativeSlot())
  var titlebarInset: CGFloat = 0 { didSet { if titlebarInset != oldValue { requestLayout() } } }
  private let (backdrop, forms) = (ThemeBackdrop(.sidebar, in: .init()), ProjectFormPresenter())
  private let relay = SearchTextRelay(.constant(""))
  private var (context, current, wasSearching) = (NativeViewContext(), nil as SidebarView?, false)
  private var (lastExpansion, shelf): (String?, OpenGadgetsAction.ShelfID?) = (nil, nil)
  private var load: Task<Void, Never>?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([backdrop, stack])
    headerArea.append(header)
    stack.append(headerArea)
    configurePlatformSearch()
    stack.append(list, share: 1)
    for slot in [selection, undo, notice, footer] { stack.append(slot) }
  }
  isolated deinit { load?.cancel() }
  func apply(_ source: SidebarView, in env: NativeViewContext) {
    let prev = current
    var next = source
    if let prev, prev.memory.account == next.memory.account,
      prev.memory.store === env.settingsDefaults
    {
      next.memory = prev.memory
      if prev.state.display.show != next.state.display.show { next.memory.bulk.end() }
      next.expandNewPins(from: prev.livePins, to: next.livePins)
    } else {
      prev?.memory.dialogs.present = {}
      next.memory = SidebarMemory(
        account: source.state.disclosureAccount, store: env.settingsDefaults)
      (lastExpansion, shelf) = (nil, nil)
      load?.cancel()
    }
    if !context.windowIsActive, env.windowIsActive { env.openGadgets?.refresh() }
    (context, context.presentationAnchor) = (env, self)
    (next.openCommandPalette, next.openGadgets) = (env.openCommandPalette, env.openGadgets)
    current = next
    next.memory.dialogs.present = { [weak self] in
      if let self { current?.presentDialogs(in: context, presenter: forms) }
    }
    context.pagePaletteActions(on: self) { [weak self] in
      self?.current?.paletteControls.sidebarCommands ?? []
    }
    refreshGadgets(next)
    forms.update(next.state.projectRunChoices)
    updateChrome(next)
    observation.bind(
      { SidebarInputs(next) }, update: { [weak self] in self?.refresh(next, inputs: $0) })
  }
  private func refreshGadgets(_ next: SidebarView) {
    guard shelf != next.openGadgets?.shelfID else { return }
    shelf = next.openGadgets?.shelfID
    load?.cancel()
    let mem = next.memory
    guard let action = next.openGadgets else {
      mem.pins = .init()
      return
    }
    load = Task { [weak mem, snap = mem.pins] in
      let updated = await snap.refreshed(using: action)
      if !Task.isCancelled, mem?.pins != updated { mem?.pins = updated }
    }
  }
  private func updateChrome(_ sidebar: SidebarView) {
    backdrop.isHidden = context.isSidebarPeek
    backdrop.configure(.sidebar, in: context)
    relay.latest = sidebar.$searchText
    if let account = sidebar.state.account {
      let chip = AccountChip(
        account: account, style: .sidebarFooter, signOut: sidebar.actions.signOut)
      footer.reuse(SidebarAccountFooter.init).show(chip, in: context)
    } else {
      footer.content = nil
    }
    let undoBar = sidebar.state.undo.map { UndoBar(banner: $0, actions: sidebar.actions).bar }
    undo.show(undoBar, in: context)
    notice.show(sidebar.noticeBar, in: context)
  }
  private func showStandardHeader(_ sidebar: SidebarView) {
    headerArea.insets = Self.headerInsets
    header.reuse(SidebarHeaderView.init).show(
      state: sidebar.state, actions: sidebar.actions, in: context)
  }
  private func refresh(_ sidebar: SidebarView, inputs: SidebarInputs) {
    let searching = !inputs.search.isEmpty
    if searching, !wasSearching { sidebar.memory.behavior.searchCollapsed = [] }
    wasSearching = searching
    if inputs.projects != lastExpansion {
      lastExpansion = inputs.projects
      sidebar.actions.setOpenProjects?(sidebar.expandedProjects)
    }
    refreshPlatformContent(sidebar, inputs: inputs)
    selection.show(sidebar.selectionBar?.bar, in: context)
    context.pagePaletteActions(on: selection) { [weak self] in
      self?.current?.selectionBar?.paletteActions ?? []
    }
    stack.invalidateMeasurement()
  }
  #if os(macOS)
    fileprivate struct PlatformInputs: Equatable {
      let quickActions: Bool
      init(_ sidebar: SidebarView) { quickActions = sidebar.memory.quickActions.value }
    }
    private func configurePlatformSearch() {
      let insets = ContentInsets(
        leading: Space.medium, bottom: Space.small, trailing: Space.medium)
      stack.append(NativeStack(insets: insets, views: [search]))
      let opts: NSTrackingArea.Options = [
        .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited,
      ]
      addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self, userInfo: nil))
    }
    private func refreshPlatformContent(_ sidebar: SidebarView, inputs: SidebarInputs) {
      showStandardHeader(sidebar)
      search.mount(SidebarSearchBox(text: relay.binding), in: context)
      list.mount(sidebar.table, in: context)
    }
    override func arrange(in rect: CGRect) {
      backdrop.place(in: rect)
      stack.place(in: ContentInsets(top: titlebarInset).inset(rect, rtl: isLayoutRightToLeft))
    }
    override func mouseEntered(with event: NSEvent) { pointer(inside: true) }
    override func mouseExited(with event: NSEvent) { pointer(inside: false) }
    private func pointer(inside: Bool) {
      if let cur = current {
        cur.memory.behavior.pointer(inside: inside, sessions: cur.state.list.sessions)
      }
    }
  #else
    fileprivate struct PlatformInputs: Equatable {
      let section: PhoneSidebarSection?
      init(_ sidebar: SidebarView) { section = sidebar.phoneSection?.value }
    }
    private func configurePlatformSearch() { stack.append(search) }
    override func arrange(in rect: CGRect) {
      backdrop.place(in: rect)
      stack.place(in: rect.inset(by: safeAreaInsets))
    }
    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      setNeedsLayout()
    }
    private func refreshPlatformContent(_ sidebar: SidebarView, inputs: SidebarInputs) {
      if let section = sidebar.phoneSection {
        headerArea.insets = .init(top: 12, bottom: 8, trailing: 20)
        header.reuse(MobilePhoneSidebarHeaderView.init).show(
          sidebar: sidebar, page: section.wrappedValue,
          back: {
            sidebar.cancelSelection()
            section.wrappedValue = .home
          }, env: context)
      } else {
        showStandardHeader(sidebar)
      }
      if sidebar.openCommandPalette == nil, inputs.platform.section != .projects {
        search.reuse(MobileSidebarSearchBar.init).show(
          text: inputs.search, relay: relay, env: context)
      } else {
        search.content = nil
      }
      switch inputs.platform.section {
      case .home:
        if let section = sidebar.phoneSection {
          list.mount(MobileSidebarHome(sidebar: sidebar, section: section), in: context)
        }
      case .projects: list.mount(MobileProjectDirectory(sidebar: sidebar), in: context)
      case .allSessions, nil: list.mount(sidebar.mobileSessionList, in: context)
      }
    }
  #endif
}
extension NativeSlot {
  func mount<Model: NativeControlConfiguration>(_ model: Model, in context: NativeViewContext) {
    if let existing = content as? BoundControl<Model> {
      existing.apply(model, in: context)
    } else {
      content = model.makeView(in: context)
    }
  }
  fileprivate func show(_ bar: SidebarNativeBar?, in context: NativeViewContext) {
    if let bar, let existing = content as? SidebarBarView {
      existing.show(bar, in: context)
    } else {
      content = bar?.makeView(in: context)
    }
  }
}
private final class SidebarAccountFooter: NativeLayoutView {
  private let divider = contentDivider()
  private let padding = ContentInsets(horizontal: Space.small, vertical: Space.extraSmall)
  private var chip: AuthView?
  func show(_ model: AccountChip, in ctx: NativeViewContext) {
    var opts = AuthViewOptions()
    (opts.isEnabled, opts.locale, opts.openURL) = (ctx.isEnabled, ctx.locale, ctx.openURL)
    opts.direction = ctx.isRightToLeft ? .rightToLeft : .leftToRight
    if let chip {
      chip.options = opts
      model.update(chip)
    } else {
      let view = model.makeView(options: opts)
      chip = view
      addSubviews([divider, view])
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width.map { max(0, $0 - padding.horizontal) }
    let size = chip?.sizeThatFits(width: width) ?? .zero
    return CGSize(
      width: limit.width ?? size.width + padding.horizontal,
      height: size.height + padding.vertical + 1)
  }
  override func arrange(in rect: CGRect) {
    let (rule, body) = rect.divided(atDistance: 1, from: .minYEdge)
    divider.place(in: rule)
    chip?.place(in: padding.inset(body, rtl: isLayoutRightToLeft))
  }
}
