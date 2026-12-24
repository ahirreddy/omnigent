public import Foundation
public import OmnigentCoreFFI

/// How the sidebar orders projects (the projects header's "Sort projects by").
nonisolated public enum ProjectSort: String, Hashable, Sendable, CaseIterable {
  /// By name.
  case alphabetical
  /// The user's own order (drag, or Move).
  case manual

  /// The menu title.
  public var title: String {
    switch self {
    case .alphabetical: "Alphabetically"
    case .manual: "Manual order"
    }
  }
}

/// Where a project's Move submenu puts it.
nonisolated public enum ProjectMove: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// One place up.
  case upOne
  /// One place down.
  case downOne
  /// First.
  case top
  /// Last.
  case bottom

  /// Stable id.
  public var id: String { rawValue }

  /// The menu title, in the web's words.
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
  /// `projects` with the project `id` moved as `move` says (the web's `moveProject`); empty
  /// when it is missing or already there.
  public static func moved(_ projects: [Self], id: String, _ move: ProjectMove) -> [Self] {
    projects.moved(id, move)
  }
}

/// One choice in a Project settings picker.
nonisolated public struct ProjectSettingsChoice: Hashable, Sendable, Identifiable {
  /// The stored value.
  public var id: String
  /// What the picker shows.
  public var title: String

  /// Whether the selected host explicitly reports this choice cannot run.
  public var isDisabled: Bool

  /// Creates a choice.
  public init(id: String, title: String, isDisabled: Bool = false) {
    self.id = id
    self.title = title
    self.isDisabled = isDisabled
  }
}

/// The Project settings sheet's fields backed directly by ``ProjectSettings``.
nonisolated public struct ProjectSettingsDraft: Hashable, Sendable {
  /// Underlying core project settings record.
  public var settings: ProjectSettings

  /// The host id.
  public var hostID: String? {
    get { settings.hostId }
    set { settings.hostId = newValue }
  }
  /// The working directory on the host.
  public var workspace: String {
    get { settings.workspace ?? "" }
    set { settings.workspace = newValue }
  }
  /// Start each session in a fresh worktree.
  public var useWorktree: Bool {
    get { settings.useWorktree ?? false }
    set { settings.useWorktree = newValue }
  }
  /// The branch new worktrees fork from.
  public var baseBranch: String {
    get { settings.baseBranch ?? "" }
    set { settings.baseBranch = newValue }
  }
  /// The agent id.
  public var agentID: String? {
    get { settings.agentId }
    set { settings.agentId = newValue }
  }
  /// The model.
  public var model: String? {
    get { settings.model }
    set { settings.model = newValue }
  }
  /// The reasoning effort.
  public var effort: String? {
    get { settings.effort }
    set { settings.effort = newValue }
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
    self.settings = ProjectSettings(
      hostId: nil, workspace: "", useWorktree: false, baseBranch: "", agentId: nil, model: nil,
      effort: nil)
  }
}

/// The Project settings sheet (the web's `ProjectSettingsDialog`).
nonisolated public struct ProjectSettingsViewState: Hashable, Sendable {
  /// Whether the stored settings are loaded.
  public enum Phase: Hashable, Sendable {
    /// Reading them.
    case loading
    /// Ready to edit.
    case loaded
    /// They could not be read; saving is blocked so they are not overwritten.
    case failed(String)
  }

  /// The project's name.
  public var projectName: String
  /// Load state.
  public var phase: Phase
  /// Hosts to choose (online ones, the sandbox, and a stored host that is offline).
  public var hosts: [ProjectSettingsChoice] = []
  /// The chosen host is a machine (not the sandbox), so the folder field applies.
  public var hostTakesFolder = false
  /// The selected online machine whose folders can be read.
  public var browsableHost: ProjectSettingsChoice?
  /// Agents to choose.
  public var agents: [ProjectSettingsChoice] = []
  /// The Model field shows: the chosen agent's host lists models, or one is stored.
  public var showsModel = false
  /// The chosen agent's models.
  public var models: [ProjectSettingsChoice] = []
  /// The Effort field shows: the chosen model has effort levels, or one is stored.
  public var showsEffort = false
  /// The chosen model's effort levels.
  public var efforts: [ProjectSettingsChoice] = []
  /// A save is in flight.
  public var isSaving = false
  /// Why the last save failed.
  public var saveError: String?

  /// Creates the state.
  public init(projectName: String, phase: Phase) {
    self.projectName = projectName
    self.phase = phase
  }
}

/// The Project settings sheet's actions.
public struct ProjectSettingsActions {
  /// Saves the draft; the host closes the sheet once it is saved.
  public var save: @MainActor () -> Void
  /// Closes without saving.
  public var cancel: @MainActor () -> Void

  /// Reads a directory on the selected host.
  public var browse:
    (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?

  /// Creates actions.
  public init(
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void,
    browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)? = nil
  ) {
    self.browse = browse
    self.save = save
    self.cancel = cancel
  }
}

// MARK: - ProjectBoardState

// Mirrors of the core's project board (`omnigent-core` `project_board.rs`): the lanes, the cards
// in them and what dropping a card does are the core's; this is what the page draws.

/// One of the project board's lanes, left to right.
public typealias ProjectBoardLane = BoardLane

nonisolated extension BoardLane {
  /// All lanes, left to right.
  public static let allCases: [Self] = [.draft, .needsAttention, .working, .unread, .done]

  /// The lane itself.
  public var id: Self { self }

  /// Stable identifier suffix.
  public var rawValue: String {
    switch self {
    case .draft: "draft"
    case .needsAttention: "needsAttention"
    case .working: "working"
    case .unread: "unread"
    case .done: "done"
    }
  }

  /// The web's lane title.
  public var title: String { boardLaneTitle(lane: self) }

  /// The lane's SF Symbol.
  public var systemImage: String {
    switch self {
    case .draft: "pencil"
    case .needsAttention: "exclamationmark.bubble"
    case .working: "circle.dotted.circle"
    case .unread: "envelope.badge"
    case .done: "checkmark.circle"
    }
  }
}

/// One card: a session family, or a session on its own.
nonisolated public struct ProjectBoardCard: Hashable, Sendable, Identifiable {
  /// The family's head, or the lone session: what the card shows and opens.
  public var session: OmnigentUIComponents.SessionSummary
  /// Its row facts: harness, environment, repository, branch, draft.
  public var info: SessionRowInfo
  /// Every session it stands for, head first.
  public var memberIDs: [String]
  /// Its lane.
  public var lane: ProjectBoardLane
  /// A member has activity the user has not seen.
  public var isUnread: Bool
  /// Pending decisions the user can answer, for the Needs you capsule.
  public var requests: Int
  /// The opening sentences of the last reply; `nil` until read, or when there is none.
  public var preview: String?

  /// The head's id.
  public var id: String { session.id }

  /// Sessions nested under the head.
  public var nestedCount: Int { max(0, memberIDs.count - 1) }

  /// Creates a card.
  /// - Parameters:
  ///   - session: The head.
  ///   - info: Its row facts.
  ///   - memberIDs: Every member, head first; empty for the head alone.
  ///   - lane: Its lane.
  ///   - isUnread: A member is unread.
  ///   - requests: Pending decisions.
  ///   - preview: The last reply's opening sentences.
  public init(
    session: OmnigentUIComponents.SessionSummary, info: SessionRowInfo = SessionRowInfo(),
    memberIDs: [String] = [], lane: ProjectBoardLane, isUnread: Bool = false, requests: Int = 0,
    preview: String? = nil
  ) {
    self.session = session
    self.info = info
    self.memberIDs = memberIDs.isEmpty ? [session.id] : memberIDs
    self.lane = lane
    self.isUnread = isUnread
    self.requests = requests
    self.preview = preview
  }
}

/// One lane and the cards in it that match the filter.
nonisolated public struct ProjectBoardColumn: Hashable, Sendable, Identifiable {
  /// The lane.
  public var lane: ProjectBoardLane
  /// Its cards, in the board's order.
  public var cards: [ProjectBoardCard]

  /// The lane.
  public var id: ProjectBoardLane { lane }

  /// Creates a lane.
  /// - Parameters:
  ///   - lane: The lane.
  ///   - cards: Its cards.
  public init(lane: ProjectBoardLane, cards: [ProjectBoardCard] = []) {
    self.lane = lane
    self.cards = cards
  }
}

/// Where the board's sessions stand.
nonisolated public enum ProjectBoardPhase: Hashable, Sendable {
  /// The project's first page is loading.
  case loading
  /// It could not be read.
  case failed(message: String)
  /// Read; the lanes may still be empty.
  case loaded
}

/// A project's board (the web's project home): its sessions as cards in five status lanes, the
/// filter, New session's floating composer and a card's quick view beside the lanes.
nonisolated public struct ProjectBoardViewState: Hashable, Sendable {
  /// The project.
  public var project: SessionProject
  /// The lanes left to right, each with its cards.
  public var columns: [ProjectBoardColumn]
  /// Where its sessions stand.
  public var phase: ProjectBoardPhase
  /// More of its sessions are on the server.
  public var hasMore = false
  /// The next page is loading.
  public var isLoadingMore = false
  /// The filter's text.
  public var filter = ""
  /// The row details each card's line shows (the sidebar's Show choice).
  public var details: Set<SessionRowDetail> = [.updated]
  /// How the harness mark leads each card.
  public var harnessIcon = HarnessIconStyle.default
  /// Cards that just joined the board, outlined for a moment.
  public var arrivals: Set<String> = []
  /// The session open in quick view beside the lanes.
  public var quickViewID: String?
  /// New session's composer floats over the lanes.
  public var isComposerShown = false
  /// The projects a card can move to.
  public var projects: [SessionProject] = []
  /// The time ages are counted from; `nil` follows the clock.
  public var now: Date?

  /// Creates the state.
  /// - Parameters:
  ///   - project: The project.
  ///   - columns: The lanes; empty ones for each lane by default.
  ///   - phase: Where its sessions stand.
  public init(
    project: SessionProject,
    columns: [ProjectBoardColumn] = ProjectBoardLane.allCases.map { ProjectBoardColumn(lane: $0) },
    phase: ProjectBoardPhase = .loaded
  ) {
    self.project = project
    self.columns = columns
    self.phase = phase
  }

  /// What an empty lane says.
  public var emptyLabel: String {
    filter.trimmingCharacters(in: .whitespaces).isEmpty ? "No sessions" : "No matching sessions"
  }

  /// The card with this id, in any lane.
  /// - Parameter id: The head's id.
  /// - Returns: The card.
  public func card(_ id: String) -> ProjectBoardCard? {
    columns.lazy.flatMap(\.cards).first { $0.id == id }
  }

  /// The lane a phone opens on: the first with cards, else the first.
  public var openingLane: ProjectBoardLane {
    columns.first { !$0.cards.isEmpty }?.lane ?? .draft
  }
}

/// What the board can do. `nil` hides or disables the matching control.
public struct ProjectBoardActions {
  /// Opens a card's session in full.
  public var open: @MainActor (String) -> Void
  /// Shows a session in quick view beside the lanes, or closes it (`nil`); `nil` offers none.
  public var quickView: (@MainActor (String?) -> Void)?
  /// The filter's text changed.
  public var setFilter: (@MainActor (String) -> Void)?
  /// Whether a card in the first lane can drop on the second (the core's rule).
  public var accepts: @MainActor (ProjectBoardLane, ProjectBoardLane) -> Bool = { _, _ in false }
  /// A card dropped on a lane that accepts it.
  public var drop: (@MainActor (ProjectBoardCard, ProjectBoardLane) -> Void)?
  /// Marks a card read (`false`) or unread (`true`), as its menu does.
  public var setUnread: (@MainActor (ProjectBoardCard, Bool) -> Void)?
  /// Reads a card's reply preview, for its head as it is now.
  public var loadPreview: (@MainActor (ProjectBoardCard) async -> Void)?
  /// Reads the next page of the project's sessions.
  public var loadMore: (@MainActor () -> Void)?
  /// Reads the project's sessions again after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Shows or hides New session's composer.
  public var toggleComposer: (@MainActor () -> Void)?
  /// The session row's actions, for each card's menu.
  public var sessions = SessionListActions()

  /// Creates actions.
  /// - Parameter open: Opens a card's session.
  public init(open: @escaping @MainActor (String) -> Void) {
    self.open = open
  }
}

// MARK: - TasksState

/// Where a task stands (the core's `StepState`).
public typealias TaskState = OmnigentCoreFFI.StepState

/// What a task's menu asks the agent (the core's `TaskAction`).
public typealias TaskMenuAction = OmnigentCoreFFI.TaskAction

/// The line under a task's name (the core's `TaskDetail`).
public typealias TaskDetailLine = OmnigentCoreFFI.TaskDetail

/// One status in a task's history (the core's `TaskHistoryEntry`).
public typealias TaskHistoryLine = OmnigentCoreFFI.TaskHistoryEntry

/// A count after the tasks' summary: "2 running" (the core's `TaskCount`).
public typealias TaskCountLine = OmnigentCoreFFI.TaskCount

/// One task's row in the Tasks tab (the core's `TaskRow`).
public typealias TaskRowState = OmnigentCoreFFI.TaskRow

/// The tasks the tab lists, with their summary (the core's `TasksView`).
public typealias TaskListState = OmnigentCoreFFI.TasksView

nonisolated extension TaskAction {
  /// Continue a stopped task.
  public static var resume: Self { .`continue` }

  /// Stable identifier key matching the web action verbs.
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
  /// Plain text.
  public static func text(_ text: String) -> Self { .text(text: text) }

  /// "Started 3m ago · text".
  public static func started(since: Date, text: String?) -> Self {
    .started(at: Int64(since.timeIntervalSince1970), text: text)
  }
}

nonisolated extension TaskHistoryEntry: @retroactive Identifiable {
  /// What the status was.
  public var state: TaskState {
    get {
      switch status {
      case .started: .running
      case .done: .done
      case .needsInput: .needsInput
      case .failed: .failed
      }
    }
    set {
      switch newValue {
      case .done: status = .done
      case .needsInput: status = .needsInput
      case .failed: status = .failed
      case .waiting, .ready, .running, .stopped: status = .started
      }
    }
  }

  /// When the status was recorded.
  public var date: Date {
    get { Date(timeIntervalSince1970: TimeInterval(createdAt)) }
    set { createdAt = Int64(newValue.timeIntervalSince1970) }
  }

  /// Creates a history entry using UI state and date values.
  public init(
    id: String, label: String, state: TaskState, text: String?, date: Date, restarted: Bool
  ) {
    let status: StepStatus =
      switch state {
      case .done: .done
      case .needsInput: .needsInput
      case .failed: .failed
      case .waiting, .ready, .running, .stopped: .started
      }
    self.init(
      id: id, status: status, label: label, text: text,
      createdAt: Int64(date.timeIntervalSince1970), restarted: restarted)
  }
}

nonisolated extension TaskRow: @retroactive Identifiable {
  /// An item of the agent's own list, which has no history.
  public var isNative: Bool {
    get { native }
    set { native = newValue }
  }

  /// When a done or failed task ended.
  public var endedDate: Date? {
    get { endedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    set { endedAt = newValue.map { Int64($0.timeIntervalSince1970) } }
  }

  /// When its current attempt started; a running task counts up from it.
  public var runningSince: Date? {
    get { countsUp ? startedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } : nil }
    set {
      startedAt = newValue.map { Int64($0.timeIntervalSince1970) }
      countsUp = newValue != nil
    }
  }

  /// What its menu offers.
  public var menuItem: TaskMenuItem? {
    get {
      guard let action, let actionTitle else { return nil }
      return TaskMenuItem(kind: action, title: actionTitle)
    }
    set {
      action = newValue?.kind
      actionTitle = newValue?.title
    }
  }

  /// The chat marker key or row id linked to this task.
  public var markerRowID: String? {
    get { markerId }
    set { markerId = newValue }
  }

  /// The tasks it waits on, by name.
  public var dependsOn: [String] {
    get { dependsOnNames }
    set { dependsOnNames = newValue }
  }

  /// Creates a task row from UI values.
  public init(
    id: String, number: Int, name: String, state: TaskState, stateLabel: String,
    isNative: Bool = false, detail: TaskDetailLine? = nil, endedAt: Date? = nil,
    runningSince: Date? = nil, action: TaskMenuItem? = nil,
    markerRowID: String? = nil, dependsOn: [String] = [], goal: String? = nil,
    history: [TaskHistoryLine] = []
  ) {
    self.init(
      id: id, number: UInt32(max(0, number)), name: name, state: state, stateLabel: stateLabel,
      native: isNative, detail: detail, goal: goal,
      endedAt: endedAt.map { Int64($0.timeIntervalSince1970) },
      startedAt: runningSince.map { Int64($0.timeIntervalSince1970) },
      countsUp: runningSince != nil, action: action?.kind, actionTitle: action?.title,
      markerId: markerRowID, failedNames: [], dependsOnNames: dependsOn, pendingNames: [],
      history: history)
  }
}

nonisolated extension TasksView {
  /// When the plan or a status last changed.
  public var updatedDate: Date? {
    get { updatedAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    set { updatedAt = newValue.map { Int64($0.timeIntervalSince1970) } }
  }

  /// A disabled "Stopping…" shows in the stop control's place, from Stop until the run stops.
  public var isStopping: Bool {
    get { stopping }
    set { stopping = newValue }
  }

  /// Creates a task list from UI values.
  public init(
    planName: String? = nil, updatedAt: Date? = nil, summary: String,
    counts: [TaskCountLine] = [], paused: String? = nil, canStop: Bool = false,
    isStopping: Bool = false, canContinue: Bool = false, fromPlan: Bool = false,
    rows: [TaskRowState]
  ) {
    self.init(
      planName: planName, workflowId: nil, fromPlan: fromPlan,
      native: rows.allSatisfy(\.native),
      updatedAt: updatedAt.map { Int64($0.timeIntervalSince1970) },
      summary: summary, finished: UInt32(rows.count { $0.state == .done }), preview: nil,
      counts: counts, paused: paused, canStop: canStop, stopping: isStopping,
      canContinue: canContinue, rows: rows)
  }
}

/// A task's menu item: what it asks and its title.
nonisolated public struct TaskMenuItem: Hashable, Sendable {
  /// What it asks.
  public var kind: TaskMenuAction
  /// "Run", "Continue", "Retry", "Stop".
  public var title: String

  /// An item.
  public init(kind: TaskMenuAction, title: String) {
    self.kind = kind
    self.title = title
  }
}

/// What the Tasks tab shows.
nonisolated public enum TasksPanelState: Hashable, Sendable {
  /// The journal is being read.
  case loading
  /// The journal could not be read.
  case failed(String)
  /// No tasks yet.
  case empty
  /// The tasks.
  case loaded(TaskListState)
}

/// The Tasks tab's content and what it can ask for.
public struct TasksPanelContent {
  /// What it shows.
  public var state: TasksPanelState
  /// Maps each task's `markerId` to its transcript row id; `nil` treats `markerId` directly as the row id.
  public var markerRows: [String: String]?
  /// A task to scroll to and flash, from its chat marker; cleared through ``shown``.
  public var taskToShow: String?
  /// Runs a task's menu action.
  public var perform: @MainActor (TaskMenuAction, TaskRowState) -> Void
  /// The plan's stop control.
  public var stop: @MainActor () -> Void
  /// The plan's play control.
  public var continuePlan: @MainActor () -> Void
  /// Scrolls the chat to a task's marker row.
  public var showInChat: @MainActor (String) -> Void
  /// Reads the journal again after a failure.
  public var retry: @MainActor () -> Void
  /// The tab scrolled to ``taskToShow``.
  public var shown: @MainActor () -> Void
  /// The plan's steps as a graph; `nil` hides View the plan on the graph.
  public var graph: WorkflowGraphState?
  /// Save as workflow; `nil` hides it.
  public var saveAsWorkflow: WorkflowSaveSource?
  /// Run a workflow from the empty tab; `nil` leaves the link out.
  public var runWorkflow: WorkflowRunSource?
  /// The session's current run of the plan's workflow, for "Ran N workflows" below the tasks;
  /// `nil` while it started none.
  public var workflowRun: WorkflowRunRowState?
  /// What that run's rows can do.
  public var workflowRunActions = WorkflowDetailActions()
  /// Reads that run again, as the tab shows and as its tasks change.
  public var loadWorkflowRun: (@MainActor () async -> Void)?

  /// Resolves the transcript row id for a task's marker, or `nil` when none is shown.
  public func markerRowID(for row: TaskRowState) -> String? {
    guard let marker = row.markerId else { return nil }
    return markerRows.map { $0[marker] } ?? marker
  }

  /// Content.
  public init(
    state: TasksPanelState, markerRows: [String: String]? = nil, taskToShow: String? = nil,
    perform: @escaping @MainActor (TaskMenuAction, TaskRowState) -> Void = { _, _ in },
    stop: @escaping @MainActor () -> Void = {},
    continuePlan: @escaping @MainActor () -> Void = {},
    showInChat: @escaping @MainActor (String) -> Void = { _ in },
    retry: @escaping @MainActor () -> Void = {}, shown: @escaping @MainActor () -> Void = {}
  ) {
    self.state = state
    self.markerRows = markerRows
    self.taskToShow = taskToShow
    self.perform = perform
    self.stop = stop
    self.continuePlan = continuePlan
    self.showInChat = showInChat
    self.retry = retry
    self.shown = shown
  }
}

/// The Tasks tab in the right panel, read when the panel draws, so the tasks redraw only it.
public struct TasksSlot {
  /// Whether the tab shows.
  public var isShown: @MainActor () -> Bool
  /// What it shows.
  public var content: @MainActor () -> TasksPanelContent

  /// A slot.
  public init(
    isShown: @escaping @MainActor () -> Bool = { true },
    content: @escaping @MainActor () -> TasksPanelContent
  ) {
    self.isShown = isShown
    self.content = content
  }
}

/// What the Tasks tab lists, for the chat's task markers.
nonisolated public enum ListedTasks: Hashable, Sendable {
  /// The tab does not show, so markers link nowhere.
  case hidden
  /// The tab shows these tasks.
  case shown(Set<String>)

  /// Whether the tab shows.
  public var isShown: Bool { self != .hidden }

  /// Whether the tab lists `task`.
  public func contains(_ task: String) -> Bool {
    if case .shown(let tasks) = self { return tasks.contains(task) }
    return false
  }
}

/// How the transcript's task markers link to the Tasks tab (the web's `TaskMarkersProvider`).
/// A chat keeps one, so the environment holding it stays the same as the tasks change; a marker
/// reads them as it draws.
public final class TaskMarkerLinks {
  /// What the tab lists now; a marker of another task links nowhere.
  public var listed: @MainActor () -> ListedTasks
  /// Opens the Tasks tab, at a task when given one.
  public var open: @MainActor (String?) -> Void

  /// Links that read the tasks through `listed`.
  public init(
    listed: @escaping @MainActor () -> ListedTasks = { .hidden },
    open: @escaping @MainActor (String?) -> Void = { _ in }
  ) {
    self.listed = listed
    self.open = open
  }

  /// Links to a fixed list of tasks.
  public convenience init(taskIDs: Set<String>, open: @escaping @MainActor (String?) -> Void) {
    self.init(listed: { .shown(taskIDs) }, open: open)
  }
}
