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
