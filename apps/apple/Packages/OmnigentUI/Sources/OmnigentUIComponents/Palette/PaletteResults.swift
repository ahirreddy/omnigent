import Foundation

/// What the palette searches: everything, sessions by name (Option-Command-S), or servers.
nonisolated enum PaletteScope: String, CaseIterable, Identifiable, Sendable {
  case all = "All"
  case sessions = "Sessions"
  case servers = "Servers"

  var id: Self { self }
}

/// A titled group of palette results.
nonisolated struct PaletteSection: Hashable, Sendable, Identifiable {
  let title: String
  let entries: [PaletteEntry]

  var id: String { title }
}

/// The palette's result groups in the web's order: sessions (up to five recent ones before the
/// user types), then "In messages", then actions.
nonisolated enum PaletteResults {
  /// Recent sessions shown before typing, so the actions stay in view.
  static let idleSessionLimit = 5
  /// Server matches asked for at a time, of each kind; Show more asks for this many more.
  static let searchPageSize = 10

  /// The groups for a scope and query.
  /// - Parameters:
  ///   - scope: What is searched.
  ///   - query: The typed text.
  ///   - commands: The actions.
  ///   - state: Loaded sessions and servers.
  ///   - found: Server matches for the query.
  ///   - recent: Archive-inclusive recent sessions, when loaded.
  ///   - index: Folded fields reused while the palette is open.
  /// - Returns: Non-empty groups, in display order.
  static func sections(
    scope: PaletteScope, query: String, commands: [PaletteEntry], state: PaletteViewState,
    found: PaletteSearchResults, recent: PaletteSearchResults? = nil, index: QuickPickIndex? = nil
  ) -> [PaletteSection] {
    let typing = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if scope != .servers, state.quickPickAvailable, state.usesFuzzySearch,
      let lookup = PalettePullRequestLookup(query)
    {
      let rows = state.sessions.filter(lookup.matches)
      return rows.isEmpty ? [] : [PaletteSection(title: "Sessions", entries: rows)]
    }
    let sections: [PaletteSection]
    switch scope {
    case .servers:
      sections = [
        PaletteSection(
          title: "Servers",
          entries: search(state.servers, query: query, state: state, source: .server, index: index))
      ]
    case .sessions:
      sections = [
        PaletteSection(
          title: "Sessions",
          entries: sessionMatches(state, query, found, titlesOnly: true, index: index))
      ]
    case .all where !typing:
      sections = [
        PaletteSection(
          title: "Sessions",
          entries: Array((recent?.titles ?? state.sessions).prefix(idleSessionLimit))),
        PaletteSection(title: "Actions", entries: commands),
      ]
    case .all:
      let titles = sessionMatches(state, query, found, index: index)
      var shown = Set(titles.map(\.target))
      sections = [
        PaletteSection(title: "Sessions", entries: titles),
        PaletteSection(
          title: "In messages", entries: found.messages.filter { shown.insert($0.target).inserted }
        ),
        PaletteSection(
          title: "Actions",
          entries: search(commands, query: query, state: state, source: .command, index: index)),
      ]
    }
    return sections.filter { !$0.entries.isEmpty }
  }

  /// Loaded sessions that match, then the server's title matches not already listed.
  static func sessionMatches(
    _ state: PaletteViewState, _ query: String, _ found: PaletteSearchResults,
    titlesOnly: Bool = false, index: QuickPickIndex? = nil
  ) -> [PaletteEntry] {
    if state.quickPickAvailable, state.usesFuzzySearch, let lookup = PalettePullRequestLookup(query)
    {
      return state.sessions.filter(lookup.matches)
    }
    let local = search(
      state.sessions, query: query, state: state, source: .session, titlesOnly: titlesOnly,
      index: index)
    var shown = Set(local.map(\.target))
    return local + found.titles.filter { shown.insert($0.target).inserted }
  }

  static func search(
    _ entries: [PaletteEntry], query: String, state: PaletteViewState,
    source: QuickPickMatch.Source,
    titlesOnly: Bool = false, index: QuickPickIndex? = nil
  ) -> [PaletteEntry] {
    if state.quickPickAvailable && state.usesFuzzySearch {
      return QuickPickMatch(query, source: source, index: index).results(entries)
    }
    return PaletteSearch.results(
      entries, query: query, titlesOnly: titlesOnly, fuzzy: state.usesFuzzySearch)
  }
  static func highlighted(
    _ entry: PaletteEntry, query: String, state: PaletteViewState, index: QuickPickIndex
  ) -> (
    title: AttributedString, detail: AttributedString
  ) {
    guard state.quickPickAvailable && state.usesFuzzySearch else {
      return (PaletteSearch.highlighted(entry.title, query: query), AttributedString(entry.detail))
    }
    let source: QuickPickMatch.Source
    switch entry.target {
    case .session: source = .session
    case .server: source = .server
    default: source = .command
    }
    return QuickPickMatch(query, source: source, index: index).highlighted(entry)
  }

}
