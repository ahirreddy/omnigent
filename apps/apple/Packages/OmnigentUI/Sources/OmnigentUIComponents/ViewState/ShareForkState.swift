public import Foundation
public import OmnigentCoreFFI

/// One person or group granted access to a shared session.
nonisolated public struct ShareGrant: Hashable, Sendable, Identifiable {
  /// Access level for a grant.
  public enum Role: String, Hashable, Sendable, CaseIterable {
    case read
    case edit
    /// Display label.
    public var title: String { self == .read ? "Read" : "Edit" }
  }
  /// Stable grant identifier.
  public var id: String
  /// User email or group name.
  public var principal: String
  /// Granted access role.
  public var role: Role
  /// Creates a share grant.
  public init(id: String, principal: String, role: Role) {
    (self.id, self.principal, self.role) = (id, principal, role)
  }
}
/// Share sheet view state.
nonisolated public struct ShareViewState: Hashable, Sendable {
  /// Available general access options.
  public var generalAccessOptions: [String]
  /// Selected general access option.
  public var generalAccess: String
  /// Whether view-access users can browse workspace files.
  public var workspaceFiles: Bool
  /// Explicit user and group grants.
  public var grants: [ShareGrant]
  /// Shareable session URL.
  public var link: URL?
  /// Mobile QR code session URL.
  public var mobileLink: URL?
  /// Whether a share mutation is in flight.
  public var isSaving: Bool
  /// Last save failure message.
  public var errorMessage: String?
  /// Allowed grant roles.
  public var roles: [ShareGrant.Role] = ShareGrant.Role.allCases
  /// Whether the server restricts sharing to read-only.
  public var isReadOnlySharing = false
  /// Reason sharing is blocked for this session's directory, if any.
  public var blockedReason: String?
  /// Managing automation name when shares are synced from an automation.
  public var managedBy: String?
  /// Creates share sheet state.
  public init(
    generalAccessOptions: [String] = ["Restricted", "Anyone in the workspace can view"],
    generalAccess: String = "Restricted", workspaceFiles: Bool = false, grants: [ShareGrant] = [],
    link: URL? = nil, isSaving: Bool = false, errorMessage: String? = nil
  ) {
    (self.generalAccessOptions, self.generalAccess) = (generalAccessOptions, generalAccess)
    (self.workspaceFiles, self.grants, self.link) = (workspaceFiles, grants, link)
    (self.isSaving, self.errorMessage) = (isSaving, errorMessage)
  }
}
/// Actions for the Share sheet.
public struct ShareActions {
  /// Read currently open workspace file link when showing the Share sheet.
  public var mobileFile: (@MainActor () -> (path: String, link: URL)?)?
  /// Ensure workspace file sharing is enabled before displaying a file QR code.
  public var prepareMobileFile: (@MainActor () async -> Bool)?
  /// Update general access selection.
  public var setGeneralAccess: (@MainActor (String) -> Void)?
  /// Toggle workspace file browsing.
  public var setWorkspaceFiles: (@MainActor (Bool) -> Void)?
  /// Grant access to a principal with a role.
  public var addGrant: (@MainActor (String, ShareGrant.Role) -> Void)?
  /// Update an existing grant's role.
  public var setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)?
  /// Revoke an existing grant.
  public var removeGrant: (@MainActor (ShareGrant) -> Void)?
  /// Open the managing automation's share sheet.
  public var openManagingAutomation: (@MainActor () -> Void)?
  /// Creates share sheet actions.
  public init(
    setGeneralAccess: (@MainActor (String) -> Void)? = nil,
    setWorkspaceFiles: (@MainActor (Bool) -> Void)? = nil,
    addGrant: (@MainActor (String, ShareGrant.Role) -> Void)? = nil,
    setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)? = nil,
    removeGrant: (@MainActor (ShareGrant) -> Void)? = nil
  ) {
    (self.setGeneralAccess, self.setWorkspaceFiles) = (setGeneralAccess, setWorkspaceFiles)
    (self.addGrant, self.setRole, self.removeGrant) = (addGrant, setRole, removeGrant)
  }
}
/// Fork/clone dialog view state.
nonisolated public struct ForkViewState: Hashable, Sendable, Identifiable {
  /// Kind of fork operation.
  public enum Kind: Hashable, Sendable {
    case session
    case fromMessage(rowID: String)
    case anotherDirectory
  }
  /// Stable dialog identifier.
  public var id: String
  /// Fork operation kind.
  public var kind: Kind
  /// Available target agents.
  public var agents: [CreationAgent]
  /// Selected agent id.
  public var agentID: String
  /// Target directory path.
  public var directory: String
  /// Recent directory choices.
  public var recentDirectories: [String]
  /// Whether the copy requires selecting a host or sandbox destination.
  public var needsDestination = true
  /// Whether the hosts/agents catalog is loading.
  public var isLoadingCatalog = false
  /// Whether the host is verifying the chosen directory.
  public var isCheckingDirectory = false
  /// Whether creation has started and the sheet may close.
  public var isCreating = false
  /// Placeholder title when none is typed.
  public var namePlaceholder = "Fork of the original"
  /// Directory rejected by the host, cleared on edit.
  public var rejectedDirectory: String?
  /// Whether the fork request is in flight.
  public var isForking: Bool
  /// Last attempt error message.
  public var errorMessage: String?
  /// Reason starting the copy is unavailable, if any.
  public var startUnavailableReason: String?
  /// Host, sandbox, model, effort, and approval options.
  public var options = ForkOptions()
  /// Creates fork dialog state.
  public init(
    id: String, kind: Kind, agents: [CreationAgent], agentID: String, directory: String,
    recentDirectories: [String] = [], isForking: Bool = false, errorMessage: String? = nil,
    startUnavailableReason: String? = nil
  ) {
    (self.id, self.kind, self.agents, self.agentID) = (id, kind, agents, agentID)
    (self.directory, self.recentDirectories) = (directory, recentDirectories)
    (self.isForking, self.errorMessage) = (isForking, errorMessage)
    self.startUnavailableReason = startUnavailableReason
  }
  /// Validates the selected destination before submission, returning a blocking message or `nil`.
  public func startProblem(_ choices: ForkChoices) -> String? {
    guard needsDestination else { return nil }
    if isLoadingCatalog { return "Loading hosts…" }
    if choices.isSandbox {
      guard kind != .anotherDirectory, options.offersSandbox else {
        return "Choose an available host."
      }
      if options.isCheckingBranches { return "Checking current branches…" }
      if let problem = options.sandboxProblem { return problem }
      if options.modelSelection.map({ $0 != choices.selection }) == true || options.isLoadingModels
      {
        return "Loading models…"
      }
      return options.modelProblem
    }
    return hostProblem(choices)
  }
  private func hostProblem(_ choices: ForkChoices) -> String? {
    guard let id = choices.hostID else {
      return startUnavailableReason ?? "Choose a host to continue on."
    }
    guard let host = options.hosts.first(where: { $0.id == id }) else {
      return options.hosts.isEmpty
        ? (startUnavailableReason ?? "Choose an available host.") : "Choose an available host."
    }
    if let reason = host.unavailableReason { return reason }
    guard let path = choices.directory.trimmedNonEmpty else {
      return "Choose a working directory."
    }
    return HostMoveRules.resolvedWorkspace(path, home: "/") == nil || path.contains("\0")
      ? "Enter an absolute directory or a path under ~/." : nil
  }
  /// Dialog title.
  public var title: String { kindCopy.title }
  /// Confirm button verb.
  public var verb: String { kindCopy.verb }
  private var kindCopy: (title: String, verb: String) {
    switch kind {
    case .session: ("Clone session", "Clone")
    case .fromMessage: ("Fork from this response", "Fork")
    case .anotherDirectory: ("Continue in another directory", "Continue")
    }
  }
  var initialChoices: ForkChoices {
    var initial = ForkChoices(agentID: agentID, directory: directory, start: needsDestination)
    guard needsDestination else { return initial }
    initial.hostID = options.sourceHostID
    let available = options.hosts.first { $0.unavailableReason == nil }
    let sameProvider = options.sandboxes.first {
      $0.provider != nil && $0.provider == options.sourceSandboxProvider
    }
    if options.offersSandbox, kind != .anotherDirectory,
      sameProvider != nil || available == nil
    {
      initial.selectHost(
        nil, sandbox: true, provider: (sameProvider ?? options.sandboxes.first)?.provider)
    } else if let host = available ?? options.hosts.first {
      initial.selectHost(host.id)
    }
    return initial
  }
}
/// Actions for the fork dialog.
public struct ForkActions {
  /// Notify when the sheet disappears to release active requests.
  public var disappeared: (@MainActor () -> Void)?
  /// Execute the fork with the user's choices.
  public var forkWith: @MainActor (ForkChoices) -> Void
  /// Load models when agent, host, or sandbox provider changes.
  public var selectionChanged: (@MainActor (ForkSelection) -> Void)?
  /// Notify when a sandbox provider is chosen to load profiles and repositories.
  public var sandboxSelected: (@MainActor (_ provider: String?) -> Void)?
  /// Sandbox repository picker actions.
  public var repositories: SandboxRepositoriesActions?
  /// Sandbox profile picker actions.
  public var profiles: SandboxProfilesActions?
  /// Browse a directory on a host (`nil` path for home).
  public var browse:
    (
      @MainActor (_ hostID: String?, _ path: String?) async -> Result<
        FolderListing, FolderBrowseError
      >
    )?
  /// Dismiss the fork dialog.
  public var cancel: @MainActor () -> Void
  /// Creates fork actions.
  public init(
    forkWith: @escaping @MainActor (ForkChoices) -> Void,
    selectionChanged: (@MainActor (ForkSelection) -> Void)? = nil,
    cancel: @escaping @MainActor () -> Void
  ) { (self.forkWith, self.selectionChanged, self.cancel) = (forkWith, selectionChanged, cancel) }
}

// MARK: - ForkOptionsState
/// Host destination option for the fork dialog.
public typealias ForkHostOption = OmnigentCoreFFI.ForkHost
/// New-sandbox destination option for the fork dialog.
public typealias ForkSandboxOption = OmnigentCoreFFI.SandboxProviderOption
nonisolated extension ForkHost: @retroactive Identifiable {
  /// Host id.
  public var id: String { hostId }
}
nonisolated extension SandboxProviderOption: @retroactive Identifiable {
  /// Provider id, or empty string for the server default.
  public var id: String { provider ?? "" }
  /// Creates a sandbox provider option with `maxRepos = 1`.
  public init(provider: String?, label: String) {
    self.init(provider: provider, label: label, maxRepos: 1)
  }
}
/// Run-configuration options offered by the fork dialog.
nonisolated public struct ForkOptions: Hashable, Sendable {
  /// Source host id eligible for directory reuse.
  public var sourceHostID: String?
  /// Preferred sandbox provider from the source session.
  public var sourceSandboxProvider: String?
  /// Selection whose models are currently shown.
  public var modelSelection: ForkSelection?
  /// Whether destination models are loading.
  public var isLoadingModels = false
  /// Advisory notice when model preview is unavailable.
  public var modelNotice: String?
  /// Blocking error when the destination cannot run the agent.
  public var modelProblem: String?
  /// Suggested compatible model id.
  public var selectedModel: String?
  /// Suggested reasoning effort.
  public var selectedEffort: String?
  /// Efforts supported by the destination's default model.
  public var defaultEfforts: [String] = []
  /// Original session's approval mode.
  public var originalApprovalMode: String?
  /// Candidate hosts, source host first.
  public var hosts: [ForkHostOption]
  /// Whether forking into a new sandbox is offered.
  public var offersSandbox: Bool
  /// Available sandbox provider options.
  public var sandboxes: [ForkSandboxOption]
  /// Sandbox repository picker state.
  public var repositories: SandboxRepositoriesState
  /// Whether original repositories are being checked for current branches.
  public var isCheckingBranches: Bool
  /// Sandbox profile picker state, when profiles apply.
  public var profiles: SandboxProfilesState?
  /// Validation error blocking sandbox launch.
  public var sandboxProblem: String?
  /// Available models for the selected agent and destination.
  public var models: [ModelOption]
  /// Approval mode options keyed by agent id.
  public var approvalModes: [String: [ApprovalModeOption]]
  /// Harness display names keyed by agent id.
  public var harnessNames: [String: String] = [:]
  /// Creates fork options.
  public init(
    hosts: [ForkHostOption] = [], offersSandbox: Bool = false,
    sandboxes: [ForkSandboxOption] = [],
    repositories: SandboxRepositoriesState = SandboxRepositoriesState(),
    isCheckingBranches: Bool = false, profiles: SandboxProfilesState? = nil,
    models: [ModelOption] = [], approvalModes: [String: [ApprovalModeOption]] = [:]
  ) {
    (self.hosts, self.offersSandbox, self.sandboxes) = (hosts, offersSandbox, sandboxes)
    (self.repositories, self.isCheckingBranches) = (repositories, isCheckingBranches)
    (self.profiles, self.models, self.approvalModes) = (profiles, models, approvalModes)
  }
}
/// Key identifying which model catalog applies in the fork dialog.
nonisolated public struct ForkSelection: Hashable, Sendable {
  /// Selected agent id.
  public let agentID: String
  /// Selected host id when targeting a host.
  public let hostID: String?
  /// Whether targeting a fresh sandbox.
  public let isSandbox: Bool
  /// Selected sandbox provider, or `nil` for default.
  public let provider: String?
}
/// User selections submitted from the fork dialog.
nonisolated public struct ForkChoices: Hashable, Sendable {
  /// Target agent id.
  public var agentID: String
  /// Target directory path.
  public var directory: String
  /// Whether to start the copy immediately.
  public var start: Bool
  /// Target host id; `nil` inherits source.
  public var hostID: String?
  /// Whether to launch in a new sandbox.
  public var isSandbox = false
  /// Selected sandbox provider, or `nil` for default.
  public var sandboxProvider: String?
  /// Model override; `nil` inherits source.
  public var model: String?
  /// Reasoning effort override; `nil` inherits source.
  public var effort: String?
  /// Explicit approval mode override; `nil` inherits original.
  public var approvalMode: String?
  /// Optional new worktree branch name.
  public var branch = ""
  /// Optional custom title.
  public var title = ""
  /// Model-catalog key derived from the current destination and agent.
  public var selection: ForkSelection {
    ForkSelection(
      agentID: agentID, hostID: isSandbox ? nil : hostID, isSandbox: isSandbox,
      provider: isSandbox ? sandboxProvider : nil)
  }
  mutating func selectHost(_ id: String?, sandbox: Bool = false, provider: String? = nil) {
    guard hostID != id || isSandbox != sandbox || sandboxProvider != provider else { return }
    isSandbox = sandbox
    sandboxProvider = provider
    hostID = id
    model = nil
    effort = nil
    directory = ""
    branch = ""
  }
  mutating func selectAgent(_ id: String) {
    guard agentID != id else { return }
    agentID = id
    model = nil
    effort = nil
    approvalMode = nil
  }
  /// Creates fork choices.
  public init(agentID: String, directory: String, start: Bool, hostID: String? = nil) {
    (self.agentID, self.directory, self.start, self.hostID) = (agentID, directory, start, hostID)
  }
}
