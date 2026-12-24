import Foundation
public import OmnigentCoreFFI

/// One repository a new sandbox clones (the core's `SandboxRepo`).
public typealias SandboxRepoChoice = OmnigentCoreFFI.SandboxRepo

nonisolated extension SandboxRepo: @retroactive Identifiable {
  /// The URL.
  public var id: String { url }

  /// Creates a choice using the repository's default branch.
  public init(url: String) {
    self.init(url: url, branch: "")
  }
}

/// A repository the caller's GitHub connection sees.
nonisolated public struct GithubRepoOption: Hashable, Sendable, Identifiable {
  /// `owner/name`.
  public var fullName: String
  /// Clone URL.
  public var cloneURL: String
  /// Default branch.
  public var defaultBranch: String?
  /// Private.
  public var isPrivate: Bool

  /// The full name.
  public var id: String { fullName }

  /// Creates an option.
  public init(fullName: String, cloneURL: String, defaultBranch: String?, isPrivate: Bool) {
    self.fullName = fullName
    self.cloneURL = cloneURL
    self.defaultBranch = defaultBranch
    self.isPrivate = isPrivate
  }
}

/// The sandbox repository picker (the web's `SandboxRepositoryPicker`): the chosen
/// repositories with their branches, the caller's GitHub repositories to add, and a URL field.
nonisolated public struct SandboxRepositoriesState: Hashable, Sendable {
  /// The chosen repositories, in clone order.
  public var repos: [SandboxRepoChoice]
  /// How many the provider clones.
  public var maxRepos: Int
  /// GitHub repositories to add; empty when GitHub is not connected.
  public var githubRepos: [GithubRepoOption]
  /// More GitHub repositories exist than are listed.
  public var githubTruncated: Bool
  /// Why the GitHub repositories could not be read.
  public var githubError: String?
  /// Branch names by GitHub `owner/name`, once read.
  public var branches: [String: [String]]
  /// Notes about a repository's branch, by URL (a fork's unpushed branch).
  public var notes: [String: String]
  /// Why the repositories cannot start a sandbox.
  public var problem: String?

  /// Creates state.
  public init(
    repos: [SandboxRepoChoice] = [], maxRepos: Int = 1, githubRepos: [GithubRepoOption] = [],
    githubTruncated: Bool = false, githubError: String? = nil, branches: [String: [String]] = [:],
    notes: [String: String] = [:], problem: String? = nil
  ) {
    self.repos = repos
    self.maxRepos = maxRepos
    self.githubRepos = githubRepos
    self.githubTruncated = githubTruncated
    self.githubError = githubError
    self.branches = branches
    self.notes = notes
    self.problem = problem
  }

  /// The chip's label: none, the one repository's name, or a count.
  public func label(name: (String) -> String) -> String {
    switch repos.count {
    case 0: "No repository"
    case 1: name(repos[0].url)
    default: "\(repos.count) repositories"
    }
  }
}

/// The repository picker's actions.
public struct SandboxRepositoriesActions {
  /// Replace the chosen repositories.
  public var setRepos: @MainActor ([SandboxRepoChoice]) -> Void
  /// Why a typed URL cannot be added to the chosen ones.
  public var urlProblem: @MainActor (String, [SandboxRepoChoice]) -> String?
  /// Why a branch of a repository cannot be used.
  public var branchProblem: @MainActor (_ url: String, _ branch: String) -> String?
  /// A repository's display name.
  public var repoName: @MainActor (String) -> String
  /// Whether two URLs name the same repository.
  public var isSameRepo: @MainActor (String, String) -> Bool
  /// Read a GitHub repository's branches.
  public var loadBranches: (@MainActor (String) -> Void)?

  /// Creates actions.
  public init(
    setRepos: @escaping @MainActor ([SandboxRepoChoice]) -> Void,
    urlProblem: @escaping @MainActor (String, [SandboxRepoChoice]) -> String?,
    branchProblem: @escaping @MainActor (String, String) -> String?,
    repoName: @escaping @MainActor (String) -> String,
    isSameRepo: @escaping @MainActor (String, String) -> Bool,
    loadBranches: (@MainActor (String) -> Void)? = nil
  ) {
    self.setRepos = setRepos
    self.urlProblem = urlProblem
    self.branchProblem = branchProblem
    self.repoName = repoName
    self.isSameRepo = isSameRepo
    self.loadBranches = loadBranches
  }
}

/// A server-defined sandbox profile (the core's `SandboxProfile`).
public typealias SandboxProfileOption = OmnigentCoreFFI.SandboxProfile

nonisolated extension SandboxProfile: @retroactive Identifiable {
  /// Creates a profile option without specifying the provider.
  public init(id: String, name: String, description: String = "", revision: String) {
    self.init(id: id, name: name, description: description, provider: "", revision: revision)
  }
}

/// The sandbox profile picker (the web's `SandboxProfilePicker`), shown when the provider's
/// sandboxes launch with a profile.
nonisolated public struct SandboxProfilesState: Hashable, Sendable {
  /// The provider's first profiles.
  public var profiles: [SandboxProfileOption]
  /// The chosen profile.
  public var selected: SandboxProfileOption?
  /// The list is loading.
  public var isLoading: Bool
  /// Why the list could not be read.
  public var error: String?
  /// More match than are listed.
  public var hasMore: Bool
  /// The chosen profile changed on the server since it was chosen, or is gone.
  public var isStale: Bool

  /// Creates state.
  public init(
    profiles: [SandboxProfileOption] = [], selected: SandboxProfileOption? = nil,
    isLoading: Bool = false, error: String? = nil, hasMore: Bool = false, isStale: Bool = false
  ) {
    self.profiles = profiles
    self.selected = selected
    self.isLoading = isLoading
    self.error = error
    self.hasMore = hasMore
    self.isStale = isStale
  }

  /// The chip's label: the chosen profile, marked "(changed)" when it is stale, as on the web.
  public var label: String {
    if let selected { return isStale ? "\(selected.name) (changed)" : selected.name }
    if isLoading { return "Loading profiles\u{2026}" }
    if error != nil { return "Profiles unavailable" }
    return profiles.isEmpty ? "No profiles available" : "Choose profile"
  }
}

/// The profile picker's actions.
public struct SandboxProfilesActions {
  /// Choose a profile.
  public var select: @MainActor (SandboxProfileOption) -> Void
  /// Profiles matching a search.
  public var search:
    (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)?
  /// Read the list again after a failure.
  public var retry: (@MainActor () -> Void)?

  /// Creates actions.
  public init(
    select: @escaping @MainActor (SandboxProfileOption) -> Void,
    search: (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)? =
      nil,
    retry: (@MainActor () -> Void)? = nil
  ) {
    self.select = select
    self.search = search
    self.retry = retry
  }
}

// MARK: - SandboxStatusState

nonisolated extension SandboxOperation {
  /// Stable action identifier passed to ``SandboxStatusActions/perform``.
  public var identifier: String {
    switch self {
    case .wake: "wake"
    case .stop: "stop"
    }
  }
}

/// A session's managed sandbox, as the titlebar's status control and its panel show it.
nonisolated public struct SandboxStatusState: Hashable, Sendable {
  /// The small state mark on the control's icon.
  public enum Mark: String, Hashable, Sendable, CaseIterable {
    /// Launching or waking: a spinner.
    case progress
    /// The agent is connected: a steady mark.
    case running
    /// Asleep, stopped or not reported: a dim mark.
    case resting
    /// The launch waits on the user: the attention color.
    case attention
    /// The launch failed: the failure color.
    case failed

    /// The mark for a core sandbox phase.
    public init(_ phase: SandboxPhase) {
      switch phase {
      case .launching, .waking: self = .progress
      case .actionRequired: self = .attention
      case .failed: self = .failed
      case .running: self = .running
      case .agentAsleep, .asleep, .offline, .unknown: self = .resting
      }
    }

    /// The mark in a word, for assistive technology.
    public var label: String {
      switch self {
      case .progress: "In progress"
      case .running: "Running"
      case .resting: "At rest"
      case .attention: "Needs you"
      case .failed: "Failed"
      }
    }
  }

  /// Whether the server reports something as connected.
  public enum Link: String, Hashable, Sendable {
    /// Connected.
    case online
    /// Not connected.
    case offline
    /// The server has not said.
    case unreported

    // swiftlint:disable:next discouraged_optional_boolean
    public init(_ isOnline: Bool?) {
      switch isOnline {
      case true?: self = .online
      case false?: self = .offline
      case nil: self = .unreported
      }
    }

    /// The link in words.
    public var label: String {
      switch self {
      case .online: "Online"
      case .offline: "Offline"
      case .unreported: "Not reported"
      }
    }
  }

  /// One thing the server or local runtime sheet can be asked to do with the sandbox.
  public struct Operation: Hashable, Sendable, Identifiable {
    /// The operation's name, passed back to ``SandboxStatusActions/perform``.
    public var id: String
    /// The button's title.
    public var title: String
    /// What it does.
    public var help: String
    /// Why it does not apply now; `nil` when it does.
    public var unavailableReason: String?
    /// It ends running work, so it asks first while a turn runs.
    public var isDestructive: Bool

    /// Creates an operation.
    public init(
      id: String, title: String, help: String = "", unavailableReason: String? = nil,
      isDestructive: Bool = false
    ) {
      self.id = id
      self.title = title
      self.help = help
      self.unavailableReason = unavailableReason
      self.isDestructive = isDestructive
    }

    /// Creates an operation from the core's ``SandboxOperationState``.
    public init(_ core: SandboxOperationState) {
      self.init(
        id: core.operation.identifier, title: core.title, help: core.help,
        unavailableReason: core.unavailableReason, isDestructive: core.isDestructive)
    }
  }

  /// The mark on the icon.
  public var mark: Mark
  /// The provider's name, for example "Modal Sandbox".
  public var title: String
  /// The profile it launched with.
  public var profile: String?
  /// The state in words, for example "Cloning repository" or "Asleep".
  public var summary: String
  /// What happens next without the user.
  public var hint: String?
  /// What the user must do, while the launch waits on them.
  public var details: String?
  /// Why the launch failed.
  public var error: String?
  /// The sandbox's host.
  public var host = Link.unreported
  /// The agent's runner.
  public var runner = Link.unreported
  /// A turn is running, which a destructive operation would cut short.
  public var isTurnRunning = false
  /// The operations the server supports, each with why it does not apply now.
  public var operations: [Operation]

  /// Creates a state.
  public init(mark: Mark, title: String, summary: String, operations: [Operation] = []) {
    self.mark = mark
    self.title = title
    self.summary = summary
    self.operations = operations
  }

  /// Creates a state directly from the core's ``OmnigentCoreFFI/SandboxState``.
  public init(_ core: OmnigentCoreFFI.SandboxState, isTurnRunning: Bool = false) {
    self.init(
      mark: Mark(core.phase), title: core.title, summary: core.summary,
      operations: core.operations.map(Operation.init))
    profile = core.profile
    hint = core.hint
    details = core.details
    error = core.error
    host = Link(core.hostOnline)
    runner = Link(core.runnerOnline)
    self.isTurnRunning = isTurnRunning
  }

  /// The summary, with an ellipsis while the sandbox is on its way.
  public var statusLine: String { mark == .progress ? "\(summary)\u{2026}" : summary }
}

/// What the sandbox panel's buttons do.
public struct SandboxStatusActions {
  /// Asks the server for the operation with this id. Returns why it failed, or `nil` once the
  /// server took it. Without it the panel shows no buttons.
  public var perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)?

  /// Creates the actions.
  public init(perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)? = nil) {
    self.perform = perform
  }
}
