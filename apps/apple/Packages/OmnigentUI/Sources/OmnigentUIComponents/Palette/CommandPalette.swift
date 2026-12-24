import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A native floating search sheet shared by Mac and hardware-keyboard iPad.
public final class CommandPalette: NativeLayoutView {
  private let state: PaletteViewState
  private let commands: [PaletteEntry]
  private let perform: (PaletteTarget) -> Void
  private let search: (@MainActor (String, Int) async -> PaletteSearchResults)?
  private let sessionActions: (@MainActor (String) -> [PaletteEntry])?
  private var page = PaletteSessionPage.root
  private var parents: [PaletteReturnPoint] = []
  private let recent: (@MainActor (Int) async -> PaletteSearchResults?)?
  private var query = ""
  /// Server matches for the current query, beyond the loaded sessions.
  private var found = PaletteSearchResults()
  private var recentSessions: PaletteSearchResults?
  /// How many server matches of each kind to ask for; Show more raises it.
  private var searchIndex = QuickPickIndex()
  private var searchLimit = PaletteResults.searchPageSize
  /// Bumped by Retry, to search again.
  private var searchAttempt = 0
  private var isSearching = false
  private var scope: PaletteScope
  private var cursor = PaletteCursor()
  private var searchFocused = true
  private let context: NativeViewContext
  private var locale: Locale { context.locale }
  private var pane: BoundControl<PaletteSurface>?
  private var visibleSections: [PaletteSection] = []
  private var results: [PaletteEntry] = []
  private var searchTask: Task<Void, Never>?
  private var recentTask: Task<Void, Never>?
  private var searchRequest: PaletteSearchRequest?
  private var requestedRecent: Int?
  private var attached = false

  /// Creates the palette with resolved, window-local actions.
  /// - Parameters:
  ///   - state: Loaded sessions and servers.
  ///   - commands: Commands.
  ///   - findsSessions: Opens scoped to sessions, searching by name (Option-Command-S).
  ///   - initialQuery: Text to search for when the palette opens.
  ///   - search: Server-side session search, debounced as the query changes.
  ///   - recent: Server-side archive-inclusive recent sessions.
  ///   - sessionActions: Actions for the highlighted session.
  ///   - context: Presentation and locale for the originating scene.
  ///   - perform: Executes a destination.
  public init(
    state: PaletteViewState, commands: [PaletteEntry], findsSessions: Bool = false,
    initialQuery: String = "",
    search: (@MainActor (String, Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil,
    sessionActions: (@MainActor (String) -> [PaletteEntry])? = nil,
    context: NativeViewContext = .init(), perform: @escaping (PaletteTarget) -> Void
  ) {
    self.state = state
    self.commands = commands
    self.search = search
    self.recent = recent
    self.sessionActions = sessionActions
    self.perform = perform
    self.context = context
    query = initialQuery
    scope = findsSessions ? .sessions : .all
    super.init(frame: .zero)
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
      searchRequest = nil
      requestedRecent = nil
    }
  }

  private var sections: [PaletteSection] {
    switch page {
    case .root:
      let verbs = sessionActions == nil ? [] : PaletteSessionVerb.all.map(\.entry)
      return PaletteResults.sections(
        scope: scope, query: query, commands: commands + verbs,
        state: state, found: found, recent: recentSessions, index: searchIndex)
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
    query = value
    cursor.editedQuery = value
    searchLimit = PaletteResults.searchPageSize
    reload()
  }

  private func submit() {
    if let entry = results.first(where: { $0.id == cursor.id }) { activate(entry) }
  }

  private func escape() {
    if parents.isEmpty { context.dismiss() } else { back() }
  }

  private func reload(reset: Bool = false) {
    if attached { updateSearch() }
    visibleSections = sections
    results = visibleSections.flatMap(\.entries)
    cursor.selectAfterEditing(query, in: results)
    if reset || !results.contains(where: { $0.id == cursor.id && ($0.isEnabled || showsActions) }) {
      if unavailableAction(in: results) == nil { resetSelection(results) }
    }
    render()
  }

  private func searchField() -> SearchField {
    var field = SearchField(
      placeholder,
      text: NativeValue(
        get: { [weak self] in self?.query ?? "" }, set: { [weak self] in self?.edit($0) }),
      identifier: "palette-search",
      isFocused: NativeValue(
        get: { [weak self] in self?.searchFocused == true },
        set: { [weak self] in self?.searchFocused = $0 }),
      submit: { [weak self] in self?.submit() },
      escape: { [weak self] in
        self?.escape()
        return true
      })
    field.moveSelection = { [weak self] in self?.move(forward: $0) }
    return field
  }

  /// A repeated arrow key changes only the highlight and scroll position, without re-ranking.
  private func render() {
    let field = searchField()
    let list = PaletteResultList(
      sections: visibleSections, query: query,
      quickPick: state.quickPickAvailable && state.usesFuzzySearch,
      selection: cursor.id, status: searchStatus,
      highlighted: { [query, state, searchIndex] entry in
        PaletteResults.highlighted(entry, query: query, state: state, index: searchIndex)
      }, activate: { [weak self] in self?.activate($0) })
    let backAction: (() -> Void)? = parents.isEmpty ? nil : { [weak self] in self?.back() }
    let source = PaletteSurface(
      searchField: field, list: list, scope: page == .root ? scope : nil,
      contextTitle: state.scope, unavailableAction: unavailableAction(in: results),
      empty: emptyState(hasResults: !results.isEmpty), back: backAction,
      dismiss: context.dismiss,
      changeScope: { [weak self] next in
        self?.scope = next
        self?.reload(reset: true)
      }, showActions: actions(in: results, selection: cursor.id), locale: locale,
      switchRecent: switchRecent)
    if let pane {
      pane.apply(source, in: context)
    } else {
      let view = source.makeView(in: context)
      pane = view
      addSubview(view)
    }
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
}

extension CommandPalette {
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
        title: String(localized: "No actions for this session", locale: locale),
        detail: nil, symbol: "ellipsis.circle")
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
    guard !showsActions, !pullRequestLookup, scope != .servers, search != nil, isTyping
    else { return nil }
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

  private var isTyping: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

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
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !showsActions, !pullRequestLookup, let search, !text.isEmpty else {
      found = PaletteSearchResults()
      isSearching = false
      return
    }
    isSearching = true
    searchTask = Task { [weak self] in
      do {
        try await Task.sleep(for: Theme.Timing.pause(.milliseconds(250)))
      } catch {
        // A newer query replaced this one.
        return
      }
      let results = await search(text, request.limit)
      guard !Task.isCancelled else { return }
      self?.found = results
      self?.isSearching = false
      self?.reload()
    }
  }

  private func resetSelection(_ results: [PaletteEntry]) {
    cursor.id = results.first(where: \.isEnabled)?.id
  }

  private func activate(_ entry: PaletteEntry) {
    guard entry.isEnabled else { return }
    switch entry.target {
    case .pickSession(let id):
      if let verb = PaletteSessionVerb.all.first(where: { $0.id == id }) { enter(.picker(verb)) }
    case .session where page != .root:
      openActions(entry)
    case .findSession:
      scope = .sessions
      query = ""
      reload(reset: true)
    case .switchServer:
      scope = .servers
      query = ""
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
    var requested: PaletteSessionVerb?
    if case .picker(let verb) = page { requested = verb }
    enter(.actions(id: id, title: entry.title, verb: requested))
    let choices = sessionActions(id)
    if let requested {
      cursor.id = choices.first(where: requested.matches)?.id
    } else {
      cursor.id = choices.first(where: \.isEnabled)?.id
    }
    render()
  }

  private func enter(_ destination: PaletteSessionPage) {
    parents.append(
      PaletteReturnPoint(
        page: page, query: query, selection: cursor.id, matches: found, limit: searchLimit))
    cursor.editedQuery = nil
    page = destination
    query = ""
    found = PaletteSearchResults()
    searchLimit = PaletteResults.searchPageSize
    cursor.id = nil
    searchFocused = true
    searchRequest = nil
    reload(reset: true)
  }

  private func back() {
    guard let previous = parents.popLast() else { return }
    cursor.editedQuery = nil
    page = previous.page
    query = previous.query
    found = previous.matches
    searchLimit = previous.limit
    cursor.id = previous.selection
    searchFocused = true
    searchRequest = nil
    reload()
  }
}

// MARK: - PaletteSurface

struct PaletteEmptyState: Equatable {
  let title: String
  let detail: String?
  let symbol: String
}

/// Shared presentation and actions for the native command palette.
struct PaletteSurface {
  let searchField: SearchField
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
      if input == ShortcutKey.escape.input {
        return searchField.escape?() ?? false
      }
      guard input == ShortcutKey.upArrow.input || input == ShortcutKey.downArrow.input else {
        return false
      }
      searchField.moveSelection?(input == ShortcutKey.downArrow.input)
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

// MARK: - PaletteEntryText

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
      let attachment = NSTextAttachment()
      #if os(macOS)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
          return
        }
        attachment.image = image.withSymbolConfiguration(
          .init(pointSize: font.pointSize, weight: .regular))
      #else
        guard
          let image = UIImage(
            systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))
        else { return }
        attachment.image = image.imageFlippedForRightToLeftLayoutDirection()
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
