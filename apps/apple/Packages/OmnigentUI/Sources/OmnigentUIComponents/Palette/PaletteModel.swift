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
    self.project = project
    self.parent = parent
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
  private static let searchSettings = PaletteEntry(
    id: "search-settings", title: "Search settings\u{2026}",
    detail: "Settings and keyboard shortcuts", symbol: "magnifyingglass",
    keywords: ["preferences", "find a setting", "shortcut"], target: .searchSettings)

  static func entries(state: PaletteViewState, commands: SessionCommandActions) -> [PaletteEntry] {
    var entries = [
      PaletteEntry(
        id: "new", title: "New chat", detail: state.scope, symbol: "square.and.pencil",
        shortcut: AppShortcuts.text(AppShortcuts.newSession),
        keywords: ["new session", "compose", "start"], target: .newSession),
      PaletteEntry(
        id: "inbox", title: "Go to Inbox", detail: state.scope, symbol: "tray",
        keywords: ["notifications", "comments", "needs you"], target: .inbox),
      PaletteEntry(
        id: "settings", title: "Go to Settings", detail: "Preferences and servers",
        symbol: "gearshape", shortcut: AppShortcuts.text(AppShortcuts.settings),
        keywords: ["preferences", "configuration", "account"], target: .settings),
      PaletteEntry(
        id: "sidebar", title: "Toggle conversations sidebar", detail: "Window",
        symbol: "sidebar.left", shortcut: AppShortcuts.text(AppShortcuts.toggleSidebarAlias),
        keywords: ["sessions list", "left panel"], target: .toggleSidebar),
      PaletteEntry(
        id: "inspector", title: "Toggle workspace sidebar", detail: "Current session",
        symbol: "sidebar.right", shortcut: AppShortcuts.text(AppShortcuts.toggleInspector),
        isEnabled: commands.toggleInspector != nil, keywords: ["right panel", "files", "changes"],
        target: .toggleInspector),
      PaletteEntry(
        id: "find", title: "Find a session by name", detail: state.scope, symbol: "magnifyingglass",
        shortcut: AppShortcuts.text(AppShortcuts.findSession), target: .findSession),
      PaletteEntry(
        id: "next", title: "Go to next session that needs you", detail: state.scope,
        symbol: "hand.raised", isEnabled: state.hasNextRequest, keywords: ["request", "approval"],
        target: .nextRequest),
      PaletteEntry(
        id: "changes", title: "Open Changes", detail: "Current session",
        symbol: "doc.text.magnifyingglass", isEnabled: commands.openChanges != nil,
        keywords: ["diff"], target: .changes),
      PaletteEntry(
        id: "composer", title: "Focus chat input", detail: "Current session", symbol: "text.cursor",
        shortcut: AppShortcuts.text(AppShortcuts.focusComposer),
        isEnabled: commands.focusComposer != nil, keywords: ["composer"], target: .composer),
      PaletteEntry(
        id: "terminal", title: "Toggle Chat / Terminal view", detail: "Current session",
        symbol: "apple.terminal", shortcut: AppShortcuts.text(AppShortcuts.toggleViewMode),
        isEnabled: commands.toggleViewMode != nil, target: .toggleTerminal),
      searchSettings,
      PaletteEntry(
        id: "server", title: "Switch server", detail: "Configured servers", symbol: "server.rack",
        target: .switchServer),
    ]
    let inbox = (entries.firstIndex { $0.id == "inbox" } ?? entries.count - 1) + 1
    entries.insert(contentsOf: pages(state), at: inbox)
    return entries + quickPickEntries(state, commands) + state.sidebarViewCommands
  }

  private static func quickPickEntries(_ state: PaletteViewState, _ commands: SessionCommandActions)
    -> [PaletteEntry]
  {
    guard state.quickPickAvailable else { return [] }
    let enabled = state.usesFuzzySearch
    let feature = PaletteEntry(
      id: enabled ? "feature-flags" : "enable-quick-pick",
      title: enabled ? "Override UI feature flag…" : "Use QuickPick command palette",
      detail: "This device", symbol: "flag",
      keywords: ["flags", "features", "overrides", "palette"],
      target: enabled ? .featureOverrides : .enableQuickPick)
    return enabled ? [feature] + FocusedPaletteCommand.entries(for: commands) : [feature]
  }

  private static func pages(_ state: PaletteViewState) -> [PaletteEntry] {
    var pages: [PaletteEntry] = []
    if state.showsAutomations {
      pages.append(
        PaletteEntry(
          id: "automations", title: "Go to Automations", detail: state.scope, symbol: "clock",
          keywords: ["scheduled", "recurring", "cron"], target: .automations))
    }
    if state.showsPullRequests {
      pages.append(
        PaletteEntry(
          id: "all-pull-requests", title: "Show all pull requests", detail: "This session",
          symbol: TabKind.pullRequest.systemImage, target: .pullRequests))
    }
    pages.append(contentsOf: state.pullRequestCommands)
    if state.canFinishReview {
      pages.append(
        PaletteEntry(
          id: "finish-review", title: "Finish Review…", detail: "Selected pull request",
          symbol: "checkmark.bubble", target: .finishReview))
    }
    if state.canDiscardReview {
      pages.append(
        PaletteEntry(
          id: "discard-review", title: "Discard Pending Review…", detail: "Selected pull request",
          symbol: "trash", target: .discardReview))
    }
    if state.showsWorkflows {
      pages.append(
        PaletteEntry(
          id: "workflows", title: "Go to Workflows", detail: state.scope, symbol: "flowchart",
          keywords: ["plan", "steps", "routine"], target: .workflows))
    }
    if state.showsUsage {
      pages.append(
        PaletteEntry(
          id: "usage", title: "Go to Usage", detail: state.scope, symbol: "creditcard",
          target: .usage))
    }
    return pages
  }
}

final class PaletteCursor {
  var id: String?
  var editedQuery: String?

  func selectAfterEditing(_ query: String, in results: [PaletteEntry]) {
    guard editedQuery == query else { return }
    editedQuery = nil
    id = results.first(where: \.isEnabled)?.id
  }

  func move(forward: Bool, in results: [PaletteEntry]) {
    let current = results.firstIndex { $0.id == id && $0.isEnabled }
    let next: PaletteEntry? =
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
    identity = repository.flatMap { $0.isEmpty ? nil : $0 }.map { "\($0)#\(number)" }
    self.number = number
    self.url = url
  }
}

nonisolated enum PalettePullRequestLookup: Equatable {
  case number(UInt64)
  case link(String)

  init?(_ query: String) {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
    parts.query = nil
    parts.fragment = nil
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
  static let idleSessionLimit = 5
  static let searchPageSize = 10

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
  private struct Match {
    let score: Int
    let index: Int
    let entry: PaletteEntry
  }

  static func results(
    _ entries: [PaletteEntry], query: String, titlesOnly: Bool = false, fuzzy: Bool = true
  ) -> [PaletteEntry] {
    let query = normalize(query.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !query.isEmpty else { return entries }
    return entries.enumerated().compactMap { index, entry -> Match? in
      let text =
        titlesOnly
        ? entry.title : ([entry.title, entry.detail] + entry.keywords).joined(separator: " ")
      return score(query, in: normalize(text), fuzzy: fuzzy).map {
        Match(score: $0, index: index, entry: entry)
      }
    }.sorted { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }.map(\.entry)
  }

  static func highlighted(_ title: String, query: String) -> AttributedString {
    var text = AttributedString(title)
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
    var cursor = 0
    var score = 0
    var previous = -2
    for character in query where !character.isWhitespace {
      guard let index = characters[cursor...].firstIndex(of: character) else { return nil }
      score +=
        (index == previous + 1 ? 20 : 1)
        + (index == 0 || characters[index - 1].isWhitespace ? 10 : 0) - (index - cursor)
      previous = index
      cursor = index + 1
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

  static let all = [
    Self(
      id: "add-sibling", label: "Add a nested agent to a session", symbol: "plus.square.on.square"),
    Self(id: "pin", label: "Pin a session", symbol: "pin"),
    Self(id: "unpin", label: "Unpin a session", symbol: "pin.slash"),
    Self(id: "share", label: "Share a session", symbol: "person.badge.plus"),
    Self(id: "fork", label: "Fork a session", symbol: "arrow.triangle.branch"),
    Self(id: "rename", label: "Rename a session", symbol: "pencil"),
    Self(id: "mark-unread", label: "Mark a session as unread", symbol: "envelope.badge"),
    Self(id: "mark-read", label: "Mark a session as read", symbol: "envelope.open"),
    Self(
      id: "create-automation", label: "Create an automation from a session",
      symbol: "clock.arrow.circlepath"),
    Self(id: "move-to-project", label: "Add a session to a project", symbol: "folder"),
    Self(id: "move-to-nest", label: "Move a session to a nest", symbol: "square.on.square"),
    Self(id: "stop", label: "Stop a session", symbol: "stop.circle"),
    Self(id: "archive", label: "Archive a session", symbol: "archivebox"),
    Self(id: "unarchive", label: "Unarchive a session", symbol: "tray.and.arrow.up"),
    Self(id: "delete", label: "Delete a session", symbol: "trash"),
    Self(id: "leave", label: "Leave a session", symbol: "rectangle.portrait.and.arrow.right"),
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

@MainActor
struct FocusedPaletteCommand {
  let id: String
  let title: String
  let symbol: String
  let shortcut: AppShortcut?
  let action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>

  private init(
    _ id: String, _ title: String, _ symbol: String, _ shortcut: AppShortcut?,
    _ action: KeyPath<SessionCommandActions, (@MainActor () -> Void)?>
  ) {
    self.id = id
    self.title = title
    self.symbol = symbol
    self.shortcut = shortcut
    self.action = action
  }

  private static let commands: [Self] = [
    Self("rename", "Rename session…", "pencil", AppShortcuts.renameSession, \.rename),
    Self(
      "toggleUnread", "Mark session read or unread", "envelope.badge", AppShortcuts.toggleUnread,
      \.toggleUnread),
    Self("togglePin", "Pin or unpin session", "pin", AppShortcuts.togglePin, \.togglePin),
    Self("fork", "Fork session…", "arrow.triangle.branch", AppShortcuts.forkSession, \.fork),
    Self("archive", "Archive session", "archivebox", AppShortcuts.archiveSession, \.archive),
    Self(
      "addNestedAgent", "Add nested agent…", "person.badge.plus", AppShortcuts.addNestedAgent,
      \.addNestedAgent),
    Self("send", "Send message", "paperplane", AppShortcuts.send, \.send),
    Self("interrupt", "Stop current turn", "stop.circle", AppShortcuts.stopAgent, \.interrupt),
    Self(
      "jumpToLatest", "Jump to latest message", "arrow.down.to.line", AppShortcuts.jumpToLatest,
      \.jumpToLatest),
    Self("chooseModel", "Choose model…", "cpu", AppShortcuts.chooseModel, \.chooseModel),
    Self("cycleModel", "Next model", "cpu", AppShortcuts.cycleModel, \.cycleModel),
    Self(
      "cycleEffort", "Next reasoning effort", "gauge.with.dots.needle.50percent",
      AppShortcuts.cycleEffort, \.cycleEffort),
    Self(
      "previousSession", "Previous session", "chevron.up", AppShortcuts.previousSession,
      \.previousSession),
    Self("nextSession", "Next session", "chevron.down", AppShortcuts.nextSession, \.nextSession),
    Self(
      "splitTerminalRight", "Split terminal right", "rectangle.split.2x1",
      AppShortcuts.splitTerminalRight, \.splitTerminalRight),
    Self(
      "splitTerminalDown", "Split terminal down", "rectangle.split.1x2",
      AppShortcuts.splitTerminalDown, \.splitTerminalDown),
    Self(
      "previousTerminalPane", "Previous terminal pane", "arrow.left.square",
      AppShortcuts.previousPane, \.previousTerminalPane),
    Self(
      "nextTerminalPane", "Next terminal pane", "arrow.right.square", AppShortcuts.nextPane,
      \.nextTerminalPane),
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
