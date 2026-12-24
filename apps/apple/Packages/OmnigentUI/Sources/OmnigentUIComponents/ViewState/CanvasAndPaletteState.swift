public import Foundation

/// One board of the Canvas: Main or a project.
nonisolated public struct CanvasBoard: Hashable, Sendable, Identifiable {
  /// The board id.
  public var id: String
  /// "Main" or the project's name.
  public var name: String
  /// The project's emoji icon, when set.
  public var icon: String?

  /// Creates a board.
  public init(id: String, name: String, icon: String? = nil) {
    self.id = id
    self.name = name
    self.icon = icon
  }
}

/// The PR a card links to, as the web's card shows it.
nonisolated public struct CanvasPullRequest: Hashable, Sendable {
  /// "#212 Ship the upload retry".
  public var text: String
  /// Its page.
  public var url: URL
  /// "Ship the upload retry (merged, as of 2h ago)".
  public var tooltip: String
  /// "Open pull request #212".
  public var accessibilityLabel: String

  /// Creates a link.
  /// - Parameters:
  ///   - text: What the card shows.
  ///   - url: The page.
  ///   - tooltip: Its title and state.
  ///   - accessibilityLabel: What VoiceOver says.
  public init(text: String, url: URL, tooltip: String, accessibilityLabel: String) {
    self.text = text
    self.url = url
    self.tooltip = tooltip
    self.accessibilityLabel = accessibilityLabel
  }

  /// The web's card tooltip: the title, then the stored state and, once past fresh, its age
  /// ("Ship it (merged, as of 2h ago)").
  /// - Parameters:
  ///   - title: The PR's title, or its number when it has none.
  ///   - pullRequest: Its stored state and when it was fetched.
  ///   - now: The time to measure the age from.
  /// - Returns: The tooltip.
  public static func tooltip(title: String, _ pullRequest: SessionRowPullRequest, now: Date)
    -> String
  {
    guard let status = pullRequest.status else { return title }
    var state = status.lowercased()
    if let checked = pullRequest.checkedAt,
      now.timeIntervalSince(checked) >= SessionRowTooltip.pullRequestFreshness
    {
      state += ", as of \(RelativeTime.short(checked, now: now)) ago"
    }
    return "\(title) (\(state))"
  }
}

/// One session's card, as the sidebar row shows it.
nonisolated public struct CanvasCard: Hashable, Sendable, Identifiable {
  /// The card's state badge.
  public enum State: Hashable, Sendable {
    /// Waiting on the user.
    case needsYou
    /// A turn is running.
    case running
    /// New messages since the user last looked.
    case unread
    /// The last turn failed.
    case failed
    /// Nothing happening.
    case idle

    /// The label under the title.
    public var label: String {
      switch self {
      case .needsYou: "Needs response"
      case .running: "Running"
      case .unread: "New messages"
      case .failed: "Failed"
      case .idle: "Idle"
      }
    }
  }

  /// The session.
  public var id: String
  /// The session's title.
  public var title: String
  /// Its state.
  public var state: State
  /// The working directory, or "No working directory".
  public var workspace: String
  /// The worktree branch, when it has one.
  public var branch: String?
  /// How many requests wait on the user.
  public var requests = 1
  /// The session's PR, when the server stores one.
  public var pullRequest: CanvasPullRequest?
  /// The card's left edge on the board, in points.
  public var left: Int
  /// The card's top edge on the board, in points.
  public var top: Int

  /// Creates a card.
  public init(
    id: String, title: String, state: State, workspace: String, branch: String? = nil,
    left: Int, top: Int
  ) {
    self.id = id
    self.title = title
    self.state = state
    self.workspace = workspace
    self.branch = branch
    self.left = left
    self.top = top
  }
}

/// The Canvas page.
nonisolated public struct CanvasViewState: Hashable, Sendable {
  /// Main first, then each project.
  public var boards: [CanvasBoard]
  /// The board on screen.
  public var activeBoard: String
  /// The cards on the active board.
  public var cards: [CanvasCard]
  /// The first load has not landed yet.
  public var isLoading = false
  /// A reload is in flight with the cards on screen.
  public var isRefreshing = false
  /// The first load failed; nothing is on screen.
  public var loadError: String?
  /// A reload failed; the earlier cards stay.
  public var refreshError: String?
  /// What the empty board says.
  public var emptyTitle = "No sessions"
  /// The session open beside the board.
  public var quickViewID: String?

  /// Creates the state.
  public init(boards: [CanvasBoard], activeBoard: String, cards: [CanvasCard]) {
    self.boards = boards
    self.activeBoard = activeBoard
    self.cards = cards
  }
}

/// What the Canvas can do.
public struct CanvasActions {
  /// Open a session.
  public var open: (@MainActor (String) -> Void)?
  /// Show a board.
  public var selectBoard: (@MainActor (String) -> Void)?
  /// A card was dropped with its top-left corner at `(left, top)`.
  public var move: (@MainActor (String, Int, Int) -> Void)?
  /// Lay the board's cards out afresh.
  public var resetLayout: (@MainActor () -> Void)?
  /// Start a session (in the board's project).
  public var newSession: (@MainActor () -> Void)?
  /// Load again after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Show a session beside the board, or close it (`nil`); without it a card opens its
  /// session in place of the board.
  public var quickView: (@MainActor (String?) -> Void)?

  /// Creates actions.
  public init(open: (@MainActor (String) -> Void)? = nil) {
    self.open = open
  }
}

// MARK: - PaletteState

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

// MARK: - ExtensionPageState

/// A sidebar entry an extension contributes, between Canvas and Usage.
nonisolated public struct SidebarExtensionEntry: Hashable, Sendable, Identifiable {
  /// The entry's id.
  public var id: String
  /// The row's label.
  public var label: String
  /// The SF Symbol.
  public var systemImage: String
  /// The page it opens.
  public var destination: SidebarDestination

  /// Creates an entry.
  /// - Parameters:
  ///   - id: The entry's id.
  ///   - label: The row's label.
  ///   - icon: The web's icon name (`dashboard`, `panels-top-left`, `puzzle`, `search`).
  ///   - extensionID: The extension.
  ///   - route: The page's route.
  public init(id: String, label: String, icon: String?, extensionID: String, route: String) {
    self.id = id
    self.label = label
    systemImage = Self.systemImage(forIcon: icon)
    destination = .extensionPage(extensionID: extensionID, route: route)
  }

  /// The SF Symbol for one of the web's extension icon names; any other is the puzzle piece.
  /// - Parameter icon: The icon name.
  /// - Returns: The symbol.
  public static func systemImage(forIcon icon: String?) -> String {
    switch icon {
    case "dashboard": "rectangle.3.group"
    case "panels-top-left": "sidebar.left"
    case "search": "magnifyingglass"
    default: "puzzlepiece.extension"
    }
  }
}

/// An extension page as it starts: its bundle loading, the page activating, running, or why it
/// could not start.
nonisolated public struct ExtensionPageState: Hashable, Sendable {
  /// Where the page stands.
  public enum Phase: Hashable, Sendable {
    /// Reading the extensions or the page's bundle.
    case loading
    /// The page is loading in its frame and has not said it is ready.
    case activating
    /// The page is running.
    case ready
    /// It could not start, with why.
    case failed(String)
    /// The server has no such extension page.
    case notFound
  }

  /// The page's title.
  public var title: String
  /// Where it stands.
  public var phase: Phase
  /// The native page that frames the bundle, once its bundle is read.
  public var hostPage: String?
  /// Changes with every mount, so a retry loads a new frame.
  public var mountID: String

  /// Creates a state.
  /// - Parameters:
  ///   - title: The page's title.
  ///   - phase: Where it stands.
  ///   - hostPage: The native page that frames the bundle.
  ///   - mountID: The mount.
  public init(title: String, phase: Phase, hostPage: String? = nil, mountID: String = "") {
    self.title = title
    self.phase = phase
    self.hostPage = hostPage
    self.mountID = mountID
  }

  /// The error card's heading, as the web's.
  public var failureTitle: String { "\(title) could not start" }
}

/// What an extension page asks of its host.
public struct ExtensionPageActions {
  /// Loads the page again after a failure.
  public var retry: @MainActor () -> Void
  /// The appearance changed: `true` for dark.
  public var themeChanged: @MainActor (Bool) -> Void

  /// Creates actions.
  /// - Parameters:
  ///   - retry: Loads the page again.
  ///   - themeChanged: Reports the appearance.
  public init(
    retry: @escaping @MainActor () -> Void, themeChanged: @escaping @MainActor (Bool) -> Void
  ) {
    self.retry = retry
    self.themeChanged = themeChanged
  }

  /// Actions that do nothing, for previews and renders.
  public static let inert = Self(retry: {}, themeChanged: { _ in })
}
