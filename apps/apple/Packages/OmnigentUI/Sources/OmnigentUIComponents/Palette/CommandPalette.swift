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
  @State private var selection: String?
  @FocusState private var searchFocused: Bool
  @Environment(\.paletteRecentSessions) private var recentSwitch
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
    return VStack(spacing: 0) {
      HStack(spacing: Theme.Spacing.small) {
        if !parents.isEmpty {
          Button("Back", systemImage: "chevron.backward", action: back).labelStyle(.iconOnly)
            .buttonStyle(.plain).accessibilityIdentifier("palette-back")
        } else {
          Image(systemName: "magnifyingglass").accessibilityHidden(true)
        }
        TextField(
          placeholder,
          text: Binding(
            get: { query },
            set: {
              guard query != $0 else { return }
              query = $0
              resetSelection(self.results)
              searchLimit = PaletteResults.searchPageSize
            })
        )
        .textFieldStyle(.plain)
        .font(.title3)
        .focused($searchFocused)
        .onKeyPress(keys: ["[", "]"]) { key in
          guard state.quickPickAvailable, state.usesFuzzySearch, recentSwitch != nil,
            key.modifiers == .control
          else { return .ignored }
          perform(.recentSessions(holdingDirection: key.key == "]" ? 1 : -1))
          return .handled
        }
        .onKeyPress(keys: [.return], phases: .down) { key in
          guard key.modifiers == .command || key.modifiers == .control, page == .root,
            sessionActions != nil, let selected = results.first(where: { $0.id == selection }),
            case .session = selected.target
          else { return .ignored }
          openActions(selected)
          return .handled
        }
        .onSubmit { activateSelection() }
        .accessibilityIdentifier("palette-search")
        Button("Close", systemImage: "xmark") { dismiss() }
          .labelStyle(.iconOnly).buttonStyle(.plain)
          .accessibilityIdentifier("palette-close")
      }
      .padding(Theme.Spacing.large)
      HStack {
        if page == .root {
          Picker("Search scope", selection: $scope) {
            ForEach(PaletteScope.allCases) { Text($0.rawValue).tag($0) }
          }
          .pickerStyle(.segmented).tint(Theme.secondary).labelsHidden().fixedSize()
          .accessibilityIdentifier("palette-scope")
        } else if case .actions(_, let title, let verb?) = page,
          !results.contains(where: verb.matches), query.isEmpty
        {
          Text("This action is unavailable for “\(title)”.").font(.caption)
        }
        Spacer()
        Text(state.scope).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(.horizontal, Theme.Spacing.large)
      .padding(.bottom, Theme.Spacing.small)
      Divider()
      ScrollViewReader { proxy in
        List {
          ForEach(sections) { section in
            Section(section.title) {
              ForEach(section.entries) { row($0) }
            }
          }
          if !showsActions, !pullRequestLookup, scope != .servers, search != nil, isTyping {
            PaletteSearchStatus(
              isSearching: isSearching, found: found, retry: { searchAttempt += 1 },
              showMore: { searchLimit += PaletteResults.searchPageSize })
          }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .overlay {
          if results.isEmpty, !isSearching, found.failure == nil {
            if showsActions, !isTyping {
              ContentUnavailableView("No actions for this session", systemImage: "ellipsis.circle")
            } else if pullRequestLookup {
              ContentUnavailableView(
                "No session found for that pull request", systemImage: "magnifyingglass",
                description: Text("Search checks the linked pull requests of loaded sessions."))
            } else {
              ContentUnavailableView.search(text: query)
            }
          }
        }
        .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
      }
      Divider()
      HStack {
        Text(
          parents.isEmpty
            ? "↑ ↓  Navigate     Return  Open     Esc  Close"
            : "↑ ↓  Navigate     Return  Open     Esc  Back")
        Spacer()
        if page == .root, sessionActions != nil,
          let entry = results.first(where: { $0.id == selection }), case .session = entry.target
        {
          Button("Show actions  ⌘↵") { openActions(entry) }
            .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("palette-show-actions")
        } else {
          Text("⌘K")
        }
      }
      .font(.caption).foregroundStyle(.secondary).padding(Theme.Spacing.medium)
    }
    .frame(idealWidth: 620, maxWidth: 720, minHeight: 360, idealHeight: 480)
    .themeCanvas()
    .presentationDetents([.large])
    .onAppear {
      searchFocused = true
      selection = results.first(where: \.isEnabled)?.id
    }
    .onChange(of: results) {
      if case .actions(_, _, let verb?) = page, query.isEmpty, selection == nil,
        !results.contains(where: verb.matches)
      {
        return
      }
      if !results.contains(where: { $0.id == selection && ($0.isEnabled || showsActions) }) {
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
    .onChange(of: scope) { resetSelection(results) }
    .onKeyPress(.downArrow) {
      move(1)
      return .handled
    }
    .onKeyPress(.upArrow) {
      move(-1)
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
  private func row(_ entry: PaletteEntry) -> some View {
    Button {
      activate(entry)
    } label: {
      result(entry)
    }
    .buttonStyle(.plain)
    .disabled(!entry.isEnabled)
    .listRowBackground(
      Rectangle().fill(ThemeColor.selection.opacity(selection == entry.id ? 1 : 0))
    )
    .accessibilityIdentifier("palette-result-\(entry.id)")
    .id(entry.id)
  }

  private func result(_ entry: PaletteEntry) -> some View {
    let text = PaletteResults.highlighted(entry, query: query, state: state, index: searchIndex)
    return HStack(spacing: Theme.Spacing.medium) {
      Image(systemName: entry.symbol).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        Text(text.title).font(Theme.Typography.label)
        if let breadcrumb = entry.breadcrumb { PaletteBreadcrumbLine(breadcrumb: breadcrumb) }
        Text(text.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
      Spacer()
      Text(entry.shortcut).font(.caption.monospaced()).foregroundStyle(.secondary)
    }
    .padding(.vertical, Theme.Spacing.small)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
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
    selection = results.first(where: \.isEnabled)?.id
  }

  private func move(_ offset: Int) {
    let enabled = results.filter(\.isEnabled)
    guard !enabled.isEmpty else {
      selection = nil
      return
    }
    let index = enabled.firstIndex { $0.id == selection } ?? (offset > 0 ? -1 : enabled.count)
    selection = enabled[min(max(index + offset, 0), enabled.count - 1)].id
  }

  private func activateSelection() {
    if let entry = results.first(where: { $0.id == selection }) { activate(entry) }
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
      selection = choices.first(where: requested.matches)?.id
    } else {
      selection = choices.first(where: \.isEnabled)?.id
    }
  }

  private func enter(_ destination: PaletteSessionPage) {
    parents.append(
      PaletteReturnPoint(
        page: page, query: query, selection: selection, matches: found, limit: searchLimit))
    page = destination
    query = ""
    found = PaletteSearchResults()
    searchLimit = PaletteResults.searchPageSize
    selection = results.first(where: \.isEnabled)?.id
    searchFocused = true
  }

  private func back() {
    guard let previous = parents.popLast() else { return }
    page = previous.page
    query = previous.query
    found = previous.matches
    searchLimit = previous.limit
    selection = previous.selection
    searchFocused = true
  }
}
