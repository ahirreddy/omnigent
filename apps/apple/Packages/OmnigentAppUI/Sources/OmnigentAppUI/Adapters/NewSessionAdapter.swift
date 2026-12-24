import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

/// The worktree branch the always-use-worktree setting chose, and the folder it chose it for.
struct WorktreeSeed: Hashable {
  let folder: String
  let branch: String
}

/// Settings › Git's worktree defaults for a new session.
struct WorktreeDefaults {
  /// "Always use a random worktree".
  var alwaysUse: Bool
  /// The default base branch.
  var base: String
  /// A new random branch name.
  var makeBranch: () -> String = NewSessionAdapter.randomWorktreeBranch
}

/// Maps the core's creation catalog and the new-session form's choices to the composer and the
/// start options, the way the web's new-session page lays them out.
enum NewSessionAdapter {
  /// The Host menu's entries for a new sandbox the server provisions: this prefix and the
  /// provider (empty for the server's default).
  static let newSandboxHostID = "omnigent.new-sandbox:"

  /// The Host menu id of a new sandbox of `provider`.
  static func sandboxHostID(_ provider: String?) -> String {
    newSandboxHostID + (provider ?? "")
  }

  /// The provider of a Host menu sandbox id, or `nil` when `hostID` is not a sandbox row
  /// (`.some(nil)` for the server's default).
  static func sandboxProvider(hostID: String) -> String?? {
    guard hostID.hasPrefix(newSandboxHostID) else { return nil }
    let provider = String(hostID.dropFirst(newSandboxHostID.count))
    return .some(provider.isEmpty ? nil : provider)
  }

  /// The agent picker rows in the web's order (primary harnesses, other harnesses, built-in
  /// agents, the user's own) and each row's group.
  /// - Parameters:
  ///   - catalog: The creation catalog.
  ///   - hostID: The selected host, for readiness.
  ///   - selectedID: With Settings' "Hide unconfigured harnesses", the selected agent: harnesses
  ///     not set up on the host are left out, except this one. `nil` badges them instead.
  /// - Returns: The rows and their groups.
  static func agents(
    _ catalog: OmnigentCoreFFI.CreationCatalog, hostID: String,
    hidingUnconfigured selectedID: String? = nil
  ) -> (choices: [OmnigentUIComponents.HarnessChoice], groups: [String: AgentPickerGroup]) {
    let creatable = catalog.agents.filter(\.supportsCreation)
    let grouped = creatable.enumerated().map { index, agent in
      (index: index, agent: agent, group: group(agent))
    }
    let sorted = grouped.sorted { first, second in
      let firstRank = (order(first.group), first.agent.pickerRank, first.index)
      let secondRank = (order(second.group), second.agent.pickerRank, second.index)
      return firstRank < secondRank
    }
    let choices = sorted.map { entry in
      OmnigentUIComponents.HarnessChoice(
        id: entry.agent.id,
        name: HarnessAppearance.agentName(entry.agent.name, harness: entry.agent.harness),
        harness: entry.agent.harness,
        builtin: entry.agent.builtin,
        unavailableReason: hostID.hasPrefix(newSandboxHostID)
          ? nil
          : creationUnavailableReason(catalog: catalog, agentId: entry.agent.id, hostId: hostID))
    }
    let groups = Dictionary(uniqueKeysWithValues: sorted.map { ($0.agent.id, $0.group) })
    guard let selectedID else { return (choices, groups) }
    let shown = choices.filter { choice in
      let isHarness = [.harness, .otherHarness].contains(groups[choice.id])
      return !isHarness || choice.unavailableReason == nil || choice.id == selectedID
    }
    return (shown, groups)
  }

  static func group(_ agent: OmnigentCoreFFI.CreationAgent) -> AgentPickerGroup {
    switch agent.pickerSection {
    case .harness: agent.isPrimaryHarness ? .harness : .otherHarness
    case .agent: .agent
    case .custom: .custom
    }
  }

  private static func order(_ group: AgentPickerGroup) -> Int {
    switch group {
    case .harness: 0
    case .otherHarness: 1
    case .agent: 2
    case .custom: 3
    }
  }

  /// The Host menu: a new sandbox row per provider the server offers ("Modal Sandbox", or
  /// "New Sandbox" when it names none), then the server's hosts.
  static func hosts(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> [ComposerHost] {
    let sandboxes = catalog.map { sandboxProviderOptions(catalog: $0) } ?? []
    let machines = (catalog?.hosts ?? []).map { host in
      ComposerHost(
        id: host.hostId, name: ExecutionContext.hostDisplayName(host.name) ?? host.hostId,
        kind: host.sandboxProvider == nil ? .machine : .cloud, isOnline: host.isAvailable)
    }
    return sandboxes.map { option in
      ComposerHost(
        id: sandboxHostID(option.provider), name: option.label, kind: .cloud, isOnline: true)
    } + machines
  }

  /// The Host menu of an Add nested agent composer: the new sandbox rows when the policy offers
  /// them, then the hosts it offers (the source's own sandbox host among them, online when its
  /// host is).
  static func nestedHosts(
    _ catalog: OmnigentCoreFFI.CreationCatalog?, choices: NestedHostChoices
  ) -> [ComposerHost] {
    let sandboxes =
      choices.offersNewSandbox
      ? hosts(catalog).filter { sandboxProvider(hostID: $0.id) != nil } : []
    let offered = (catalog?.hosts ?? []).filter { choices.hostIds.contains($0.hostId) }
    return sandboxes
      + offered.map { host in
        ComposerHost(
          id: host.hostId, name: ExecutionContext.hostDisplayName(host.name) ?? host.hostId,
          kind: host.sandboxProvider == nil ? .machine : .cloud, isOnline: host.status == "online")
      }
  }

  /// The approval modes the selected agent can start in, with `selected` (or its default).
  static func approvalModes(
    _ agent: OmnigentCoreFFI.CreationAgent?, selected: String?
  ) -> ApprovalModes? {
    guard let agent, let menu = creationApprovalModeMenu(agent: agent) else { return nil }
    var modes = ComposerAdapter.approvalModes(menu)
    modes.selectedID = selected ?? menu.selected
    return modes
  }

  /// The `git` block and workspace for a worktree choice in `folder`.
  static func git(
    _ choice: NewSessionWorktreeChoice, folder: String
  ) -> (git: OmnigentCoreFFI.CreationGit?, workspace: String) {
    switch choice {
    case .none:
      return (nil, folder)
    case .new(let branch, let base):
      return (
        CreationGit(
          branchName: branch, baseBranch: base.isEmpty ? nil : base, existingWorktree: false),
        folder
      )
    case .existing(let worktree):
      return (
        worktree.branch.map { CreationGit(branchName: $0, existingWorktree: true) },
        worktree.path
      )
    }
  }

  /// The worktree a new session starts in under Settings › Git's "Always use a random worktree"
  /// (the web's seed): once per folder, a fresh `worktree-xxxxxxxx` branch from the default base
  /// when the folder is a git repository and nothing else is chosen. Turning the setting off
  /// takes back a branch it chose, and lets a later turn-on choose again.
  /// - Parameters:
  ///   - choice: The current worktree choice.
  ///   - folder: The chosen folder.
  ///   - isRepository: The folder's worktrees were read and it is in a git repository.
  ///   - defaults: Settings › Git.
  ///   - previous: The branch this rule last chose, and for which folder.
  /// - Returns: The choice, and what this rule has chosen.
  static func seededWorktree(
    _ choice: NewSessionWorktreeChoice, folder: String, isRepository: Bool,
    defaults: WorktreeDefaults, previous: WorktreeSeed?
  ) -> (choice: NewSessionWorktreeChoice, seed: WorktreeSeed?) {
    guard defaults.alwaysUse else {
      if case .new(let branch, _) = choice, branch == previous?.branch { return (.none, nil) }
      return (choice, nil)
    }
    guard previous?.folder != folder, choice == .none, !folder.isEmpty, isRepository else {
      return (choice, previous)
    }
    let branch = defaults.makeBranch()
    let base = defaults.base.trimmingCharacters(in: .whitespaces)
    return (.new(branch: branch, base: base), WorktreeSeed(folder: folder, branch: branch))
  }

  /// Whether `worktrees`, once read, belong to a git repository (they include its main one).
  static func isRepository(_ worktrees: CreationLoad<[HostWorktree]>) -> Bool {
    worktrees.value?.contains(where: \.isMain) == true
  }

  /// A throwaway branch name, as the web generates one: `worktree-` and eight hex digits.
  nonisolated static func randomWorktreeBranch() -> String {
    "worktree-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
  }

  /// Existing worktrees to offer: the repository's linked worktrees, main excluded.
  static func worktrees(_ worktrees: [HostWorktree]) -> [NewSessionWorktreeOption] {
    worktrees.filter { !$0.isMain }
  }

  /// A host directory listing for the folder browser.
  static func listing(_ listing: HostDirectoryListing) -> FolderListing {
    listing
  }

  /// The model rows for the picker.
  static func models(_ choices: [ModelChoice]) -> [OmnigentUIComponents.ModelOption] {
    choices.filter { $0.hidden != true }.map { choice in
      OmnigentUIComponents.ModelOption(
        id: choice.value, model: choice.model, displayName: choice.title,
        defaultReasoningEffort: choice.defaultReasoningEffort,
        supportedReasoningEfforts: (choice.supportedReasoningEfforts ?? []).map(\.reasoningEffort),
        isDefault: choice.isDefault ?? false, hidden: false)
    }
  }
}

// MARK: - Sandbox Adapter

/// Identifies the session and host the user selected before a runtime sheet opens.
public struct SandboxRuntimeTarget: Sendable {
  /// Session selected when the sheet opened.
  public let sessionID: String
  /// Signed-in account that owns the session.
  public let accountID: String
  /// Expected host, verified again on confirmation.
  public let hostID: String
}

extension NativeViewContext {
  /// A locally installed provider and its runtime sheet.
  public typealias ManageSandbox = (
    provider: String, present: @MainActor @Sendable (SandboxRuntimeTarget) async -> String?
  )

  /// Available on Macs with local process support and a sandbox CLI.
  public var manageSandbox: ManageSandbox? {
    get { self[SandboxKey.self] }
    set { self[SandboxKey.self] = newValue }
  }

  private enum SandboxKey: NativeContextKey {
    static let defaultValue: ManageSandbox? = nil
  }
}

/// The open session's managed sandbox for the titlebar's status control, and its launch for the
/// lines that would otherwise call a launching session disconnected. The rules are the core's
/// (`sandboxState`); this maps what the conversation reports into them and back out.
enum SandboxAdapter {
  /// The sandbox of the session `store` shows, `nil` for a session without one, for a child
  /// session (it runs under its parent's) and until the header loads.
  static func state(
    _ store: ConversationStore, environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxStatusState? {
    guard let header = store.header, let settings = header.settings, settings.parentId == nil,
      settings.sideChatSourceId == nil
    else { return nil }
    let isRunning = header.status == .running
    let signals = SandboxSignals(
      launch: header.sandboxLaunch, profile: settings.sandboxProfile,
      hostSandbox: hostSandbox(settings.hostId.flatMap(environment)), hostId: settings.hostId,
      hostOnline: settings.hostOnline, runnerOnline: settings.runnerOnline,
      hostResumable: settings.hostResumable, turnActive: isRunning,
      canEdit: !header.readOnly && !header.archived,
      // Owners hold level 4 or above; an unshared session reports no level.
      isOwner: header.permissionLevel.map { $0 >= 4 } ?? true)
    guard let sandbox = sandboxState(signals: signals) else { return nil }
    return SandboxStatusState(sandbox, isTurnRunning: isRunning)
  }

  /// The listed session's sandbox phase. A child inherits its top-level session's sandbox.
  static func phase(
    _ session: OmnigentCoreFFI.SessionSummary, environments: [String: SessionEnvironment],
    lookup: (String) -> OmnigentCoreFFI.SessionSummary?
  ) -> SandboxPhase? {
    guard let top = familyTop(session, lookup: lookup), let configuration = top.configuration
    else { return nil }
    let signals = SandboxSignals(
      launch: configuration.sandboxLaunch, profile: nil,
      hostSandbox: hostSandbox(configuration.hostId.flatMap { environments[$0] }),
      hostId: configuration.hostId, hostOnline: configuration.hostOnline,
      runnerOnline: configuration.runnerOnline, hostResumable: configuration.hostResumable,
      // Only the phase is read, and permissions do not change it.
      turnActive: top.status != .idle, canEdit: false, isOwner: false)
    return sandboxState(signals: signals)?.phase
  }

  /// The session at the top of `session`'s parent chain; `nil` when a parent is not listed.
  static func familyTop(
    _ session: OmnigentCoreFFI.SessionSummary,
    lookup: (String) -> OmnigentCoreFFI.SessionSummary?
  ) -> OmnigentCoreFFI.SessionSummary? {
    var current = session
    // A bound on the chain, so a parent loop cannot hang the sidebar.
    for _ in 0..<16 {
      guard let parentID = current.configuration?.parentId, !parentID.isEmpty else {
        return current
      }
      guard let parent = lookup(parentID) else { return nil }
      current = parent
    }
    return nil
  }

  /// Whether a sandbox in `phase` is launching, waking or up (its agent asleep included).
  static func isAlive(_ phase: SandboxPhase) -> Bool {
    switch phase {
    case .launching, .actionRequired, .waking, .running, .agentAsleep: true
    case .failed, .asleep, .offline, .unknown: false
    }
  }

  static let runtime = SandboxStatusState.Operation(
    id: "sandbox-runtime", title: "Sandbox runtime…",
    help: "Check Long Running availability or keep this Sandbox awake for 24 hours.")

  /// Older sessions can have a managed host without a saved profile.
  static func runtimeTarget(
    _ store: ConversationStore, accountID: String?, expectedProvider: String,
    environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxRuntimeTarget? {
    guard let accountID, let header = store.header, header.permissionLevel == 4,
      !header.readOnly, !header.archived, let settings = header.settings,
      settings.parentId == nil, settings.sideChatSourceId == nil,
      let hostID = settings.hostId, !hostID.isEmpty
    else { return nil }
    let provider = settings.sandboxProfile?.provider ?? header.sandboxLaunch?.provider
    guard
      provider == expectedProvider
        || (provider == nil
          && hostSandbox(environment(hostID))?.lowercased() == "\(expectedProvider) sandbox")
    else { return nil }
    return SandboxRuntimeTarget(sessionID: store.sessionID, accountID: accountID, hostID: hostID)
  }

  /// The panel's buttons over `store`: one request each, and why the server refused.
  static func actions(
    _ store: ConversationStore, manage: (@MainActor () async -> String?)? = nil
  ) -> SandboxStatusActions {
    SandboxStatusActions { id in
      if id == runtime.id, let manage { return await manage() }
      guard id == SandboxOperation.stop.identifier || id == SandboxOperation.wake.identifier else {
        return "This action is no longer available."
      }
      do throws(CoreError) {
        let operation = id == SandboxOperation.stop.identifier ? SandboxOperation.stop : .wake
        let outcome = try await store.performSandboxOperation(operation)
        // Nothing was woken, which the user who pressed Wake should hear.
        return outcome == .alreadyRunning ? "The agent is already connected." : nil
      } catch {
        return error.message
      }
    }
  }

  /// A host's sandbox name in the host list, `nil` for a machine and for an unlisted host.
  static func hostSandbox(_ environment: SessionEnvironment?) -> String? {
    if case .sandbox(let label) = environment { return label }
    return nil
  }

  /// Where an unfinished launch stands, `nil` without one and once it is ready.
  static func launchNote(_ launch: SandboxLaunch?) -> SandboxLaunchNote? {
    guard let launch, launch.stage != .ready else { return nil }
    return launch
  }
}

extension ConversationContainer {
  var manageRuntime: (@MainActor () async -> String?)? {
    guard let manage = context.manageSandbox,
      let target = SandboxAdapter.runtimeTarget(
        conversation, accountID: server?.accountId, expectedProvider: manage.provider,
        environment: hostEnvironment)
    else { return nil }
    return { await manage.present(target) }
  }

  /// What the sandbox panel's buttons do for this conversation.
  var sandboxActions: SandboxStatusActions {
    SandboxAdapter.actions(conversation, manage: manageRuntime)
  }
}

// MARK: - Sandbox Choices

/// A new sandbox's choices on the new-session page and the fork sheet, as the web offers them:
/// the provider row chosen in the Host picker, the repositories it clones and the profile it
/// launches with. The rules (limits, validation, profile requirements) are the core's.
struct SandboxChoices: Equatable {
  /// The provider; `nil` takes the server's default.
  var provider: String?
  /// Repositories to clone.
  var repos: [SandboxRepo] = []
  /// The profile to launch with.
  var profile: SandboxProfile?

  /// The chosen sandbox row, or the first when the chosen provider is no longer offered.
  func option(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxProviderOption? {
    guard let catalog else { return nil }
    let options = sandboxProviderOptions(catalog: catalog)
    return options.first { $0.provider == provider } ?? options.first
  }

  /// The provider whose profiles apply: the chosen one, else the server's default.
  func profileProvider(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> String? {
    guard let catalog, catalog.sandboxProfiles, catalog.managedSandboxes else { return nil }
    return option(catalog)?.provider ?? catalog.defaultSandboxProvider
  }

  /// Why the sandbox cannot start yet: repositories it would refuse, or a profile to choose.
  func problem(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore?) -> String? {
    if let problem = sandboxReposProblem(repos: repos, max: option(catalog)?.maxRepos ?? 1) {
      return problem
    }
    guard let provider = profileProvider(catalog) else { return nil }
    switch sandboxes?.profiles[provider] {
    case .loaded(let page):
      switch profileCheck(page, provider: provider, sandboxes: sandboxes) {
      case .pending: return "Loading sandbox profiles\u{2026}"
      case .failed: return "Could not load sandbox profiles. Try again."
      case .changed:
        return "This profile changed or is unavailable. Choose a profile again before launching."
      case .current: break
      }
      return sandboxProfileProblem(
        page: page, provider: provider,
        selected: profile.map { Self.profile($0, provider: provider) })
    case .failed: return "Could not load sandbox profiles. Try again."
    case .idle, .loading, nil: return "Loading sandbox profiles\u{2026}"
    }
  }

  /// Where the chosen profile's revision stands against the server's.
  enum ProfileCheck: Equatable {
    /// Nothing chosen, or the server lists it at the chosen revision.
    case current
    /// Being looked up.
    case pending
    /// The lookup failed.
    case failed
    /// The server lists another revision, or no longer offers it.
    case changed
  }

  /// The chosen profile against the server: current when the first page lists it at the chosen
  /// revision, else as its lookup by id says.
  func profileCheck(
    _ page: SandboxProfilePage, provider: String, sandboxes: SandboxStore?
  ) -> ProfileCheck {
    guard let profile else { return .current }
    if page.profiles.contains(where: { $0.id == profile.id && $0.revision == profile.revision }) {
      return .current
    }
    switch sandboxes?.profileChecks[SandboxStore.profileKey(provider: provider, id: profile.id)] {
    case .loaded(let current): return current?.revision == profile.revision ? .current : .changed
    case .failed: return .failed
    case .idle, .loading, nil: return .pending
    }
  }

  /// The profile a new sandbox starts with when the user has not chosen: the one used last
  /// when it is still offered, else the first x86 one (most repositories build there), else
  /// the first.
  static func defaultProfile(
    _ offered: [SandboxProfile], last: String?, serverDefault: String? = nil,
    lookedUp: [String: SandboxProfile] = [:]
  ) -> SandboxProfile? {
    let find = { (id: String) in offered.first { $0.id == id } ?? lookedUp[id] }
    if let last, let same = find(last) { return same }
    if let serverDefault, let chosen = find(serverDefault) { return chosen }
    let isX86: (SandboxProfile) -> Bool = { profile in
      ["x86", "amd64"].contains { architecture in
        profile.name.localizedCaseInsensitiveContains(architecture)
          || profile.id.localizedCaseInsensitiveContains(architecture)
      }
    }
    return offered.first(where: isX86) ?? offered.first
  }

  /// The sandbox a new session starts on.
  func target(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxTarget {
    SandboxTarget(
      provider: option(catalog)?.provider, profile: chosenProfile(catalog),
      workspaces: composeSandboxWorkspaces(repos: repos))
  }

  /// The chosen profile for the core, when the provider uses profiles.
  func chosenProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxProfile? {
    profileProvider(catalog).flatMap { provider in
      profile.map { Self.profile($0, provider: provider) }
    }
  }

  /// The repository picker's state.
  func repositoriesState(
    _ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore?
  ) -> SandboxRepositoriesState {
    let github = catalog?.githubConnection == true ? sandboxes?.githubRepos : nil
    let list = github?.value
    let max = option(catalog)?.maxRepos ?? 1
    var githubError: String?
    if case .failed(let error) = github { githubError = error.message }
    return SandboxRepositoriesState(
      repos: repos, maxRepos: Int(max),
      githubRepos: list?.connected == true ? list?.repos.map(Self.githubOption) ?? [] : [],
      githubTruncated: list?.truncated ?? false, githubError: githubError,
      branches: (sandboxes?.branches ?? [:]).compactMapValues(\.value),
      problem: sandboxReposProblem(repos: repos, max: max))
  }

  /// The profile picker's state, when the provider launches with a profile.
  func profilesState(
    _ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore?
  ) -> SandboxProfilesState? {
    guard let provider = profileProvider(catalog) else { return nil }
    let load = sandboxes?.profiles[provider]
    if let page = load?.value, !page.managedProviders.contains(provider) { return nil }
    var error: String?
    if case .failed(let failure) = load { error = failure.message }
    let isStale = load?.value.map {
      profileCheck($0, provider: provider, sandboxes: sandboxes) == .changed
    }
    return SandboxProfilesState(
      profiles: load?.value?.profiles ?? [], selected: profile,
      isLoading: load?.value == nil && error == nil, error: error,
      hasMore: load?.value?.hasMore ?? false, isStale: isStale ?? false)
  }

  /// Reads what the chosen sandbox offers: its profiles and the caller's GitHub repositories.
  func load(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore) async {
    if catalog?.githubConnection == true { await sandboxes.loadGithubRepos() }
    if let provider = profileProvider(catalog) { await sandboxes.loadProfiles(provider) }
  }

  /// Looks the chosen profile up by id when the first page doesn't list it at the chosen
  /// revision, so a changed or removed one shows as such.
  func checkChosenProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore)
    async
  {
    guard let provider = profileProvider(catalog), let profile,
      let page = sandboxes.profiles[provider]?.value,
      profileCheck(page, provider: provider, sandboxes: sandboxes) == .pending
    else { return }
    await sandboxes.checkProfile(provider, id: profile.id)
  }

  /// The repository picker's actions; `set` stores the new list.
  static func repositoryActions(
    _ sandboxes: SandboxStore?, set: @escaping @MainActor ([SandboxRepo]) -> Void
  ) -> SandboxRepositoriesActions {
    SandboxRepositoriesActions(
      setRepos: set,
      urlProblem: { url, chosen in sandboxUrlProblem(url: url, selected: chosen) },
      branchProblem: { sandboxBranchProblem(url: $0, branch: $1) },
      repoName: { sandboxRepoName(url: $0) },
      isSameRepo: { isSameSandboxRepo(first: $0, second: $1) },
      loadBranches: { fullName in Task { await sandboxes?.loadBranches(fullName) } })
  }

  /// The profile picker's actions for `provider`; `select` stores the choice.
  static func profileActions(
    _ provider: String?, sandboxes: SandboxStore?,
    select: @escaping @MainActor (SandboxProfile) -> Void
  ) -> SandboxProfilesActions? {
    guard let provider, let sandboxes else { return nil }
    return SandboxProfilesActions(
      select: select,
      search: { text in
        await sandboxes.searchProfiles(provider, text: text)
          .map(\.profiles)
          .mapError { FolderBrowseError(message: $0.message) }
      },
      retry: { Task { await sandboxes.loadProfiles(provider) } })
  }

  static func repo(_ choice: SandboxRepoChoice) -> SandboxRepo { choice }

  static func profile(_ option: SandboxProfileOption, provider: String) -> SandboxProfile {
    var profile = option
    profile.provider = provider
    return profile
  }

  static func profileOption(_ profile: SandboxProfile) -> SandboxProfileOption { profile }

  static func githubOption(_ repo: GithubRepo) -> GithubRepoOption {
    GithubRepoOption(
      fullName: repo.fullName, cloneURL: repo.cloneUrl, defaultBranch: repo.defaultBranch,
      isPrivate: repo.isPrivate)
  }
}

// MARK: - Picker Visibility

/// Settings › Show in agent pickers over the catalog: the entries it lists, and the agents each
/// picker (new session, project defaults, automations) keeps after the user's hidden names.
public enum PickerVisibilityAdapter {
  /// The catalog's agents a picker shows: hidden ones dropped, except `selectedID`.
  static func shown(
    _ agents: [OmnigentCoreFFI.CreationAgent], selectedID: String?,
    hidden: Set<String> = PickerVisibility.hidden()
  ) -> [OmnigentCoreFFI.CreationAgent] {
    PickerVisibility.shown(
      agents, name: \.name, id: \.id, selectedID: selectedID, hidden: hidden)
  }

  /// The setting's entries: the harnesses, then the agents, in the picker's order.
  static func entries(_ catalog: OmnigentCoreFFI.CreationCatalog) -> [PickerVisibilityEntry] {
    let ordered = NewSessionAdapter.agents(catalog, hostID: "").choices
    let agents = Dictionary(
      catalog.agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    return ordered.compactMap { choice in
      guard let agent = agents[choice.id], seen.insert(agent.name).inserted else { return nil }
      let isHarness = agent.pickerSection == .harness
      let title = isHarness && !agent.harnessLabel.isEmpty ? agent.harnessLabel : agent.name
      return PickerVisibilityEntry(
        name: agent.name, title: title, group: isHarness ? .harnesses : .agents)
    }
  }

  /// The setting's source: the first signed-in server's catalog, reusing a loaded one.
  @MainActor
  public static func source(
    _ connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> PickerVisibilitySource {
    let connection = connections.first
    return PickerVisibilitySource(server: connection?.supervisedServerURL ?? "") {
      await load(connection)
    }
  }

  @MainActor
  private static func load(_ connection: ConnectionStore?) async -> PickerVisibilityLoad {
    guard let creation = connection?.creation() else {
      return .failed("Sign in to a server first.")
    }
    if creation.catalog.value == nil { await creation.loadCatalog() }
    switch creation.catalog {
    case .loaded(let catalog): return .loaded(entries(catalog))
    case .failed(let error): return .failed(error.message)
    case .idle, .loading: return .failed("The server's agents are still loading.")
    }
  }
}
