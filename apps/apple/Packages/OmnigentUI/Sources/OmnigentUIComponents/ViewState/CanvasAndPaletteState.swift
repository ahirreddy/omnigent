public import Foundation
public import OmnigentCoreFFI

/// One board of the Canvas (Main or a project).
nonisolated public struct CanvasBoard: Hashable, Sendable, Identifiable {
  /// Board id.
  public var id: String
  /// Display name.
  public var name: String
  /// Optional emoji icon.
  public var icon: String?
  /// Creates a Canvas board.
  public init(id: String, name: String, icon: String? = nil) {
    (self.id, self.name, self.icon) = (id, name, icon)
  }
}
/// Pull request link displayed on a Canvas card.
nonisolated public struct CanvasPullRequest: Hashable, Sendable {
  /// Formatted PR chip text.
  public var text: String
  /// PR page URL.
  public var url: URL
  /// Hover tooltip describing title, status, and freshness.
  public var tooltip: String
  /// Accessibility label for the link.
  public var accessibilityLabel: String
  /// Creates a Canvas PR link.
  public init(text: String, url: URL, tooltip: String, accessibilityLabel: String) {
    (self.text, self.url, self.tooltip) = (text, url, tooltip)
    self.accessibilityLabel = accessibilityLabel
  }
  /// Formats the card PR tooltip with stored status and age once past freshness.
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
/// One session card positioned on a Canvas board.
nonisolated public struct CanvasCard: Hashable, Sendable, Identifiable {
  /// Card status badge state.
  public enum State: Hashable, Sendable {
    case needsYou
    case running
    case unread
    case failed
    case idle
    /// Display label shown under the title.
    public var label: String {
      switch self {
      case .needsYou: "Needs response"
      case .running: "Running"
      case .unread: "New messages"
      case .failed: "Failed"
      case .idle: "Idle"
      }
    }
    /// Maps a sidebar attention state to a card badge state.
    public init(_ attention: SessionAttentionState) {
      switch attention {
      case .needsYou: self = .needsYou
      case .failed: self = .failed
      case .working: self = .running
      case .unread: self = .unread
      case .idle: self = .idle
      }
    }
  }
  /// Session id.
  public var id: String
  /// Session title.
  public var title: String
  /// Badge state.
  public var state: State
  /// Workspace directory label.
  public var workspace: String
  /// Optional git branch name.
  public var branch: String?
  /// Pending request count.
  public var requests = 1
  /// Stored PR link, if any.
  public var pullRequest: CanvasPullRequest?
  /// Card left edge in points.
  public var left: Int
  /// Card top edge in points.
  public var top: Int
  /// Creates a Canvas card.
  public init(
    id: String, title: String, state: State, workspace: String, branch: String? = nil,
    left: Int, top: Int
  ) {
    (self.id, self.title, self.state, self.workspace) = (id, title, state, workspace)
    (self.branch, self.left, self.top) = (branch, left, top)
  }
}
/// Canvas page view state.
nonisolated public struct CanvasViewState: Hashable, Sendable {
  /// Available boards, Main first.
  public var boards: [CanvasBoard]
  /// Active board id.
  public var activeBoard: String
  /// Cards on the active board.
  public var cards: [CanvasCard]
  /// Whether the first load is in flight.
  public var isLoading = false
  /// Whether a background refresh is in flight.
  public var isRefreshing = false
  /// Initial load failure message.
  public var loadError: String?
  /// Refresh failure message while keeping existing cards.
  public var refreshError: String?
  /// Placeholder heading when the active board is empty.
  public var emptyTitle = "No sessions"
  /// Session id open in quick view beside the board.
  public var quickViewID: String?
  /// Creates Canvas view state.
  public init(boards: [CanvasBoard], activeBoard: String, cards: [CanvasCard]) {
    (self.boards, self.activeBoard, self.cards) = (boards, activeBoard, cards)
  }
}
/// Actions for the Canvas page.
public struct CanvasActions {
  /// Open a session by id.
  public var open: (@MainActor (String) -> Void)?
  /// Select a board by id.
  public var selectBoard: (@MainActor (String) -> Void)?
  /// Move a card to `(left, top)` coordinates.
  public var move: (@MainActor (String, Int, Int) -> Void)?
  /// Reset the active board's layout.
  public var resetLayout: (@MainActor () -> Void)?
  /// Start a new session in the active board's project.
  public var newSession: (@MainActor () -> Void)?
  /// Retry loading after failure.
  public var retry: (@MainActor () -> Void)?
  /// Show or close a session in quick view beside the board.
  public var quickView: (@MainActor (String?) -> Void)?
  /// Creates Canvas actions.
  public init(open: (@MainActor (String) -> Void)? = nil) { self.open = open }
}

// MARK: - PaletteState
/// Destination or command offered by the command palette.
nonisolated public enum PaletteTarget: Hashable, Sendable {
  case focusedCommand(String)
  case pageCommand(source: UUID, id: String)
  case pullRequests
  case recentSessions(holdingDirection: Int?)
  case pickSession(String)
  case sessionCommand(source: UUID, session: String, id: String)
  case finishReview
  case discardReview
  case pullRequestCommand(String)
  case sidebarView(SidebarViewCommand)
  case featureOverrides
  case enableQuickPick
  case findSession
  case newSession
  case nextRequest
  case changes
  case switchServer
  case composer
  case toggleTerminal
  case inbox
  case automations
  case workflows
  case usage
  case settings
  case searchSettings
  case toggleSidebar
  case toggleInspector
  case session(String)
  case server(String)
}
/// Command palette action for managing saved sidebar views.
nonisolated public enum SidebarViewCommand: Hashable, Sendable {
  case save
  case apply(String)
  case delete(String)
}
/// One searchable entry in the command palette.
nonisolated public struct PaletteEntry: Hashable, Sendable, Identifiable {
  /// Stable result identity.
  public var id: String
  /// Display title.
  public var title: String
  /// Secondary detail line.
  public var detail: String
  /// SF Symbol name.
  public var symbol: String
  /// Formatted keyboard shortcut.
  public var shortcut: String
  /// Whether the command is currently enabled.
  public var isEnabled: Bool
  /// Hidden search keywords.
  public var keywords: [String]
  /// Destination executed when chosen.
  public var target: PaletteTarget
  /// Linked PR metadata for session rows.
  public var pullRequest: PalettePullRequest?
  /// Whether the target session is archived.
  public var archivedSession = false
  /// Ancestor breadcrumb for nested sessions.
  public var breadcrumb: PaletteBreadcrumb?
  /// Creates a palette entry.
  public init(
    id: String, title: String, detail: String = "", symbol: String,
    shortcut: String = "", isEnabled: Bool = true, keywords: [String] = [],
    target: PaletteTarget, breadcrumb: PaletteBreadcrumb? = nil
  ) {
    (self.id, self.title, self.detail, self.symbol) = (id, title, detail, symbol)
    (self.shortcut, self.isEnabled, self.keywords) = (shortcut, isEnabled, keywords)
    (self.target, self.breadcrumb) = (target, breadcrumb)
  }
}
/// Server-backed session search results for the command palette.
nonisolated public struct PaletteSearchResults: Hashable, Sendable {
  /// Sessions matching by title.
  public var titles: [PaletteEntry]
  /// Sessions matching by message content.
  public var messages: [PaletteEntry]
  /// Search failure message.
  public var failure: String?
  /// Whether more results exist on the server.
  public var hasMore = false
  /// Creates palette search results.
  public init(titles: [PaletteEntry] = [], messages: [PaletteEntry] = [], failure: String? = nil) {
    (self.titles, self.messages, self.failure) = (titles, messages, failure)
  }
}
/// Window-local data powering the command palette.
nonisolated public struct PaletteViewState: Hashable, Sendable {
  /// Whether QuickPick mode is active.
  public var quickPickAvailable = false
  /// Whether fuzzy matching is enabled.
  public var usesFuzzySearch = true
  /// Whether the pull request page is available.
  public var showsPullRequests = false
  /// Whether Finish review is offered.
  public var canFinishReview = false
  /// Stack comparison base commands for the active PR.
  public var pullRequestCommands: [PaletteEntry] = []
  /// Whether Discard review is offered.
  public var canDiscardReview = false
  /// Active server display name.
  public var scope: String
  /// Loaded sessions, newest first.
  public var sessions: [PaletteEntry]
  /// Saved view commands for this account.
  public var sidebarViewCommands: [PaletteEntry] = []
  /// Configured servers in preference order.
  public var servers: [PaletteEntry]
  /// Whether a waiting request exists for Next Request.
  public var hasNextRequest: Bool
  /// Whether Automations is offered.
  public var showsAutomations = false
  /// Whether Workflows is offered.
  public var showsWorkflows = false
  /// Whether Usage is offered.
  public var showsUsage = false
  /// Whether Add nested agent is offered.
  public var offersNestedAgents = false
  /// Whether Terminal split shortcuts are offered.
  public var offersTerminalSplit = false
  /// Creates palette view state.
  public init(
    scope: String, sessions: [PaletteEntry], servers: [PaletteEntry] = [],
    hasNextRequest: Bool = false
  ) {
    (self.scope, self.sessions, self.servers) = (scope, sessions, servers)
    self.hasNextRequest = hasNextRequest
  }
}
/// Navigation and search callbacks for the command palette.
public struct PaletteActions {
  /// Execute a chosen target after dismissing the palette.
  public var perform: @MainActor (PaletteTarget) -> Void
  /// Search the server for matching sessions.
  public var search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)?
  /// Load archive-inclusive recent sessions.
  public var recent: (@MainActor (_ limit: Int) async -> PaletteSearchResults?)?
  /// Creates palette actions.
  public init(
    perform: @escaping @MainActor (PaletteTarget) -> Void,
    search: (@MainActor (_ query: String, _ limit: Int) async -> PaletteSearchResults)? = nil,
    recent: (@MainActor (Int) async -> PaletteSearchResults?)? = nil
  ) { (self.perform, self.search, self.recent) = (perform, search, recent) }
}

// MARK: - ExtensionPageState
/// Sidebar navigation entry contributed by an extension.
nonisolated public struct SidebarExtensionEntry: Hashable, Sendable, Identifiable {
  /// Entry id.
  public var id: String
  /// Display label.
  public var label: String
  /// SF Symbol name.
  public var systemImage: String
  /// Target destination.
  public var destination: SidebarDestination
  /// Creates a sidebar extension entry.
  public init(id: String, label: String, icon: String?, extensionID: String, route: String) {
    (self.id, self.label) = (id, label)
    systemImage = Self.systemImage(forIcon: icon)
    destination = .extensionPage(extensionID: extensionID, route: route)
  }
  /// Maps web extension icon names to SF Symbols.
  public static func systemImage(forIcon icon: String?) -> String {
    switch icon {
    case "dashboard": "rectangle.3.group"
    case "panels-top-left": "sidebar.left"
    case "search": "magnifyingglass"
    default: "puzzlepiece.extension"
    }
  }
}
/// Lifecycle state of a mounted extension page.
nonisolated public struct ExtensionPageState: Hashable, Sendable {
  /// Startup phase of the extension page.
  public enum Phase: Hashable, Sendable {
    case loading
    case activating
    case ready
    case failed(String)
    case notFound
  }
  /// Page display title.
  public var title: String
  /// Current startup phase.
  public var phase: Phase
  /// Native host HTML framing the bundle once loaded.
  public var hostPage: String?
  /// Mount token changing on each retry.
  public var mountID: String
  /// Creates extension page state.
  public init(title: String, phase: Phase, hostPage: String? = nil, mountID: String = "") {
    (self.title, self.phase, self.hostPage, self.mountID) = (title, phase, hostPage, mountID)
  }
  /// Failure card heading.
  public var failureTitle: String { "\(title) could not start" }
}
/// Host callbacks for an extension page.
public struct ExtensionPageActions {
  /// Retry loading after failure.
  public var retry: @MainActor () -> Void
  /// Notify the page when dark mode changes.
  public var themeChanged: @MainActor (Bool) -> Void
  /// Creates extension page actions.
  public init(
    retry: @escaping @MainActor () -> Void, themeChanged: @escaping @MainActor (Bool) -> Void
  ) { (self.retry, self.themeChanged) = (retry, themeChanged) }
  /// No-op actions for previews and tests.
  public static let inert = Self(retry: {}, themeChanged: { _ in })
}
