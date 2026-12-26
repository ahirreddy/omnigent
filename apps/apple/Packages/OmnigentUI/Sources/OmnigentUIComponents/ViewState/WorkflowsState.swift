import Foundation
public import OmnigentCoreFFI

/// One saved workflow row in the Run a workflow picker, backed by ``SavedWorkflow``.
@dynamicMemberLookup
nonisolated public struct WorkflowRowState: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  var (workflow, isBusy): (SavedWorkflow, Bool)
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, SavedWorkflow> { \.workflow }
  /// Workflow id.
  public var id: String { workflow.id }
  var sharedBy: String? {
    get { workflow.sharedWithMe ? (workflow.ownerDisplayName ?? "someone else") : nil }
    set { (workflow.sharedWithMe, workflow.ownerDisplayName) = (newValue != nil, newValue) }
  }
  var isReadOnly: Bool { workflow.sharedWithMe }
  /// Creates a row from a core workflow record.
  public init(_ workflow: SavedWorkflow, isBusy: Bool = false) { (self.workflow, self.isBusy) = (workflow, isBusy) }
}
/// Payload sent when running a workflow from the composer.
nonisolated public struct RunWorkflowRequest: Hashable, Sendable {
  /// New workflow description or additional details for a saved workflow.
  public var description: String
  /// Whether to review the plan before executing.
  public var reviewPlanFirst: Bool
  /// Target saved workflow id, or `nil` for a new workflow.
  public var savedWorkflowID: String?
}
/// Filtered saved workflows offered by the Run a workflow picker.
nonisolated public struct RunWorkflowChoices: Hashable, Sendable {
  /// Matching saved workflows with plans.
  public var rows: [WorkflowRowState] = []
  /// Whether any runnable saved workflow exists.
  public var hasAny = false
  /// Whether more workflows can be loaded.
  public var hasMore = false
  /// Whether more workflows are loading.
  public var isLoadingMore = false
  /// Creates empty workflow choices.
  public init() {}
}
/// Source powering Run a workflow from the composer.
public struct WorkflowRunSource {
  var choices: @MainActor (String) -> RunWorkflowChoices
  var loadMore: (@MainActor () -> Void)?
  var refresh: @MainActor () -> Void
  var blockedReason: @MainActor () -> String?
  var run: @MainActor (RunWorkflowRequest) -> Void
  var draft: @MainActor () -> String
  /// Creates a workflow run source.
  public init(
    choices: @escaping @MainActor (String) -> RunWorkflowChoices, loadMore: (@MainActor () -> Void)? = nil,
    refresh: @escaping @MainActor () -> Void = {}, blockedReason: @escaping @MainActor () -> String? = { nil },
    run: @escaping @MainActor (RunWorkflowRequest) -> Void, draft: @escaping @MainActor () -> String = { "" }
  ) { (self.choices, self.loadMore, self.refresh, self.blockedReason, self.run, self.draft) = (choices, loadMore, refresh, blockedReason, run, draft) }
}
/// Source powering Save as workflow.
public struct WorkflowSaveSource {
  var (initialName, disabledReason): (String, String?)
  var blockedReason: @MainActor () -> String?
  var save: @MainActor (String) -> Void
  /// Creates a workflow save source.
  public init(initialName: String, disabledReason: String? = nil, blockedReason: @escaping @MainActor () -> String? = { nil }, save: @escaping @MainActor (String) -> Void) {
    (self.initialName, self.disabledReason, self.blockedReason, self.save) = (initialName, disabledReason, blockedReason, save)
  }
}
/// How the sidebar orders projects.
nonisolated public enum ProjectSort: String, Hashable, Sendable, CaseIterable {
  case alphabetical, manual
  var title: String { self == .alphabetical ? "Alphabetically" : "Manual order" }
}
nonisolated enum ProjectMove: String, Hashable, Sendable, CaseIterable, Identifiable {
  case upOne, downOne, top, bottom
  var id: String { rawValue }
  var title: String { pick("Move up", "Move down", "Move to top", "Move to bottom") }
}
extension SessionProject {
  static func moved(_ projects: [Self], id: String, _ move: ProjectMove) -> [Self] { projects.moved(id, move) }
}
/// One choice in a Project settings picker.
nonisolated public struct ProjectSettingsChoice: Hashable, Sendable, Identifiable {
  /// Stored option value.
  public var id: String
  var (title, isDisabled): (String, Bool)
  /// Creates a picker choice.
  public init(id: String, title: String, isDisabled: Bool = false) { (self.id, self.title, self.isDisabled) = (id, title, isDisabled) }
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
  var workspace: String {
    get { settings.workspace ?? "" }
    set { settings.workspace = newValue }
  }
  var useWorktree: Bool {
    get { settings.useWorktree ?? false }
    set { settings.useWorktree = newValue }
  }
  var baseBranch: String {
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
    (resolved.workspace, resolved.useWorktree, resolved.baseBranch) = (settings.workspace ?? "", settings.useWorktree ?? alwaysUseWorktree, settings.baseBranch ?? "")
    self.settings = resolved
  }
  /// Creates an empty draft.
  public init() { settings = ProjectSettings(hostId: nil, workspace: "", useWorktree: false, baseBranch: "", agentId: nil, model: nil, effort: nil) }
}
/// Project settings sheet view state.
nonisolated public struct ProjectSettingsViewState: Hashable, Sendable {
  /// Load state of stored project settings.
  public enum Phase: Hashable, Sendable {
    case loading, loaded
    case failed(String)
  }
  var (projectName, phase): (String, Phase)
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
  public init(projectName: String, phase: Phase) { (self.projectName, self.phase) = (projectName, phase) }
}
/// Actions for the Project settings sheet.
public struct ProjectSettingsActions {
  var (save, cancel): (@MainActor () -> Void, @MainActor () -> Void)
  var browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Creates project settings actions.
  public init(save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void, browse: (@MainActor (String, String?) async -> Result<FolderListing, FolderBrowseError>)? = nil) {
    (self.browse, self.save, self.cancel) = (browse, save, cancel)
  }
}
/// Set of tasks currently listed in the Tasks tab, for chat task markers.
nonisolated public enum ListedTasks: Hashable, Sendable {
  case hidden
  case shown(Set<String>)
  var isShown: Bool { self != .hidden }
  func contains(_ task: String) -> Bool { if case .shown(let tasks) = self { tasks.contains(task) } else { false } }
}
/// Reference-stable link target connecting chat task markers to the Tasks tab.
public final class TaskMarkerLinks {
  /// Evaluates currently listed task ids.
  public var listed: @MainActor () -> ListedTasks
  /// Opens the Tasks tab, optionally focusing a task id.
  public var open: @MainActor (String?) -> Void
  /// Creates dynamic task marker links.
  public init(listed: @escaping @MainActor () -> ListedTasks = { .hidden }, open: @escaping @MainActor (String?) -> Void = { _ in }) {
    (self.listed, self.open) = (listed, open)
  }
  convenience init(taskIDs: Set<String>, open: @escaping @MainActor (String?) -> Void) { self.init(listed: { .shown(taskIDs) }, open: open) }
}
