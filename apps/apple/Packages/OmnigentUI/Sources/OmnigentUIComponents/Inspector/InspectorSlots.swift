public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// The right panel's fixed tabs: the web's Files, Changes, Pull Requests, Tasks and Agents, the
/// native Info tab with the session facts, and content Search when the server offers it.
/// Tasks shows while the session has tasks of the agent's own or the server keeps journals.
/// Terminals, browsers and side chats open as window tabs, not panel tabs.
nonisolated public enum InspectorTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// Files.
  case files
  /// Changes.
  case changes
  /// Pull requests.
  case pullRequests
  /// The session's tasks: its plan's steps, or the agent's own list.
  case tasks
  /// Agents (sub-agents).
  case agents
  /// Session facts (native).
  case info
  /// Content search over the session workspace.
  case search

  /// The tab itself.
  public var id: Self { self }

  /// The tabs the panel shows, in order; Search and Tasks only when the panel has them.
  /// - Parameters:
  ///   - hasSearch: The panel has content search.
  ///   - hasTasks: The panel has the Tasks tab.
  ///   - showsWorkspaceFiles: The session permits browsing and has a workspace.
  /// - Returns: The tabs.
  static func shown(hasSearch: Bool, hasTasks: Bool = false, showsWorkspaceFiles: Bool = true)
    -> [Self]
  {
    allCases.filter {
      switch $0 {
      case .files, .changes, .pullRequests: showsWorkspaceFiles
      case .search: showsWorkspaceFiles && hasSearch
      case .tasks: hasTasks
      case .agents, .info: true
      }
    }
  }

  /// The tabs `slots` shows, in order.
  @MainActor
  static func shown(_ slots: WorkspaceSlots) -> [Self] {
    shown(
      hasSearch: slots.hasSearch, hasTasks: slots.tasks?.isShown() == true,
      showsWorkspaceFiles: slots.showsWorkspaceFiles)
  }

  /// The label.
  public var title: String {
    switch self {
    case .files: "Files"
    case .changes: "Changes"
    case .pullRequests: "Pull Requests"
    case .tasks: "Tasks"
    case .agents: "Agents"
    case .info: "Info"
    case .search: "Search"
    }
  }

  /// A one-word label for the tab picker when the panel is wide enough to show labels.
  public var shortTitle: String {
    switch self {
    case .pullRequests: "PRs"
    default: title
    }
  }

  /// The SF Symbol.
  public var systemImage: String {
    switch self {
    case .files: "folder"
    case .changes: "plus.forwardslash.minus"
    case .pullRequests: "arrow.triangle.pull"
    case .tasks: "checklist"
    case .agents: "cpu"
    case .info: "info.circle"
    case .search: "magnifyingglass"
    }
  }
}

/// A file or diff open as a tab in the right panel.
nonisolated public struct InspectorDocumentTab: Hashable, Sendable, Identifiable {
  /// Stable id.
  public var id: String
  /// The file name.
  public var title: String
  /// The full path, for the tooltip.
  public var detail: String
  /// The SF Symbol.
  public var systemImage: String

  /// Creates a tab.
  /// - Parameters:
  ///   - id: Id.
  ///   - title: File name.
  ///   - detail: Full path.
  ///   - systemImage: Symbol.
  public init(id: String, title: String, detail: String, systemImage: String) {
    self.id = id
    self.title = title
    self.detail = detail
    self.systemImage = systemImage
  }
}

/// The files and diffs open as tabs in the right panel, as the web's rail opens them, and the
/// shown one's viewer.
public struct InspectorDocuments {
  /// The open tabs, in order.
  public var tabs: [InspectorDocumentTab]
  /// The shown tab; `nil` shows the selected fixed tab.
  public var selected: String?
  /// Shows a tab.
  public var select: @MainActor (String) -> Void
  /// Closes a tab.
  public var close: @MainActor (String) -> Void
  /// Closes the open documents, keeping the given tab when supplied.
  public var closeGroup: (@MainActor (String?) -> Void)?
  /// Shows the fixed tab again, keeping the open tabs.
  public var showPanel: @MainActor () -> Void
  /// The shown tab's viewer.
  public var content: NativeView

  /// Creates the open tabs.
  /// - Parameters:
  ///   - tabs: Tabs.
  ///   - selected: The shown tab.
  ///   - select: Show a tab.
  ///   - close: Close a tab.
  ///   - closeGroup: Close all or the other document tabs.
  ///   - showPanel: Show the fixed tab.
  ///   - content: The shown tab's viewer.
  public init(
    tabs: [InspectorDocumentTab], selected: String?, select: @escaping @MainActor (String) -> Void,
    close: @escaping @MainActor (String) -> Void, closeGroup: (@MainActor (String?) -> Void)? = nil,
    showPanel: @escaping @MainActor () -> Void,
    content: NativeView
  ) {
    self.tabs = tabs
    self.selected = selected
    self.select = select
    self.close = close
    self.closeGroup = closeGroup
    self.showPanel = showPanel
    self.content = content
  }
}

/// One entry of the right panel's "Open new" menu.
public struct InspectorMenuItem: Identifiable {
  /// Stable id.
  public var id: String
  /// The label.
  public var title: String
  /// The SF Symbol.
  public var systemImage: String
  /// Whether it can be chosen now.
  public var isEnabled: Bool
  /// What choosing it does.
  public var action: @MainActor () -> Void

  /// Creates an item.
  /// - Parameters:
  ///   - id: Id.
  ///   - title: Label.
  ///   - systemImage: Symbol.
  ///   - isEnabled: Whether it can be chosen.
  ///   - action: What it does.
  public init(
    id: String, title: String, systemImage: String, isEnabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
    self.isEnabled = isEnabled
    self.action = action
  }
}

/// A group of "Open new" items under an optional heading.
public struct InspectorMenuSection: Identifiable {
  /// Stable id.
  public var id: String
  /// The heading.
  public var title: String?
  /// The items.
  public var items: [InspectorMenuItem]

  /// Creates a section.
  /// - Parameters:
  ///   - id: Id.
  ///   - title: Heading.
  ///   - items: Items.
  public init(id: String, title: String? = nil, items: [InspectorMenuItem]) {
    self.id = id
    self.title = title
    self.items = items
  }
}

/// What the Pull Requests tab shows.
nonisolated public enum PullRequestsPanelState: Hashable, Sendable {
  /// The first read is in flight.
  case loading
  /// The session's pull requests; `synced` is false while the server has not imported them
  /// from the host, so an empty list is "not known yet".
  case loaded([PullRequestSummary], synced: Bool)
  /// The read failed.
  case failed(String)
  /// The server does not track pull requests.
  case unsupported
}

/// Content the app supplies for the right panel: the Files, Changes and Search tabs (for
/// example `OmnigentWorkspaceUI`'s file tree, changed-files list and content search), the open
/// file and diff tabs, the Pull Requests list and the "Open new" menu. `nil` shows the
/// built-in fallback.
public struct WorkspaceSlots {
  /// The viewer may browse this session’s workspace and it has not been confirmed absent.
  public var showsWorkspaceFiles = true
  /// The Files tab.
  public var files: NativeView?
  /// The Changes tab.
  public var changes: NativeView?
  /// The Search tab; `nil` hides it.
  public var search: NativeView? {
    get {
      #if os(macOS)
        if let searchPanel { return searchPanel.view }
      #endif
      return customSearch
    }
    set {
      customSearch = newValue
      #if os(macOS)
        searchPanel = nil
      #endif
    }
  }

  private var customSearch: NativeView?
  var hasSearch: Bool {
    #if os(macOS)
      if searchPanel != nil { return true }
    #endif
    return customSearch != nil
  }

  #if os(macOS)
    /// Construct a search field only once its tab opens.
    private final class SearchSlot {
      let panel: ContentSearchPanel
      lazy var view = panel.makeView()
      init(_ panel: ContentSearchPanel) { self.panel = panel }
    }

    private var searchPanel: SearchSlot?
    var contentSearch: ContentSearchPanel? { searchPanel?.panel }

    /// Uses the supplied search panel in place of custom content search.
    public mutating func setContentSearch(_ panel: ContentSearchPanel) {
      customSearch = nil
      searchPanel = SearchSlot(panel)
    }
  #endif
  /// The open file and diff tabs.
  public var documents: InspectorDocuments?
  /// A document from an independently permitted child in this session’s tab strip.
  public var linkedDocuments: InspectorDocuments?
  /// The open viewer belonging to the session that supplies its file reads.
  var visibleDocuments: InspectorDocuments? {
    linkedDocuments ?? (showsWorkspaceFiles ? documents : nil)
  }
  /// The Pull Requests tab; `nil` lists the conversation's `pullRequests`.
  public var pullRequests: PullRequestsPanelState?
  /// Re-reads the pull requests; called when the tab shows.
  public var refreshPullRequests: (@MainActor () -> Void)?
  /// The Agents tab; `nil` lists the conversation's own sub-agents.
  public var agents: NativeView?
  /// The Tasks tab; `nil` hides it.
  public var tasks: TasksSlot?
  /// The "Open new" menu, read when the panel draws so its sources are observed there; `nil`
  /// or empty hides it.
  public var openNew: (@MainActor () -> [InspectorMenuSection])?
  /// The Pull Requests tab's detail view, choices and actions.
  public var pullRequestPanel = PullRequestPanelExtras()

  /// Creates slots.
  /// - Parameters:
  ///   - files: Files content.
  ///   - changes: Changes content.
  ///   - search: Search content.
  ///   - documents: Open file and diff tabs.
  ///   - pullRequests: Pull requests.
  ///   - refreshPullRequests: Re-reads the pull requests.
  ///   - agents: The Agents tab.
  ///   - openNew: The "Open new" menu.
  public init(
    files: NativeView? = nil, changes: NativeView? = nil, search: NativeView? = nil,
    documents: InspectorDocuments? = nil, pullRequests: PullRequestsPanelState? = nil,
    refreshPullRequests: (@MainActor () -> Void)? = nil, agents: NativeView? = nil,
    openNew: (@MainActor () -> [InspectorMenuSection])? = nil
  ) {
    self.files = files
    self.changes = changes
    self.search = search
    self.documents = documents
    self.pullRequests = pullRequests
    self.refreshPullRequests = refreshPullRequests
    self.agents = agents
    self.openNew = openNew
  }
}

/// The panel's on-demand choices and the state of its changes.
public struct PullRequestPanelExtras {
  /// Reads the current account’s attached Markdown images through the session host.
  public var imageReader: PullRequestImageReader?
  /// Opens the current panel content in its own tab.
  public var openInTab: (@MainActor () -> Void)?
  /// The user checked an uncertain change on its provider.
  public var acknowledgeWrite: (@MainActor () -> Void)?
  /// The session reports an explicit host liveness state.
  public var hostAvailability: SessionHostAvailability = .unknown
  /// Observes a host return while this PR view is open.
  public var hostStatusChanged: (@MainActor (SessionHostAvailability) -> Void)?
  /// The host could not refresh previously loaded detail.
  public var showsLastLoadedDetail = false
  /// The PR shown in detail; `nil` shows the list.
  public var detail: PullRequestDetailContent?
  /// Host-backed branch picker, lookup and list sort.
  public var discovery: NativeView?
  /// Searches allowed people and teams in the active repository.
  public var markdownSearch: PullRequestMarkdownSearch?
  /// Search the provider for a typed reviewer.
  public var searchReviewers: (@MainActor (String) async -> Void)?
  /// Host-backed lifecycle and stack controls.
  public var lifecycle: NativeView?
  /// Queue controls replacing direct merge on provider-managed branches.
  public var mergeQueue: NativeView?
  /// An optional control for enabling automatic merge beside the ordinary merge section.
  public var autoMerge: NativeView?
  /// Host-provided controls for a top-level comment at its provider URL.
  public var commentTools: (@MainActor (String) -> NativeView?)?
  /// The private review menu for the current host account.
  public var pendingReview: NativeView?
  /// The Changes tab: the PR's files as a stacked diff.
  public var changes: (@MainActor (_ reusable: NativeView?, NativeViewContext) -> NativeView)?
  /// Switch the detail to its Changes tab (a composer chip opened a local comment).
  public var opensChanges = false
  /// Labels the repository offers.
  public var labelChoices: PullRequestChoices = .idle
  /// The repository has more labels than were read.
  public var labelsTruncated = false
  /// Who a review can be requested from.
  public var reviewerChoices: PullRequestChoices = .idle
  /// The provider lists more review candidates than were read.
  public var reviewersTruncated = false
  /// The accounts to pick from while the upstream repository can't be reached.
  public var accountChoices: [PullRequestAccountChoice] = []
  /// The checkout remotes offered for this workspace, with the selected remote checked.
  public var baseRemotes: [PullRequestChip] = []
  /// Saves a choice for the checkout.
  public var setBaseRemote: (@MainActor (String) -> Void)?
  /// Each listed PR's checks and offline state, by URL.
  public var rows: [String: PullRequestRowExtras] = [:]
  /// What the provider calls a PR, for the list's wording.
  public var provider = PullRequestProviderWording()
  /// Why the list hasn't synced, when the session's sandbox or host is down.
  public var notSyncedHint: String?
  /// Merge methods, the default first.
  public var mergeMethods: PullRequestChoices = .idle
  /// A change is in flight.
  public var isBusy = false
  /// The last change's failure.
  public var error: String?
  /// What the panel can do.
  public var actions = PullRequestPanelActions()

  /// Creates extras.
  public init() {}
}
