/// One existing git worktree offered on a new session.
nonisolated public struct NewSessionWorktreeOption: Hashable, Sendable, Identifiable {
  /// Absolute path.
  public var path: String
  /// Checked-out branch; `nil` when detached.
  public var branch: String?

  /// The path.
  public var id: String { path }

  /// Creates an option.
  /// - Parameters:
  ///   - path: Path.
  ///   - branch: Branch.
  public init(path: String, branch: String?) {
    self.path = path
    self.branch = branch
  }
}

/// Where a new session works in its folder's repository.
nonisolated public enum NewSessionWorktreeChoice: Hashable, Sendable {
  /// In the folder itself.
  case none
  /// A new worktree on a new branch, from `base` (empty for the repository default).
  case new(branch: String, base: String)
  /// An existing worktree.
  case existing(NewSessionWorktreeOption)
}

/// The new-session page's start options under the composer, as on the web: the folder (with
/// recents, a host folder browser and a typed path), the worktree, and a sandbox's repositories.
nonisolated public struct NewSessionOptions: Hashable, Sendable {
  /// The chosen folder; `nil` shows "Choose folder".
  public var folder: String?
  /// Folders offered as recents.
  public var recentFolders: [String]
  /// The recents the menu lists: dot folders only once the session's folder is inside one.
  var offeredFolders: [String] {
    if let folder, FolderListing.isInDotFolder(folder) { return recentFolders }
    return recentFolders.filter { !FolderListing.isInDotFolder($0) }
  }
  /// The session starts on a new sandbox: repositories replace the folder.
  public var isSandbox: Bool
  /// Repositories to clone into the sandbox.
  public var repositories: SandboxRepositoriesState
  /// The sandbox's profile, when its provider launches with one.
  public var profiles: SandboxProfilesState?
  /// The folder is a git repository, so worktrees are offered.
  public var offersWorktrees: Bool
  /// Existing worktrees, main excluded.
  public var worktrees: [NewSessionWorktreeOption]
  /// The worktree choice.
  public var worktree: NewSessionWorktreeChoice
  /// The selected agent is not ready on the host (`"<agent> isn't ready on <host>."`), or may
  /// need a sign-in there before it starts.
  public var harnessNotice: String?
  /// The Set Up button's agent name.
  public var setUpName: String?
  /// No host is online, so offer to connect one.
  public var needsHost = false
  /// Plan mode is armed for the launch.
  public var isPlanMode: Bool
  /// Settings › Git's default base branch, pre-filled when naming a new worktree branch.
  public var defaultBaseBranch: String
  /// The project the session is filed in; `nil` for none.
  public var project: String?
  /// The caller's projects, by name.
  public var projects: [String] = []
  /// The name the session starts with; empty leaves it to its first message.
  public var name = ""
  /// The server-configured MCP services it can start with; `nil` where the server has none.
  public var mcpServices: McpLaunchServices?

  /// Creates options.
  /// - Parameters:
  ///   - folder: Folder.
  ///   - recentFolders: Recents.
  ///   - isSandbox: New sandbox.
  ///   - repositories: Sandbox repositories.
  ///   - profiles: The sandbox profile picker.
  ///   - offersWorktrees: Git repository.
  ///   - worktrees: Existing worktrees.
  ///   - worktree: Worktree choice.
  ///   - harnessNotice: The not-ready or sign-in notice.
  ///   - setUpName: The Set Up button's agent name.
  ///   - isPlanMode: Plan mode is armed.
  ///   - defaultBaseBranch: The base pre-filled for a new branch.
  public init(
    folder: String? = nil, recentFolders: [String] = [], isSandbox: Bool = false,
    repositories: SandboxRepositoriesState = SandboxRepositoriesState(),
    profiles: SandboxProfilesState? = nil, offersWorktrees: Bool = false,
    worktrees: [NewSessionWorktreeOption] = [], worktree: NewSessionWorktreeChoice = .none,
    harnessNotice: String? = nil, setUpName: String? = nil, isPlanMode: Bool = false,
    defaultBaseBranch: String = ""
  ) {
    self.folder = folder
    self.recentFolders = recentFolders
    self.isSandbox = isSandbox
    self.repositories = repositories
    self.profiles = profiles
    self.offersWorktrees = offersWorktrees
    self.worktrees = worktrees
    self.worktree = worktree
    self.harnessNotice = harnessNotice
    self.setUpName = setUpName
    self.isPlanMode = isPlanMode
    self.defaultBaseBranch = defaultBaseBranch
  }

  /// The worktree chip's title.
  public var worktreeTitle: String {
    switch worktree {
    case .none: "No worktree"
    case .new(let branch, _): "New branch: \(branch)"
    case .existing(let option): "Worktree: \(option.branch ?? option.path)"
    }
  }
}
