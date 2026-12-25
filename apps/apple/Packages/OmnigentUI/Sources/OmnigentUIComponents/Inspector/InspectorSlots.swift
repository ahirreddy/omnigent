import CoreGraphics
public import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Fixed tabs in the workspace inspector panel.
nonisolated public enum InspectorTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  case files
  case changes
  case pullRequests
  case tasks
  case agents
  case info
  case search

  /// Tab identifier.
  public var id: Self { self }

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

  @MainActor
  static func shown(_ slots: WorkspaceSlots) -> [Self] {
    shown(
      hasSearch: slots.hasSearch, hasTasks: slots.tasks?.isShown() == true,
      showsWorkspaceFiles: slots.showsWorkspaceFiles)
  }

  /// Display title for the tab.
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

  /// Short title for compact tab pickers.
  public var shortTitle: String { self == .pullRequests ? "PRs" : title }

  /// SF Symbol name for the tab.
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

/// File or diff open as a tab in the right panel.
nonisolated public struct InspectorDocumentTab: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  /// File display title.
  public var title: String
  /// Full path for tooltip display.
  public var detail: String
  /// SF Symbol name.
  public var systemImage: String

  /// Creates a document tab.
  public init(id: String, title: String, detail: String, systemImage: String) {
    (self.id, self.title, self.detail, self.systemImage) = (id, title, detail, systemImage)
  }
}

/// Open document tabs and active viewer in the right panel.
public struct InspectorDocuments {
  /// Open tabs in display order.
  public var tabs: [InspectorDocumentTab]
  /// Selected document tab id, or `nil` for the fixed tab.
  public var selected: String?
  /// Selects a document tab.
  public var select: @MainActor (String) -> Void
  /// Closes a document tab.
  public var close: @MainActor (String) -> Void
  /// Closes open documents, optionally keeping one tab.
  public var closeGroup: (@MainActor (String?) -> Void)?
  /// Returns to the fixed panel tab while keeping open documents.
  public var showPanel: @MainActor () -> Void
  /// Viewer for the active document tab.
  public var content: NativeView

  /// Creates the open document tab model.
  public init(
    tabs: [InspectorDocumentTab], selected: String?, select: @escaping @MainActor (String) -> Void,
    close: @escaping @MainActor (String) -> Void, closeGroup: (@MainActor (String?) -> Void)? = nil,
    showPanel: @escaping @MainActor () -> Void, content: NativeView
  ) {
    (self.tabs, self.selected, self.select, self.close) = (tabs, selected, select, close)
    (self.closeGroup, self.showPanel, self.content) = (closeGroup, showPanel, content)
  }
}

/// Entry in the inspector's "Open new" menu.
public struct InspectorMenuItem: Identifiable {
  /// Stable identifier.
  public var id: String
  /// Menu item title.
  public var title: String
  /// SF Symbol name.
  public var systemImage: String
  /// Whether the item can be chosen.
  public var isEnabled: Bool
  /// Action executed on selection.
  public var action: @MainActor () -> Void

  /// Creates a menu item.
  public init(
    id: String, title: String, systemImage: String, isEnabled: Bool = true,
    action: @escaping @MainActor () -> Void
  ) {
    (self.id, self.title, self.systemImage) = (id, title, systemImage)
    (self.isEnabled, self.action) = (isEnabled, action)
  }
}

/// Section of "Open new" menu items under an optional heading.
public struct InspectorMenuSection: Identifiable {
  /// Stable identifier.
  public var id: String
  /// Optional section heading.
  public var title: String?
  /// Items in this section.
  public var items: [InspectorMenuItem]

  /// Creates a menu section.
  public init(id: String, title: String? = nil, items: [InspectorMenuItem]) {
    (self.id, self.title, self.items) = (id, title, items)
  }
}

/// Loading state for the Pull Requests inspector tab.
nonisolated public enum PullRequestsPanelState: Hashable, Sendable {
  case loading
  case loaded([PullRequestSummary], synced: Bool)
  case failed(String)
  case unsupported
}

/// App-supplied tab views, open documents, and actions for the right inspector panel.
public struct WorkspaceSlots {
  /// Whether this session's workspace files are browsable.
  public var showsWorkspaceFiles = true
  /// Files tab content.
  public var files: NativeView?
  /// Changes tab content.
  public var changes: NativeView?
  /// Search tab content; `nil` hides the tab.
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
  /// Open file and diff tabs.
  public var documents: InspectorDocuments?
  /// Document tabs belonging to a linked child session.
  public var linkedDocuments: InspectorDocuments?
  var visibleDocuments: InspectorDocuments? {
    linkedDocuments ?? (showsWorkspaceFiles ? documents : nil)
  }
  /// Pull Requests tab state; `nil` lists conversation pull requests.
  public var pullRequests: PullRequestsPanelState?
  /// Refreshes pull requests when the tab becomes visible.
  public var refreshPullRequests: (@MainActor () -> Void)?
  /// Custom Agents tab content; `nil` lists conversation sub-agents.
  public var agents: NativeView?
  /// Tasks tab content; `nil` hides the tab.
  public var tasks: TasksSlot?
  /// Lazily evaluated "Open new" menu sections.
  public var openNew: (@MainActor () -> [InspectorMenuSection])?
  /// Pull Requests detail state, choices, and actions.
  public var pullRequestPanel = PullRequestPanelExtras()

  /// Creates workspace slots.
  public init(
    files: NativeView? = nil, changes: NativeView? = nil, search: NativeView? = nil,
    documents: InspectorDocuments? = nil, pullRequests: PullRequestsPanelState? = nil,
    refreshPullRequests: (@MainActor () -> Void)? = nil, agents: NativeView? = nil,
    openNew: (@MainActor () -> [InspectorMenuSection])? = nil
  ) {
    (self.files, self.changes, self.documents, self.pullRequests) = (
      files, changes, documents, pullRequests
    )
    (self.refreshPullRequests, self.agents, self.openNew) = (refreshPullRequests, agents, openNew)
    self.search = search
  }
}

/// On-demand choices, detail state, and actions for the Pull Requests panel.
public struct PullRequestPanelExtras {
  /// Authenticated Markdown image reader for the active account.
  public var imageReader: PullRequestImageReader?
  /// Opens the active panel content in its own tab.
  public var openInTab: (@MainActor () -> Void)?
  /// Clears an uncertain write state after provider confirmation.
  public var acknowledgeWrite: (@MainActor () -> Void)?
  /// Explicit host availability reported by the session.
  public var hostAvailability: SessionHostAvailability = .unknown
  /// Observes host availability changes while this PR view is open.
  public var hostStatusChanged: (@MainActor (SessionHostAvailability) -> Void)?
  /// Whether stale cached detail is shown after a failed refresh.
  public var showsLastLoadedDetail = false
  /// Currently opened PR detail, or `nil` for the list.
  public var detail: PullRequestDetailContent?
  /// Host-backed branch picker, lookup, and sort controls.
  public var discovery: NativeView?
  /// Repository people and team search for Markdown autocomplete.
  public var markdownSearch: PullRequestMarkdownSearch?
  /// Searches the provider for a typed reviewer.
  public var searchReviewers: (@MainActor (String) async -> Void)?
  /// Host-backed lifecycle and stack controls.
  public var lifecycle: NativeView?
  /// Merge queue controls replacing direct merge.
  public var mergeQueue: NativeView?
  /// Optional auto-merge toggle beside the merge section.
  public var autoMerge: NativeView?
  /// Host-provided controls for a top-level comment URL.
  public var commentTools: (@MainActor (String) -> NativeView?)?
  /// Private pending review menu for the active host account.
  public var pendingReview: NativeView?
  /// Stacked diff builder for the Changes tab.
  public var changes: (@MainActor (_ reusable: NativeView?, NativeViewContext) -> NativeView)?
  /// Switches PR detail to the Changes tab when true.
  public var opensChanges = false
  /// Repository label choices.
  public var labelChoices: PullRequestChoices = .idle
  /// Whether more labels exist than were loaded.
  public var labelsTruncated = false
  /// Review candidate choices.
  public var reviewerChoices: PullRequestChoices = .idle
  /// Whether more review candidates exist than were loaded.
  public var reviewersTruncated = false
  /// Account choices when the upstream repository is unreachable.
  public var accountChoices: [PullRequestAccountChoice] = []
  /// Available checkout remotes with the selected remote checked.
  public var baseRemotes: [PullRequestChip] = []
  /// Saves the chosen checkout base remote.
  public var setBaseRemote: (@MainActor (String) -> Void)?
  /// Per-PR check and offline state keyed by URL.
  public var rows: [String: PullRequestRowExtras] = [:]
  /// Provider-specific pull request wording.
  public var provider = PullRequestProviderWording()
  /// Explanation shown when the list has not synced yet.
  public var notSyncedHint: String?
  /// Available merge methods with the default first.
  public var mergeMethods: PullRequestChoices = .idle
  /// Whether a write is currently in flight.
  public var isBusy = false
  /// Last write failure message.
  public var error: String?
  /// Panel action handlers.
  public var actions = PullRequestPanelActions()

  /// Creates default panel extras.
  public init() {}
}

// MARK: - Shared Platform Helpers

nonisolated func platformValue<Value>(mac: Value, ios: Value) -> Value {
  #if os(macOS)
    mac
  #else
    ios
  #endif
}

func currentDrawingContext() -> CGContext? {
  #if os(macOS)
    NSGraphicsContext.current?.cgContext
  #else
    UIGraphicsGetCurrentContext()
  #endif
}

/// Layout view that optionally pins an AppKit height constraint for self-sizing table rows.
class InspectorMeasuredRow: NativeLayoutView {
  #if os(macOS)
    private var rowHeightConstraint: NSLayoutConstraint?
  #endif

  func enableMeasuredHeight(_ initial: CGFloat = 1, minimum: Bool = false) {
    #if os(macOS)
      let constraint =
        minimum
        ? heightAnchor.constraint(greaterThanOrEqualToConstant: initial)
        : heightAnchor.constraint(equalToConstant: initial)
      constraint.isActive = true
      rowHeightConstraint = constraint
    #endif
  }

  func setMeasuredHeight(_ height: CGFloat) {
    #if os(macOS)
      if let rowHeightConstraint, rowHeightConstraint.constant != height {
        rowHeightConstraint.constant = height
      }
    #endif
  }
}

extension NativeColor {
  static var disabledLabel: NativeColor {
    #if os(macOS)
      .disabledControlTextColor
    #else
      .tertiaryLabel
    #endif
  }
}

extension NativeView {
  func makeTransparentDrawing(redraw: Bool = false) {
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
      if redraw { contentMode = .redraw }
    #endif
  }

  func setAccessibleCustomActions(
    _ actions: [(name: String, perform: @MainActor @Sendable () -> Bool)]
  ) {
    #if os(macOS)
      setAccessibilityCustomActions(
        actions.map { entry in
          let perform = entry.perform
          return NSAccessibilityCustomAction(name: entry.name) {
            MainActor.assumeIsolated { perform() }
          }
        })
    #else
      accessibilityCustomActions = actions.map { entry in
        let perform = entry.perform
        return UIAccessibilityCustomAction(name: entry.name) { _ in perform() }
      }
    #endif
  }
}

extension NativeButtonBase {
  func configurePlainPress(target: AnyObject, action: Selector, transparent: Bool = false) {
    #if os(macOS)
      title = ""
      isBordered = false
      self.target = target
      self.action = action
    #else
      if transparent { isOpaque = false }
      backgroundColor = .clear
      addTarget(target, action: action, for: .primaryActionTriggered)
    #endif
  }

  func setButtonTint(_ color: NativeColor?) {
    #if os(macOS)
      contentTintColor = color
    #else
      tintColor = color
    #endif
  }

  func setButtonImage(_ image: NativeImage?) {
    #if os(macOS)
      self.image = image
    #else
      setImage(image, for: .normal)
    #endif
  }

  func setLeadingAlignment() {
    #if os(macOS)
      alignment = .left
    #else
      contentHorizontalAlignment = .leading
    #endif
  }
}

extension NativeIconBase {
  func setIconTint(_ color: NativeColor?) {
    #if os(macOS)
      contentTintColor = color
    #else
      tintColor = color
    #endif
  }
}

extension NativeControl {
  func setSmallControlSize() {
    #if os(macOS)
      controlSize = .small
    #endif
  }
}

extension NativeLabel {
  func truncatesLastLine() {
    #if os(macOS)
      cell?.truncatesLastVisibleLine = true
    #endif
  }
}
