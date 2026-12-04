public import SwiftUI

/// A native floating search sheet shared by Mac and hardware-keyboard iPad.
public struct CommandPalette: View {
  private let state: PaletteViewState
  private let commands: [PaletteEntry]
  private let perform: (PaletteTarget) -> Void
  private let search: (@MainActor (String, Int) async -> PaletteSearchResults)?
  private let sessionActions: (@MainActor (String) -> [PaletteEntry])?
  @State private var page = PaletteSessionPage.root
  @State private var parents: [PaletteReturnPoint] = []
  private let recent: (@MainActor (Int) async -> PaletteSearchResults?)?
  @State private var query = ""
  /// Server matches for the current query, beyond the loaded sessions.
  @State private var found = PaletteSearchResults()
  @State private var recentSessions: PaletteSearchResults?
  /// How many server matches of each kind to ask for; Show more raises it.
  @State private var searchIndex = QuickPickIndex()
  @State private var searchLimit = PaletteResults.searchPageSize
  /// Bumped by Retry, to search again.
  @State private var searchAttempt = 0
  @State private var isSearching = false
  @State private var scope: PaletteScope
  @State private var cursor = PaletteCursor()
  @State private var searchFocused = true
  @Environment(\.paletteRecentSessions) private var recentSwitch
  @Environment(\.locale) private var locale
  @Environment(\.dismiss) private var dismiss

  /// Creates the palette with resolved, window-local actions.
  /// - Parameters:
  ///   - state: Loaded sessions and servers.
  ///   - commands: Commands.
  ///   - findsSessions: Opens scoped to sessions, searching by name (Option-Command-S).
  ///   - initialQuery: Text to search for when the palette opens.
  ///   - search: Server-side session search, debounced as the query changes.
  ///   - recent: Server-side archive-inclusive recent sessions.
  ///   - sessionActions: Actions for the highlighted session.
  ///   - perform: Executes a destination.
  public init(
    state: PaletteViewState, commands: [PaletteEntry], findsSessions: Bool = false,
    initialQuery: String = "",
    search: (@MainActor (String, Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil,
    sessionActions: (@MainActor (String) -> [PaletteEntry])? = nil,
    perform: @escaping (PaletteTarget) -> Void
  ) {
    self.state = state
    self.commands = commands
    self.search = search
    self.recent = recent
    self.sessionActions = sessionActions
    self.perform = perform
    _query = State(initialValue: initialQuery)
    _scope = State(initialValue: findsSessions ? .sessions : .all)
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

  private var results: [PaletteEntry] { sections.flatMap(\.entries) }

  private var placeholder: String {
    if case .actions = page { return "Search session actions" }
    if case .picker = page { return "Find a session" }
    return switch scope {
    case .all: "Search sessions or run a command"
    case .sessions: "Search sessions by name"
    case .servers: "Find a server"
    }
  }

  /// Search, scoped results and keyboard help.
  public var body: some View {
    // One search per update: the list, the empty state and the selection share it.
    let sections = self.sections
    let results = sections.flatMap(\.entries)
    let searchContext = (query, scope, page)
    func keyboardResults() -> [PaletteEntry] {
      let current = searchContext == (query, scope, page) ? results : self.results
      cursor.selectAfterEditing(query, in: current)
      return current
    }
    let field = SearchField(
      placeholder,
      text: Binding(
        get: { query },
        set: {
          guard query != $0 else { return }
          query = $0
          cursor.editedQuery = $0
          searchLimit = PaletteResults.searchPageSize
        }), identifier: "palette-search", isFocused: $searchFocused,
      submit: {
        if let entry = keyboardResults().first(where: { $0.id == cursor.id }) { activate(entry) }
      },
      escape: {
        if parents.isEmpty { dismiss() } else { back() }
        return true
      })
    let status = searchStatus
    let empty = emptyState(hasResults: !results.isEmpty)
    let unavailable = unavailableAction(in: results)
    let displayedScope: PaletteScope? = page == .root ? scope : nil
    let backAction: (() -> Void)? = parents.isEmpty ? nil : { back() }
    let closePalette: () -> Void = { dismiss() }
    let changeScope: (PaletteScope) -> Void = { scope = $0 }
    func surface(_ selection: String?) -> PaletteSurface {
      let list = PaletteResultList(
        sections: sections, query: query,
        quickPick: state.quickPickAvailable && state.usesFuzzySearch,
        selection: selection, status: status,
        highlighted: {
          PaletteResults.highlighted($0, query: query, state: state, index: searchIndex)
        }, activate: activate)
      return PaletteSurface(
        searchField: field, list: list, scope: displayedScope,
        contextTitle: state.scope, unavailableAction: unavailable, empty: empty,
        back: backAction, dismiss: closePalette, changeScope: changeScope,
        showActions: actions(in: results, selection: selection), locale: locale)
    }
    return PaletteHighlight(cursor: cursor, content: surface)
      .onKeyPress(keys: ["[", "]"]) { key in
        guard state.quickPickAvailable, state.usesFuzzySearch, recentSwitch != nil,
          key.modifiers == .control
        else { return .ignored }
        perform(.recentSessions(holdingDirection: key.key == "]" ? 1 : -1))
        return .handled
      }
      .onKeyPress(keys: [.return], phases: .down) { key in
        guard key.modifiers == .command || key.modifiers == .control,
          let action = actions(in: keyboardResults(), selection: cursor.id)
        else { return .ignored }
        action()
        return .handled
      }
      .frame(idealWidth: 620, maxWidth: 720, minHeight: 360, idealHeight: 480)
      .themeCanvas()
      .presentationDetents([.large])
      .onAppear {
        cursor.id = results.first(where: \.isEnabled)?.id
      }
      .onChange(of: results) {
        if case .actions(_, _, let verb?) = page, query.isEmpty, cursor.id == nil,
          !results.contains(where: verb.matches)
        {
          return
        }
        if !results.contains(where: { $0.id == cursor.id && ($0.isEnabled || showsActions) }) {
          resetSelection(results)
        }
      }

      .task(id: PaletteSearchRequest(query: query, limit: searchLimit, attempt: searchAttempt)) {
        await searchServer()
      }
      .task(id: recentLimit) {
        guard let limit = recentLimit, let recent else { return }
        let rows = await recent(limit)
        guard !Task.isCancelled else { return }
        recentSessions = rows
      }
      .onChange(of: query) { cursor.selectAfterEditing(query, in: results) }
      .onChange(of: scope) { resetSelection(results) }
      .onKeyPress(.downArrow) {
        cursor.move(forward: true, in: keyboardResults())
        return .handled
      }
      .onKeyPress(.upArrow) {
        cursor.move(forward: false, in: keyboardResults())
        return .handled
      }
      .onKeyPress(.escape) {
        if parents.isEmpty { dismiss() } else { back() }
        return .handled
      }
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("command-palette")
  }

}

extension CommandPalette {
  private func actions(in results: [PaletteEntry], selection: String?) -> (() -> Void)? {
    guard page == .root, sessionActions != nil,
      let entry = results.first(where: { $0.id == selection }), case .session = entry.target
    else { return nil }
    return { openActions(entry) }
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
      return PaletteSearchStatus(content: .failure(failure)) { searchAttempt += 1 }
    }
    guard found.hasMore else { return nil }
    return PaletteSearchStatus(content: .more) { searchLimit += PaletteResults.searchPageSize }
  }

  private var isTyping: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// Asks the server once typing pauses; a newer query cancels the wait.
  private func searchServer() async {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !showsActions, !pullRequestLookup, let search, !text.isEmpty else {
      found = PaletteSearchResults()
      isSearching = false
      return
    }
    isSearching = true
    do {
      try await Task.sleep(for: Theme.Timing.pause(.milliseconds(250)))
    } catch {
      // A newer query replaced this one.
      return
    }
    let results = await search(text, searchLimit)
    guard !Task.isCancelled else { return }
    found = results
    isSearching = false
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
    case .switchServer:
      scope = .servers
      query = ""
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
    cursor.id = results.first(where: \.isEnabled)?.id
    searchFocused = true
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
  }
}
