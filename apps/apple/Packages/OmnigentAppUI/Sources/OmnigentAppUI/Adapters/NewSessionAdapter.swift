import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct WorktreeSeed: Hashable { let folder, branch: String }
struct WorktreeDefaults {
  var alwaysUse: Bool
  var base: String
  var makeBranch: () -> String = NewSessionAdapter.randomWorktreeBranch
}
enum NewSessionAdapter {
  static let newSandboxHostID = "omnigent.new-sandbox:"
  private struct AgentsCacheKey: Equatable {
    let catalog: CoreCatalog
    let hostID: String
  }
  private static var agentsCache:
    (
      key: AgentsCacheKey, choices: [OmnigentUIComponents.HarnessChoice],
      groups: [String: AgentPickerGroup]
    )?
  private static var hostsCache: (catalog: CoreCatalog, hosts: [ComposerHost])?
  private static var sandboxOptionsCache: (catalog: CoreCatalog, options: [SandboxProviderOption])?
  static func sandboxOptions(_ catalog: CoreCatalog) -> [SandboxProviderOption] {
    if let cached = sandboxOptionsCache, cached.catalog == catalog { return cached.options }
    let options = sandboxProviderOptions(catalog: catalog)
    sandboxOptionsCache = (catalog, options)
    return options
  }
  static func sliced(_ catalog: CoreCatalog, agentID: String, hostID: String) -> CoreCatalog {
    var copy = catalog
    copy.hosts = catalog.hosts.first { $0.hostId == hostID }.map { [$0] } ?? []
    copy.agents = catalog.agents.first { $0.id == agentID }.map { [$0] } ?? []
    return copy
  }
  static func sandboxHostID(_ provider: String?) -> String { newSandboxHostID + (provider ?? "") }
  static func sandboxProvider(hostID: String) -> String?? {
    hostID.strippingPrefix(newSandboxHostID).map { $0.isEmpty ? String?.none : .some($0) }
  }
  static func agents(
    _ catalog: CoreCatalog, hostID: String, hidingUnconfigured selectedID: String? = nil
  ) -> (choices: [OmnigentUIComponents.HarnessChoice], groups: [String: AgentPickerGroup]) {
    let cacheKey = AgentsCacheKey(catalog: catalog, hostID: hostID)
    let baseChoices: [OmnigentUIComponents.HarnessChoice]
    let groups: [String: AgentPickerGroup]
    if let cached = agentsCache, cached.key == cacheKey {
      (baseChoices, groups) = (cached.choices, cached.groups)
    } else {
      let rank: (AgentPickerGroup) -> Int = {
        $0 == .harness ? 0 : $0 == .otherHarness ? 1 : $0 == .agent ? 2 : 3
      }
      let sorted = catalog.agents.filter(\.supportsCreation).enumerated().map {
        (index: $0, agent: $1, group: group($1))
      }.sorted {
        (rank($0.group), $0.agent.pickerRank, $0.index) < (
          rank($1.group), $1.agent.pickerRank, $1.index
        )
      }
      let isNewSandbox = hostID.hasPrefix(newSandboxHostID)
      let hostSlice = catalog.hosts.first { $0.hostId == hostID }.map { [$0] } ?? []
      var hostCatalog = catalog
      hostCatalog.hosts = hostSlice
      var reasonByHarness: [String: String?] = [:]
      baseChoices = sorted.map { entry in
        let reason: String?
        if isNewSandbox {
          reason = nil
        } else {
          let key = "\(entry.agent.harness ?? "")|\(entry.agent.harnessId)|\(entry.agent.supportsCreation)"
          if let cachedReason = reasonByHarness[key] {
            reason = cachedReason
          } else {
            hostCatalog.agents = [entry.agent]
            let computed = creationUnavailableReason(
              catalog: hostCatalog, agentId: entry.agent.id, hostId: hostID)
            reasonByHarness[key] = computed
            reason = computed
          }
        }
        return OmnigentUIComponents.HarnessChoice(
          id: entry.agent.id,
          name: HarnessAppearance.agentName(entry.agent.name, harness: entry.agent.harness),
          harness: entry.agent.harness, builtin: entry.agent.builtin,
          unavailableReason: reason)
      }
      groups = sorted.keyed(by: \.agent.id, value: \.group)
      agentsCache = (cacheKey, baseChoices, groups)
    }
    guard let selectedID else { return (baseChoices, groups) }
    let shown = baseChoices.filter {
      ![.harness, .otherHarness].contains(groups[$0.id]) || $0.unavailableReason == nil
        || $0.id == selectedID
    }
    return (shown, groups)
  }
  static func group(_ agent: CoreAgent) -> AgentPickerGroup {
    switch agent.pickerSection {
    case .harness: agent.isPrimaryHarness ? .harness : .otherHarness
    case .agent: .agent
    case .custom: .custom
    }
  }
  private static func machine(_ host: OmnigentCoreFFI.CreationHost, isOnline: Bool) -> ComposerHost
  {
    ComposerHost(
      id: host.hostId, name: ExecutionContext.hostDisplayName(host.name) ?? host.hostId,
      kind: host.sandboxProvider == nil ? .machine : .cloud, isOnline: isOnline)
  }
  static func hosts(_ catalog: CoreCatalog?) -> [ComposerHost] {
    guard let catalog else { return [] }
    if let cached = hostsCache, cached.catalog == catalog { return cached.hosts }
    let sandboxes = sandboxOptions(catalog).map {
      ComposerHost(id: sandboxHostID($0.provider), name: $0.label, kind: .cloud, isOnline: true)
    }
    let result = sandboxes + catalog.hosts.map { machine($0, isOnline: $0.isAvailable) }
    hostsCache = (catalog, result)
    return result
  }
  static func nestedHosts(_ catalog: CoreCatalog?, choices: NestedHostChoices) -> [ComposerHost] {
    let sandboxes =
      choices.offersNewSandbox
      ? hosts(catalog).filter { sandboxProvider(hostID: $0.id) != nil } : []
    return sandboxes
      + (catalog?.hosts ?? []).filter { choices.hostIds.contains($0.hostId) }.map {
        machine($0, isOnline: $0.status == "online")
      }
  }
  static func approvalModes(_ agent: CoreAgent?, selected: String?) -> ApprovalModes? {
    guard let agent, let menu = creationApprovalModeMenu(agent: agent) else { return nil }
    var modes = ComposerAdapter.approvalModes(menu)
    modes.selectedID = selected ?? menu.selected
    return modes
  }
  static func git(_ choice: NewSessionWorktreeChoice, folder: String) -> (
    git: OmnigentCoreFFI.CreationGit?, workspace: String
  ) {
    switch choice {
    case .none: (nil, folder)
    case .new(let branch, let base):
      (
        CreationGit(
          branchName: branch, baseBranch: base.isEmpty ? nil : base, existingWorktree: false),
        folder
      )
    case .existing(let worktree):
      (worktree.branch.map { CreationGit(branchName: $0, existingWorktree: true) }, worktree.path)
    }
  }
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
    return (
      .new(branch: branch, base: defaults.base.trimmedText),
      WorktreeSeed(folder: folder, branch: branch)
    )
  }
  static func isRepository(_ worktrees: Load<[HostWorktree]>) -> Bool {
    worktrees.value?.contains(where: \.isMain) == true
  }
  nonisolated static func randomWorktreeBranch() -> String {
    "worktree-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8).lowercased()
  }
  static func worktrees(_ worktrees: [HostWorktree]) -> [NewSessionWorktreeOption] {
    worktrees.filter { !$0.isMain }
  }
  static func models(_ choices: [ModelChoice]) -> [OmnigentUIComponents.ModelOption] {
    choices.filter { $0.hidden != true }.map {
      OmnigentUIComponents.ModelOption(
        id: $0.value, model: $0.model, displayName: $0.title,
        defaultReasoningEffort: $0.defaultReasoningEffort,
        supportedReasoningEfforts: ($0.supportedReasoningEfforts ?? []).map(\.reasoningEffort),
        isDefault: $0.isDefault ?? false, hidden: false)
    }
  }
}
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
  private enum SandboxKey: NativeContextKey { static let defaultValue: ManageSandbox? = nil }
}
enum SandboxAdapter {
  static let runtime = SandboxStatusState.Operation(
    id: "sandbox-runtime", title: "Sandbox runtime…",
    help: "Check Long Running availability or keep this Sandbox awake for 24 hours.")
  static func state(_ store: ChatStore, environment: @MainActor (String) -> SessionEnvironment?)
    -> SandboxStatusState?
  {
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
      isOwner: header.permissionLevel.map { $0 >= 4 } ?? true)
    return sandboxState(signals: signals).map { SandboxStatusState($0, isTurnRunning: isRunning) }
  }
  static func phase(
    _ session: CoreSession, environments: [String: SessionEnvironment],
    lookup: (String) -> CoreSession?
  ) -> SandboxPhase? {
    var current = session
    for _ in 0..<16 {
      guard let parentID = current.configuration?.parentId, !parentID.isEmpty else { break }
      guard let parent = lookup(parentID) else { return nil }
      current = parent
    }
    guard (current.configuration?.parentId ?? "").isEmpty, let config = current.configuration else {
      return nil
    }
    return sandboxState(
      signals: SandboxSignals(
        launch: config.sandboxLaunch, profile: nil,
        hostSandbox: hostSandbox(config.hostId.flatMap { environments[$0] }), hostId: config.hostId,
        hostOnline: config.hostOnline, runnerOnline: config.runnerOnline,
        hostResumable: config.hostResumable, turnActive: current.status != .idle, canEdit: false,
        isOwner: false))?.phase
  }
  static func isAlive(_ phase: SandboxPhase) -> Bool {
    ![.failed, .asleep, .offline, .unknown].contains(phase)
  }
  static func runtimeTarget(
    _ store: ChatStore, accountID: String?, expectedProvider: String,
    environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxRuntimeTarget? {
    guard let accountID, let header = store.header, header.permissionLevel == 4, !header.readOnly,
      !header.archived, let settings = header.settings, settings.parentId == nil,
      settings.sideChatSourceId == nil, let hostID = settings.hostId, !hostID.isEmpty
    else { return nil }
    let provider = settings.sandboxProfile?.provider ?? header.sandboxLaunch?.provider
    guard
      provider == expectedProvider
        || (provider == nil
          && hostSandbox(environment(hostID))?.lowercased() == "\(expectedProvider) sandbox")
    else { return nil }
    return SandboxRuntimeTarget(sessionID: store.sessionID, accountID: accountID, hostID: hostID)
  }
  static func actions(_ store: ChatStore, manage: (@MainActor () async -> String?)? = nil)
    -> SandboxStatusActions
  {
    SandboxStatusActions { id in
      if id == runtime.id, let manage { return await manage() }
      guard id == SandboxOperation.stop.identifier || id == SandboxOperation.wake.identifier else {
        return "This action is no longer available."
      }
      do throws(CoreError) {
        let outcome = try await store.performSandboxOperation(
          id == SandboxOperation.stop.identifier ? .stop : .wake)
        return outcome == .alreadyRunning ? "The agent is already connected." : nil
      } catch { return error.message }
    }
  }
  static func hostSandbox(_ environment: SessionEnvironment?) -> String? {
    if case .sandbox(let label) = environment { label } else { nil }
  }
  static func launchNote(_ launch: SandboxLaunch?) -> SandboxLaunchNote? {
    launch.flatMap { $0.stage == .ready ? nil : $0 }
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
  var sandboxActions: SandboxStatusActions {
    SandboxAdapter.actions(conversation, manage: manageRuntime)
  }
}
struct SandboxChoices: Equatable {
  enum ProfileCheck: Equatable { case current, pending, failed, changed }
  var provider: String?
  var repos: [SandboxRepo] = []
  var profile: SandboxProfile?
  func option(_ catalog: CoreCatalog?) -> SandboxProviderOption? {
    guard let catalog else { return nil }
    let options = NewSessionAdapter.sandboxOptions(catalog)
    return options.first { $0.provider == provider } ?? options.first
  }
  func profileProvider(_ catalog: CoreCatalog?) -> String? {
    guard let catalog, catalog.sandboxProfiles, catalog.managedSandboxes else { return nil }
    return option(catalog)?.provider ?? catalog.defaultSandboxProvider
  }
  func problem(_ catalog: CoreCatalog?, sandboxes: SandboxStore?) -> String? {
    if let problem = sandboxReposProblem(repos: repos, max: option(catalog)?.maxRepos ?? 1) {
      return problem
    }
    guard let provider = profileProvider(catalog) else { return nil }
    let (loading, failed) = (
      "Loading sandbox profiles\u{2026}", "Could not load sandbox profiles. Try again."
    )
    switch sandboxes?.profiles[provider] {
    case .loaded(let page):
      return switch profileCheck(page, provider: provider, sandboxes: sandboxes) {
      case .pending: loading
      case .failed: failed
      case .changed:
        "This profile changed or is unavailable. Choose a profile again before launching."
      case .current:
        sandboxProfileProblem(
          page: page, provider: provider,
          selected: profile.map { Self.profile($0, provider: provider) })
      }
    case .failed: return failed
    case .idle, .loading, nil: return loading
    }
  }
  func profileCheck(_ page: SandboxProfilePage, provider: String, sandboxes: SandboxStore?)
    -> ProfileCheck
  {
    guard let profile else { return .current }
    if page.profiles.contains(where: { $0.id == profile.id && $0.revision == profile.revision }) {
      return .current
    }
    return
      switch sandboxes?.profileChecks[SandboxStore.profileKey(provider: provider, id: profile.id)]
    {
    case .loaded(let current): current?.revision == profile.revision ? .current : .changed
    case .failed: .failed
    case .idle, .loading, nil: .pending
    }
  }
  static func defaultProfile(
    _ offered: [SandboxProfile], last: String?, serverDefault: String? = nil,
    lookedUp: [String: SandboxProfile] = [:]
  ) -> SandboxProfile? {
    let find = { (id: String) in offered.first { $0.id == id } ?? lookedUp[id] }
    if let same = last.flatMap(find) ?? serverDefault.flatMap(find) { return same }
    return offered.first { candidate in
      ["x86", "amd64"].contains {
        candidate.name.localizedCaseInsensitiveContains($0)
          || candidate.id.localizedCaseInsensitiveContains($0)
      }
    } ?? offered.first
  }
  func target(_ catalog: CoreCatalog?) -> SandboxTarget {
    SandboxTarget(
      provider: option(catalog)?.provider, profile: chosenProfile(catalog),
      workspaces: composeSandboxWorkspaces(repos: repos))
  }
  func chosenProfile(_ catalog: CoreCatalog?) -> SandboxProfile? {
    profileProvider(catalog).flatMap { provider in
      profile.map { Self.profile($0, provider: provider) }
    }
  }
  func repositoriesState(_ catalog: CoreCatalog?, sandboxes: SandboxStore?)
    -> SandboxRepositoriesState
  {
    let github = catalog?.githubConnection == true ? sandboxes?.githubRepos : nil
    let (list, max) = (github?.value, option(catalog)?.maxRepos ?? 1)
    return SandboxRepositoriesState(
      repos: repos, maxRepos: Int(max),
      githubRepos: list?.connected == true ? list?.repos ?? [] : [],
      githubTruncated: list?.truncated ?? false, githubError: github?.errorMessage,
      branches: (sandboxes?.branches ?? [:]).compactMapValues(\.value),
      problem: sandboxReposProblem(repos: repos, max: max))
  }
  func profilesState(_ catalog: CoreCatalog?, sandboxes: SandboxStore?) -> SandboxProfilesState? {
    guard let provider = profileProvider(catalog) else { return nil }
    let load = sandboxes?.profiles[provider]
    if let page = load?.value, !page.managedProviders.contains(provider) { return nil }
    let error = load?.errorMessage
    return SandboxProfilesState(
      profiles: load?.value?.profiles ?? [], selected: profile,
      isLoading: load?.value == nil && error == nil, error: error,
      hasMore: load?.value?.hasMore ?? false,
      isStale: load?.value.map {
        profileCheck($0, provider: provider, sandboxes: sandboxes) == .changed
      } ?? false)
  }
  func load(_ catalog: CoreCatalog?, sandboxes: SandboxStore) async {
    let reposTask: Task<Void, Never>? =
      catalog?.githubConnection == true
      ? Task { @MainActor in await sandboxes.loadGithubRepos() } : nil
    let profilesTask: Task<Void, Never>? =
      profileProvider(catalog).map { provider in
        Task { @MainActor in await sandboxes.loadProfiles(provider) }
      }
    await reposTask?.value
    await profilesTask?.value
  }
  func checkChosenProfile(_ catalog: CoreCatalog?, sandboxes: SandboxStore) async {
    guard let provider = profileProvider(catalog), let profile,
      let page = sandboxes.profiles[provider]?.value,
      profileCheck(page, provider: provider, sandboxes: sandboxes) == .pending
    else { return }
    await sandboxes.checkProfile(provider, id: profile.id)
  }
  static func repositoryActions(
    _ sandboxes: SandboxStore?, set: @escaping @MainActor ([SandboxRepo]) -> Void
  ) -> SandboxRepositoriesActions {
    SandboxRepositoriesActions(
      setRepos: set, urlProblem: { sandboxUrlProblem(url: $0, selected: $1) },
      branchProblem: { sandboxBranchProblem(url: $0, branch: $1) },
      repoName: { sandboxRepoName(url: $0) },
      isSameRepo: { isSameSandboxRepo(first: $0, second: $1) },
      loadBranches: asyncAction { await sandboxes?.loadBranches($0) })
  }
  static func profileActions(
    _ provider: String?, sandboxes: SandboxStore?,
    select: @escaping @MainActor (SandboxProfile) -> Void
  ) -> SandboxProfilesActions? {
    guard let provider, let sandboxes else { return nil }
    return SandboxProfilesActions(
      select: select,
      search: {
        await sandboxes.searchProfiles(provider, text: $0).map(\.profiles).mapError(
          FolderBrowseError.init)
      }, retry: asyncAction { await sandboxes.loadProfiles(provider) })
  }
  static func profile(_ option: SandboxProfileOption, provider: String) -> SandboxProfile {
    var profile = option
    profile.provider = provider
    return profile
  }
}
/// Settings › Show in agent pickers over the catalog.
public enum PickerVisibilityAdapter {
  static func shown(
    _ agents: [CoreAgent], selectedID: String?, hidden: Set<String> = PickerVisibility.hidden()
  ) -> [CoreAgent] {
    PickerVisibility.shown(agents, name: \.name, id: \.id, selectedID: selectedID, hidden: hidden)
  }
  static func entries(_ catalog: CoreCatalog) -> [PickerVisibilityEntry] {
    let (ordered, agents) = (
      NewSessionAdapter.agents(catalog, hostID: "").choices, catalog.agents.keyed(by: \.id)
    )
    var seen: Set<String> = []
    return ordered.compactMap { choice in
      guard let agent = agents[choice.id], seen.insert(agent.name).inserted else { return nil }
      let isHarness = agent.pickerSection == .harness
      return PickerVisibilityEntry(
        name: agent.name,
        title: isHarness && !agent.harnessLabel.isEmpty ? agent.harnessLabel : agent.name,
        group: isHarness ? .harnesses : .agents)
    }
  }
  /// The setting's source: the first signed-in server's catalog, reusing a loaded one.
  @MainActor public static func source(
    _ connections: [ConnectionStore] = SupervisionConnections.shared.connections
  ) -> PickerVisibilitySource {
    let connection = connections.first
    return PickerVisibilitySource(server: connection?.supervisedServerURL ?? "") {
      guard let creation = connection?.creation() else {
        return .failed("Sign in to a server first.")
      }
      if creation.catalog.value == nil { await creation.loadCatalog() }
      return creation.catalog.project(
        loading: .failed("The server's agents are still loading."), failed: { .failed($0.message) },
        loaded: { .loaded(entries($0)) })
    }
  }
}
struct WorkspaceFileExport {
  enum Failure: Error, Equatable, CustomStringConvertible {
    case write(name: String, reason: String)
    var description: String {
      switch self {
      case .write(let name, let reason): "\(name) could not be saved for sharing: \(reason)"
      }
    }
  }
  let directory: URL
  static let temporary = Self(
    directory: FileManager.default.temporaryDirectory.appending(
      path: "WorkspaceFiles", directoryHint: .isDirectory))
  func write(_ data: Data, path: String) throws(Failure) -> URL {
    let name = Self.fileName(of: path)
    let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: name, directoryHint: .notDirectory)
    do {
      let manager = FileManager.default
      if manager.fileExists(atPath: directory.path(percentEncoded: false)) {
        try manager.removeItem(at: directory)
      }
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      try data.write(to: file, options: .atomic)
    } catch { throw .write(name: name, reason: error.localizedDescription) }
    return file
  }
  static func fileName(of path: String) -> String {
    let name = path.split(separator: "/").last.map(String.init) ?? ""
    return name.isEmpty || name == "." || name == ".." ? "file" : name
  }
}
#if os(macOS)
  @MainActor enum WorkspaceFileSaver {
    static func save(_ path: String, from store: WorkspaceStore, report: @escaping IDAction) async {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = WorkspaceFileExport.fileName(of: path)
      (panel.canCreateDirectories, panel.allowsOtherFileTypes) = (true, true)
      let response = await withCheckedContinuation { done in
        if let window = NSApplication.shared.keyWindow {
          panel.beginSheetModal(for: window) { done.resume(returning: $0) }
        } else {
          panel.begin { done.resume(returning: $0) }
        }
      }
      if response == .OK, let destination = panel.url {
        await download(path, from: store, to: destination, report: report)
      }
    }
    static func download(
      _ path: String, from store: WorkspaceStore, to destination: URL, report: @escaping IDAction
    ) async {
      let name = WorkspaceFileExport.fileName(of: path)
      let data: Data
      do { data = try await store.downloadBytes(path) } catch {
        report("\(name) could not be downloaded: \(error.localizedDescription)")
        return
      }
      do { try data.write(to: destination, options: .atomic) } catch {
        report("\(name) could not be saved: \(error.localizedDescription)")
      }
    }
  }
#else
  enum WorkspaceFilePresenter {
    static func present(_ path: String, from store: WorkspaceStore, report: @escaping IDAction) async
    {
      let file: URL
      do {
        file = try WorkspaceFileExport.temporary.write(
          try await store.downloadBytes(path), path: path)
      } catch {
        report(String(describing: error))
        return
      }
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let scene =
        scenes.first { $0.activationState == .foregroundActive }
        ?? scenes.first { $0.activationState == .foregroundInactive }
      var top = scene?.keyWindow?.rootViewController
      while let presented = top?.presentedViewController, !presented.isBeingDismissed {
        top = presented
      }
      guard let presenter = top else {
        report("No window is showing to share \(WorkspaceFileExport.fileName(of: path)) from.")
        return
      }
      let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      if let pop = controller.popoverPresentationController {
        let bounds = presenter.view.bounds
        (pop.sourceView, pop.permittedArrowDirections) = (presenter.view, [])
        pop.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
      }
      presenter.present(controller, animated: true)
    }
  }
#endif
