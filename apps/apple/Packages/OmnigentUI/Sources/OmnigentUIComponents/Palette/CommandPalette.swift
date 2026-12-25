import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Floating command and session search palette shared by macOS and iPadOS.
public final class CommandPalette: NativeLayoutView {
  private let state: PaletteViewState
  private let commands: [PaletteEntry]
  private let perform: (PaletteTarget) -> Void
  private let search: (@MainActor (String, Int) async -> PaletteSearchResults)?
  private let sessionActions: (@MainActor (String) -> [PaletteEntry])?
  private var page = PaletteSessionPage.root
  private var parents: [PaletteReturnPoint] = []
  private let recent: (@MainActor (Int) async -> PaletteSearchResults?)?
  private var (query, found) = ("", PaletteSearchResults())
  private var recentSessions: PaletteSearchResults?
  private var (searchIndex, searchLimit) = (QuickPickIndex(), PaletteResults.searchPageSize)
  private var (searchAttempt, isSearching) = (0, false)
  private var scope: PaletteScope
  private var (cursor, searchFocused) = (PaletteCursor(), true)
  private let context: NativeViewContext
  private var locale: Locale { context.locale }
  private let surfaceView = CommandPaletteView()
  private var (visibleSections, results): ([PaletteSection], [PaletteEntry]) = ([], [])
  private var (searchTask, recentTask): (Task<Void, Never>?, Task<Void, Never>?) = (nil, nil)
  private var (searchRequest, requestedRecent): (PaletteSearchRequest?, Int?) = (nil, nil)
  private var attached = false
  /// Creates the palette with resolved window-local actions and search providers.
  public init(
    state: PaletteViewState, commands: [PaletteEntry], findsSessions: Bool = false,
    initialQuery: String = "",
    search: (@MainActor (String, Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil,
    sessionActions: (@MainActor (String) -> [PaletteEntry])? = nil,
    context: NativeViewContext = .init(), perform: @escaping (PaletteTarget) -> Void
  ) {
    (self.state, self.commands, self.search, self.recent, self.sessionActions) = (
      state, commands, search, recent, sessionActions
    )
    (self.perform, self.context, query, scope) = (
      perform, context, initialQuery, findsSessions ? .sessions : .all
    )
    super.init(frame: .zero)
    addSubview(surfaceView)
    attachmentDidChange = { [weak self] in self?.setAttached($0) }
    reload(reset: true)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  deinit {
    searchTask?.cancel()
    recentTask?.cancel()
  }
  public override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: min(limit.width ?? 620, 720), height: limit.height ?? 480)
  }
  private func setAttached(_ mounted: Bool) {
    attached = mounted
    if mounted {
      reload()
    } else {
      searchTask?.cancel()
      recentTask?.cancel()
      (searchRequest, requestedRecent) = (nil, nil)
    }
  }
  private var sections: [PaletteSection] {
    switch page {
    case .root:
      let verbs = sessionActions == nil ? [] : PaletteSessionVerb.all.map(\.entry)
      return PaletteResults.sections(
        scope: scope, query: query, commands: commands + verbs, state: state, found: found,
        recent: recentSessions, index: searchIndex)
    case .picker(let verb):
      var candidates = state
      var shown = Set(candidates.sessions.map(\.target))
      candidates.sessions += (recentSessions?.titles ?? []).filter {
        shown.insert($0.target).inserted
      }
      let entries = PaletteResults.sessionMatches(candidates, query, found, index: searchIndex)
        .filter { verb.includesArchived || !$0.archivedSession }
      return [PaletteSection(title: verb.question, entries: entries)]
    case .actions(let id, let previousTitle, _):
      let title = state.sessions.first(where: { $0.target == .session(id) })?.title ?? previousTitle
      return [
        PaletteSection(
          title: "Actions for “\(title)”",
          entries: PaletteResults.search(
            sessionActions?(id) ?? [], query: query, state: state, source: .command,
            index: searchIndex))
      ]
    }
  }
  private var placeholder: String {
    if case .actions = page { return "Search session actions" }
    if case .picker = page { return "Find a session" }
    return switch scope {
    case .all: "Search sessions or run a command"
    case .sessions: "Search sessions by name"
    case .servers: "Find a server"
    }
  }
  private func edit(_ value: String) {
    guard query != value else { return }
    (query, cursor.editedQuery, searchLimit) = (value, value, PaletteResults.searchPageSize)
    reload()
  }
  private func submit() {
    if let entry = results.first(where: { $0.id == cursor.id }) { activate(entry) }
  }
  private func escape() { if parents.isEmpty { context.dismiss() } else { back() } }
  private func reload(reset: Bool = false) {
    if attached { updateSearch() }
    visibleSections = sections
    results = visibleSections.flatMap(\.entries)
    cursor.selectAfterEditing(query, in: results)
    if reset || !results.contains(where: { $0.id == cursor.id && ($0.isEnabled || showsActions) }),
      unavailableAction(in: results) == nil
    {
      cursor.id = results.first(where: \.isEnabled)?.id
    }
    render()
  }
  private func render() {
    let list = PaletteResultList(
      sections: visibleSections, query: query,
      quickPick: state.quickPickAvailable && state.usesFuzzySearch, selection: cursor.id,
      status: searchStatus,
      highlighted: { [query, state, searchIndex] in
        PaletteResults.highlighted($0, query: query, state: state, index: searchIndex)
      }, activate: { [weak self] in self?.activate($0) })
    surfaceView.update(
      PaletteSurface(
        query: query, placeholder: placeholder, searchFocused: searchFocused,
        onQueryChange: { [weak self] in self?.edit($0) },
        onSubmit: { [weak self] in self?.submit() },
        onEscape: { [weak self] in
          self?.escape()
          return true
        }, onMoveSelection: { [weak self] in self?.move(forward: $0) }, list: list,
        scope: page == .root ? scope : nil, contextTitle: state.scope,
        unavailableAction: unavailableAction(in: results),
        empty: emptyState(hasResults: !results.isEmpty),
        back: parents.isEmpty ? nil : { [weak self] in self?.back() }, dismiss: context.dismiss,
        changeScope: { [weak self] next in
          self?.scope = next
          self?.reload(reset: true)
        }, showActions: actions(in: results, selection: cursor.id), locale: locale,
        switchRecent: switchRecent), environment: context)
  }
  private func move(forward: Bool) {
    cursor.move(forward: forward, in: results)
    render()
  }
  private var switchRecent: ((Int) -> Void)? {
    guard state.quickPickAvailable, state.usesFuzzySearch, context.paletteRecentSessions != nil
    else { return nil }
    return { [weak self] in self?.perform(.recentSessions(holdingDirection: $0)) }
  }
  private func actions(in results: [PaletteEntry], selection: String?) -> (() -> Void)? {
    guard page == .root, sessionActions != nil,
      let entry = results.first(where: { $0.id == selection }), case .session = entry.target
    else { return nil }
    return { [weak self] in self?.openActions(entry) }
  }
  private func unavailableAction(in results: [PaletteEntry]) -> String? {
    guard case .actions(_, let title, let verb?) = page, query.isEmpty,
      !results.contains(where: verb.matches)
    else { return nil }
    return String(localized: "This action is unavailable for “\(title)”.", locale: locale)
  }
  private func emptyState(hasResults: Bool) -> PaletteEmptyState? {
    guard !hasResults, !isSearching, found.failure == nil else { return nil }
    if showsActions, !isTyping {
      return .init(
        title: String(localized: "No actions for this session", locale: locale), detail: nil,
        symbol: "ellipsis.circle")
    }
    if pullRequestLookup {
      return .init(
        title: String(localized: "No session found for that pull request", locale: locale),
        detail: String(
          localized: "Search checks the linked pull requests of loaded sessions.", locale: locale),
        symbol: "magnifyingglass")
    }
    return .init(
      title: query.isEmpty
        ? String(localized: "No Results", locale: locale)
        : String(localized: "No Results for “\(query)”", locale: locale),
      detail: String(localized: "Check the spelling or try a new search.", locale: locale),
      symbol: "magnifyingglass")
  }
  private var searchStatus: PaletteSearchStatus? {
    guard !showsActions, !pullRequestLookup, scope != .servers, search != nil, isTyping else {
      return nil
    }
    if isSearching { return PaletteSearchStatus(content: .searching) }
    if let failure = found.failure {
      return PaletteSearchStatus(content: .failure(failure)) { [weak self] in
        self?.searchAttempt += 1
        self?.reload()
      }
    }
    guard found.hasMore else { return nil }
    return PaletteSearchStatus(content: .more) { [weak self] in
      self?.searchLimit += PaletteResults.searchPageSize
      self?.reload()
    }
  }
  private var isTyping: Bool { !query.trimmed.isEmpty }
  private func updateSearch() {
    if requestedRecent != recentLimit {
      requestedRecent = recentLimit
      recentTask?.cancel()
      if let limit = recentLimit, let recent {
        recentTask = Task { [weak self] in
          let rows = await recent(limit)
          guard !Task.isCancelled else { return }
          self?.recentSessions = rows
          self?.reload()
        }
      }
    }
    let request = PaletteSearchRequest(query: query, limit: searchLimit, attempt: searchAttempt)
    guard request != searchRequest else { return }
    searchRequest = request
    searchTask?.cancel()
    let text = query.trimmed
    guard !showsActions, !pullRequestLookup, let search, !text.isEmpty else {
      (found, isSearching) = (PaletteSearchResults(), false)
      return
    }
    isSearching = true
    searchTask = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(250))) } catch { return }
      let results = await search(text, request.limit)
      guard !Task.isCancelled else { return }
      self?.found = results
      self?.isSearching = false
      self?.reload()
    }
  }
  private func activate(_ entry: PaletteEntry) {
    guard entry.isEnabled else { return }
    switch entry.target {
    case .pickSession(let id):
      if let verb = PaletteSessionVerb.all.first(where: { $0.id == id }) { enter(.picker(verb)) }
    case .session where page != .root: openActions(entry)
    case .findSession:
      (scope, query) = (.sessions, "")
      reload(reset: true)
    case .switchServer:
      (scope, query) = (.servers, "")
      reload(reset: true)
    default: perform(entry.target)
    }
  }
  private var pullRequestLookup: Bool {
    !showsActions && state.quickPickAvailable && state.usesFuzzySearch
      && PalettePullRequestLookup(query) != nil
  }
  private var showsActions: Bool { if case .actions = page { true } else { false } }
  private var recentLimit: Int? {
    if case .picker = page { return 200 }
    return page == .root && scope == .all ? PaletteResults.idleSessionLimit : nil
  }
  private func openActions(_ entry: PaletteEntry) {
    guard case .session(let id) = entry.target, let sessionActions else { return }
    let requested: PaletteSessionVerb? = if case .picker(let verb) = page { verb } else { nil }
    enter(.actions(id: id, title: entry.title, verb: requested))
    let choices = sessionActions(id)
    cursor.id =
      requested.flatMap { verb in choices.first(where: verb.matches)?.id }
      ?? choices.first(where: \.isEnabled)?.id
    render()
  }
  private func enter(_ destination: PaletteSessionPage) {
    parents.append(
      PaletteReturnPoint(
        page: page, query: query, selection: cursor.id, matches: found, limit: searchLimit))
    (cursor.editedQuery, page, query, found, searchLimit) = (
      nil, destination, "", PaletteSearchResults(), PaletteResults.searchPageSize
    )
    (cursor.id, searchFocused, searchRequest) = (nil, true, nil)
    reload(reset: true)
  }
  private func back() {
    guard let previous = parents.popLast() else { return }
    (cursor.editedQuery, page, query, found, searchLimit) = (
      nil, previous.page, previous.query, previous.matches, previous.limit
    )
    (cursor.id, searchFocused, searchRequest) = (previous.selection, true, nil)
    reload()
  }
}
struct PaletteEmptyState: Equatable {
  let title: String
  let detail: String?
  let symbol: String
}
struct PaletteSurface {
  let query: String
  let placeholder: String
  let searchFocused: Bool
  let onQueryChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Bool
  let onMoveSelection: (Bool) -> Void
  let list: PaletteResultList
  let scope: PaletteScope?
  let contextTitle: String
  let unavailableAction: String?
  let empty: PaletteEmptyState?
  let back: (() -> Void)?
  let dismiss: () -> Void
  let changeScope: (PaletteScope) -> Void
  let showActions: (() -> Void)?
  let locale: Locale
  let switchRecent: ((Int) -> Void)?
  func handle(_ input: String, modifiers: ShortcutModifiers) -> Bool {
    if modifiers.isEmpty {
      if input == ShortcutKey.escape.input { return onEscape() }
      guard input == ShortcutKey.upArrow.input || input == ShortcutKey.downArrow.input else {
        return false
      }
      onMoveSelection(input == ShortcutKey.downArrow.input)
      return true
    }
    if modifiers == .control, let switchRecent, input == "[" || input == "]" {
      switchRecent(input == "]" ? 1 : -1)
      return true
    }
    guard input == ShortcutKey.return.input, modifiers == .command || modifiers == .control,
      let show = showActions
    else { return false }
    show()
    return true
  }
  var keyHelp: String {
    back == nil
      ? String(localized: "↑ ↓  Navigate     Return  Open     Esc  Close", locale: locale)
      : String(localized: "↑ ↓  Navigate     Return  Open     Esc  Back", locale: locale)
  }
  var actionsTitle: String { String(localized: "Show actions  ⌘↵", locale: locale) }
  var shortcut: String { "⌘K" }
}
extension PaletteEntry {
  var accessibilityLabel: String {
    var label = [title]
    if let breadcrumb {
      if let project = breadcrumb.project { label.append(String(localized: "Project: \(project)")) }
      label.append(String(localized: "Nested under: \(breadcrumb.parent)"))
    }
    label += [detail, shortcut].filter { !$0.isEmpty }
    return label.joined(separator: ", ")
  }
  static func styled(_ text: AttributedString, size: CGFloat, weight: PlatformFont.Weight)
    -> NSAttributedString
  {
    let result = NSMutableAttributedString()
    for run in text.runs {
      let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
      result.append(
        NSAttributedString(
          string: String(text[run.range].characters),
          attributes: [.font: PlatformFont.systemFont(ofSize: size, weight: bold ? .bold : weight)])
      )
    }
    return result
  }
}
extension PaletteBreadcrumb {
  func attributedCaption(font: PlatformFont) -> NSAttributedString {
    let result = NSMutableAttributedString()
    func symbol(_ name: String) {
      guard let image = NativeImage.symbol(name, pointSize: font.pointSize) else { return }
      let attachment = NSTextAttachment()
      #if os(iOS)
        attachment.image = image.imageFlippedForRightToLeftLayoutDirection()
      #else
        attachment.image = image
      #endif
      result.append(NSAttributedString(attachment: attachment))
    }
    func append(_ text: String) {
      result.append(NSAttributedString(string: text, attributes: [.font: font]))
    }
    if let project {
      symbol("folder")
      append(" \(project) ")
      symbol("chevron.forward")
      append(" ")
    }
    symbol("arrow.turn.down.forward")
    append(" \(parent)")
    return result
  }
}
/// Action contributed by a mounted page to the command palette.
public struct PagePaletteAction {
  let id: String
  let title: String
  let symbol: String
  let detail: String
  let keywords: [String]
  let isEnabled: Bool
  let run: @MainActor () -> Void
  /// Creates an action with a stable identifier within its page.
  public init(
    _ id: String, _ title: String, symbol: String, detail: String = "", keywords: [String] = [],
    enabled: Bool = true, run: @escaping @MainActor () -> Void
  ) {
    (self.id, self.title, self.symbol, self.detail, self.keywords, isEnabled, self.run) = (
      id, title, symbol, detail, keywords, enabled, run
    )
  }
  func entry(source: UUID, session: String? = nil) -> PaletteEntry {
    PaletteEntry(
      id: "page-\(source)-\(id)", title: title, detail: detail, symbol: symbol,
      isEnabled: isEnabled, keywords: keywords,
      target: session.map { .sessionCommand(source: source, session: $0, id: id) }
        ?? .pageCommand(source: source, id: id))
  }
}
final class PagePaletteSource: Equatable {
  let id = UUID()
  var actions: @MainActor () -> [PagePaletteAction] = { [] }
  var sessionActions: (@MainActor (String) -> [PagePaletteAction])?
  nonisolated static func == (lhs: PagePaletteSource, rhs: PagePaletteSource) -> Bool {
    lhs === rhs
  }
}
final class PagePaletteSources {
  private var (providers, pages): ([PagePaletteSource], [Page]) = ([], [])
  var windowSessions: PagePaletteSource?
  private struct Page {
    weak var view: NativeView?
    let source: PagePaletteSource
    var isVisible: Bool {
      guard let view, view.isAttachedToWindow else { return false }
      #if os(macOS)
        return !view.isHiddenOrHasHiddenAncestor
      #else
        var ancestor: UIView? = view
        while let current = ancestor {
          if current.isHidden || current.alpha == 0 { return false }
          ancestor = current.superview
        }
        return true
      #endif
    }
  }
  var visible: [PagePaletteSource] {
    get {
      pages.removeAll { $0.view == nil }
      return providers + pages.filter(\.isVisible).map(\.source)
        + [windowSessions].compactMap(\.self)
    }
    set { providers = newValue }
  }
  func update(_ view: NativeView, actions: (@MainActor () -> [PagePaletteAction])?) {
    pages.removeAll { $0.view == nil || ($0.view === view && actions == nil) }
    guard let actions else { return }
    if let page = pages.first(where: { $0.view === view }) {
      page.source.actions = actions
    } else {
      let source = PagePaletteSource()
      source.actions = actions
      pages.append(Page(view: view, source: source))
    }
  }
  func entries(for state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in source.actions().map { $0.entry(source: source.id) } }
  }
  func sessionEntries(_ session: String, state: PaletteViewState) -> [PaletteEntry] {
    guard state.quickPickAvailable, state.usesFuzzySearch else { return [] }
    return visible.flatMap { source in
      (source.sessionActions?(session) ?? []).map { $0.entry(source: source.id, session: session) }
    }
  }
  func perform(source: UUID, id: String, state: PaletteViewState, session: String? = nil) {
    guard state.quickPickAvailable, state.usesFuzzySearch,
      let provider = visible.first(where: { $0.id == source })
    else { return }
    let offered = session.map { provider.sessionActions?($0) ?? [] } ?? provider.actions()
    guard let action = offered.first(where: { $0.id == id }), action.isEnabled else { return }
    action.run()
  }
}
extension NativeViewContext {
  var pagePaletteSources: PagePaletteSources? {
    get { self[PaletteSourceKey.self] }
    set { self[PaletteSourceKey.self] = newValue }
  }
  private enum PaletteSourceKey: NativeContextKey {
    static let defaultValue: PagePaletteSources? = nil
  }
  /// Registers palette actions while `view` is mounted in the active pane.
  public func pagePaletteActions(
    on view: NativeView, _ actions: @escaping @MainActor () -> [PagePaletteAction]
  ) {
    pagePaletteSources?.update(
      view, actions: isActiveTabPane && !isTabContentHidden ? actions : nil)
  }
  /// Registers session palette actions for a window even when its sidebar is hidden.
  public func sessionPaletteActions(
    state: @escaping @MainActor () -> SidebarViewState, actions: SidebarActions,
    row: @escaping @MainActor (String) -> SidebarRowContent?
  ) {
    guard let sources = pagePaletteSources else { return }
    let host = SessionPaletteHost(
      state: state, actions: actions, row: row, context: setting(\.pagePaletteSources, nil))
    let source = sources.windowSessions ?? PagePaletteSource()
    source.sessionActions = host.commands
    sources.windowSessions = source
  }
}
private final class SessionPaletteHost {
  let state: @MainActor () -> SidebarViewState
  let actions: SidebarActions
  let row: @MainActor (String) -> SidebarRowContent?
  private let context: NativeViewContext
  private var renaming: SessionSummary?
  private var renameText = ""
  private var (deleting, leaving): (SessionSummary?, SessionSummary?) = (nil, nil)
  private var (stopping, projectPrompt): (SessionSummary?, ProjectPrompt?) = (nil, nil)
  private var projectName = ""
  init(
    state: @escaping @MainActor () -> SidebarViewState, actions: SidebarActions,
    row: @escaping @MainActor (String) -> SidebarRowContent?, context: NativeViewContext
  ) { (self.state, self.actions, self.row, self.context) = (state, actions, row, context) }
  private func value<Value>(_ field: ReferenceWritableKeyPath<SessionPaletteHost, Value>)
    -> NativeValue<Value>
  { NativeValue({ self[keyPath: field] }, { self[keyPath: field] = $0 }) }
  private func presentSession() {
    let info = [deleting, stopping].compactMap(\.self).reduce(into: [String: SessionRowInfo]()) {
      $0[$1.id] = row($1.id)?.info
    }
    SessionDialogs(
      renaming: value(\.renaming), renameText: value(\.renameText),
      confirmingDelete: value(\.deleting), confirmingBulkDelete: .constant([]),
      confirmingLeave: value(\.leaving), confirmingStop: value(\.stopping), rowInfo: info,
      actions: actions.sessions, deletedMany: {}
    ).present(in: context)
  }
  private func presentProject() {
    ProjectDialogs(
      prompt: value(\.projectPrompt), name: value(\.projectName),
      confirmingDelete: .constant(nil), actions: actions
    ).present(in: context)
  }
  func commands(_ id: String) -> [PagePaletteAction] {
    guard let row = row(id) else { return [] }
    let state = state()
    guard state.nestedDrafts[id] == nil else { return [] }
    let session = row.session
    let newProject: (@MainActor () -> Void)? =
      if actions.createProject != nil {
        { [self] in
          (projectName, projectPrompt) = ("", .create(moving: session))
          presentProject()
        }
      } else { nil }
    let menu = SessionRowMenu(
      session: session, isUnread: row.isUnread, isShared: row.info.isShared,
      pinLimitReached: state.pinnedCount >= state.pinLimit, projects: state.filingProjects,
      actions: actions.sessions,
      rename: { [self] in
        (renameText, renaming) = (session.title, session)
        presentSession()
      },
      confirmDelete: {
        self.deleting = session
        self.presentSession()
      },
      confirmLeave: {
        self.leaving = session
        self.presentSession()
      },
      confirmStop: {
        self.stopping = session
        self.presentSession()
      },
      project: state.filingProjects.first {
        $0.sessionIds.contains(id)
          || (row.info.projectID != nil && row.info.projectID == $0.projectID)
          || (row.info.projectID == nil && row.info.projectLabel == $0.name)
      }, newProject: newProject, shareUnavailableReason: actions.sessions.shareUnavailableReason)
    return menu.paletteActions(ownerIsUnknown: row.info.ownerIsUnknown)
  }
}
