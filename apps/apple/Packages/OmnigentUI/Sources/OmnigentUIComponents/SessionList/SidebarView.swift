import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The sidebar's navigation, filters, projects and sessions, with native selection, keyboard,
/// context menu, pin, swipe and archive actions.
public struct SidebarView {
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

  var gadgets: SidebarGadgets? {
    openGadgets.map { SidebarGadgets($0, snapshot: memory.pins) }
  }

  var isBulkSelecting: Bool { memory.bulk.isActive }

  /// Creates the sidebar.
  /// - Parameters:
  ///   - state: Sessions, projects, counts and servers.
  ///   - selection: The selected destination.
  ///   - searchText: Search text; the host re-queries the core.
  ///   - actions: Host actions.
  public init(
    state: SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: NativeValue<String>, actions: SidebarActions
  ) {
    self.state = state
    self.memory = SidebarMemory(account: state.disclosureAccount)
    pinLimitReached = state.pinnedCount >= state.pinLimit
    _selection = selection
    _searchText = searchText
    self.actions = actions
  }

  /// Builds the native list and its controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let pane = SidebarPane(frame: .zero)
    update(pane, in: context)
    return pane
  }

  /// Applies a new snapshot without replacing the table or search field.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? SidebarPane)?.apply(self, in: context)
  }

  var bottomBars: SidebarBottomBars {
    SidebarBottomBars(
      state: state, actions: actions, bulk: memory.value(\.bulk),
      confirmDelete: { memory.dialogs.confirmingBulkDelete = $0 })
  }

  func presentDialogs(in context: NativeViewContext, presenter: ProjectFormPresenter) {
    memory.dialogs.show(
      in: context, presenter: presenter, rowInfo: state.rowInfo,
      sessions: actions.sessions, projects: actions, choices: state.projectRunChoices,
      deletedMany: { memory.bulk.clear() })
  }

  func pagingControls(_ sections: [SidebarSections.Section]) -> SidebarPagingControls {
    SidebarPagingControls(
      state: state, searchText: searchText, autoLoads: memory.autoLoads,
      hasOpenSection: sections.contains { !$0.isProjects && !collapsedTitles.contains($0.title) },
      load: actions.loadMoreSessions)
  }

  func cancelSelection() {
    if memory.bulk.isActive { memory.bulk.end() }
  }

  #if os(macOS)
    var table: MacSidebarTable {
      var value = sidebarTable(
        behavior: memory.behavior,
        selection: NativeValue(get: { memory.bulk.isActive ? nil : selection }, set: select),
        gridsExpanded: expansion(of: "Grids"),
        sessionInputs: .init(
          state: state, selection: selection, actions: .init(actions),
          bulk: memory.bulk, editingID: memory.inlineEdit.session?.id,
          harness: memory.harnessIcon.value, search: searchText))
      value.quickActions = memory.quickActions.value
      return value
    }
  #else
    var mobileSessionList: MobileAllSessions {
      // UIKit resolves these inputs only when a cell becomes visible.
      _ = (
        selection, memory.bulk, memory.harnessIcon.value, memory.boardsEnabled.value,
        memory.shownInProject, memory.inlineEdit.session
      )
      return MobileAllSessions(
        sidebar: self, behavior: memory.behavior, layouts: memory.mobileLayouts)
    }
  #endif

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
      // Changing directory pages may deselect the old list's rows. Keep its chat open.
      if phoneSection != nil, destination == nil { return }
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

  /// The rows on screen for a Shift-click range.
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
      visibleSessionIDs: { visibleSessionIDs },
      expandedProjects: expandedProjects, setExpandedProjects: setExpandedProjects)
  }

  /// Collapsed sections: the saved ones, or while searching those collapsed during the search.
  private var collapsedTitles: Set<String> {
    searchText.isEmpty
      ? SidebarNavigationOrder.lines(memory.collapsedSections.value)
      : memory.behavior.searchCollapsed
  }

  /// Whether a section is expanded; collapsing one is remembered (outside a search).
  func expansion(of title: String) -> NativeValue<Bool> {
    NativeValue(
      get: { !collapsedTitles.contains(title) },
      set: { expanded in
        guard searchText.isEmpty else {
          if expanded {
            memory.behavior.searchCollapsed.remove(title)
          } else {
            memory.behavior.searchCollapsed.insert(title)
          }
          return
        }
        var titles = memory.collapsedSections.value.split(separator: "\n").map(String.init)
        titles.removeAll { $0 == title }
        if !expanded { titles.append(title) }
        memory.collapsedSections.value = titles.joined(separator: "\n")
      })
  }
}

extension SidebarView {
  var expandedProjects: Set<String> {
    Set(memory.expandedProjectIDs.value.split(separator: "\n").map(String.init))
  }

  private func setExpandedProjects(_ ids: Set<String>) {
    let text = ids.sorted().joined(separator: "\n")
    if text != memory.expandedProjectIDs.value { memory.expandedProjectIDs.value = text }
  }

  var allowsProjectBoards: Bool { state.projectBoards && memory.boardsEnabled.value }

  func projectExpansion(_ id: String) -> NativeValue<Bool> {
    NativeValue(
      get: { expandedProjects.contains(id) },
      set: { expanded in
        var ids = expandedProjects
        if expanded { ids.insert(id) } else { ids.remove(id) }
        setExpandedProjects(ids)
        // Each expansion starts at one page.
        if !expanded { memory.shownInProject[id] = nil }
      })
  }

  func projectGroup(_ project: SessionProject, index: SidebarFamilies.Index) -> ProjectFolder {
    #if DEBUG
      FrameMonitor.count("project folder model")
      RenderTally.count("project folder model")
    #endif
    let expanded = expandedProjects.contains(project.id)
    let sessions = SidebarSections.sessions(of: project, in: state, index: index, ordered: expanded)
    let marker = { (rows: ArraySlice<SessionSummary>) in
      SidebarHiddenMarker(sessions: Array(rows), state: state, live: actions.live)
    }
    let pages = ProjectFolderPages(
      project: project, sessions: sessions, paging: state.paging,
      shown: memory.shownInProject[project.id], selection: selection,
      account: state.disclosureAccount,
      load: actions.loadProjectPage, setShown: { memory.shownInProject[project.id] = $0 })
    let layout = familyLayout(
      expanded ? sessions : [], listedCount: pages.visibleCount, scope: .project(project.id))
    return ProjectFolder(
      project: project, sessions: sessions,
      expansion: projectExpansion(project.id),
      pages: pages,
      menu: paletteControls.projectMenu(project),
      drop: { item in drop(item, on: .project(project)) },
      folderMarker: expanded ? nil : marker(sessions[...]),
      moreMarker: expanded && pages.visibleCount < sessions.count
        ? marker(sessions.dropFirst(pages.visibleCount)) : nil, layout: layout,
      isComposing: composing(in: project), boardsEnabled: opensBoard(project)
    )
  }
  func rowIsSelected(_ session: SessionSummary) -> Bool {
    if memory.bulk.isActive { return memory.bulk.ids.contains(session.id) }
    return selection == state.destination(of: session) || state.gridSessions.contains(session.id)
  }

  /// A row and its menu for the session as it is now.
  func sessionRow(
    _ row: SidebarRowContent, place: SidebarRowPlace
  ) -> SessionRow {
    #if DEBUG
      FrameMonitor.count("session row")
      RenderTally.count("session row")
    #endif
    let session = row.session
    var sessionActions = state.rowActions(session, actions.sessions)
    if let move = sessionActions.moveToProject {
      // The session shows in the folder it moved to, not hidden in a collapsed one.
      sessionActions.moveToProject = { session, project in
        move(session, project)
        if let project { setExpandedProjects(expandedProjects.union([project.id])) }
      }
    }
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: pinLimitReached,
      projects: state.filingProjects, actions: sessionActions,
      rename: {
        memory.dialogs.renameText = session.title
        memory.dialogs.renaming = session
      },
      confirmDelete: { memory.dialogs.confirmingDelete = session },
      confirmLeave: { memory.dialogs.confirmingLeave = session },
      confirmStop: { memory.dialogs.confirmingStop = session },
      project: place.enclosingProject
        ?? state.projects.first { $0.sessionIds.contains(session.id) },
      newProject: actions.createProject.map { _ in
        {
          memory.dialogs.projectName = ""
          memory.dialogs.projectPrompt = .create(moving: session)
        }
      }, shareUnavailableReason: sessionActions.shareUnavailableReason,
      move: { dropHandler.move(in: place.target?.group) },
      nests: nestDestinations(for: session))
    return SessionRow(
      session: session, info: row.info, isUnread: row.isUnread, attention: row.requests ?? 0,
      details: state.display.details,
      project: place.projectLabel(for: row.info, in: state),
      harnessIcon: memory.harnessIcon.value,
      now: state.list.now, menu: menu, creatorLookup: actions.creatorLookup,
      isSelecting: memory.bulk.isActive, isChecked: memory.bulk.ids.contains(session.id),
      inlineRename: memory.inlineEdit.session?.id == session.id
        ? SidebarInlineEdit.field(memory.value(\.inlineEdit), rename: actions.sessions.rename)
        : nil,
      beginInlineRename: canRenameInline(session, info: row.info)
        ? { memory.inlineEdit.begin(session) } : nil, family: place.family,
      familyDetail: place.detail
    )
  }

  /// A double-click on one session row renames it in place.
  func renameOnDoubleClick(_ destinations: Set<SidebarDestination>) {
    guard destinations.count == 1, let id = destinations.first?.sessionID,
      let session = current(id),
      canRenameInline(session, info: state.rowInfo[id] ?? SessionRowInfo())
    else { return }
    memory.inlineEdit.begin(session)
  }
}

// MARK: - SidebarView+Families

/// Where a row sits: its place in its family, where a drop on it lands, and its tooltip's
/// family line.
struct SidebarRowPlace {
  let family: SessionRowFamily
  let target: SidebarDropTarget?
  let detail: String?
  var enclosingProject: SessionProject?

  func projectLabel(for info: SessionRowInfo, in state: SidebarViewState) -> SessionProject? {
    guard state.display.details.contains(.project) else { return nil }
    return SessionProject.rowLabel(
      info: info, projectsByID: state.projectsByID, enclosing: enclosingProject)
  }
}

extension SidebarView {
  /// The owner only, as the web, and never while selecting.
  func canRenameInline(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    actions.sessions.rename != nil && session.canRename && !info.isShared && !isBulkSelecting
  }

  /// How a section or folder draws its families: `rows` family-ordered, `listedCount` of them on
  /// its page, collapsed in `scope`.
  func familyLayout(
    _ rows: [SessionSummary], listedCount: Int = .max, scope: SidebarFamilyScope
  ) -> SidebarFamilyLayout {
    SidebarFamilyLayout(
      rows: rows, listedCount: listedCount, scope: scope, state: state,
      setCollapsed: actions.setFamilyCollapsed)
  }

  /// How a row of `section` sits in its family, and where a drop on it lands: a row that moves
  /// with its family stands for the section, so nothing lands inside a family.
  func rowPlace(
    _ session: SessionSummary, in section: SidebarSections.Section, layout: SidebarFamilyLayout
  ) -> SidebarRowPlace {
    let family = layout.family(of: session)
    let isNested = family.movesWithFamily(session)
    return SidebarRowPlace(
      family: family, target: dropHandler.rowTarget(session, in: section, isNested: isNested),
      detail: layout.detail(of: session))
  }

  /// How a row of `project`'s folder sits in its family, and where a drop on it lands.
  func rowPlace(
    _ session: SessionSummary, in project: SessionProject, layout: SidebarFamilyLayout
  ) -> SidebarRowPlace {
    let family = layout.family(of: session)
    let isNested = family.movesWithFamily(session)
    return SidebarRowPlace(
      family: family, target: isNested ? .project(project) : .projectSlot(project, session.id),
      detail: layout.detail(of: session), enclosingProject: project)
  }

  func sectionMarker(_ section: SidebarSections.Section) -> SidebarHiddenMarker {
    SidebarHiddenMarker(
      sessions: section.isProjects ? loadedProjectSessions : section.sessions,
      state: state, live: actions.live)
  }

  var loadedProjectSessions: [SessionSummary] {
    let index = SidebarFamilies.Index(state.list.sessions)
    return state.projects.flatMap { $0.sessionIds.compactMap { index.loaded[$0] } }
  }

  func summary(_ id: String) -> SessionSummary? {
    state.list.sessions.first { $0.id == id }
  }

  /// A session as it is now; the list's own copy can be a message behind.
  func current(_ id: String) -> SessionSummary? {
    actions.live?.row(id, false)?.session ?? summary(id)
  }

  var dropHandler: SidebarDropHandler { SidebarDropHandler(state: state, actions: actions) }

  func drop(_ item: SidebarDragItem, on target: SidebarDropTarget?) -> Bool {
    guard let target, !isBulkSelecting else { return false }
    return dropHandler.drop(item, on: target)
  }

  /// A row as a drag source and target; a row that moves with its family drags only between
  /// nests.
  func rowDrag(_ session: SessionSummary, family: SessionRowFamily) -> SidebarRowDrag {
    dropHandler.rowDrag(session, movesWithFamily: family.movesWithFamily(session))
  }

  /// The nests `session` can join, read when its menu shows.
  func nestDestinations(for session: SessionSummary) -> @MainActor () -> [SessionSummary] {
    let state = state
    return {
      SidebarFamilies.nestDestinations(for: session, among: state.list.sessions) {
        state.rowInfo[$0]?.isShared == true
      }
    }
  }
}

// MARK: - SidebarView+List

extension SidebarView {
  func deleteSelection() {
    guard !isBulkSelecting, let id = selection?.sessionID, let session = current(id),
      session.canArchive, let setArchived = actions.sessions.setArchived
    else { return }
    setArchived(session, !session.isArchived)
  }

  func composing(in project: SessionProject) -> Bool {
    selection == .newSession && state.composingFolderID == project.id
  }

  func opensBoard(_ project: SessionProject) -> Bool {
    allowsProjectBoards && !project.isPlaceholder
  }
}

// MARK: - SidebarView+MacTable

#if os(macOS)

  extension SidebarView {
    func sidebarTable(
      behavior: SidebarBehavior, selection: NativeValue<SidebarDestination?>,
      gridsExpanded: NativeValue<Bool>, sessionInputs: MacSidebarSessionInputs
    ) -> MacSidebarTable {
      MacSidebarTable(
        makeOutline: { layouts in
          let groups = layouts.groups.snapshot(state, behavior: behavior)
          return tableOutline(groups, gridsExpanded: gridsExpanded, layouts: layouts)
        },
        selection: selection, rename: renameOnDoubleClick, delete: deleteSelection,
        cancel: cancelSelection, sessionInputs: sessionInputs)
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
        rows.append([
          .init(id: .heading(section.title), heading: { heading(section, expanded: expanded) })
        ])
        guard expanded.wrappedValue else { continue }
        if section.isProjects {
          rows.append(projectTableRows(index: groups.projectIndex))
          continue
        }
        let layout = layouts.layout(section, state: state)
        rows.append(
          layout.visible, id: { .session($0.id) }, destination: state.destination(of:),
          row: { session in
            .init(
              id: .session(session.id), destination: state.destination(of: session),
              title: session.title,
              session: {
                let place = rowPlace(session, in: section, layout: layout)
                return tableSession(session, place: place)
              })
          })
      }
      let paging = pagingControls(groups.sections)
      let commands = paging.commands(palette: openCommandPalette)
      if commands.search != nil || commands.nextPage != nil {
        rows.append([.init(id: .paging, paging: commands)])
      }
      let empty = SidebarEmptyState.content(state: state, searchText: searchText)
      if let placeholder = MacSidebarPlaceholder(empty, setQuickFilter: actions.setQuickFilter) {
        rows.append([.init(id: .empty, placeholder: placeholder)])
      }
      return rows
    }

    private func projectTableRows(index: SidebarFamilies.Index) -> [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else {
        return [.init(id: .noProjects, notice: .noProjects)]
      }
      let expanded = expandedProjects
      let selected = selection
      return state.projects.flatMap { project in
        let listed = listedProject(
          project, index: index, expanded: expanded.contains(project.id))
        let opensBoard = self.opensBoard(project)
        let folder = listed.folder
        return listed.entries.map { entry in
          var row = entry.tableRow(
            project: project, opensBoard: opensBoard, destination: state.destination(of:)
          )
          if case .composing = entry {
            row.notice = .composing(project.id, listed.entries.count > 2 ? .middle : .bottom)
          }
          if case .folder = entry {
            let closed: MacSidebarProjectRow.Closed? =
              folder == nil
              ? .init(
                id: project.id, composes: composing(in: project), opensBoard: opensBoard,
                selected: selected == .project(project.id)) : nil
            row.projectFolder = .init(closed: closed) {
              listed.resolve().nativeHeader
            }
          }
          if case .notice = entry, let folder {
            row.notice = folder.pages.waitsForSessions ? .loadingSessions : .noSessions
          }
          if case .more = entry, let folder { row.more = folder.nativeMore }
          if case .session(let session) = entry, let folder {
            row.session = {
              let place = rowPlace(session, in: project, layout: folder.layout)
              return tableSession(session, place: place, box: folder.boxPart(for: session))
            }
          }
          return row
        }
      }
    }

    private func appendGrids(to rows: inout MacSidebarOutline, expanded: NativeValue<Bool>) {
      guard !state.grids.isEmpty else { return }
      rows.append([
        .init(
          id: .gridsHeading,
          heading: { MacSidebarHeadingSource(title: "Grids", expansion: expanded) })
      ])
      guard expanded.wrappedValue else { return }
      rows.append(
        state.grids, id: { .grid($0.id) }, destination: { .grid($0.id) },
        row: { grid in
          .init(
            id: .grid(grid.id), destination: .grid(grid.id), title: grid.title,
            navigation: SidebarNavigationSource(
              .grid(grid), state: state, selection: selection, actions: actions)
          )
        })
    }

    private var navigationTableRows: [MacSidebarTable.Row] {
      let items = SidebarNavigationItem.rows(
        state, gadgets: gadgets, filters: actions.setQuickFilter != nil)
      return items.map { item in
        if item == .pagesFailure, let failure = state.pagesFailure {
          return MacSidebarTable.Row(
            id: .navigation(item), placeholder: .init(failure: failure, retry: actions.retryPages))
        }
        return MacSidebarTable.Row(
          id: .navigation(item), destination: item.destination, title: item.title,
          navigation: SidebarNavigationSource(
            item, state: state, selection: selection, actions: actions, gadgets: gadgets)
        )
      }
    }

  }
#endif

// MARK: - SidebarView+PhoneNavigation

#if os(iOS)

  enum PhoneSidebarSection {
    case home, projects, allSessions
  }

  extension NativeViewContext {
    var isPhoneRecentSession: Bool {
      get { self[IsPhoneRecentSessionOption.self] }
      set { self[IsPhoneRecentSessionOption.self] = newValue }
    }

    private enum IsPhoneRecentSessionOption: NativeContextKey {
      static let defaultValue: Bool = false
    }
  }

  enum PhoneSidebarStyle {
    static let surface = UIColor { traits in
      traits.userInterfaceStyle == .dark
        ? .secondarySystemBackground : UIColor(white: 246 / 255, alpha: 1)
    }
    static let divider = UIColor.separator.withAlphaComponent(0.45)
    static let ink = UIColor { traits in
      traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
        ? .label : UIColor(white: 24 / 255, alpha: 1)
    }
    static let caption = UIColor { traits in
      traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high
        ? .secondaryLabel : UIColor(white: 98 / 255, alpha: 1)
    }
  }

  extension SidebarView {
    func phoneNavigation(
      _ section: NativeValue<PhoneSidebarSection>, close: (() -> Void)? = nil
    ) -> Self {
      var view = self
      view.phoneSection = section
      view.closePhoneSidebar = close
      return view
    }

    func phoneHeader(section: NativeValue<PhoneSidebarSection>) -> MobilePhoneSidebarHeader {
      MobilePhoneSidebarHeader(
        sidebar: self, page: section.wrappedValue,
        back: {
          cancelSelection()
          section.wrappedValue = .home
        }
      )
    }
  }
#endif

// MARK: - SidebarListParts

/// What the list shows with no sessions and no projects: loading, no matches, or none.
enum SidebarEmptyState {
  /// What the list says when there is nothing to list.
  enum Content: Equatable {
    case filteredOut(String)
    case loading
    case noMatches(String)
    case empty(String)
    case nothing
  }

  /// What to say. A search or the Archived display that finds nothing says so even beside project
  /// folders; otherwise folders alone are a list, with nothing to explain.
  static func content(state: SidebarViewState, searchText: String) -> Content {
    guard state.list.sessions.isEmpty else { return .nothing }
    if state.savedFilters != SidebarSessionFilters() {
      return .empty("No sessions match these filters")
    }
    if searchText.isEmpty {
      switch state.quickFilter {
      case .running:
        return .filteredOut(
          state.paging.hasMore ? "No loaded sessions are running" : "Nothing is running")
      case .needsResponse:
        return .filteredOut(
          state.paging.hasMore ? "No loaded sessions need you" : "Nothing needs you")
      case .all, .archived, .none: break
      }
    }
    let showsArchived = state.display.show == .archived
    guard state.projects.isEmpty || !searchText.isEmpty || showsArchived else { return .nothing }
    if case .loading = state.list.phase { return .loading }
    if !searchText.isEmpty { return .noMatches(searchText) }
    return .empty(showsArchived ? "No archived sessions" : "No sessions")
  }

}

/// The line under the sidebar while the list is this device's saved copy.
nonisolated public enum SidebarSavedListNotice: Hashable, Sendable {
  /// The server cannot be reached.
  case offline(String)
  /// The app is connecting, and the server's list replaces the saved one once it arrives.
  case refreshing(String)
}

#if os(iOS)
  /// A row's iPhone and iPad swipe actions: read state and pin leading, archive trailing.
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
          items.append(
            .init(
              title: isUnread ? String(localized: "Read") : String(localized: "Unread"),
              symbol: isUnread ? "envelope.open" : "envelope.badge", tint: Theme.unread
            ) { setUnread(session, !isUnread) })
        }
        if offersPin {
          items.append(
            .init(
              title: session.isPinned ? String(localized: "Unpin") : String(localized: "Pin"),
              symbol: "pin", tint: .system(.systemOrange), perform: togglePin))
        }
      } else if let setArchived = actions.setArchived, session.canArchive {
        items.append(
          .init(
            title: session.isArchived
              ? String(localized: "Unarchive") : String(localized: "Archive"),
            symbol: "archivebox", tint: .system(.systemIndigo)
          ) { setArchived(session, !session.isArchived) })
      }
      return items
    }
  }
#endif

/// A row's hover tooltip: the title, when it was updated, its harness and environment, then
/// the web's details (its place in its family, Created by, Repo, PR, Branch).
nonisolated enum SessionRowTooltip {
  /// How long a stored PR state counts as current, as on the web.
  static let pullRequestFreshness: TimeInterval = 5 * 60

  static func text(
    _ session: SessionSummary, info: SessionRowInfo, now: Date, family: String? = nil,
    creatorTitle: String? = nil
  ) -> String {
    var lines = [session.title, "Updated \(RelativeTime.short(session.updatedDate, now: now)) ago"]
    if let goal = info.goal { lines.append(goal.detail) }
    if let harness = info.harness { lines.append(HarnessAppearance(harness: harness).label) }
    if let environment = info.environment { lines.append(environment) }
    let creator = info.creatorSessionID
    let duplicatesCreator =
      creator != nil && session.family?.representativeID == creator
      && session.id != creator
    let details = [
      duplicatesCreator ? nil : family,
      creator.map { _ in "Created by: \(creatorTitle ?? "Another session")" },
      info.createdBy.map { "\(creator == nil ? "Created by" : "Owner"): \($0)" },
      info.repo.map { "Repo: \($0)" },
      info.pullRequest.map { "PR: \(pullRequest($0, now: now))" },
      info.branch.map { "Branch: \($0)" },
    ].compactMap { $0 }
    if !details.isEmpty { lines += [""] + details }
    return lines.joined(separator: "\n")
  }

  /// "#212 · Merged (as of 2h ago)": the stored state, and how old it is once past fresh.
  static func pullRequest(_ pullRequest: SessionRowPullRequest, now: Date) -> String {
    var text = "#\(pullRequest.number)"
    guard let status = pullRequest.status else { return text }
    text += " \u{00B7} \(status)"
    if let checked = pullRequest.checkedAt,
      now.timeIntervalSince(checked) >= pullRequestFreshness
    {
      text += " (as of \(RelativeTime.short(checked, now: now)) ago)"
    }
    return text
  }
}

/// The sidebar's latest search binding, behind a reference that stays the same between renders.
@MainActor
final class SearchTextRelay {
  var latest: NativeValue<String>

  init(_ latest: NativeValue<String>) {
    self.latest = latest
  }

  /// Reads and writes through whichever binding is the latest when it is used.
  var binding: NativeValue<String> {
    NativeValue(get: { self.latest.wrappedValue }, set: { self.latest.wrappedValue = $0 })
  }
}

extension NativeViewContext {
  /// The sidebar is peeking over the content, outside the split view (Mac).
  var isSidebarPeek: Bool {
    get { self[IsSidebarPeekOption.self] }
    set { self[IsSidebarPeekOption.self] = newValue }
  }

  private enum IsSidebarPeekOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}
