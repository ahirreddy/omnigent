public import Foundation

/// One person or group with access to a shared session.
nonisolated public struct ShareGrant: Hashable, Sendable, Identifiable {
  /// Read or edit.
  public enum Role: String, Hashable, Sendable, CaseIterable {
    /// Read.
    case read
    /// Edit.
    case edit

    /// The label.
    public var title: String { self == .read ? "Read" : "Edit" }
  }

  /// Stable id.
  public var id: String
  /// Email or group name.
  public var principal: String
  /// Role.
  public var role: Role

  /// Creates a grant.
  /// - Parameters:
  ///   - id: Id.
  ///   - principal: Email or group.
  ///   - role: Role.
  public init(id: String, principal: String, role: Role) {
    self.id = id
    self.principal = principal
    self.role = role
  }
}

/// The Share sheet ("Share this session").
nonisolated public struct ShareViewState: Hashable, Sendable {
  /// General access choices, for example "Restricted" or "Anyone in the workspace can view".
  public var generalAccessOptions: [String]
  /// The selected general access.
  public var generalAccess: String
  /// "Let people with view access browse this session's files".
  public var workspaceFiles: Bool
  /// Grants.
  public var grants: [ShareGrant]
  /// The session link.
  public var link: URL?
  /// Basename-less mobile URL for the session QR code.
  public var mobileLink: URL?
  /// A change is being saved.
  public var isSaving: Bool
  /// The last save failed.
  public var errorMessage: String?
  /// The roles a grant can have: Read alone on a read-only sharing server.
  public var roles: [ShareGrant.Role] = ShareGrant.Role.allCases
  /// The server allows read-only sharing only, so the sheet says so.
  public var isReadOnlySharing = false
  /// Why this session can't be shared at all (its folder is a home or root directory); new
  /// grants are then off, and existing ones can still be removed.
  public var blockedReason: String?
  /// The automation that keeps the session's shares, by name; the sheet says so.
  public var managedBy: String?

  /// Creates share state.
  /// - Parameters:
  ///   - generalAccessOptions: Choices.
  ///   - generalAccess: Selected.
  ///   - workspaceFiles: Files browsing.
  ///   - grants: Grants.
  ///   - link: Link.
  ///   - isSaving: Saving.
  ///   - errorMessage: Error.
  public init(
    generalAccessOptions: [String] = ["Restricted", "Anyone in the workspace can view"],
    generalAccess: String = "Restricted", workspaceFiles: Bool = false, grants: [ShareGrant] = [],
    link: URL? = nil, isSaving: Bool = false, errorMessage: String? = nil
  ) {
    self.generalAccessOptions = generalAccessOptions
    self.generalAccess = generalAccess
    self.workspaceFiles = workspaceFiles
    self.grants = grants
    self.link = link
    self.isSaving = isSaving
    self.errorMessage = errorMessage
  }
}

/// Share sheet actions.
public struct ShareActions {
  /// The currently open workspace file, read only when showing the Share sheet.
  public var mobileFile: (@MainActor () -> (path: String, link: URL)?)?
  /// Confirms workspace sharing before showing the QR code for a file.
  public var prepareMobileFile: (@MainActor () async -> Bool)?
  /// Change general access.
  public var setGeneralAccess: (@MainActor (String) -> Void)?
  /// Toggle workspace files.
  public var setWorkspaceFiles: (@MainActor (Bool) -> Void)?
  /// Add a person with a role.
  public var addGrant: (@MainActor (String, ShareGrant.Role) -> Void)?
  /// Change a grant's role.
  public var setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)?
  /// Remove a grant.
  public var removeGrant: (@MainActor (ShareGrant) -> Void)?
  /// Open the automation that keeps the shares, on its share sheet.
  public var openManagingAutomation: (@MainActor () -> Void)?

  /// Creates actions.
  /// - Parameters:
  ///   - setGeneralAccess: General access.
  ///   - setWorkspaceFiles: Files toggle.
  ///   - addGrant: Add a person.
  ///   - setRole: Change role.
  ///   - removeGrant: Remove.
  public init(
    setGeneralAccess: (@MainActor (String) -> Void)? = nil,
    setWorkspaceFiles: (@MainActor (Bool) -> Void)? = nil,
    addGrant: (@MainActor (String, ShareGrant.Role) -> Void)? = nil,
    setRole: (@MainActor (ShareGrant, ShareGrant.Role) -> Void)? = nil,
    removeGrant: (@MainActor (ShareGrant) -> Void)? = nil
  ) {
    self.setGeneralAccess = setGeneralAccess
    self.setWorkspaceFiles = setWorkspaceFiles
    self.addGrant = addGrant
    self.setRole = setRole
    self.removeGrant = removeGrant
  }
}

/// The Fork dialog.
nonisolated public struct ForkViewState: Hashable, Sendable, Identifiable {
  /// What is being forked.
  public enum Kind: Hashable, Sendable {
    /// The whole session ("Clone session").
    case session
    /// From one response ("Fork from this response").
    case fromMessage(rowID: String)
    /// "Continue in another directory".
    case anotherDirectory
  }

  /// Stable id.
  public var id: String
  /// Kind.
  public var kind: Kind
  /// Agents to fork into.
  public var agents: [CreationAgent]
  /// The selected agent id.
  public var agentID: String
  /// The directory.
  public var directory: String
  /// Recent directories.
  public var recentDirectories: [String]
  /// Whether the copy needs a host or a fresh sandbox.
  public var needsDestination = true
  /// The initial list of hosts and agents is still loading.
  public var isLoadingCatalog = false
  /// The host is checking the chosen directory.
  public var isCheckingDirectory = false
  /// The server is creating the session and the dialog may close.
  public var isCreating = false
  /// Suggested name when no title has been entered.
  public var namePlaceholder = "Fork of the original"
  /// The path the host rejected, so editing it clears the inline error.
  public var rejectedDirectory: String?
  /// The request is in flight.
  public var isForking: Bool
  /// The last attempt failed.
  public var errorMessage: String?
  /// Why "Clone & start" is unavailable (for example the host is offline); `nil` allows it.
  public var startUnavailableReason: String?
  /// Host, model, effort and approval choices; empty hides them.
  public var options = ForkOptions()

  /// Creates fork state.
  /// - Parameters:
  ///   - id: Id.
  ///   - kind: Kind.
  ///   - agents: Agents.
  ///   - agentID: Selected agent.
  ///   - directory: Directory.
  ///   - recentDirectories: Recents.
  ///   - isForking: In flight.
  ///   - errorMessage: Error.
  ///   - startUnavailableReason: Why "Clone & start" is unavailable.
  public init(
    id: String, kind: Kind, agents: [CreationAgent], agentID: String, directory: String,
    recentDirectories: [String] = [], isForking: Bool = false, errorMessage: String? = nil,
    startUnavailableReason: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.agents = agents
    self.agentID = agentID
    self.directory = directory
    self.recentDirectories = recentDirectories
    self.isForking = isForking
    self.errorMessage = errorMessage
    self.startUnavailableReason = startUnavailableReason
  }

  /// Validates the active destination before any copy can be submitted.
  public func startProblem(_ choices: ForkChoices) -> String? {
    guard needsDestination else { return nil }
    if isLoadingCatalog { return "Loading hosts…" }
    if choices.isSandbox {
      guard kind != .anotherDirectory, options.offersSandbox else {
        return "Choose an available host."
      }
      if options.isCheckingBranches { return "Checking current branches…" }
      if let problem = options.sandboxProblem { return problem }
      if let selection = options.modelSelection, selection != choices.selection {
        return "Loading models…"
      }
      if options.isLoadingModels { return "Loading models…" }
      return options.modelProblem
    }
    return hostProblem(choices)
  }

  private func hostProblem(_ choices: ForkChoices) -> String? {
    guard let id = choices.hostID else {
      return startUnavailableReason ?? "Choose a host to continue on."
    }
    guard let host = options.hosts.first(where: { $0.id == id }) else {
      if options.hosts.isEmpty, let startUnavailableReason { return startUnavailableReason }
      return "Choose an available host."
    }
    if let reason = host.unavailableReason { return reason }
    let path = choices.directory.trimmingCharacters(in: .whitespacesAndNewlines)
    if path.isEmpty { return "Choose a working directory." }
    return HostMoveRules.resolvedWorkspace(path, home: "/") == nil || path.contains("\0")
      ? "Enter an absolute directory or a path under ~/." : nil
  }

  /// The web's dialog title.
  public var title: String {
    switch kind {
    case .session: "Clone session"
    case .fromMessage: "Fork from this response"
    case .anotherDirectory: "Continue in another directory"
    }
  }

  /// The confirm button's verb, matching the title: "Clone", "Fork" or "Continue".
  public var verb: String {
    switch kind {
    case .session: "Clone"
    case .fromMessage: "Fork"
    case .anotherDirectory: "Continue"
    }
  }
}

/// Fork actions.
public struct ForkActions {
  /// Releases this sheet's interest in a running request when its parent disappears.
  public var disappeared: (@MainActor () -> Void)?
  /// Fork with the dialog's choices; `start` begins work immediately ("Clone & start").
  public var forkWith: @MainActor (ForkChoices) -> Void
  /// Load models when the agent, host or sandbox provider changes.
  public var selectionChanged: (@MainActor (ForkSelection) -> Void)?
  /// A new sandbox of the provider (`nil` for the default) was chosen: read its profiles and
  /// the original's repositories.
  public var sandboxSelected: (@MainActor (_ provider: String?) -> Void)?
  /// Edit the new sandbox's repositories.
  public var repositories: SandboxRepositoriesActions?
  /// Choose the new sandbox's profile.
  public var profiles: SandboxProfilesActions?
  /// Read a folder on a host for the directory browser (`nil` path: its home).
  public var browse:
    (
      @MainActor (_ hostID: String?, _ path: String?) async -> Result<
        FolderListing, FolderBrowseError
      >
    )?
  /// Close the dialog.
  public var cancel: @MainActor () -> Void

  /// Creates actions that use every choice.
  /// - Parameters:
  ///   - forkWith: Fork.
  ///   - selectionChanged: Load the models for an agent on a host.
  ///   - cancel: Close.
  public init(
    forkWith: @escaping @MainActor (ForkChoices) -> Void,
    selectionChanged: (@MainActor (ForkSelection) -> Void)? = nil,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.forkWith = forkWith
    self.selectionChanged = selectionChanged
    self.cancel = cancel
  }

  /// Creates actions that take only the agent, directory and start.
  /// - Parameters:
  ///   - fork: Fork.
  ///   - cancel: Close.
  public init(
    fork: @escaping @MainActor (_ agentID: String, _ directory: String, _ start: Bool) -> Void,
    cancel: @escaping @MainActor () -> Void
  ) {
    self.init(forkWith: { fork($0.agentID, $0.directory, $0.start) }, cancel: cancel)
  }
}
