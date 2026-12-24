import Foundation
public import OmnigentCoreFFI

/// One repository a new sandbox clones.
public typealias SandboxRepoChoice = OmnigentCoreFFI.SandboxRepo
/// A repository visible to the caller's GitHub connection.
public typealias GithubRepoOption = OmnigentCoreFFI.GithubRepo
/// A server-defined sandbox profile.
public typealias SandboxProfileOption = OmnigentCoreFFI.SandboxProfile
nonisolated extension SandboxRepo: @retroactive Identifiable {
  /// The repository URL.
  public var id: String { url }
  /// Creates a choice using the repository's default branch.
  public init(url: String) { self.init(url: url, branch: "") }
}
nonisolated extension GithubRepo: @retroactive Identifiable {
  /// The full `owner/name` identifier.
  public var id: String { fullName }
  var cloneURL: String { cloneUrl }
  /// Creates an option using UI property names.
  public init(fullName: String, cloneURL: String, defaultBranch: String?, isPrivate: Bool) {
    self.init(
      fullName: fullName, cloneUrl: cloneURL, defaultBranch: defaultBranch, isPrivate: isPrivate)
  }
}
/// The sandbox repository picker state.
nonisolated public struct SandboxRepositoriesState: Hashable, Sendable {
  /// Chosen repositories in clone order.
  public var repos: [SandboxRepoChoice]
  /// Maximum repositories the provider clones.
  public var maxRepos: Int
  /// GitHub repositories to add; empty when not connected.
  public var githubRepos: [GithubRepoOption]
  /// More GitHub repositories exist than listed.
  public var githubTruncated: Bool
  /// Why GitHub repositories could not be read.
  public var githubError: String?
  /// Branch names by GitHub `owner/name`.
  public var branches: [String: [String]]
  /// Notes about a repository's branch, by URL.
  public var notes: [String: String]
  /// Why the repositories cannot start a sandbox.
  public var problem: String?
  /// Creates repository picker state.
  public init(
    repos: [SandboxRepoChoice] = [], maxRepos: Int = 1, githubRepos: [GithubRepoOption] = [],
    githubTruncated: Bool = false, githubError: String? = nil, branches: [String: [String]] = [:],
    notes: [String: String] = [:], problem: String? = nil
  ) {
    (self.repos, self.maxRepos, self.githubRepos) = (repos, maxRepos, githubRepos)
    (self.githubTruncated, self.githubError) = (githubTruncated, githubError)
    (self.branches, self.notes, self.problem) = (branches, notes, problem)
  }
  /// The chip's label: none, the single repository's name, or a count.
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
  /// Why a typed URL cannot be added.
  public var urlProblem: @MainActor (String, [SandboxRepoChoice]) -> String?
  /// Why a repository branch cannot be used.
  public var branchProblem: @MainActor (_ url: String, _ branch: String) -> String?
  /// A repository's display name.
  public var repoName: @MainActor (String) -> String
  /// Whether two URLs name the same repository.
  public var isSameRepo: @MainActor (String, String) -> Bool
  /// Read a GitHub repository's branches.
  public var loadBranches: (@MainActor (String) -> Void)?
  /// Creates repository picker actions.
  public init(
    setRepos: @escaping @MainActor ([SandboxRepoChoice]) -> Void,
    urlProblem: @escaping @MainActor (String, [SandboxRepoChoice]) -> String?,
    branchProblem: @escaping @MainActor (String, String) -> String?,
    repoName: @escaping @MainActor (String) -> String,
    isSameRepo: @escaping @MainActor (String, String) -> Bool,
    loadBranches: (@MainActor (String) -> Void)? = nil
  ) {
    (self.setRepos, self.urlProblem, self.branchProblem) = (setRepos, urlProblem, branchProblem)
    (self.repoName, self.isSameRepo, self.loadBranches) = (repoName, isSameRepo, loadBranches)
  }
}
nonisolated extension SandboxProfile: @retroactive Identifiable {
  /// Creates a profile option without specifying the provider.
  public init(id: String, name: String, description: String = "", revision: String) {
    self.init(id: id, name: name, description: description, provider: "", revision: revision)
  }
}
/// The sandbox profile picker state.
nonisolated public struct SandboxProfilesState: Hashable, Sendable {
  /// Available profiles.
  public var profiles: [SandboxProfileOption]
  /// Chosen profile.
  public var selected: SandboxProfileOption?
  /// Whether the list is loading.
  public var isLoading: Bool
  /// Why the list could not be read.
  public var error: String?
  /// More profiles match than listed.
  public var hasMore: Bool
  /// Whether the chosen profile changed or disappeared on the server.
  public var isStale: Bool
  /// Creates profile picker state.
  public init(
    profiles: [SandboxProfileOption] = [], selected: SandboxProfileOption? = nil,
    isLoading: Bool = false, error: String? = nil, hasMore: Bool = false, isStale: Bool = false
  ) {
    (self.profiles, self.selected, self.isLoading) = (profiles, selected, isLoading)
    (self.error, self.hasMore, self.isStale) = (error, hasMore, isStale)
  }
  /// Chip label, marking stale selections as "(changed)".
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
  /// Search matching profiles.
  public var search:
    (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)?
  /// Retry loading profiles after a failure.
  public var retry: (@MainActor () -> Void)?
  /// Creates profile picker actions.
  public init(
    select: @escaping @MainActor (SandboxProfileOption) -> Void,
    search: (@MainActor (String) async -> Result<[SandboxProfileOption], FolderBrowseError>)? =
      nil,
    retry: (@MainActor () -> Void)? = nil
  ) { (self.select, self.search, self.retry) = (select, search, retry) }
}

// MARK: - SandboxStatusState
nonisolated extension SandboxOperation {
  /// Stable action identifier passed to ``SandboxStatusActions/perform``.
  public var identifier: String { self == .wake ? "wake" : "stop" }
}
/// A session's managed sandbox status for the titlebar control and panel.
nonisolated public struct SandboxStatusState: Hashable, Sendable {
  /// Small status mark on the control icon.
  public enum Mark: String, Hashable, Sendable, CaseIterable {
    case progress
    case running
    case resting
    case attention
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
    /// Accessibility label for the mark.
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
  /// Whether the server reports a component as connected.
  public enum Link: String, Hashable, Sendable {
    case online
    case offline
    case unreported
    // swiftlint:disable discouraged_optional_boolean
    /// Creates a link from an optional online flag.
    public init(_ isOnline: Bool?) {
      switch isOnline {
      case true?: self = .online
      case false?: self = .offline
      case nil: self = .unreported
      }
    }
    // swiftlint:enable discouraged_optional_boolean
    /// Human-readable label for the link state.
    public var label: String {
      switch self {
      case .online: "Online"
      case .offline: "Offline"
      case .unreported: "Not reported"
      }
    }
  }
  /// One operation offered for the sandbox.
  public struct Operation: Hashable, Sendable, Identifiable {
    /// Operation identifier passed to ``SandboxStatusActions/perform``.
    public var id: String
    /// Button title.
    public var title: String
    /// Tooltip description.
    public var help: String
    /// Why the operation does not apply now; `nil` when available.
    public var unavailableReason: String?
    /// Whether the operation interrupts running work.
    public var isDestructive: Bool
    /// Creates an operation.
    public init(
      id: String, title: String, help: String = "", unavailableReason: String? = nil,
      isDestructive: Bool = false
    ) {
      (self.id, self.title, self.help) = (id, title, help)
      (self.unavailableReason, self.isDestructive) = (unavailableReason, isDestructive)
    }
    /// Creates an operation from the core's ``SandboxOperationState``.
    public init(_ core: SandboxOperationState) {
      self.init(
        id: core.operation.identifier, title: core.title, help: core.help,
        unavailableReason: core.unavailableReason, isDestructive: core.isDestructive)
    }
  }
  /// Status mark on the icon.
  public var mark: Mark
  /// Provider display name.
  public var title: String
  /// Launch profile name.
  public var profile: String?
  /// Short state summary.
  public var summary: String
  /// Next-step hint when transitioning.
  public var hint: String?
  /// User action details when waiting on input.
  public var details: String?
  /// Launch failure message.
  public var error: String?
  /// Sandbox host connection state.
  public var host = Link.unreported
  /// Agent runner connection state.
  public var runner = Link.unreported
  /// Whether a turn is currently running.
  public var isTurnRunning = false
  /// Supported sandbox operations.
  public var operations: [Operation]
  /// Creates sandbox status state.
  public init(mark: Mark, title: String, summary: String, operations: [Operation] = []) {
    (self.mark, self.title, self.summary, self.operations) = (mark, title, summary, operations)
  }
  /// Creates state directly from the core's ``OmnigentCoreFFI/SandboxState``.
  public init(_ core: OmnigentCoreFFI.SandboxState, isTurnRunning: Bool = false) {
    self.init(
      mark: Mark(core.phase), title: core.title, summary: core.summary,
      operations: core.operations.map(Operation.init))
    (profile, hint, details, error) = (core.profile, core.hint, core.details, core.error)
    (host, runner) = (Link(core.hostOnline), Link(core.runnerOnline))
    self.isTurnRunning = isTurnRunning
  }
  /// Summary text, adding an ellipsis while in progress.
  public var statusLine: String { mark == .progress ? "\(summary)\u{2026}" : summary }
}
/// Actions for the sandbox status panel.
public struct SandboxStatusActions {
  /// Runs a sandbox operation by id, returning an error message or `nil` on success.
  public var perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)?
  /// Creates sandbox status actions.
  public init(perform: (@MainActor (SandboxStatusState.Operation.ID) async -> String?)? = nil) {
    self.perform = perform
  }
}
