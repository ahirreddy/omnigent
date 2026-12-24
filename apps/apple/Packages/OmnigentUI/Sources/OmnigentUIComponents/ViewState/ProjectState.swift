public import Foundation
public import OmnigentCoreFFI

/// How the sidebar orders projects.
nonisolated public enum ProjectSort: String, Hashable, Sendable, CaseIterable {
  case alphabetical
  case manual
  /// Menu display title.
  public var title: String { self == .alphabetical ? "Alphabetically" : "Manual order" }
}
/// Target position in a project's Move submenu.
nonisolated public enum ProjectMove: String, Hashable, Sendable, CaseIterable, Identifiable {
  case upOne
  case downOne
  case top
  case bottom
  /// Stable identifier.
  public var id: String { rawValue }
  /// Menu display title.
  public var title: String {
    switch self {
    case .upOne: "Move up"
    case .downOne: "Move down"
    case .top: "Move to top"
    case .bottom: "Move to bottom"
    }
  }
}
extension SessionProject {
  /// Returns `projects` with `id` moved according to `move`, or empty if unchanged.
  public static func moved(_ projects: [Self], id: String, _ move: ProjectMove) -> [Self] {
    projects.moved(id, move)
  }
}
/// One choice in a Project settings picker.
nonisolated public struct ProjectSettingsChoice: Hashable, Sendable, Identifiable {
  /// Stored option value.
  public var id: String
  /// Display label.
  public var title: String
  /// Whether the selected host reports this choice cannot run.
  public var isDisabled: Bool
  /// Creates a picker choice.
  public init(id: String, title: String, isDisabled: Bool = false) {
    (self.id, self.title, self.isDisabled) = (id, title, isDisabled)
  }
}
/// Editable Project settings fields backed by ``ProjectSettings``.
@dynamicMemberLookup
nonisolated public struct ProjectSettingsDraft: Hashable, Sendable, CoreRecordWrapping {
  /// Underlying core project settings record.
  public var settings: ProjectSettings
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, ProjectSettings> { \.settings }
  /// Selected host id.
  public var hostID: String? {
    get { settings.hostId }
    set { settings.hostId = newValue }
  }
  /// Working directory on the host.
  public var workspace: String {
    get { settings.workspace ?? "" }
    set { settings.workspace = newValue }
  }
  /// Whether each session starts in a fresh worktree.
  public var useWorktree: Bool {
    get { settings.useWorktree ?? false }
    set { settings.useWorktree = newValue }
  }
  /// Base branch for new worktrees.
  public var baseBranch: String {
    get { settings.baseBranch ?? "" }
    set { settings.baseBranch = newValue }
  }
  /// Selected agent id.
  public var agentID: String? {
    get { settings.agentId }
    set { settings.agentId = newValue }
  }
  /// Creates a draft from stored settings, applying `alwaysUseWorktree` when unset.
  public init(_ settings: ProjectSettings, alwaysUseWorktree: Bool = false) {
    var resolved = settings
    resolved.workspace = settings.workspace ?? ""
    resolved.useWorktree = settings.useWorktree ?? alwaysUseWorktree
    resolved.baseBranch = settings.baseBranch ?? ""
    self.settings = resolved
  }
  /// Creates an empty draft.
  public init() {
    settings = ProjectSettings(
      hostId: nil, workspace: "", useWorktree: false, baseBranch: "", agentId: nil, model: nil,
      effort: nil)
  }
}
/// Project settings sheet view state.
nonisolated public struct ProjectSettingsViewState: Hashable, Sendable {
  /// Load state of stored project settings.
  public enum Phase: Hashable, Sendable {
    case loading
    case loaded
    case failed(String)
  }
  /// Project display name.
  public var projectName: String
  /// Load phase.
  public var phase: Phase
  /// Available host choices.
  public var hosts: [ProjectSettingsChoice] = []
  /// Whether the chosen host takes a directory path.
  public var hostTakesFolder = false
  /// Selected online host supporting folder browsing.
  public var browsableHost: ProjectSettingsChoice?
  /// Available agent choices.
  public var agents: [ProjectSettingsChoice] = []
  /// Whether the Model picker shows.
  public var showsModel = false
  /// Available model choices.
  public var models: [ProjectSettingsChoice] = []
  /// Whether the Effort picker shows.
  public var showsEffort = false
  /// Available effort choices.
  public var efforts: [ProjectSettingsChoice] = []
  /// Whether a save is in flight.
  public var isSaving = false
  /// Last save error message.
  public var saveError: String?
  /// Creates project settings state.
  public init(projectName: String, phase: Phase) {
    (self.projectName, self.phase) = (projectName, phase)
  }
}
/// Actions for the Project settings sheet.
public struct ProjectSettingsActions {
  /// Save the draft settings.
  public var save: @MainActor () -> Void
  /// Close without saving.
  public var cancel: @MainActor () -> Void
  /// Browse a directory on the selected host.
  public var browse:
    (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Creates project settings actions.
  public init(
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void,
    browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)? = nil
  ) { (self.browse, self.save, self.cancel) = (browse, save, cancel) }
}

// MARK: - ProjectBoardState
/// One lane on a project board, left to right.
public typealias ProjectBoardLane = BoardLane
/// Load phase of a project board's sessions.
public typealias ProjectBoardPhase = SessionListPhase
nonisolated extension BoardLane {
  /// All lanes in display order.
  public static let allCases: [Self] = [.draft, .needsAttention, .working, .unread, .done]
  /// The lane itself.
  public var id: Self { self }
  /// Stable identifier suffix.
  public var rawValue: String { metadata.raw }
  /// Display title.
  public var title: String { boardLaneTitle(lane: self) }
  /// SF Symbol for the lane.
  public var systemImage: String { metadata.symbol }
  private var metadata: (raw: String, symbol: String) {
    switch self {
    case .draft: ("draft", "pencil")
    case .needsAttention: ("needsAttention", "exclamationmark.bubble")
    case .working: ("working", "circle.dotted.circle")
    case .unread: ("unread", "envelope.badge")
    case .done: ("done", "checkmark.circle")
    }
  }
}
/// One card on a project board (a session or session family).
nonisolated public struct ProjectBoardCard: Hashable, Sendable, Identifiable {
  /// Representative session summary.
  public var session: OmnigentUIComponents.SessionSummary
  /// Row metadata (harness, environment, repo, branch, draft).
  public var info: SessionRowInfo
  /// All represented session ids, head first.
  public var memberIDs: [String]
  /// Assigned board lane.
  public var lane: ProjectBoardLane
  /// Whether any member is unread.
  public var isUnread: Bool
  /// Pending decision count.
  public var requests: Int
  /// Cached opening snippet of the latest reply.
  public var preview: String?
  /// Representative session id.
  public var id: String { session.id }
  var nestedCount: Int { max(0, memberIDs.count - 1) }
  /// Creates a project board card.
  public init(
    session: OmnigentUIComponents.SessionSummary, info: SessionRowInfo = SessionRowInfo(),
    memberIDs: [String] = [], lane: ProjectBoardLane, isUnread: Bool = false, requests: Int = 0,
    preview: String? = nil
  ) {
    (self.session, self.info) = (session, info)
    self.memberIDs = memberIDs.isEmpty ? [session.id] : memberIDs
    (self.lane, self.isUnread, self.requests, self.preview) = (lane, isUnread, requests, preview)
  }
}
/// One lane and its filtered cards on a project board.
nonisolated public struct ProjectBoardColumn: Hashable, Sendable, Identifiable {
  /// Lane kind.
  public var lane: ProjectBoardLane
  /// Cards in lane order.
  public var cards: [ProjectBoardCard]
  /// Stable identifier.
  public var id: ProjectBoardLane { lane }
  /// Creates a board column.
  public init(lane: ProjectBoardLane, cards: [ProjectBoardCard] = []) {
    (self.lane, self.cards) = (lane, cards)
  }
}
/// Project board view state.
nonisolated public struct ProjectBoardViewState: Hashable, Sendable {
  /// Displayed project.
  public var project: SessionProject
  /// Lanes left to right.
  public var columns: [ProjectBoardColumn]
  /// Session load phase.
  public var phase: ProjectBoardPhase
  /// Whether more sessions exist on the server.
  public var hasMore = false
  /// Whether the next page is loading.
  public var isLoadingMore = false
  /// Current search filter text.
  public var filter = ""
  /// Visible row detail fields.
  public var details: Set<SessionRowDetail> = [.updated]
  /// Leading harness icon style.
  public var harnessIcon = HarnessIconStyle.default
  /// Newly arrived card ids to highlight briefly.
  public var arrivals: Set<String> = []
  /// Session id shown in quick view beside the lanes.
  public var quickViewID: String?
  /// Whether the floating new-session composer is shown.
  public var isComposerShown = false
  /// Projects available as move targets.
  public var projects: [SessionProject] = []
  /// Reference clock for relative times; `nil` follows current time.
  public var now: Date?
  /// Creates project board view state.
  public init(
    project: SessionProject,
    columns: [ProjectBoardColumn] = ProjectBoardLane.allCases.map { ProjectBoardColumn(lane: $0) },
    phase: ProjectBoardPhase = .loaded
  ) { (self.project, self.columns, self.phase) = (project, columns, phase) }
  var emptyLabel: String {
    filter.trimmingCharacters(in: .whitespaces).isEmpty ? "No sessions" : "No matching sessions"
  }
  /// Finds the card with `id` in any lane.
  public func card(_ id: String) -> ProjectBoardCard? {
    columns.lazy.flatMap(\.cards).first { $0.id == id }
  }
  var openingLane: ProjectBoardLane {
    columns.first { !$0.cards.isEmpty }?.lane ?? .draft
  }
}
/// Actions for a project board; `nil` hides or disables the corresponding control.
public struct ProjectBoardActions {
  /// Open a card's session in full.
  public var open: @MainActor (String) -> Void
  /// Open or close a session in quick view.
  public var quickView: (@MainActor (String?) -> Void)?
  /// Update the search filter text.
  public var setFilter: (@MainActor (String) -> Void)?
  /// Whether a card may drop from the first lane onto the second.
  public var accepts: @MainActor (ProjectBoardLane, ProjectBoardLane) -> Bool = { _, _ in false }
  /// Handle dropping a card onto an accepted lane.
  public var drop: (@MainActor (ProjectBoardCard, ProjectBoardLane) -> Void)?
  /// Mark a card read (`false`) or unread (`true`).
  public var setUnread: (@MainActor (ProjectBoardCard, Bool) -> Void)?
  /// Load the latest reply preview for a card.
  public var loadPreview: (@MainActor (ProjectBoardCard) async -> Void)?
  /// Load the next page of project sessions.
  public var loadMore: (@MainActor () -> Void)?
  /// Retry loading project sessions after failure.
  public var retry: (@MainActor () -> Void)?
  /// Toggle the floating new-session composer.
  public var toggleComposer: (@MainActor () -> Void)?
  /// Session row menu actions for each card.
  public var sessions = SessionListActions()
  /// Creates project board actions.
  public init(open: @escaping @MainActor (String) -> Void) { self.open = open }
}

// MARK: - TasksState
/// Task step status.
public typealias TaskState = OmnigentCoreFFI.StepState
/// Task menu action verb.
public typealias TaskMenuAction = OmnigentCoreFFI.TaskAction
/// Detail line under a task name.
public typealias TaskDetailLine = OmnigentCoreFFI.TaskDetail
/// One status entry in a task's history.
public typealias TaskHistoryLine = OmnigentCoreFFI.TaskHistoryEntry
/// Status count item after the tasks summary.
public typealias TaskCountLine = OmnigentCoreFFI.TaskCount
/// One task row in the Tasks tab.
public typealias TaskRowState = OmnigentCoreFFI.TaskRow
/// Task list and summary for the Tasks tab.
public typealias TaskListState = OmnigentCoreFFI.TasksView
nonisolated extension TaskAction {
  /// Continue a stopped task.
  public static var resume: Self { .`continue` }
  /// Stable identifier matching web action verbs.
  public var rawValue: String {
    switch self {
    case .run: "run"
    case .`continue`: "resume"
    case .proceed: "proceed"
    case .retry: "retry"
    case .stop: "stop"
    }
  }
}
nonisolated extension TaskDetail {
  /// Plain detail text.
  public static func text(_ text: String) -> Self { .text(text: text) }
  /// Elapsed start timestamp with optional detail text.
  public static func started(since: Date, text: String?) -> Self {
    .started(at: since.unixSeconds, text: text)
  }
}
nonisolated extension TaskHistoryEntry: @retroactive Identifiable {
  /// Mapped task step state.
  public var state: TaskState {
    switch status {
    case .started: .running
    case .done: .done
    case .needsInput: .needsInput
    case .failed: .failed
    }
  }
  /// Timestamp when this history status was recorded.
  public var date: Date { createdAt.unixDate }
}
nonisolated extension TaskRow: @retroactive Identifiable {
  /// Whether this row comes from the agent's native todo list.
  public var isNative: Bool {
    get { native }
    set { native = newValue }
  }
  var endedDate: Date? {
    get { endedAt?.unixDate }
    set { endedAt = newValue?.unixSeconds }
  }
  var runningSince: Date? {
    get { countsUp ? startedAt?.unixDate : nil }
    set {
      startedAt = newValue?.unixSeconds
      countsUp = newValue != nil
    }
  }
  /// Primary menu item offered for this task.
  public var menuItem: TaskMenuItem? {
    get { action.flatMap { act in actionTitle.map { TaskMenuItem(kind: act, title: $0) } } }
    set {
      action = newValue?.kind
      actionTitle = newValue?.title
    }
  }
  var markerRowID: String? { markerId }
  var dependsOn: [String] { dependsOnNames }
}
nonisolated extension TasksView {
  var updatedDate: Date? { updatedAt?.unixDate }
  /// Whether a plan stop is winding down.
  public var isStopping: Bool {
    get { stopping }
    set { stopping = newValue }
  }
}
/// Task menu item pairing an action with its display title.
nonisolated public struct TaskMenuItem: Hashable, Sendable {
  /// Action kind.
  public var kind: TaskMenuAction
  /// Button or menu title.
  public var title: String
  /// Creates a task menu item.
  public init(kind: TaskMenuAction, title: String) { (self.kind, self.title) = (kind, title) }
}
/// Load state for the Tasks tab.
nonisolated public enum TasksPanelState: Hashable, Sendable {
  case loading
  case failed(String)
  case empty
  case loaded(TaskListState)
}
/// Content and callbacks for the Tasks tab.
public struct TasksPanelContent {
  /// Current panel load state.
  public var state: TasksPanelState
  /// Maps each task's `markerId` to its transcript row id.
  public var markerRows: [String: String]?
  /// Task id to scroll to and flash; cleared via ``shown``.
  public var taskToShow: String?
  /// Execute a task menu action.
  public var perform: @MainActor (TaskMenuAction, TaskRowState) -> Void
  /// Stop the active plan.
  public var stop: @MainActor () -> Void
  /// Continue the paused plan.
  public var continuePlan: @MainActor () -> Void
  /// Scroll the chat transcript to a marker row id.
  public var showInChat: @MainActor (String) -> Void
  /// Retry loading the journal after failure.
  public var retry: @MainActor () -> Void
  /// Notify that ``taskToShow`` was scrolled into view.
  public var shown: @MainActor () -> Void
  /// Plan steps laid out as a workflow graph.
  public var graph: WorkflowGraphState?
  /// Source for Save as workflow; `nil` hides the control.
  public var saveAsWorkflow: WorkflowSaveSource?
  /// Source for Run a workflow on the empty tab; `nil` hides the control.
  public var runWorkflow: WorkflowRunSource?
  /// Current workflow run for descendant runs display.
  public var workflowRun: WorkflowRunRowState?
  /// Actions for descendant workflow runs.
  public var workflowRunActions = WorkflowDetailActions()
  /// Reload the session's workflow run while visible.
  public var loadWorkflowRun: (@MainActor () async -> Void)?
  func markerRowID(for row: TaskRowState) -> String? {
    row.markerId.flatMap { marker in markerRows.map { $0[marker] } ?? marker }
  }
  /// Creates Tasks panel content.
  public init(
    state: TasksPanelState, markerRows: [String: String]? = nil, taskToShow: String? = nil,
    perform: @escaping @MainActor (TaskMenuAction, TaskRowState) -> Void = { _, _ in },
    stop: @escaping @MainActor () -> Void = {},
    continuePlan: @escaping @MainActor () -> Void = {},
    showInChat: @escaping @MainActor (String) -> Void = { _ in },
    retry: @escaping @MainActor () -> Void = {}, shown: @escaping @MainActor () -> Void = {}
  ) {
    (self.state, self.markerRows, self.taskToShow) = (state, markerRows, taskToShow)
    (self.perform, self.stop, self.continuePlan) = (perform, stop, continuePlan)
    (self.showInChat, self.retry, self.shown) = (showInChat, retry, shown)
  }
}
/// Live Tasks tab slot evaluated when the right panel draws.
public struct TasksSlot {
  /// Whether the Tasks tab is visible.
  public var isShown: @MainActor () -> Bool
  /// Evaluates current Tasks panel content.
  public var content: @MainActor () -> TasksPanelContent
  /// Creates a Tasks tab slot.
  public init(
    isShown: @escaping @MainActor () -> Bool = { true },
    content: @escaping @MainActor () -> TasksPanelContent
  ) { (self.isShown, self.content) = (isShown, content) }
}
/// Set of tasks currently listed in the Tasks tab, for chat task markers.
nonisolated public enum ListedTasks: Hashable, Sendable {
  case hidden
  case shown(Set<String>)
  /// Whether the Tasks tab is visible.
  public var isShown: Bool { self != .hidden }
  /// Whether `task` is currently listed.
  public func contains(_ task: String) -> Bool {
    if case .shown(let tasks) = self { return tasks.contains(task) }
    return false
  }
}
/// Reference-stable link target connecting chat task markers to the Tasks tab.
public final class TaskMarkerLinks {
  /// Evaluates currently listed task ids.
  public var listed: @MainActor () -> ListedTasks
  /// Opens the Tasks tab, optionally focusing a task id.
  public var open: @MainActor (String?) -> Void
  /// Creates dynamic task marker links.
  public init(
    listed: @escaping @MainActor () -> ListedTasks = { .hidden },
    open: @escaping @MainActor (String?) -> Void = { _ in }
  ) { (self.listed, self.open) = (listed, open) }
  /// Creates task marker links for a fixed set of task ids.
  public convenience init(taskIDs: Set<String>, open: @escaping @MainActor (String?) -> Void) {
    self.init(listed: { .shown(taskIDs) }, open: open)
  }
}
