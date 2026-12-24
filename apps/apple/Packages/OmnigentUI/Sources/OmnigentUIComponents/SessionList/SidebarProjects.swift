public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The visible entries and shared actions for a project in either native sidebar.
struct ProjectFolder {
  let project: SessionProject
  let sessions: [SessionSummary]
  let expansion: NativeValue<Bool>
  var isExpanded: Bool { expansion.wrappedValue }
  let pages: ProjectFolderPages
  let menu: ProjectMenu
  let drop: (SidebarDragItem) -> Bool
  /// The strongest state of its sessions, while it is collapsed.
  var folderMarker: SidebarHiddenMarker?
  /// The strongest state of the sessions under Show more.
  var moreMarker: SidebarHiddenMarker?
  /// The rows its page lists, without the members of collapsed families.
  let layout: SidebarFamilyLayout
  private var listed: [SessionSummary] { layout.visible }
  /// Its New session page is open: a "New session" row leads it, collapsed or not.
  var isComposing = false

  var boardsEnabled = false

  var entries: [ProjectFolderEntry] {
    var result = ProjectFolderEntry.collapsed(isComposing: isComposing)
    guard isExpanded else { return result }
    if sessions.isEmpty, !isComposing { result.append(.notice) }
    result += listed.map(ProjectFolderEntry.session)
    if showsMore { result.append(.more) }
    return result
  }

  func boxPart(for session: SessionSummary) -> SidebarBoxPart {
    session.id == listed.last?.id && !showsMore ? .bottom : .middle
  }

  func toggle() {
    expansion.wrappedValue.toggle()
  }

  var folderMenu: ProjectMenu {
    var menu = menu
    menu.showAll = NativeValue(get: { pages.showsAll }, set: { pages.setShowsAll($0) })
    return menu
  }

  /// Show more follows the listed rows: some are left to show, here or on the server.
  private var showsMore: Bool {
    pages.visibleCount < sessions.count || (pages.hasMore && !sessions.isEmpty)
  }

  var isWaitingForMore: Bool { pages.isLoading && pages.visibleCount >= sessions.count }
  var moreTitle: String { isWaitingForMore ? "Loading\u{2026}" : "Show more" }
}

/// The Projects header's "…" menu: Sort projects by, Expand all, Collapse all and Select
/// sessions, each shown only when it would do something.
struct ProjectsHeaderMenu {
  let state: SidebarViewState
  let actions: SidebarActions
  let expanded: Set<String>
  let setExpanded: (Set<String>) -> Void
  let selectSessions: () -> Void

  var sortSelection: NativeValue<ProjectSort>? {
    actions.setProjectSort.map { setSort in
      NativeValue(
        get: { state.projectSort ?? .alphabetical },
        set: { sort in if sort != state.projectSort { setSort(sort) } })
    }
  }

  var listActions: [PagePaletteAction] {
    let ids = state.projects.map(\.id)
    var commands: [PagePaletteAction] = []
    if ids.isEmpty || !ids.allSatisfy(expanded.contains) {
      commands.append(
        .init("expand-projects", "Expand all", symbol: "arrow.up.left.and.arrow.down.right") {
          setExpanded(expanded.union(ids))
        })
    }
    if ids.contains(where: expanded.contains) {
      commands.append(
        .init("collapse-projects", "Collapse all", symbol: "arrow.down.right.and.arrow.up.left") {
          setExpanded(expanded.subtracting(ids))
        })
    }
    if state.projects.contains(where: { !$0.sessionIds.isEmpty }) {
      commands.append(
        .init("select-sessions", "Select sessions", symbol: "checklist") { selectSessions() })
    }
    return commands
  }

}

// MARK: - SidebarProjectSource

/// Only visible or expanded folders need to resolve their members.
struct ListedProject {
  let folder: ProjectFolder?
  let entries: [ProjectFolderEntry]
  private let build: () -> ProjectFolder

  init(expanded: Bool, composing: Bool, build: @escaping () -> ProjectFolder) {
    self.build = build
    folder = expanded ? build() : nil
    entries = folder?.entries ?? ProjectFolderEntry.collapsed(isComposing: composing)
  }

  func resolve() -> ProjectFolder { folder ?? build() }
}

extension SidebarView {
  func listedProject(_ project: SessionProject, index: SidebarFamilies.Index, expanded: Bool)
    -> ListedProject
  {
    ListedProject(expanded: expanded, composing: composing(in: project)) {
      projectGroup(project, index: index)
    }
  }
}

struct SidebarProjectSource {
  let project: SessionProject
  let expanded: Bool
  let composing: Bool
  let opensBoard: Bool
  let memberCount: Int
  let pages: ProjectFolderPages
  let marker: SidebarHiddenMarker?
  let menu: ProjectMenu
  let toggle: () -> Void
  let drop: (SidebarDragItem) -> Bool

  var box: SidebarBoxPart { expanded || composing ? .top : .single }

  enum PageRequest: Equatable {
    case first(String)
    case remaining(String, Int)
  }

  /// A visible header schedules one load, even if it is rebound or reopened before the next turn.
  final class Pager {
    private var request: PageRequest?
    private var load: (() -> Void)?
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    func update(_ source: SidebarProjectSource?) {
      load = source?.pages.load
      let next = source?.pageRequest
      if source?.pages.isLoading == true {
        task?.cancel()
        request = next
        return
      }
      guard next != request else { return }
      task?.cancel()
      request = next
      guard next != nil else { return }
      task = Task { @MainActor [weak self] in
        guard !Task.isCancelled else { return }
        self?.load?()
      }
    }
  }

  private var pageRequest: PageRequest? {
    guard expanded, pages.load != nil else { return nil }
    if !pages.isLoaded { return .first(project.id) }
    return pages.showsAll && pages.hasMore && !pages.isLoading
      ? .remaining(project.id, memberCount) : nil
  }
}

extension ProjectFolder {
  var nativeHeader: SidebarProjectSource {
    SidebarProjectSource(
      project: project, expanded: isExpanded, composing: isComposing, opensBoard: boardsEnabled,
      memberCount: sessions.count, pages: pages, marker: folderMarker, menu: folderMenu,
      toggle: toggle, drop: drop)
  }
}

// MARK: - SidebarProjectBox

/// Where a row sits in its project's box: the folder's row opens it, the folder's last row
/// closes it, and a collapsed folder's row is the whole box.
enum SidebarBoxPart: Hashable {
  case top
  case middle
  case bottom
  case single

  /// The box starts at this row's top.
  var opens: Bool { self == .top || self == .single }
  /// The box ends at this row's bottom.
  var closes: Bool { self == .bottom || self == .single }
}

/// A project's box around its folder's row and everything listed in it, so a project reads as a
/// group without indenting its sessions: a source list's grouping on the Mac, an inset-grouped
/// section on iPhone and iPad.
enum SidebarBoxMetrics {
  /// Between a box's edge and a selected or hovered row inside it.
  static let padding = Theme.Spacing.extraSmall
  /// Between a box and the rows above and below it.
  static let gap = Theme.Spacing.tiny
  #if os(macOS)
    /// From the list's row edges to the box: a selection's own inset, less the padding.
    static let rowInset = Theme.Spacing.medium
    static let inset = rowInset - padding
    static let contentInset = rowInset + padding
    /// The box's corners, around a selection's.
    static let radius = Theme.Radius.small + padding
  #else
    static let radius = Theme.Radius.large
  #endif
}

#if os(macOS)
  extension SidebarBoxPart {
    func draw(in bounds: CGRect, context: CGContext) {
      let inset = SidebarBoxMetrics.inset
      let top = opens ? SidebarBoxMetrics.gap : 0
      let bottom = closes ? SidebarBoxMetrics.gap : 0
      let fill = CGRect(
        x: inset, y: top, width: bounds.width - 2 * inset, height: bounds.height - top - bottom)
      guard !fill.isEmpty else { return }
      context.saveGState()
      defer { context.restoreGState() }
      context.clip(to: fill)
      // Extend open ends beyond the clip so adjacent cells share straight edges.
      let radius = SidebarBoxMetrics.radius
      let start: CGFloat = opens ? 0 : radius
      let end: CGFloat = closes ? 0 : radius
      let box = CGRect(
        x: fill.minX, y: fill.minY - start, width: fill.width, height: fill.height + start + end)
      // A cell can inherit copy mode, which replaces the sidebar instead of tinting it.
      context.setBlendMode(.normal)
      let primary = NSColor.primaryText
      context.setFillColor(primary.withAlphaComponent(0.04).cgColor)
      context.addPath(NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).cgPath)
      context.fillPath()
      context.setStrokeColor(primary.withAlphaComponent(0.10).cgColor)
      context.setLineWidth(1)
      context.addPath(
        NSBezierPath(
          roundedRect: box.insetBy(dx: 0.5, dy: 0.5),
          xRadius: radius - 0.5, yRadius: radius - 0.5
        ).cgPath)
      context.strokePath()
    }
  }
#endif

// MARK: - ProjectFolderEntry

/// The identity of each visible line stays stable as related sessions and server pages arrive.
enum ProjectFolderEntry: Identifiable {
  case folder
  case composing
  case notice
  case session(SessionSummary)
  case more

  nonisolated enum ID: Hashable, Sendable {
    case folder
    case composing
    case notice
    case session(String)
    case more
  }

  static func collapsed(isComposing: Bool) -> [Self] {
    isComposing ? [.folder, .composing] : [.folder]
  }

  var id: ID {
    switch self {
    case .folder: .folder
    case .composing: .composing
    case .notice: .notice
    case .session(let session): .session(session.id)
    case .more: .more
    }
  }
}

#if os(macOS)
  extension ProjectFolderEntry {
    func tableRow(
      project: SessionProject, opensBoard: Bool,
      destination: (SessionSummary) -> SidebarDestination
    ) -> MacSidebarTable.Row {
      let tag: SidebarDestination?
      let title: String?
      switch self {
      case .folder:
        tag = opensBoard ? .project(project.id) : nil
        title = project.name
      case .composing:
        tag = .newSession
        title = "New session"
      case .session(let session):
        tag = destination(session)
        title = session.title
      case .notice, .more:
        tag = nil
        title = nil
      }
      return .init(
        id: .projectEntry(project.id, id), destination: tag, title: title)
    }
  }
#endif

// MARK: - ProjectFolderPages

/// The paging of one folder: its members are read from the server a page at a time (the web's
/// `?project=` read), and listed ten more per Show more, or all of them.
struct ProjectFolderPages {
  /// Rows listed.
  let visibleCount: Int
  /// Members left on the server.
  let hasMore: Bool
  let isLoading: Bool
  /// The first page was read.
  let isLoaded: Bool
  /// Reveal ten more rows, reading the next page when the loaded ones run out.
  let showMore: () -> Void
  /// Read the folder's first page, or its next.
  let load: (() -> Void)?
  var waitsForSessions: Bool { isLoading || (load != nil && !isLoaded) }
  /// Its board is shown.
  var isBoardShown = false
  /// Show All Sessions is on: every member is listed and every page read.
  var showsAll = false
  /// Turns Show All Sessions on or off, and keeps it.
  var setShowsAll: (Bool) -> Void = { _ in }
}

extension ProjectFolderPages {
  /// A folder's rows and pages: Show more lists ten more and reads the next server page once
  /// the loaded rows run out. `shown` is nil until Show more or the menu sets it.
  @MainActor init(
    project: SessionProject, sessions: [SessionSummary], paging: SidebarPaging, shown: Int?,
    selection: SidebarDestination?, account: String? = nil,
    load: (@MainActor (SessionProject) -> Void)?, setShown: @escaping (Int) -> Void
  ) {
    let selectedID = selection?.sessionID
    let shown = shown ?? ProjectShowAll.shown(project.id, account: account)
    let selectedIndex = selectedID.flatMap { id in sessions.firstIndex { $0.id == id } }
    let visible = ProjectFolderPaging.visibleCount(
      count: sessions.count, shown: shown, selectedIndex: selectedIndex)
    // A placeholder holds loaded rows only; the server has no project to page.
    let loadPage = project.isPlaceholder ? nil : load.map { load in { load(project) } }
    self.init(
      visibleCount: visible, hasMore: paging.projectsWithMore.contains(project.id),
      isLoading: paging.loadingProjects.contains(project.id),
      isLoaded: project.isPlaceholder || paging.loadedProjects.contains(project.id),
      showMore: {
        let next = visible + ProjectFolderPaging.pageSize
        setShown(next)
        if next > sessions.count { loadPage?() }
      },
      load: loadPage,
      isBoardShown: selection == .project(project.id),
      showsAll: shown == ProjectFolderPaging.all,
      setShowsAll: { isOn in
        ProjectShowAll.set(project.id, isOn, account: account)
        setShown(isOn ? ProjectFolderPaging.all : 0)
        if isOn, paging.projectsWithMore.contains(project.id) { loadPage?() }
      })
  }
}

struct SidebarProjectMore {
  let projectID: String
  let title: String
  let isWaiting: Bool
  let marker: SidebarHiddenMarker?
  let more: () -> Void
}

extension ProjectFolder {
  var nativeMore: SidebarProjectMore {
    SidebarProjectMore(
      projectID: project.id, title: moreTitle, isWaiting: isWaitingForMore,
      marker: moreMarker, more: pages.showMore)
  }
}

// MARK: - ProjectMenu

/// Actions shared by the project board and its sidebar folder.
struct ProjectMenu {
  let project: SessionProject
  let projects: [SessionProject]
  let sort: SessionGroupSort
  let actions: SidebarActions
  let rename: () -> Void
  let confirmDelete: () -> Void
  var showAll: NativeValue<Bool>?

  var commands: [PagePaletteAction] {
    var commands: [PagePaletteAction] = []
    if let newSession = actions.newSessionInProject {
      commands.append(
        .init("new-session", "New session", symbol: "plus.bubble") { newSession(project) })
    }
    if actions.renameProject != nil {
      commands.append(.init("rename", "Rename project…", symbol: "pencil") { rename() })
    }
    if let mute = ProjectMuteButton(project: project, actions: actions).command {
      commands.append(mute)
    }
    if let settings = actions.openProjectSettings {
      commands.append(
        .init("settings", "Project settings…", symbol: "slider.horizontal.3") {
          settings(project)
        })
    }
    return commands
  }

  var sortPicker: GroupSortPicker? {
    actions.setGroupSort.map { setSort in
      GroupSortPicker(sort: sort) { setSort(.project(project.id), $0) }
    }
  }

  var moveMenu: MoveMenu<SessionProject>? {
    guard let reorder = actions.reorderProjects, projects.count > 1 else { return nil }
    return MoveMenu(items: { projects }, id: project.id, save: reorder)
  }

  var deleteCommand: PagePaletteAction? {
    guard actions.deleteProject != nil else { return nil }
    return .init("delete", "Delete project…", symbol: "trash") { confirmDelete() }
  }

}

/// The viewer's mute control, shared by the sidebar and the project board.
struct ProjectMuteButton {
  let project: SessionProject
  let actions: SidebarActions

  var command: PagePaletteAction? {
    actions.setProjectMuted.map { setMuted in
      .init(
        "mute", project.isMuted ? "Unmute project" : "Mute project",
        symbol: project.isMuted ? "bell" : "bell.slash"
      ) {
        setMuted(project, !project.isMuted)
      }
    }
  }

}

// MARK: - SidebarSavedViews

/// The filters applied together to the sidebar’s owner and display choices.
nonisolated public struct SidebarSessionFilters: Codable, Hashable, Sendable {
  /// Filter by linked pull request state.
  public enum PullRequest: String, Codable, CaseIterable, Sendable {
    /// Every pull request state, including unknown.
    case all
    /// Open, including drafts.
    case open
    /// Open drafts.
    case draft
    /// Closed or merged.
    case closed
    /// The server has synced the session and found no pull request.
    case none

    var label: String {
      switch self {
      case .all: "Any pull request"
      case .open: "Open pull request"
      case .draft: "Draft pull request"
      case .closed: "Merged or closed pull request"
      case .none: "Without a pull request"
      }
    }

    func matches(_ info: SessionRowInfo?) -> Bool {
      let status = info?.pullRequest?.status
      switch self {
      case .all: return true
      case .open: return status == "Open" || status == "Draft"
      case .draft: return status == "Draft"
      case .closed: return status == "Merged" || status == "Closed"
      case .none: return info?.pullRequest == nil && info?.pullRequestsSynced == true
      }
    }
  }

  /// Pull request state to retain.
  public var pullRequest = PullRequest.all
  /// Status group title, or all when absent.
  public var status: String?
  /// Harness identifier, empty for sessions without one and absent for all.
  public var harness: String?
  /// Folder identifier, empty for unfiled sessions and absent for all.
  public var project: String?

  /// Unfiltered.
  public init() {}

  /// The sessions these filters keep, including the currently open session.
  public func matching(_ state: SidebarViewState, keeping selected: String? = nil)
    -> [SessionSummary]
  {
    guard self != Self() else { return state.list.sessions }
    let filed = projectIDs(in: state)
    return state.list.sessions.filter { row in
      row.id == selected || matches(row, in: state, projectID: filed[row.id])
    }
  }

  func projectIDs(in state: SidebarViewState) -> [String: String] {
    guard project != nil else { return [:] }
    return state.projects.reduce(into: [:]) { folders, project in
      for id in project.sessionIds { folders[id] = project.id }
    }
  }

  func matches(_ row: SessionSummary, in state: SidebarViewState, projectID: String?) -> Bool {
    let info = state.rowInfo[row.id]
    return pullRequest.matches(info)
      && (status == nil || status == SidebarSections.statusTitle(row, state: state))
      && (harness == nil || harness == (info?.harness ?? ""))
      && (project == nil || project == (projectID ?? ""))
  }
}

/// A named set of sidebar settings stored for a server account on this device.
nonisolated public struct SidebarSavedView: Identifiable, Codable, Hashable, Sendable {
  /// Stable identifier.
  public var id: String
  /// Viewer’s name.
  public var name: String
  /// Grouping, sort order, ownership scope and row detail fields.
  public var display: SessionDisplayOptions
  /// Filters saved alongside the display options.
  public var filters: SidebarSessionFilters

  /// Creates a saved view from the current settings.
  public init(
    id: String = UUID().uuidString, name: String, display: SessionDisplayOptions,
    filters: SidebarSessionFilters
  ) {
    self.id = id
    self.name = name
    self.display = display
    self.filters = filters
  }
}

/// Enabled filter and saved-view actions from the connected server.
public struct SidebarSavedViewActions {
  /// Updates the currently applied filters.
  public var choose: (SidebarSessionFilters) -> Void
  /// Opens the naming dialog.
  public var save: () -> Void
  /// Applies a saved view.
  public var apply: (String) -> Void
  /// Removes a saved view, offering undo.
  public var delete: (String) -> Void

  /// Creates the actions for the current account.
  public init(
    choose: @escaping (SidebarSessionFilters) -> Void, save: @escaping () -> Void,
    apply: @escaping (String) -> Void, delete: @escaping (String) -> Void
  ) {
    self.choose = choose
    self.save = save
    self.apply = apply
    self.delete = delete
  }
}

extension SidebarSavedViewActions {
  /// Runs a palette command against the same actions as the sidebar menu.
  public func perform(_ command: SidebarViewCommand) {
    switch command {
    case .save: save()
    case .apply(let id): apply(id)
    case .delete(let id): delete(id)
    }
  }
}

nonisolated struct SidebarSavedMenuState: Hashable {
  struct Project: Hashable, Identifiable {
    let id: String
    let name: String
  }
  let savedFilters: SidebarSessionFilters
  let savedViews: [SidebarSavedView]
  let display: SessionDisplayOptions
  let harnesses: [String]
  let projects: [Project]

  struct FilterChoice: Identifiable {
    let id: String?
    let title: String

    func label(locale: Locale) -> String {
      if let id, !id.isEmpty { return title }
      return String(localized: String.LocalizationValue(title), locale: locale)
    }
  }

  var statusChoices: [FilterChoice] {
    [.init(id: nil, title: "Any status")]
      + SidebarSections.statusTitles.map { .init(id: $0, title: $0) }
  }

  var harnessChoices: [FilterChoice] {
    [.init(id: nil, title: "Any harness"), .init(id: "", title: "No harness")]
      + harnesses.map { .init(id: $0, title: HarnessAppearance(harness: $0).label) }
  }

  var projectChoices: [FilterChoice] {
    [.init(id: nil, title: "Any project"), .init(id: "", title: "No project")]
      + projects.map { .init(id: $0.id, title: $0.name) }
  }

  func matches(_ view: SidebarSavedView) -> Bool {
    view.display == display && view.filters == savedFilters
  }

  init(_ state: SidebarViewState) {
    savedFilters = state.savedFilters
    savedViews = state.savedViews
    display = state.display
    harnesses = Set(state.rowInfo.values.compactMap(\.harness)).filter { !$0.isEmpty }.sorted()
    projects = state.filingProjects.map { Project(id: $0.id, name: $0.name) }
  }
}

struct SidebarSavedViewMenu {
  let state: SidebarSavedMenuState
  let actions: SidebarSavedViewActions

  func binding<Value>(_ key: WritableKeyPath<SidebarSessionFilters, Value>) -> NativeValue<
    Value
  > {
    NativeValue(
      get: { state.savedFilters[keyPath: key] },
      set: { value in
        var changed = state.savedFilters
        changed[keyPath: key] = value
        actions.choose(changed)
      })
  }
}

/// The web's sidebar "Show" choice.
nonisolated public enum SessionShowScope: String, Hashable, Sendable, CaseIterable, Codable {
  /// All sessions.
  case all
  /// Sessions I created.
  case mine
  /// Sessions shared with me.
  case shared
  /// Archived sessions.
  case archived

  /// The menu title.
  public var title: String {
    switch self {
    case .all: "All sessions"
    case .mine: "My sessions"
    case .shared: "Shared sessions"
    case .archived: "Archived sessions"
    }
  }
}

extension DisplayMenu {
  init(
    state: SidebarViewState, actions: SidebarActions,
    set: @escaping @MainActor (SessionDisplayOptions) -> Void
  ) {
    self.init(
      options: state.display, showsShared: state.showsSharedScope,
      savedViews: actions.savedViews.map {
        SidebarSavedViewMenu(state: SidebarSavedMenuState(state), actions: $0)
      },
      set: set)
  }
}
