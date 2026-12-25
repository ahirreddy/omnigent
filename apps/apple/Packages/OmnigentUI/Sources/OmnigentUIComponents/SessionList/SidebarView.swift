import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Sidebar navigation, filters, projects, and sessions with native platform controls.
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

  var gadgets: SidebarGadgets? { openGadgets.map { SidebarGadgets($0, snapshot: memory.pins) } }
  var isBulkSelecting: Bool { memory.bulk.isActive }
  var allowsProjectBoards: Bool { state.projectBoards && memory.boardsEnabled.value }
  var expandedProjects: Set<String> {
    Set(memory.expandedProjectIDs.value.split(separator: "\n").map(String.init))
  }
  var dropHandler: SidebarDropHandler { SidebarDropHandler(state: state, actions: actions) }

  /// Creates the sidebar.
  public init(
    state: SidebarViewState, selection: NativeValue<SidebarDestination?>,
    searchText: NativeValue<String>, actions: SidebarActions
  ) {
    (self.state, memory, pinLimitReached, self.actions) = (
      state, SidebarMemory(account: state.disclosureAccount), state.pinnedCount >= state.pinLimit,
      actions
    )
    (_selection, _searchText) = (selection, searchText)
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
      in: context, presenter: presenter, rowInfo: state.rowInfo, sessions: actions.sessions,
      projects: actions, choices: state.projectRunChoices, deletedMany: { memory.bulk.clear() })
  }

  func pagingControls(_ sections: [SidebarSections.Section]) -> SidebarPagingControls {
    SidebarPagingControls(
      state: state, searchText: searchText, autoLoads: memory.autoLoads,
      hasOpenSection: sections.contains { !$0.isProjects && !collapsedTitles.contains($0.title) },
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

  private func setExpandedProjects(_ ids: Set<String>) {
    let text = ids.sorted().joined(separator: "\n")
    if text != memory.expandedProjectIDs.value { memory.expandedProjectIDs.value = text }
  }

  func projectExpansion(_ id: String) -> NativeValue<Bool> {
    NativeValue(
      get: { expandedProjects.contains(id) },
      set: { expanded in
        var ids = expandedProjects
        if expanded { ids.insert(id) } else { ids.remove(id) }
        setExpandedProjects(ids)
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
      account: state.disclosureAccount, load: actions.loadProjectPage,
      setShown: { memory.shownInProject[project.id] = $0 })
    let layout = familyLayout(
      expanded ? sessions : [], listedCount: pages.visibleCount, scope: .project(project.id))
    return ProjectFolder(
      project: project, sessions: sessions, expansion: projectExpansion(project.id), pages: pages,
      menu: paletteControls.projectMenu(project), drop: { drop($0, on: .project(project)) },
      folderMarker: expanded ? nil : marker(sessions[...]),
      moreMarker: expanded && pages.visibleCount < sessions.count
        ? marker(sessions.dropFirst(pages.visibleCount)) : nil,
      layout: layout, isComposing: composing(in: project), boardsEnabled: opensBoard(project))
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
    var sessionActions = state.rowActions(session, actions.sessions)
    if let move = sessionActions.moveToProject {
      sessionActions.moveToProject = { session, project in
        move(session, project)
        if let project { setExpandedProjects(expandedProjects.union([project.id])) }
      }
    }
    let newProjectAction: (() -> Void)? =
      actions.createProject == nil
      ? nil
      : {
        (memory.dialogs.projectName, memory.dialogs.projectPrompt) = ("", .create(moving: session))
      }
    let beginRename: (() -> Void)? =
      canRenameInline(session, info: row.info) ? { memory.inlineEdit.begin(session) } : nil
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: pinLimitReached, projects: state.filingProjects, actions: sessionActions,
      rename: { (memory.dialogs.renameText, memory.dialogs.renaming) = (session.title, session) },
      confirmDelete: { memory.dialogs.confirmingDelete = session },
      confirmLeave: { memory.dialogs.confirmingLeave = session },
      confirmStop: { memory.dialogs.confirmingStop = session },
      project: place.enclosingProject
        ?? state.projects.first { $0.sessionIds.contains(session.id) },
      newProject: newProjectAction, shareUnavailableReason: sessionActions.shareUnavailableReason,
      move: { dropHandler.move(in: place.target?.group) }, nests: nestDestinations(for: session))
    return SessionRow(
      session: session, info: row.info, isUnread: row.isUnread, attention: row.requests ?? 0,
      details: state.display.details, project: place.projectLabel(for: row.info, in: state),
      harnessIcon: memory.harnessIcon.value, now: state.list.now, menu: menu,
      creatorLookup: actions.creatorLookup, isSelecting: memory.bulk.isActive,
      isChecked: memory.bulk.ids.contains(session.id),
      inlineRename: memory.inlineEdit.session?.id == session.id
        ? SidebarInlineEdit.field(memory.value(\.inlineEdit), rename: actions.sessions.rename)
        : nil,
      beginInlineRename: beginRename, family: place.family, familyDetail: place.detail)
  }

  func renameOnDoubleClick(_ destinations: Set<SidebarDestination>) {
    guard destinations.count == 1, let id = destinations.first?.sessionID, let session = current(id),
      canRenameInline(session, info: state.rowInfo[id] ?? SessionRowInfo())
    else { return }
    memory.inlineEdit.begin(session)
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
    let family = layout.family(of: session)
    return SidebarRowPlace(
      family: family,
      target: dropHandler.rowTarget(
        session, in: section, isNested: family.movesWithFamily(session)),
      detail: layout.detail(of: session))
  }

  func rowPlace(_ session: SessionSummary, in project: SessionProject, layout: SidebarFamilyLayout)
    -> SidebarRowPlace
  {
    let family = layout.family(of: session)
    return SidebarRowPlace(
      family: family,
      target: family.movesWithFamily(session)
        ? .project(project) : .projectSlot(project, session.id),
      detail: layout.detail(of: session), enclosingProject: project)
  }

  func sectionMarker(_ section: SidebarSections.Section) -> SidebarHiddenMarker {
    SidebarHiddenMarker(
      sessions: section.isProjects ? loadedProjectSessions : section.sessions, state: state,
      live: actions.live)
  }
  var loadedProjectSessions: [SessionSummary] {
    let index = SidebarFamilies.Index(state.list.sessions)
    return state.projects.flatMap { $0.sessionIds.compactMap { index.loaded[$0] } }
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
    let state = state
    return {
      SidebarFamilies.nestDestinations(for: session, among: state.list.sessions) {
        state.rowInfo[$0]?.isShared == true
      }
    }
  }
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
      var value = sidebarTable(
        behavior: memory.behavior,
        selection: NativeValue(get: { memory.bulk.isActive ? nil : selection }, set: select),
        gridsExpanded: expansion(of: "Grids"),
        sessionInputs: .init(
          state: state, selection: selection, actions: .init(actions), bulk: memory.bulk,
          editingID: memory.inlineEdit.session?.id, harness: memory.harnessIcon.value,
          search: searchText))
      value.quickActions = memory.quickActions.value
      return value
    }

    func sidebarTable(
      behavior: SidebarBehavior, selection: NativeValue<SidebarDestination?>,
      gridsExpanded: NativeValue<Bool>, sessionInputs: MacSidebarSessionInputs
    ) -> MacSidebarTable {
      MacSidebarTable(
        makeOutline: { layouts in
          tableOutline(
            layouts.groups.snapshot(state, behavior: behavior), gridsExpanded: gridsExpanded,
            layouts: layouts)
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
                tableSession(session, place: rowPlace(session, in: section, layout: layout))
              })
          })
      }
      let commands = pagingControls(groups.sections).commands(palette: openCommandPalette)
      if commands.search != nil || commands.nextPage != nil {
        rows.append([.init(id: .paging, paging: commands)])
      }
      if let placeholder = MacSidebarPlaceholder(
        SidebarEmptyState.content(state: state, searchText: searchText),
        setQuickFilter: actions.setQuickFilter)
      { rows.append([.init(id: .empty, placeholder: placeholder)]) }
      return rows
    }

    private func projectTableRows(index: SidebarFamilies.Index) -> [MacSidebarTable.Row] {
      guard !state.projects.isEmpty else { return [.init(id: .noProjects, notice: .noProjects)] }
      let (expanded, selected) = (expandedProjects, selection)
      return state.projects.flatMap { project in
        let listed = listedProject(project, index: index, expanded: expanded.contains(project.id))
        let (opensBoard, folder) = (self.opensBoard(project), listed.folder)
        return listed.entries.map { entry in
          var row = entry.tableRow(
            project: project, opensBoard: opensBoard, destination: state.destination(of:))
          switch entry {
          case .composing:
            row.notice = .composing(project.id, listed.entries.count > 2 ? .middle : .bottom)
          case .folder:
            let closed: MacSidebarProjectRow.Closed? =
              folder == nil
              ? .init(
                id: project.id, composes: composing(in: project), opensBoard: opensBoard,
                selected: selected == .project(project.id)) : nil
            row.projectFolder = .init(closed: closed) { listed.resolve().nativeHeader }
          case .notice:
            if let folder {
              row.notice = folder.pages.waitsForSessions ? .loadingSessions : .noSessions
            }
          case .more: if let folder { row.more = folder.nativeMore }
          case .session(let session):
            if let folder {
              row.session = {
                tableSession(
                  session, place: rowPlace(session, in: project, layout: folder.layout),
                  box: folder.boxPart(for: session))
              }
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
              .grid(grid), state: state, selection: selection, actions: actions))
        })
    }

    private var navigationTableRows: [MacSidebarTable.Row] {
      SidebarNavigationItem.rows(state, gadgets: gadgets, filters: actions.setQuickFilter != nil)
        .map { item in
          if item == .pagesFailure, let failure = state.pagesFailure {
            return MacSidebarTable.Row(
              id: .navigation(item), placeholder: .init(failure: failure, retry: actions.retryPages)
            )
          }
          return MacSidebarTable.Row(
            id: .navigation(item), destination: item.destination, title: item.title,
            navigation: SidebarNavigationSource(
              item, state: state, selection: selection, actions: actions, gadgets: gadgets))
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
      $0.userInterfaceStyle == .dark ? .secondarySystemBackground : UIColor(white: 246 / 255, alpha: 1)
    }
    static let divider = UIColor.separator.withAlphaComponent(0.45)
    static let ink = UIColor {
      $0.userInterfaceStyle == .dark || $0.accessibilityContrast == .high
        ? .label : UIColor(white: 24 / 255, alpha: 1)
    }
    static let caption = UIColor {
      $0.userInterfaceStyle == .dark || $0.accessibilityContrast == .high
        ? .secondaryLabel : UIColor(white: 98 / 255, alpha: 1)
    }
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
        })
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
    return searchText.isEmpty
      ? .empty(showsArchived ? "No archived sessions" : "No sessions") : .noMatches(searchText)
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
    var lines =
      [
        session.title, "Updated \(RelativeTime.short(session.updatedDate, now: now)) ago",
        info.goal?.detail, info.harness.map { HarnessAppearance(harness: $0).label },
        info.environment,
      ].compactMap(\.self)
    let creator = info.creatorSessionID
    let duplicatesCreator =
      creator != nil && session.family?.representativeID == creator && session.id != creator
    let details = [
      duplicatesCreator ? nil : family,
      creator.map { _ in "Created by: \(creatorTitle ?? "Another session")" },
      info.createdBy.map { "\(creator == nil ? "Created by" : "Owner"): \($0)" },
      info.repo.map { "Repo: \($0)" },
      info.pullRequest.map { "PR: \(pullRequest($0, now: now))" },
      info.branch.map { "Branch: \($0)" },
    ].compactMap(\.self)
    if !details.isEmpty { lines += [""] + details }
    return lines.joined(separator: "\n")
  }

  static func pullRequest(_ pullRequest: SessionRowPullRequest, now: Date) -> String {
    var text = "#\(pullRequest.number)"
    guard let status = pullRequest.status else { return text }
    text += " \u{00B7} \(status)"
    if let checked = pullRequest.checkedAt, now.timeIntervalSince(checked) >= pullRequestFreshness {
      text += " (as of \(RelativeTime.short(checked, now: now)) ago)"
    }
    return text
  }
}

@MainActor final class SearchTextRelay {
  var latest: NativeValue<String>
  init(_ latest: NativeValue<String>) { self.latest = latest }
  var binding: NativeValue<String> {
    NativeValue(get: { self.latest.wrappedValue }, set: { self.latest.wrappedValue = $0 })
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
  let selection: SidebarDestination?
  let search: String
  let bulk: SidebarBulkSelection
  let editing: String?
  let pages: [String: Int]
  let held: [String: Int]
  let searchCollapsed: Set<String>
  let projects: String
  let collapsed: String
  let harnessIcon: HarnessIconStyle
  let boardsEnabled: Bool
  let pins: SidebarGadgets.Snapshot
  let platform: SidebarPane.PlatformInputs

  init(_ sidebar: SidebarView) {
    let memory = sidebar.memory
    (
      selection, search, bulk, editing, pages, held, searchCollapsed, projects, collapsed,
      harnessIcon, boardsEnabled, pins, platform
    ) = (
      sidebar.selection, sidebar.searchText, memory.bulk, memory.inlineEdit.session?.id,
      memory.shownInProject, memory.behavior.heldOrder, memory.behavior.searchCollapsed,
      memory.expandedProjectIDs.value, memory.collapsedSections.value, memory.harnessIcon.value,
      memory.boardsEnabled.value, memory.pins, SidebarPane.PlatformInputs(sidebar)
    )
  }
}

final class SidebarPane: NativeLayoutView {
  private let observation = NativeObservation()
  private let stack = NativeStack()
  private let header = NativeSlot(frame: .zero)
  private let headerArea = NativeStack()
  private let search = NativeSlot(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let selection = NativeSlot(frame: .zero)
  private let undo = NativeSlot(frame: .zero)
  private let notice = NativeSlot(frame: .zero)
  private let footer = NativeSlot(frame: .zero)
  var titlebarInset: CGFloat = 0 { didSet { if titlebarInset != oldValue { requestLayout() } } }
  private let backdrop = ThemeBackdrop(.sidebar, in: .init())
  private let forms = ProjectFormPresenter()
  private let relay = SearchTextRelay(.constant(""))
  private var context = NativeViewContext()
  private var current: SidebarView?
  private var wasSearching = false
  private var lastExpansion: String?
  private var shelf: OpenGadgetsAction.ShelfID?
  private var load: Task<Void, Never>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(backdrop)
    addSubview(stack)
    headerArea.append(header)
    stack.append(headerArea)
    configurePlatformSearch()
    stack.append(list, share: 1)
    for slot in [selection, undo, notice, footer] { stack.append(slot) }
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  isolated deinit { load?.cancel() }

  func apply(_ source: SidebarView, in environment: NativeViewContext) {
    let previous = current
    var next = source
    if let previous, previous.memory.account == next.memory.account,
      previous.memory.store === environment.settingsDefaults
    {
      next.memory = previous.memory
      if previous.state.display.show != next.state.display.show { next.memory.bulk.end() }
      next.expandNewPins(from: previous.livePins, to: next.livePins)
    } else {
      previous?.memory.dialogs.present = {}
      next.memory = SidebarMemory(
        account: source.state.disclosureAccount, store: environment.settingsDefaults)
      (lastExpansion, shelf) = (nil, nil)
      load?.cancel()
    }
    if !context.windowIsActive, environment.windowIsActive { environment.openGadgets?.refresh() }
    (context, context.presentationAnchor) = (environment, self)
    (next.openCommandPalette, next.openGadgets, current) = (
      environment.openCommandPalette, environment.openGadgets, next
    )
    next.memory.dialogs.present = { [weak self] in
      if let self { current?.presentDialogs(in: context, presenter: forms) }
    }
    context.pagePaletteActions(on: self) { [weak self] in
      self?.current?.paletteControls.sidebarCommands ?? []
    }
    refreshGadgets(next)
    forms.update(next.state.projectRunChoices)
    updateChrome(next)
    observation.bind { SidebarInputs(next) } update: { [weak self] in self?.refresh(next, inputs: $0) }
  }

  private func refreshGadgets(_ next: SidebarView) {
    guard shelf != next.openGadgets?.shelfID else { return }
    shelf = next.openGadgets?.shelfID
    load?.cancel()
    let memory = next.memory
    guard let action = next.openGadgets else {
      memory.pins = .init()
      return
    }
    load = Task { [weak memory, snapshot = memory.pins] in
      let updated = await snapshot.refreshed(using: action)
      if !Task.isCancelled, memory?.pins != updated { memory?.pins = updated }
    }
  }

  private func updateChrome(_ sidebar: SidebarView) {
    backdrop.isHidden = context.isSidebarPeek
    backdrop.configure(.sidebar, in: context)
    relay.latest = sidebar.$searchText
    if let account = sidebar.state.account {
      let view = (footer.content as? SidebarAccountFooter) ?? SidebarAccountFooter(frame: .zero)
      footer.content = view
      view.show(
        AccountChip(account: account, style: .sidebarFooter, signOut: sidebar.actions.signOut),
        in: context)
    } else {
      footer.content = nil
    }
    undo.show(
      sidebar.state.undo.map { UndoBar(banner: $0, actions: sidebar.actions).bar }, in: context)
    notice.show(sidebar.bottomBars.notice, in: context)
  }

  private func refresh(_ sidebar: SidebarView, inputs: SidebarInputs) {
    let searching = !inputs.search.isEmpty
    if searching, !wasSearching { sidebar.memory.behavior.searchCollapsed = [] }
    wasSearching = searching
    if inputs.projects != lastExpansion {
      lastExpansion = inputs.projects
      sidebar.actions.setOpenProjects?(sidebar.expandedProjects)
    }
    refreshPlatformContent(
      sidebar, inputs: inputs,
      standard: SidebarHeader(state: sidebar.state, actions: sidebar.actions))
    selection.show(sidebar.bottomBars.selection?.bar, in: context)
    context.pagePaletteActions(on: selection) { [weak self] in
      self?.current?.bottomBars.selection?.paletteActions ?? []
    }
    stack.invalidateMeasurement()
  }

  #if os(macOS)
    fileprivate struct PlatformInputs: Equatable {
      let quickActions: Bool
      init(_ sidebar: SidebarView) { quickActions = sidebar.memory.quickActions.value }
    }

    private func configurePlatformSearch() {
      stack.append(
        NativeStack(
          insets: .init(
            leading: Theme.Spacing.medium, bottom: Theme.Spacing.small,
            trailing: Theme.Spacing.medium), views: [search]))
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited],
          owner: self, userInfo: nil))
    }

    private func refreshPlatformContent(
      _ sidebar: SidebarView, inputs: SidebarInputs, standard: SidebarHeader
    ) {
      headerArea.insets = standard.insets
      header.mount(standard, in: context)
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
      if let current {
        current.memory.behavior.pointer(inside: inside, sessions: current.state.list.sessions)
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

    private func refreshPlatformContent(
      _ sidebar: SidebarView, inputs: SidebarInputs, standard: SidebarHeader
    ) {
      if let section = sidebar.phoneSection {
        headerArea.insets = .init(top: 12, bottom: 8, trailing: 20)
        header.mount(sidebar.phoneHeader(section: section), in: context)
      } else {
        headerArea.insets = standard.insets
        header.mount(standard, in: context)
      }
      if sidebar.openCommandPalette == nil, inputs.platform.section != .projects {
        search.mount(MobileSidebarSearchBar(text: inputs.search, relay: relay), in: context)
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
  private let padding = ContentInsets(
    horizontal: Theme.Spacing.small, vertical: Theme.Spacing.extraSmall)
  private var chip: AuthView?

  func show(_ model: AccountChip, in context: NativeViewContext) {
    var options = AuthViewOptions()
    (options.isEnabled, options.direction, options.locale) = (
      context.isEnabled, context.isRightToLeft ? .rightToLeft : .leftToRight, context.locale
    )
    options.openURL = context.openURL
    if let chip {
      chip.options = options
      model.update(chip)
    } else {
      let view = model.makeView(options: options)
      chip = view
      addSubview(divider)
      addSubview(view)
    }
    invalidateMeasurement()
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size =
      chip?.sizeThatFits(width: limit.width.map { max(0, $0 - padding.horizontal) }) ?? .zero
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
