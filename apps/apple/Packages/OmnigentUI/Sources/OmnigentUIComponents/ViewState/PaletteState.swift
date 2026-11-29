public import Foundation

/// A destination or action offered by the command palette.
nonisolated public enum PaletteTarget: Hashable, Sendable {
  /// Run an action captured from the focused conversation.
  case focusedCommand(String)
  /// Run an action from the same mounted page or sidebar that offered it.
  case pageCommand(source: UUID, id: String)
  /// The current session’s linked pull requests.
  case pullRequests
  /// Open recent sessions, holding the given direction or choosing explicitly with a click or Return.
  case recentSessions(holdingDirection: Int?)
  /// Choose a session for a named action.
  case pickSession(String)
  /// Run an action on the session highlighted in search.
  case sessionCommand(source: UUID, session: String, id: String)
  /// Finish or discard the pending review in the selected tab.
  case finishReview, discardReview
  /// Change the selected pull request’s stack comparison base.
  case pullRequestCommand(String)
  /// Manage a saved sidebar view.
  case sidebarView(SidebarViewCommand)
  /// Configure device-local UI features advertised by this server.
  case featureOverrides
  /// Enable the advertised QuickPick palette on this device.
  case enableQuickPick
  /// Search only sessions, by name.
  case findSession
  /// Start a session.
  case newSession
  /// Move to the next waiting session.
  case nextRequest
  /// Show the selected session's Changes tab.
  case changes
  /// Search configured servers.
  case switchServer
  /// Focus the selected session's draft.
  case composer
  /// Switch chat and terminal.
  case toggleTerminal
  /// Open triage.
  case inbox
  /// Open Automations.
  case automations
  /// Open Workflows.
  case workflows
  /// Open Usage.
  case usage
  /// Open Settings.
  case settings
  /// Open Settings with the keyboard in its search field.
  case searchSettings
  /// Show or hide the sessions sidebar.
  case toggleSidebar
  /// Show or hide the selected session's right panel.
  case toggleInspector
  /// Open a particular session.
  case session(String)
  /// Connect to a configured server.
  case server(String)
}

/// A palette action for this account’s saved views.
nonisolated public enum SidebarViewCommand: Hashable, Sendable {
  /// Name the current display settings.
  case save
  /// Apply a saved view by identifier.
  case apply(String)
  /// Delete a saved view by identifier.
  case delete(String)
}

/// One searchable palette result.
nonisolated public struct PaletteEntry: Hashable, Sendable, Identifiable {
  /// Stable result identity.
  public var id: String
  /// Visible action or session name.
  public var title: String
  /// Scope, execution context or status preview.
  public var detail: String
  /// SF Symbol for the result.
  public var symbol: String
  /// Keyboard equivalent, when one exists.
  public var shortcut: String
  /// Whether the action is available in the current scope.
  public var isEnabled: Bool
  /// Other words that find it, unseen (an action's other names).
  public var keywords: [String]
  /// Destination to execute.
  public var target: PaletteTarget
  /// The pull request linked to this session.
  public var pullRequest: PalettePullRequest?
  /// The session is archived.
  public var archivedSession = false
  /// Where a nested session sits, shown under its title.
  public var breadcrumb: PaletteBreadcrumb?

  /// Creates a palette entry.
  public init(
    id: String, title: String, detail: String = "", symbol: String,
    shortcut: String = "", isEnabled: Bool = true, keywords: [String] = [],
    target: PaletteTarget, breadcrumb: PaletteBreadcrumb? = nil
  ) {
    self.id = id
    self.title = title
    self.detail = detail
    self.symbol = symbol
    self.shortcut = shortcut
    self.isEnabled = isEnabled
    self.keywords = keywords
    self.target = target
    self.breadcrumb = breadcrumb
  }
}

/// Server search matches for a palette query, in the web's two groups.
nonisolated public struct PaletteSearchResults: Hashable, Sendable {
  /// Sessions whose title matches.
  public var titles: [PaletteEntry]
  /// Sessions whose messages match ("In messages"), with the matching snippet.
  public var messages: [PaletteEntry]
  /// Why the search failed; the palette offers Retry.
  public var failure: String?
  /// The server may have more matches than it returned; the palette offers Show more.
  public var hasMore = false

  /// Creates results.
  /// - Parameters:
  ///   - titles: Title matches.
  ///   - messages: Message content matches.
  ///   - failure: Why the search failed.
  public init(titles: [PaletteEntry] = [], messages: [PaletteEntry] = [], failure: String? = nil) {
    self.titles = titles
    self.messages = messages
    self.failure = failure
  }
}

/// The palette's window-local search data.
nonisolated public struct PaletteViewState: Hashable, Sendable {
  /// The effective QuickPick flag. A server without one keeps native search.
  public var quickPickAvailable = false
  /// Use fuzzy matches for commands and session names.
  public var usesFuzzySearch = true
  /// The session host serves the pull request page.
  public var showsPullRequests = false
  /// Which pending-review actions the selected tab offers.
  public var canFinishReview = false
  /// Changes of diff base offered by the active pull request.
  public var pullRequestCommands: [PaletteEntry] = []
  /// The selected review has a known draft count and its host serves discarding.
  public var canDiscardReview = false
  /// Current server's display name.
  public var scope: String
  /// Available sessions, newest first.
  public var sessions: [PaletteEntry]
  /// Saved view commands for this server account.
  public var sidebarViewCommands: [PaletteEntry] = []
  /// Configured servers, in preference order.
  public var servers: [PaletteEntry]
  /// Whether the shared attention model has a next request.
  public var hasNextRequest: Bool
  /// The server offers Automations, as the sidebar row is shown.
  public var showsAutomations = false
  /// The server offers Workflows.
  public var showsWorkflows = false
  /// The server offers Usage, as the sidebar row is shown.
  public var showsUsage = false
  /// The server can add nested agents, so the shortcut guide lists Option-Command-A.
  public var offersNestedAgents = false
  /// The server splits Terminal views, so the shortcut guide lists the split keys.
  public var offersTerminalSplit = false

  /// Creates palette data without loading or searching over the network.
  public init(
    scope: String, sessions: [PaletteEntry], servers: [PaletteEntry] = [],
    hasNextRequest: Bool = false
  ) {
    self.scope = scope
    self.sessions = sessions
    self.servers = servers
    self.hasNextRequest = hasNextRequest
  }
}

/// Window-local navigation supplied by the app assembly.
public struct PaletteActions {
  /// Executes a destination after dismissing the palette.
  public var perform: @MainActor (PaletteTarget) -> Void
  /// Searches the server for sessions beyond the loaded list: title matches and message
  /// content matches ("In messages"), up to a number of each. `nil` searches only the loaded
  /// sessions.
  public var search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)?

  /// Loads archive-inclusive recent sessions without changing the sidebar.
  public var recent: (@MainActor (_ limit: Int) async -> PaletteSearchResults?)?

  /// Creates navigation actions.
  /// - Parameters:
  ///   - perform: Executes a destination.
  ///   - search: Server-side session search.
  ///   - recent: Server-side recent sessions.
  public init(
    perform: @escaping @MainActor (PaletteTarget) -> Void,
    search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil
  ) {
    self.perform = perform
    self.search = search
    self.recent = recent
  }
}
