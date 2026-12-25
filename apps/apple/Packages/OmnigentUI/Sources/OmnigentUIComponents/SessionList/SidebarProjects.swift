import CoreGraphics
public import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#endif
struct ProjectFolder {
  let (project, sessions, expansion): (SessionProject, [SessionSummary], NativeValue<Bool>)
  var isExpanded: Bool { expansion.wrappedValue }
  let (pages, menu, drop): (ProjectFolderPages, ProjectMenu, (SidebarDragItem) -> Bool)
  var folderMarker: SidebarHiddenMarker?
  var moreMarker: SidebarHiddenMarker?
  let layout: SidebarFamilyLayout
  var isComposing = false
  var boardsEnabled = false
  var box: SidebarBoxPart { isExpanded || isComposing ? .top : .single }
  private var listed: [SessionSummary] { layout.visible }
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
  func toggle() { expansion.wrappedValue.toggle() }
  var folderMenu: ProjectMenu {
    var menu = menu
    menu.showAll = NativeValue({ pages.showsAll }, { pages.setShowsAll($0) })
    return menu
  }
  private var showsMore: Bool {
    pages.visibleCount < sessions.count || (pages.hasMore && !sessions.isEmpty)
  }
  var isWaitingForMore: Bool { pages.isLoading && pages.visibleCount >= sessions.count }
  var moreTitle: String { isWaitingForMore ? "Loading\u{2026}" : "Show more" }
  var nativeMore: SidebarProjectMore {
    .init(
      projectID: project.id, title: moreTitle, isWaiting: isWaitingForMore, marker: moreMarker,
      more: pages.showMore)
  }
  enum PageRequest: Equatable {
    case first(String)
    case remaining(String, Int)
  }
  private var pageRequest: PageRequest? {
    guard isExpanded, pages.load != nil else { return nil }
    if !pages.isLoaded { return .first(project.id) }
    return pages.showsAll && pages.hasMore && !pages.isLoading
      ? .remaining(project.id, sessions.count) : nil
  }
  final class Pager {
    private var (request, load, task): (PageRequest?, (() -> Void)?, Task<Void, Never>?) = (
      nil, nil, nil
    )
    deinit { task?.cancel() }
    func update(_ source: ProjectFolder?) {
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
      task = Task { @MainActor [weak self] in if !Task.isCancelled { self?.load?() } }
    }
  }
}
struct ProjectsHeaderMenu {
  let (state, actions, expanded): (SidebarViewState, SidebarActions, Set<String>)
  let (setExpanded, selectSessions): ((Set<String>) -> Void, () -> Void)
  var sortSelection: NativeValue<ProjectSort>? {
    actions.setProjectSort.map { setSort in
      NativeValue(
        { state.projectSort ?? .alphabetical }, { if $0 != state.projectSort { setSort($0) } })
    }
  }
  var listActions: [PagePaletteAction] {
    let ids = state.projects.map(\.id)
    var cmds: [PagePaletteAction] = []
    if ids.isEmpty || !ids.allSatisfy(expanded.contains) {
      cmds.add("expand-projects", "Expand all", "arrow.up.left.and.arrow.down.right", detail: nil) {
        setExpanded(expanded.union(ids))
      }
    }
    if ids.contains(where: expanded.contains) {
      cmds.add(
        "collapse-projects", "Collapse all", "arrow.down.right.and.arrow.up.left", detail: nil
      ) { setExpanded(expanded.subtracting(ids)) }
    }
    if state.projects.contains(where: { !$0.sessionIds.isEmpty }) {
      cmds.add("select-sessions", "Select sessions", "checklist", detail: nil) { selectSessions() }
    }
    return cmds
  }
}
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
enum SidebarBoxPart: Hashable {
  case top, middle, bottom, single
  var opens: Bool { self == .top || self == .single }
  var closes: Bool { self == .bottom || self == .single }
}
enum SidebarBoxMetrics {
  static let (padding, gap, rowInset) = (Space.extraSmall, Space.tiny, Space.medium)
  static let (inset, contentInset) = (rowInset - padding, rowInset + padding)
  static let radius: CGFloat = platformValue(
    mac: Theme.Radius.small + padding, ios: Theme.Radius.large)
}
enum ProjectFolderEntry: Identifiable {
  case folder, composing, notice, more
  case session(SessionSummary)
  nonisolated enum ID: Hashable, Sendable {
    case folder, composing, notice, more
    case session(String)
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
  extension SidebarBoxPart {
    func draw(in bounds: CGRect, context: CGContext) {
      let inset = SidebarBoxMetrics.inset
      let (top, bot) = (opens ? SidebarBoxMetrics.gap : 0, closes ? SidebarBoxMetrics.gap : 0)
      let fill = CGRect(
        x: inset, y: top, width: bounds.width - 2 * inset, height: bounds.height - top - bot)
      guard !fill.isEmpty else { return }
      context.saveGState()
      defer { context.restoreGState() }
      context.clip(to: fill)
      let (rad, ink) = (SidebarBoxMetrics.radius, NSColor.primaryText)
      let (start, end): (CGFloat, CGFloat) = (opens ? 0 : rad, closes ? 0 : rad)
      let box = CGRect(
        x: fill.minX, y: fill.minY - start, width: fill.width, height: fill.height + start + end)
      context.setBlendMode(.normal)
      context.setFillColor(ink.withAlphaComponent(0.04).cgColor)
      context.addPath(NSBezierPath(roundedRect: box, xRadius: rad, yRadius: rad).cgPath)
      context.fillPath()
      context.setStrokeColor(ink.withAlphaComponent(0.10).cgColor)
      context.setLineWidth(1)
      let stroke = box.insetBy(dx: 0.5, dy: 0.5)
      context.addPath(
        NSBezierPath(roundedRect: stroke, xRadius: rad - 0.5, yRadius: rad - 0.5).cgPath)
      context.strokePath()
    }
  }
#endif
struct ProjectFolderPages {
  let (visibleCount, hasMore, isLoading, isLoaded): (Int, Bool, Bool, Bool)
  let (showMore, load): (() -> Void, (() -> Void)?)
  var waitsForSessions: Bool { isLoading || (load != nil && !isLoaded) }
  var isBoardShown = false
  var showsAll = false
  var setShowsAll: (Bool) -> Void = { _ in }
  @MainActor init(
    project: SessionProject, sessions: [SessionSummary], paging: SidebarPaging, shown: Int?,
    selection: SidebarDestination?, account: String? = nil,
    load: (@MainActor (SessionProject) -> Void)?, setShown: @escaping (Int) -> Void
  ) {
    let shown = shown ?? ProjectShowAll.shown(project.id, account: account)
    let selIdx = selection?.sessionID.flatMap { id in sessions.firstIndex { $0.id == id } }
    let visible = ProjectFolderPaging.visibleCount(
      count: sessions.count, shown: shown, selectedIndex: selIdx)
    let loadPage: (() -> Void)? =
      project.isPlaceholder ? nil : load.map { run in { @MainActor in run(project) } }
    (visibleCount, hasMore) = (visible, paging.projectsWithMore.contains(project.id))
    isLoading = paging.loadingProjects.contains(project.id)
    isLoaded = project.isPlaceholder || paging.loadedProjects.contains(project.id)
    (isBoardShown, showsAll) = (selection == .project(project.id), shown == ProjectFolderPaging.all)
    self.load = loadPage
    showMore = {
      let next = visible + ProjectFolderPaging.pageSize
      setShown(next)
      if next > sessions.count { loadPage?() }
    }
    setShowsAll = { isOn in
      ProjectShowAll.set(project.id, isOn, account: account)
      setShown(isOn ? ProjectFolderPaging.all : 0)
      if isOn, paging.projectsWithMore.contains(project.id) { loadPage?() }
    }
  }
}
struct SidebarProjectMore {
  let (projectID, title, isWaiting): (String, String, Bool)
  let (marker, more): (SidebarHiddenMarker?, () -> Void)
}
struct ProjectMenu {
  let (project, projects, sort, actions):
    (
      SessionProject, [SessionProject], SessionGroupSort, SidebarActions
    )
  let (rename, confirmDelete): (@MainActor () -> Void, @MainActor () -> Void)
  var showAll: NativeValue<Bool>?
  var commands: [PagePaletteAction] {
    var items: [PagePaletteAction] = []
    if let run = bindAction(project, to: actions.newSessionInProject) {
      items.add("new-session", "New session", "plus.bubble", detail: nil, run)
    }
    if actions.renameProject != nil {
      items.add("rename", "Rename project…", "pencil", detail: nil, rename)
    }
    if let mute = actions.setProjectMuted {
      let title = project.isMuted ? "Unmute project" : "Mute project"
      items.add("mute", title, project.isMuted ? "bell" : "bell.slash", detail: nil) {
        mute(project, !project.isMuted)
      }
    }
    if let run = bindAction(project, to: actions.openProjectSettings) {
      items.add("settings", "Project settings…", "slider.horizontal.3", detail: nil, run)
    }
    return items
  }
  var sortPicker: GroupSortPicker? {
    actions.setGroupSort.map { run in GroupSortPicker(sort: sort) { run(.project(project.id), $0) }
    }
  }
  var deleteCommand: PagePaletteAction? {
    actions.deleteProject == nil
      ? nil : .init("delete", "Delete project…", symbol: "trash", run: confirmDelete)
  }
}
/// Filters applied to the sidebar session list.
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
    /// Synced sessions with no pull request.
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
      return switch self {
      case .all: true
      case .open: status == "Open" || status == "Draft"
      case .draft: status == "Draft"
      case .closed: status == "Merged" || status == "Closed"
      case .none: info?.pullRequest == nil && info?.pullRequestsSynced == true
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
  /// Creates an unfiltered filter set.
  public init() {}
  /// Returns sessions matching these filters, always keeping `selected`.
  public func matching(_ state: SidebarViewState, keeping selected: String? = nil)
    -> [SessionSummary]
  {
    guard self != Self() else { return state.list.sessions }
    let filed = projectIDs(in: state)
    return state.list.sessions.filter {
      $0.id == selected || matches($0, in: state, projectID: filed[$0.id])
    }
  }
  func projectIDs(in state: SidebarViewState) -> [String: String] {
    guard project != nil else { return [:] }
    return state.projects.reduce(into: [:]) { folders, proj in
      for id in proj.sessionIds { folders[id] = proj.id }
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
/// Named set of sidebar display and filter settings stored per account.
nonisolated public struct SidebarSavedView: Identifiable, Codable, Hashable, Sendable {
  /// Stable identifier.
  public var id: String
  /// Viewer-chosen name.
  public var name: String
  /// Grouping, sort order, ownership scope, and row detail fields.
  public var display: SessionDisplayOptions
  /// Filters saved alongside the display options.
  public var filters: SidebarSessionFilters
  /// Creates a saved view from display and filter settings.
  public init(
    id: String = UUID().uuidString, name: String, display: SessionDisplayOptions,
    filters: SidebarSessionFilters
  ) { (self.id, self.name, self.display, self.filters) = (id, name, display, filters) }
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
  /// Creates saved-view actions for the current account.
  public init(
    choose: @escaping (SidebarSessionFilters) -> Void, save: @escaping () -> Void,
    apply: @escaping (String) -> Void, delete: @escaping (String) -> Void
  ) { (self.choose, self.save, self.apply, self.delete) = (choose, save, apply, delete) }
  /// Runs a palette command against these saved-view actions.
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
  struct FilterChoice: Identifiable {
    let id: String?
    let title: String
    func label(locale: Locale) -> String {
      id.map { !$0.isEmpty } == true ? title : locale.locText(title)
    }
  }
  let (savedFilters, savedViews, display):
    (
      SidebarSessionFilters, [SidebarSavedView], SessionDisplayOptions
    )
  let (harnesses, projects): ([String], [Project])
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
    (savedFilters, savedViews, display) = (state.savedFilters, state.savedViews, state.display)
    harnesses = Set(state.rowInfo.values.compactMap(\.harness)).filter { !$0.isEmpty }.sorted()
    projects = state.filingProjects.map { Project(id: $0.id, name: $0.name) }
  }
}
struct SidebarSavedViewMenu {
  let state: SidebarSavedMenuState
  let actions: SidebarSavedViewActions
  func binding<Value>(_ key: WritableKeyPath<SidebarSessionFilters, Value>) -> NativeValue<Value> {
    NativeValue(
      { state.savedFilters[keyPath: key] },
      {
        var changed = state.savedFilters
        changed[keyPath: key] = $0
        actions.choose(changed)
      })
  }
}
/// Sidebar ownership/archive filter scope.
nonisolated public enum SessionShowScope: String, Hashable, Sendable, CaseIterable, Codable {
  /// All sessions.
  case all
  /// Sessions I created.
  case mine
  /// Sessions shared with me.
  case shared
  /// Archived sessions.
  case archived
  /// Menu title for this scope.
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
    let saved = actions.savedViews.map {
      SidebarSavedViewMenu(state: SidebarSavedMenuState(state), actions: $0)
    }
    self.init(
      options: state.display, showsShared: state.showsSharedScope, savedViews: saved, set: set)
  }
}
