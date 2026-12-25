import Foundation
import OmnigentCoreFFI

/// Breadcrumb showing the project and parent session of a nested palette row.
nonisolated public struct PaletteBreadcrumb: Hashable, Sendable {
  /// Project folder name, when filed.
  public var project: String?
  /// Title of the parent session.
  public var parent: String
  /// Creates a breadcrumb.
  public init(project: String? = nil, parent: String) {
    (self.project, self.parent) = (project, parent)
  }
  /// Returns a breadcrumb for a nested session, or `nil` for top-level sessions.
  public static func nested(
    _ session: SessionSummary, project: String?, loadedTitle: (String) -> String?
  ) -> Self? {
    guard let representative = session.nestedUnder else { return nil }
    return Self(
      project: project,
      parent: session.family?.representativeTitle ?? loadedTitle(representative) ?? "Session group")
  }
}
enum PaletteCatalog {
  private typealias K = AppShortcuts
  private static func item(
    _ id: String, _ title: String, _ detail: String, _ sym: String, _ sc: AppShortcut,
    on: Bool = true, _ kw: [String], _ target: PaletteTarget
  ) -> PaletteEntry {
    PaletteEntry(
      id: id, title: title, detail: detail, symbol: sym, shortcut: K.text(sc), isEnabled: on,
      keywords: kw, target: target)
  }
  private static func item(
    _ id: String, _ title: String, _ detail: String, _ sym: String, _ sc: AppShortcut,
    on: Bool = true, _ target: PaletteTarget
  ) -> PaletteEntry { item(id, title, detail, sym, sc, on: on, [], target) }
  private static func item(
    _ id: String, _ title: String, _ detail: String, _ sym: String, on: Bool = true,
    _ kw: [String], _ target: PaletteTarget
  ) -> PaletteEntry {
    PaletteEntry(
      id: id, title: title, detail: detail, symbol: sym, shortcut: "", isEnabled: on, keywords: kw,
      target: target)
  }
  private static func item(
    _ id: String, _ title: String, _ detail: String, _ sym: String, on: Bool = true,
    _ target: PaletteTarget
  ) -> PaletteEntry { item(id, title, detail, sym, on: on, [], target) }
  static func entries(state: PaletteViewState, commands: SessionCommandActions) -> [PaletteEntry] {
    let (scope, cur) = (state.scope, "Current session")
    var entries = [
      item(
        "new", "New chat", scope, "square.and.pencil", K.newSession,
        ["new session", "compose", "start"], .newSession),
      item(
        "inbox", "Go to Inbox", scope, "tray", ["notifications", "comments", "needs you"], .inbox),
    ]
    entries += pages(state)
    entries += [
      item(
        "settings", "Go to Settings", "Preferences and servers", "gearshape", K.settings,
        ["preferences", "configuration", "account"], .settings),
      item(
        "sidebar", "Toggle conversations sidebar", "Window", "sidebar.left", K.toggleSidebarAlias,
        ["sessions list", "left panel"], .toggleSidebar),
      item(
        "inspector", "Toggle workspace sidebar", cur, "sidebar.right", K.toggleInspector,
        on: commands.toggleInspector != nil, ["right panel", "files", "changes"], .toggleInspector),
      item("find", "Find a session by name", scope, "magnifyingglass", K.findSession, .findSession),
      item(
        "next", "Go to next session that needs you", scope, "hand.raised", on: state.hasNextRequest,
        ["request", "approval"], .nextRequest),
      item(
        "changes", "Open Changes", cur, "doc.text.magnifyingglass", on: commands.openChanges != nil,
        ["diff"], .changes),
      item(
        "composer", "Focus chat input", cur, "text.cursor", K.focusComposer,
        on: commands.focusComposer != nil, ["composer"], .composer),
      item(
        "terminal", "Toggle Chat / Terminal view", cur, "apple.terminal", K.toggleViewMode,
        on: commands.toggleViewMode != nil, .toggleTerminal),
      item(
        "search-settings", "Search settings\u{2026}", "Settings and keyboard shortcuts",
        "magnifyingglass", ["preferences", "find a setting", "shortcut"], .searchSettings),
      item("server", "Switch server", "Configured servers", "server.rack", .switchServer),
    ]
    return entries + quickPickEntries(state, commands) + state.sidebarViewCommands
  }
  private static func quickPickEntries(_ state: PaletteViewState, _ commands: SessionCommandActions)
    -> [PaletteEntry]
  {
    guard state.quickPickAvailable else { return [] }
    let on = state.usesFuzzySearch
    let feature = item(
      on ? "feature-flags" : "enable-quick-pick",
      on ? "Override UI feature flag…" : "Use QuickPick command palette", "This device", "flag",
      ["flags", "features", "overrides", "palette"], on ? .featureOverrides : .enableQuickPick)
    return on ? [feature] + FocusedPaletteCommand.entries(for: commands) : [feature]
  }
  private static func pages(_ state: PaletteViewState) -> [PaletteEntry] {
    let (scope, pr) = (state.scope, "Selected pull request")
    var pages: [PaletteEntry] = []
    if state.showsAutomations {
      pages.append(
        item(
          "automations", "Go to Automations", scope, "clock", ["scheduled", "recurring", "cron"],
          .automations))
    }
    if state.showsPullRequests {
      pages.append(
        item(
          "all-pull-requests", "Show all pull requests", "This session",
          TabKind.pullRequest.systemImage, .pullRequests))
    }
    pages += state.pullRequestCommands
    if state.canFinishReview {
      pages.append(item("finish-review", "Finish Review…", pr, "checkmark.bubble", .finishReview))
    }
    if state.canDiscardReview {
      pages.append(item("discard-review", "Discard Pending Review…", pr, "trash", .discardReview))
    }
    if state.showsWorkflows {
      pages.append(
        item(
          "workflows", "Go to Workflows", scope, "flowchart", ["plan", "steps", "routine"],
          .workflows))
    }
    if state.showsUsage { pages.append(item("usage", "Go to Usage", scope, "creditcard", .usage)) }
    return pages
  }
}
final class PaletteCursor {
  var (id, editedQuery): (String?, String?) = (nil, nil)
  func selectAfterEditing(_ query: String, in results: [PaletteEntry]) {
    guard editedQuery == query else { return }
    (editedQuery, id) = (nil, results.first(where: \.isEnabled)?.id)
  }
  func move(forward: Bool, in results: [PaletteEntry]) {
    let current = results.firstIndex { $0.id == id && $0.isEnabled }
    let next =
      forward
      ? results[(current.map { $0 + 1 } ?? results.startIndex)...].first(where: \.isEnabled)
      : results[..<(current ?? results.endIndex)].last(where: \.isEnabled)
    id = next?.id ?? current.map { results[$0].id }
  }
}
/// Linked pull request reference used for exact number and URL lookups in QuickPick.
nonisolated public struct PalettePullRequest: Hashable, Sendable {
  let number: UInt64
  let url: String
  let identity: String?
  /// Creates a pull request reference from its number, URL, and optional repository slug.
  public init(number: UInt64, url: String, repository: String? = nil) {
    (self.number, self.url, identity) = (
      number, url, repository.flatMap { $0.isEmpty ? nil : "\($0)#\(number)" }
    )
  }
}
nonisolated enum PalettePullRequestLookup: Equatable {
  case number(UInt64)
  case link(String)
  init?(_ query: String) {
    let value = query.trimmed
    if value.hasPrefix("#"), let number = UInt64(value.dropFirst()) {
      self = .number(number)
      return
    }
    guard let link = Self.key(value),
      link.range(
        of: #"/(pull|merge_requests|pullrequest|pull-requests)/[0-9]+(/|$)"#,
        options: .regularExpression) != nil
    else { return nil }
    self = .link(link)
  }
  func matches(_ entry: PaletteEntry) -> Bool {
    guard let request = entry.pullRequest else { return false }
    switch self {
    case .number(let number): return request.number == number
    case .link(let link):
      guard let stored = Self.key(request.url) else { return false }
      return link == stored || link.hasPrefix(stored + "/")
    }
  }
  private static func key(_ text: String) -> String? {
    guard var parts = URLComponents(string: text.lowercased()),
      ["https", "http"].contains(parts.scheme), parts.host != nil
    else { return nil }
    (parts.query, parts.fragment) = (nil, nil)
    return parts.string?.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
  }
}
struct PaletteResultList {
  let sections: [PaletteSection]
  let query: String
  let quickPick: Bool
  let selection: String?
  let status: PaletteSearchStatus?
  let highlighted: (PaletteEntry) -> (title: AttributedString, detail: AttributedString)
  let activate: (PaletteEntry) -> Void
}
nonisolated enum PaletteScope: String, CaseIterable, Identifiable, Sendable {
  case all = "All"
  case sessions = "Sessions"
  case servers = "Servers"
  var id: Self { self }
}
nonisolated struct PaletteSection: Hashable, Sendable, Identifiable {
  let title: String
  let entries: [PaletteEntry]
  var id: String { title }
}
nonisolated enum PaletteResults {
  static let (idleSessionLimit, searchPageSize) = (5, 10)
  static func sections(
    scope: PaletteScope, query: String, commands: [PaletteEntry], state: PaletteViewState,
    found: PaletteSearchResults, recent: PaletteSearchResults? = nil, index: QuickPickIndex? = nil
  ) -> [PaletteSection] {
    let typing = !query.trimmed.isEmpty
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
          title: "In messages", entries: found.messages.filter { shown.insert($0.target).inserted }),
        PaletteSection(
          title: "Actions",
          entries: search(commands, query: query, state: state, source: .command, index: index)),
      ]
    }
    return sections.filter { !$0.entries.isEmpty }
  }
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
    source: QuickPickMatch.Source, titlesOnly: Bool = false, index: QuickPickIndex? = nil
  ) -> [PaletteEntry] {
    if state.quickPickAvailable && state.usesFuzzySearch {
      return QuickPickMatch(query, source: source, index: index).results(entries)
    }
    return PaletteSearch.results(
      entries, query: query, titlesOnly: titlesOnly, fuzzy: state.usesFuzzySearch)
  }
  static func highlighted(
    _ entry: PaletteEntry, query: String, state: PaletteViewState, index: QuickPickIndex
  ) -> (title: AttributedString, detail: AttributedString) {
    guard state.quickPickAvailable && state.usesFuzzySearch else {
      return (PaletteSearch.highlighted(entry.title, query: query), AttributedString(entry.detail))
    }
    let source: QuickPickMatch.Source =
      switch entry.target {
      case .session: .session
      case .server: .server
      default: .command
      }
    return QuickPickMatch(query, source: source, index: index).highlighted(entry)
  }
}
nonisolated enum PaletteSearch {
  static func results(
    _ entries: [PaletteEntry], query: String, titlesOnly: Bool = false, fuzzy: Bool = true
  ) -> [PaletteEntry] {
    let query = normalize(query.trimmed)
    guard !query.isEmpty else { return entries }
    let matches: [(score: Int, index: Int, entry: PaletteEntry)] = entries.enumerated().compactMap {
      index, entry in
      let text =
        titlesOnly
        ? entry.title : ([entry.title, entry.detail] + entry.keywords).joined(separator: " ")
      return score(query, in: normalize(text), fuzzy: fuzzy).map { ($0, index, entry) }
    }
    return matches.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.map(
      \.entry)
  }
  static func highlighted(_ title: String, query: String) -> AttributedString {
    var text = AttributedString(title)
    let needle = query.trimmed
    guard !needle.isEmpty,
      let range = title.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]),
      let attributed = Range(range, in: text)
    else { return text }
    text[attributed].inlinePresentationIntent = .stronglyEmphasized
    return text
  }
  private static func normalize(_ text: String) -> String {
    text.folding(
      options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
  }
  private static func score(_ query: String, in text: String, fuzzy: Bool) -> Int? {
    if text.hasPrefix(query) { return 10_000 - text.count }
    if text.contains(query) { return 5_000 - text.count }
    guard fuzzy else { return nil }
    let characters = Array(text)
    var (cursor, score, previous) = (0, 0, -2)
    for character in query where !character.isWhitespace {
      guard let index = characters[cursor...].firstIndex(of: character) else { return nil }
      score +=
        (index == previous + 1 ? 20 : 1)
        + (index == 0 || characters[index - 1].isWhitespace ? 10 : 0) - (index - cursor)
      (previous, cursor) = (index, index + 1)
    }
    return score
  }
}
nonisolated struct PaletteSearchRequest: Hashable {
  let query: String
  let limit: Int
  let attempt: Int
}
struct PaletteSearchStatus {
  enum Content: Equatable {
    case searching
    case failure(String)
    case more
    var message: String? {
      switch self {
      case .searching: String(localized: "Searching…")
      case .failure: String(localized: "Couldn’t load sessions.")
      case .more: nil
      }
    }
    var failure: String? { if case .failure(let detail) = self { detail } else { nil } }
    var button: (title: String, identifier: String)? {
      switch self {
      case .searching: nil
      case .failure: (String(localized: "Retry"), "palette-search-retry")
      case .more: (String(localized: "Show more"), "palette-show-more")
      }
    }
  }
  let content: Content
  var action: (@MainActor () -> Void)?
}
nonisolated struct PaletteSessionVerb: Hashable {
  let id: String
  let label: String
  let symbol: String
  var includesArchived: Bool { id == "unarchive" || id == "delete" }
  var question: String {
    label.replacingOccurrences(of: "a session", with: "which session", options: .caseInsensitive)
      + "?"
  }
  var entry: PaletteEntry {
    PaletteEntry(
      id: "pick-\(id)", title: "\(label)…", detail: "Any session", symbol: symbol,
      keywords: ["other session", "sidebar"], target: .pickSession(id))
  }
  private static func v(_ id: String, _ label: String, _ symbol: String) -> Self {
    Self(id: id, label: label, symbol: symbol)
  }
  static let all = [
    v("add-sibling", "Add a nested agent to a session", "plus.square.on.square"),
    v("pin", "Pin a session", "pin"), v("unpin", "Unpin a session", "pin.slash"),
    v("share", "Share a session", "person.badge.plus"),
    v("fork", "Fork a session", "arrow.triangle.branch"), v("rename", "Rename a session", "pencil"),
    v("mark-unread", "Mark a session as unread", "envelope.badge"),
    v("mark-read", "Mark a session as read", "envelope.open"),
    v("create-automation", "Create an automation from a session", "clock.arrow.circlepath"),
    v("move-to-project", "Add a session to a project", "folder"),
    v("move-to-nest", "Move a session to a nest", "square.on.square"),
    v("stop", "Stop a session", "stop.circle"), v("archive", "Archive a session", "archivebox"),
    v("unarchive", "Unarchive a session", "tray.and.arrow.up"),
    v("delete", "Delete a session", "trash"),
    v("leave", "Leave a session", "rectangle.portrait.and.arrow.right"),
  ]
  func matches(_ entry: PaletteEntry) -> Bool {
    guard case .sessionCommand(_, _, let action) = entry.target else { return false }
    return action == id || action.hasPrefix(id + ":")
  }
}
nonisolated enum PaletteSessionPage: Hashable {
  case root
  case picker(PaletteSessionVerb)
  case actions(id: String, title: String, verb: PaletteSessionVerb?)
}
nonisolated struct PaletteReturnPoint {
  let page: PaletteSessionPage
  let query: String
  let selection: String?
  let matches: PaletteSearchResults
  let limit: Int
}
@MainActor struct FocusedPaletteCommand {
  let id: String
  let title: String
  let symbol: String
  let shortcut: AppShortcut?
  let action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>
  private init(
    _ id: String, _ title: String, _ symbol: String, _ shortcut: AppShortcut?,
    _ action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>
  ) {
    (self.id, self.title, self.symbol, self.shortcut, self.action) = (
      id, title, symbol, shortcut, action
    )
  }
  private typealias K = AppShortcuts
  private static let commands: [Self] = [
    Self("rename", "Rename session…", "pencil", K.renameSession, \.rename),
    Self(
      "toggleUnread", "Mark session read or unread", "envelope.badge", K.toggleUnread,
      \.toggleUnread), Self("togglePin", "Pin or unpin session", "pin", K.togglePin, \.togglePin),
    Self("fork", "Fork session…", "arrow.triangle.branch", K.forkSession, \.fork),
    Self("archive", "Archive session", "archivebox", K.archiveSession, \.archive),
    Self(
      "addNestedAgent", "Add nested agent…", "person.badge.plus", K.addNestedAgent, \.addNestedAgent
    ), Self("send", "Send message", "paperplane", K.send, \.send),
    Self("interrupt", "Stop current turn", "stop.circle", K.stopAgent, \.interrupt),
    Self(
      "jumpToLatest", "Jump to latest message", "arrow.down.to.line", K.jumpToLatest, \.jumpToLatest
    ), Self("chooseModel", "Choose model…", "cpu", K.chooseModel, \.chooseModel),
    Self("cycleModel", "Next model", "cpu", K.cycleModel, \.cycleModel),
    Self(
      "cycleEffort", "Next reasoning effort", "gauge.with.dots.needle.50percent", K.cycleEffort,
      \.cycleEffort),
    Self("previousSession", "Previous session", "chevron.up", K.previousSession, \.previousSession),
    Self("nextSession", "Next session", "chevron.down", K.nextSession, \.nextSession),
    Self(
      "splitTerminalRight", "Split terminal right", "rectangle.split.2x1", K.splitTerminalRight,
      \.splitTerminalRight),
    Self(
      "splitTerminalDown", "Split terminal down", "rectangle.split.1x2", K.splitTerminalDown,
      \.splitTerminalDown),
    Self(
      "previousTerminalPane", "Previous terminal pane", "arrow.left.square", K.previousPane,
      \.previousTerminalPane),
    Self(
      "nextTerminalPane", "Next terminal pane", "arrow.right.square", K.nextPane, \.nextTerminalPane
    ),
    Self("closeTerminalPane", "Close terminal pane…", "xmark.rectangle", nil, \.closeTerminalPane),
  ]
  static func entries(for actions: SessionCommandActions) -> [PaletteEntry] {
    commands.compactMap { command in
      guard actions[keyPath: command.action] != nil else { return nil }
      return PaletteEntry(
        id: "focused-\(command.id)", title: command.title, detail: "Current session",
        symbol: command.symbol, shortcut: command.shortcut.map(AppShortcuts.text) ?? "",
        target: .focusedCommand(command.id))
    }
  }
  static func perform(_ id: String, in actions: SessionCommandActions) {
    commands.first(where: { $0.id == id }).flatMap { actions[keyPath: $0.action] }?()
  }
}
nonisolated struct QuickPickField {
  enum Role { case title, detail, alias }
  enum Strategy { case contiguous, fuzzy, words }
  enum Quality: Int, Comparable {
    case exact, prefix, wordStart, interior, subsequence
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }
  struct Hit {
    let kind: Quality
    let penalty: Double
    let offsets: [Int]
  }
  let characters: [Character]
  let weight: Int
  let role: Role
  let strategy: Strategy
  init(_ text: String, weight: Int, role: Role = .alias, strategy: Strategy) {
    (characters, self.weight, self.role, self.strategy) = (Self.fold(text), weight, role, strategy)
  }
  static func fold(_ value: String) -> [Character] {
    Array(
      value.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        .lowercased().replacingOccurrences(of: "ς", with: "σ"))
  }
  private func startsWord(at index: Int) -> Bool {
    index == 0 || !(characters[index - 1].isLetter || characters[index - 1].isNumber)
  }
  func match(_ token: [Character], contiguousOnly: Bool = false) -> Hit? {
    guard !token.isEmpty, token.count <= characters.count else { return nil }
    if let hit = substring(token) { return hit }
    guard !contiguousOnly else { return nil }
    switch strategy {
    case .contiguous: return nil
    case .fuzzy: return fuzzy(token)
    case .words: return wordPieces(token)
    }
  }
  private func substring(_ token: [Character]) -> Hit? {
    var interior: Hit?
    for start in 0...(characters.count - token.count) where characters[start] == token[0] {
      let range = start..<(start + token.count)
      guard characters[range].elementsEqual(token) else { continue }
      let kind: Quality =
        start == 0
        ? (token.count == characters.count ? .exact : .prefix)
        : (startsWord(at: start) ? .wordStart : .interior)
      let hit = Hit(
        kind: kind, penalty: Double(start + characters.count - token.count), offsets: Array(range))
      if kind != .interior { return hit }
      if interior == nil { interior = hit }
    }
    return interior
  }
  private func fuzzy(_ token: [Character]) -> Hit? {
    let filename = characters.lastIndex(where: { $0 == "/" || $0 == "\\" }).map { $0 + 1 } ?? 0
    if filename < characters.count, let hit = fuzzy(token, in: filename..<characters.count) {
      let length = Double(characters.count - filename)
      return Hit(
        kind: .subsequence, penalty: hit.penalty * (2 - Double(token.count) / length) / 2,
        offsets: hit.offsets)
    }
    guard filename > 0, let hit = fuzzy(token, in: characters.indices) else { return nil }
    return Hit(kind: .subsequence, penalty: hit.penalty * 10, offsets: hit.offsets)
  }
  private func fuzzy(_ token: [Character], in range: Range<Int>) -> Hit? {
    let starts = range.filter { characters[$0] == token[0] }
    let count = min(starts.count, 16)
    var best: Hit?
    for rank in 0..<count {
      let start = starts[rank * (starts.count - 1) / max(count - 1, 1)]
      if let hit = scan(token, from: start, to: range.upperBound),
        hit.penalty < (best?.penalty ?? .infinity)
      {
        best = hit
      }
    }
    return best
  }
  private func scan(_ token: [Character], from start: Int, to end: Int) -> Hit? {
    var (previous, sequential, penalty, offsets) = (
      start, false, startsWord(at: start) ? 1 : 3, [start]
    )
    for character in token.dropFirst() {
      guard let next = characters[(previous + 1)..<end].firstIndex(of: character) else {
        return nil
      }
      if next == previous + 1 {
        if !sequential { penalty += 1 }
        sequential = true
      } else {
        penalty += next - previous + (startsWord(at: next) ? 0 : 2)
        sequential = false
      }
      previous = next
      offsets.append(next)
    }
    return Hit(kind: .subsequence, penalty: Double(penalty), offsets: offsets)
  }
  private func wordPieces(_ token: [Character]) -> Hit? {
    let words = characters.indices.split { !characters[$0].isLetter && !characters[$0].isNumber }
    var matches: [Int: Hit] = [0: Hit(kind: .subsequence, penalty: 0, offsets: [])]
    for word in words {
      guard let start = word.first, let end = word.last else { continue }
      var next = matches.mapValues {
        Hit(kind: .subsequence, penalty: $0.penalty + 1, offsets: $0.offsets)
      }
      if let complete = matches[token.count] { next[token.count] = complete }
      for (progress, match) in matches.sorted(by: { $0.key < $1.key })
      where progress < token.count && token[progress] == characters[start] {
        var (offsets, position, consumed, penalty) = (
          match.offsets, start, progress, match.penalty + 1
        )
        while consumed < token.count {
          offsets.append(position)
          consumed += 1
          if penalty < (next[consumed]?.penalty ?? .infinity) {
            next[consumed] = Hit(kind: .subsequence, penalty: penalty, offsets: offsets)
          }
          guard consumed < token.count, position < end,
            let following = characters[(position + 1)...end].firstIndex(of: token[consumed])
          else { break }
          penalty += Double(following - position - 1)
          position = following
        }
      }
      matches = next
    }
    return matches[token.count]
  }
}
nonisolated final class QuickPickIndex {
  private struct Key: Hashable {
    let source: QuickPickMatch.Source
    let entry: PaletteEntry
  }
  private var records = BoundedCache<Key, [QuickPickField]>(limit: 4_096)
  func fields(
    for entry: PaletteEntry, source: QuickPickMatch.Source,
    build: (PaletteEntry) -> [QuickPickField]
  ) -> [QuickPickField] { records.value(for: Key(source: source, entry: entry)) { build(entry) } }
}
nonisolated struct QuickPickMatch {
  typealias Field = QuickPickField
  enum Source: String { case session, command, server }
  enum Tier: Int, Comparable {
    case exactLabel, labelWord, labelSubstring, otherField, abbreviation
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  }
  private struct Result {
    let rank: Rank
    let index: Int
    let entry: PaletteEntry
  }
  struct Rank: Comparable {
    var tier = Tier.exactLabel
    var phrase = false
    var worst = Field.Quality.exact
    var total = 0
    var penalty: Double = 0
    var weight = 0
    var titleOffsets = Set<Int>()
    var detailOffsets = Set<Int>()
    static func < (lhs: Self, rhs: Self) -> Bool {
      if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
      if lhs.phrase != rhs.phrase { return lhs.phrase }
      if lhs.phrase, lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
      return (lhs.worst, lhs.total, lhs.penalty, -lhs.weight) < (
        rhs.worst, rhs.total, rhs.penalty, -rhs.weight
      )
    }
    static func == (lhs: Self, rhs: Self) -> Bool { !(lhs < rhs || rhs < lhs) }
    mutating func add(_ hit: Field.Hit, field: Field) {
      worst = max(worst, hit.kind)
      total += hit.kind.rawValue
      weight += field.weight
      penalty += hit.penalty
      switch field.role {
      case .title: titleOffsets.formUnion(hit.offsets)
      case .detail: detailOffsets.formUnion(hit.offsets)
      case .alias: break
      }
    }
  }
  let tokens: [[Character]]
  let phrase: [Character]
  let source: Source
  let index: QuickPickIndex?
  init(_ query: String, source: Source, index: QuickPickIndex? = nil) {
    (self.index, self.source) = (index, source)
    let value = source == .session ? query : Self.withoutEllipsis(query)
    let parsed: [[Character]] = value.split(whereSeparator: \.isWhitespace).map { word in
      let digits = word.dropFirst()
      let numbered =
        word.first == "#" && !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
      return Field.fold(String(numbered ? digits : word))
    }
    tokens = parsed
    phrase = parsed.count > 1 ? Array(parsed.joined(separator: [" "])) : []
  }
  private static func withoutEllipsis(_ text: String) -> String {
    let trimmed = text.trimmed
    let suffix = trimmed.hasSuffix("…") ? 1 : trimmed.hasSuffix("...") ? 3 : 0
    let value = trimmed.dropLast(suffix).trimmed
    return value.isEmpty ? trimmed : value
  }
  func results(_ entries: [PaletteEntry]) -> [PaletteEntry] {
    guard !tokens.isEmpty else { return entries }
    let ranked: [Result] = entries.enumerated().compactMap { index, entry in
      match(entry).map { Result(rank: $0, index: index, entry: entry) }
    }
    let sorted = ranked.sorted { $0.rank == $1.rank ? $0.index < $1.index : $0.rank < $1.rank }
    return sorted.map(\.entry)
  }
  func match(_ entry: PaletteEntry) -> Rank? {
    guard !tokens.isEmpty else { return nil }
    let fields = index?.fields(for: entry, source: source, build: prepare) ?? prepare(entry)
    if source == .session { return candidate(fields) }
    if let label = fields.first, var rank = candidate([label], contiguous: true) {
      rank.tier =
        rank.worst == .exact && (tokens.count == 1 || rank.phrase)
        ? .exactLabel : (rank.worst <= .wordStart ? .labelWord : .labelSubstring)
      return rank
    }
    if var rank = candidate(fields, contiguous: true) {
      rank.tier = .otherField
      return rank
    }
    guard var rank = candidate(fields) else { return nil }
    rank.tier = .abbreviation
    return rank
  }
  private func prepare(_ entry: PaletteEntry) -> [Field] {
    if source == .session, case .session(let id) = entry.target {
      var fields = [
        Field(entry.title, weight: 30, role: .title, strategy: .fuzzy),
        Field(id, weight: 10, strategy: .contiguous),
      ]
      if let identity = entry.pullRequest?.identity {
        fields.append(Field(identity, weight: 10, strategy: .contiguous))
      }
      for keyword in entry.keywords where keyword != id && !keyword.isEmpty {
        fields.append(Field(keyword, weight: 10, strategy: .fuzzy))
      }
      return fields
    }
    let strategy: Field.Strategy = source == .command ? .words : .fuzzy
    var fields = [
      Field(Self.withoutEllipsis(entry.title), weight: 30, role: .title, strategy: strategy)
    ]
    if !entry.detail.isEmpty {
      fields.append(Field(entry.detail, weight: 20, role: .detail, strategy: strategy))
    }
    for keyword in entry.keywords { fields.append(Field(keyword, weight: 10, strategy: strategy)) }
    return fields
  }
  private func candidate(_ fields: [Field], contiguous: Bool = false) -> Rank? {
    if !phrase.isEmpty {
      let best = fields.compactMap { field -> Rank? in
        guard let hit = field.match(phrase, contiguousOnly: true) else { return nil }
        var rank = Rank(phrase: true)
        rank.add(hit, field: field)
        rank.titleOffsets = rank.titleOffsets.filter { !field.characters[$0].isWhitespace }
        rank.detailOffsets = rank.detailOffsets.filter { !field.characters[$0].isWhitespace }
        return rank
      }.min()
      if let best { return best }
    }
    var rank = Rank()
    for token in tokens {
      let hits = fields.compactMap { field in
        field.match(token, contiguousOnly: contiguous).map { (hit: $0, field: field) }
      }
      guard
        let best = hits.min(by: {
          ($0.hit.kind, $0.hit.penalty, -$0.field.weight) < (
            $1.hit.kind, $1.hit.penalty, -$1.field.weight
          )
        })
      else { return nil }
      rank.add(best.hit, field: best.field)
    }
    return rank
  }
  func highlighted(_ entry: PaletteEntry) -> (title: AttributedString, detail: AttributedString) {
    let rank = match(entry)
    return (
      emphasize(entry.title, at: rank?.titleOffsets ?? []),
      emphasize(entry.detail, at: rank?.detailOffsets ?? [])
    )
  }
  private func emphasize(_ value: String, at offsets: Set<Int>) -> AttributedString {
    var text = AttributedString(value)
    guard !offsets.isEmpty else { return text }
    let indices = Array(value.indices)
    for offset in offsets where indices.indices.contains(offset) {
      let index = indices[offset]
      if let range = Range(index..<value.index(after: index), in: text) {
        text[range].inlinePresentationIntent = .stronglyEmphasized
      }
    }
    return text
  }
}
