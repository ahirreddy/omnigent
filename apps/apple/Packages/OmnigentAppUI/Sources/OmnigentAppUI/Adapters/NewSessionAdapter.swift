import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform
public import OmnigentStores
public import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import QuickLook
  import UIKit
#endif
struct WorktreeSeed: Hashable {
  let folder: String
  let branch: String
}
struct WorktreeDefaults {
  var alwaysUse: Bool
  var base: String
  var makeBranch: () -> String = NewSessionAdapter.randomWorktreeBranch
}
enum NewSessionAdapter {
  static let newSandboxHostID = "omnigent.new-sandbox:"
  static func sandboxHostID(_ provider: String?) -> String { newSandboxHostID + (provider ?? "") }
  static func sandboxProvider(hostID: String) -> String?? {
    guard hostID.hasPrefix(newSandboxHostID) else { return nil }
    let provider = String(hostID.dropFirst(newSandboxHostID.count))
    return .some(provider.isEmpty ? nil : provider)
  }
  static func agents(
    _ catalog: OmnigentCoreFFI.CreationCatalog, hostID: String,
    hidingUnconfigured selectedID: String? = nil
  ) -> (choices: [OmnigentUIComponents.HarnessChoice], groups: [String: AgentPickerGroup]) {
    let rank: (AgentPickerGroup) -> Int = {
      switch $0 {
      case .harness: 0
      case .otherHarness: 1
      case .agent: 2
      case .custom: 3
      }
    }
    let sorted = catalog.agents.filter(\.supportsCreation).enumerated().map {
      (index: $0, agent: $1, group: group($1))
    }.sorted {
      (rank($0.group), $0.agent.pickerRank, $0.index)
        < (rank($1.group), $1.agent.pickerRank, $1.index)
    }
    let choices = sorted.map { entry in
      OmnigentUIComponents.HarnessChoice(
        id: entry.agent.id,
        name: HarnessAppearance.agentName(entry.agent.name, harness: entry.agent.harness),
        harness: entry.agent.harness, builtin: entry.agent.builtin,
        unavailableReason: hostID.hasPrefix(newSandboxHostID)
          ? nil
          : creationUnavailableReason(catalog: catalog, agentId: entry.agent.id, hostId: hostID))
    }
    let groups = sorted.keyed(by: \.agent.id, value: \.group)
    guard let selectedID else { return (choices, groups) }
    let shown = choices.filter {
      ![.harness, .otherHarness].contains(groups[$0.id]) || $0.unavailableReason == nil
        || $0.id == selectedID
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
  static func hosts(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> [ComposerHost] {
    let sandboxes = catalog.map { sandboxProviderOptions(catalog: $0) } ?? []
    let machines = (catalog?.hosts ?? []).map {
      ComposerHost(
        id: $0.hostId, name: ExecutionContext.hostDisplayName($0.name) ?? $0.hostId,
        kind: $0.sandboxProvider == nil ? .machine : .cloud, isOnline: $0.isAvailable)
    }
    return sandboxes.map {
      ComposerHost(id: sandboxHostID($0.provider), name: $0.label, kind: .cloud, isOnline: true)
    } + machines
  }
  static func nestedHosts(_ catalog: OmnigentCoreFFI.CreationCatalog?, choices: NestedHostChoices)
    -> [ComposerHost]
  {
    let sandboxes =
      choices.offersNewSandbox
      ? hosts(catalog).filter { sandboxProvider(hostID: $0.id) != nil } : []
    return sandboxes
      + (catalog?.hosts ?? []).filter { choices.hostIds.contains($0.hostId) }.map {
        ComposerHost(
          id: $0.hostId, name: ExecutionContext.hostDisplayName($0.name) ?? $0.hostId,
          kind: $0.sandboxProvider == nil ? .machine : .cloud, isOnline: $0.status == "online")
      }
  }
  static func approvalModes(_ agent: OmnigentCoreFFI.CreationAgent?, selected: String?)
    -> ApprovalModes?
  {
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
  static func isRepository(_ worktrees: CreationLoad<[HostWorktree]>) -> Bool {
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
      isOwner: header.permissionLevel.map { $0 >= 4 } ?? true)
    return sandboxState(signals: signals).map { SandboxStatusState($0, isTurnRunning: isRunning) }
  }
  static func phase(
    _ session: OmnigentCoreFFI.SessionSummary, environments: [String: SessionEnvironment],
    lookup: (String) -> OmnigentCoreFFI.SessionSummary?
  ) -> SandboxPhase? {
    var current = session
    for _ in 0..<16 {
      guard let parentID = current.configuration?.parentId, !parentID.isEmpty else { break }
      guard let parent = lookup(parentID) else { return nil }
      current = parent
    }
    guard (current.configuration?.parentId ?? "").isEmpty, let config = current.configuration
    else { return nil }
    return sandboxState(
      signals: SandboxSignals(
        launch: config.sandboxLaunch, profile: nil,
        hostSandbox: hostSandbox(config.hostId.flatMap { environments[$0] }), hostId: config.hostId,
        hostOnline: config.hostOnline, runnerOnline: config.runnerOnline,
        hostResumable: config.hostResumable, turnActive: current.status != .idle, canEdit: false,
        isOwner: false))?.phase
  }
  static func isAlive(_ phase: SandboxPhase) -> Bool {
    switch phase {
    case .launching, .actionRequired, .waking, .running, .agentAsleep: true
    case .failed, .asleep, .offline, .unknown: false
    }
  }
  static func runtimeTarget(
    _ store: ConversationStore, accountID: String?, expectedProvider: String,
    environment: @MainActor (String) -> SessionEnvironment?
  ) -> SandboxRuntimeTarget? {
    guard let accountID, let header = store.header, header.permissionLevel == 4, !header.readOnly,
      !header.archived, let settings = header.settings,
      settings.parentId == nil, settings.sideChatSourceId == nil, let hostID = settings.hostId,
      !hostID.isEmpty
    else { return nil }
    let provider = settings.sandboxProfile?.provider ?? header.sandboxLaunch?.provider
    guard
      provider == expectedProvider
        || (provider == nil
          && hostSandbox(environment(hostID))?.lowercased() == "\(expectedProvider) sandbox")
    else { return nil }
    return SandboxRuntimeTarget(sessionID: store.sessionID, accountID: accountID, hostID: hostID)
  }
  static func actions(_ store: ConversationStore, manage: (@MainActor () async -> String?)? = nil)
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
  func option(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxProviderOption? {
    guard let catalog else { return nil }
    let options = sandboxProviderOptions(catalog: catalog)
    return options.first { $0.provider == provider } ?? options.first
  }
  func profileProvider(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> String? {
    guard let catalog, catalog.sandboxProfiles, catalog.managedSandboxes else { return nil }
    return option(catalog)?.provider ?? catalog.defaultSandboxProvider
  }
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
  func target(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxTarget {
    SandboxTarget(
      provider: option(catalog)?.provider, profile: chosenProfile(catalog),
      workspaces: composeSandboxWorkspaces(repos: repos))
  }
  func chosenProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?) -> SandboxProfile? {
    profileProvider(catalog).flatMap { provider in
      profile.map { Self.profile($0, provider: provider) }
    }
  }
  func repositoriesState(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore?)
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
  func profilesState(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore?)
    -> SandboxProfilesState?
  {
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
  func load(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore) async {
    if catalog?.githubConnection == true { await sandboxes.loadGithubRepos() }
    if let provider = profileProvider(catalog) { await sandboxes.loadProfiles(provider) }
  }
  func checkChosenProfile(_ catalog: OmnigentCoreFFI.CreationCatalog?, sandboxes: SandboxStore)
    async
  {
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
        await sandboxes.searchProfiles(provider, text: $0).map(\.profiles).mapError {
          FolderBrowseError(message: $0.message)
        }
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
    _ agents: [OmnigentCoreFFI.CreationAgent], selectedID: String?,
    hidden: Set<String> = PickerVisibility.hidden()
  ) -> [OmnigentCoreFFI.CreationAgent] {
    PickerVisibility.shown(agents, name: \.name, id: \.id, selectedID: selectedID, hidden: hidden)
  }
  static func entries(_ catalog: OmnigentCoreFFI.CreationCatalog) -> [PickerVisibilityEntry] {
    let ordered = NewSessionAdapter.agents(catalog, hostID: "").choices
    let agents = catalog.agents.keyed(by: \.id)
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
enum WorkspaceActionsAdapter {
  static let markdownRenderer = WorkspaceMarkdownRenderer(
    id: "transcript", preparePreview: WorkspaceMarkdownPreviews.cachedPreview,
    renderMatches: { MarkdownView($0, highlighting: $1).makeView(in: $2) },
    render: { MarkdownView($0).makeView(in: $1) })
  static func openExternally(
    _ path: String,
    open: (URL) -> Bool = { OmnigentPlatform.ExternalURLOpener.openImmediately($0) },
    report: @MainActor (String) -> Void
  ) { if !open(URL(fileURLWithPath: path)) { report("Could not open \(path).") } }
  static func actions(
    _ workspace: WorkspaceBrowserModel, mention: ((String) -> Void)?,
    report: @escaping @MainActor (String) -> Void
  ) -> WorkspaceActions {
    var actions = WorkspaceActions(mention: mention)
    let source = workspace.source
    #if os(macOS)
      actions.download = asyncAction {
        await WorkspaceFileSaver.save($0, from: source, report: report)
      }
      if let root = source.absoluteLocation(of: ""), isLocalFolder(root) {
        actions.reveal = {
          NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)])
        }
        actions.openExternally = { openExternally($0, report: report) }
      }
    #else
      actions.share = asyncAction {
        await WorkspaceFilePresenter.present($0, from: source, as: .share, report: report)
      }
      actions.quickLook = asyncAction {
        await WorkspaceFilePresenter.present($0, from: source, as: .quickLook, report: report)
      }
    #endif
    return actions
  }
  static func isLocalFolder(_ path: String) -> Bool {
    (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
  }
}
enum WorkspaceReviewAdapter {
  static func ask(_ span: FileTextSpan, _ composer: ComposerStore) {
    composer.addMention(span.reference)
    composer.quote(span.text)
  }
}
struct WorkspaceFileExport {
  enum Failure: Error, Equatable, CustomStringConvertible {
    case truncated(name: String)
    case write(name: String, reason: String)
    var description: String {
      switch self {
      case .truncated(let name):
        "\(name) is larger than the server returns in one read, so it cannot be exported whole."
      case .write(let name, let reason): "\(name) could not be saved for sharing: \(reason)"
      }
    }
  }
  let directory: URL
  static let temporary = Self(
    directory: FileManager.default.temporaryDirectory.appending(
      path: "WorkspaceFiles", directoryHint: .isDirectory))
  func write(_ contents: WorkspaceFileContents) throws(Failure) -> URL {
    let name = try Self.completeName(for: contents)
    let folder = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let file = folder.appending(path: name, directoryHint: .notDirectory)
    do {
      let manager = FileManager.default
      if manager.fileExists(atPath: directory.path(percentEncoded: false)) {
        try manager.removeItem(at: directory)
      }
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      try contents.data.write(to: file, options: .atomic)
    } catch { throw .write(name: name, reason: error.localizedDescription) }
    return file
  }
  static func completeName(for contents: WorkspaceFileContents) throws(Failure) -> String {
    let name = fileName(of: contents.path)
    guard !contents.truncated else { throw .truncated(name: name) }
    return name
  }
  static func fileName(of path: String) -> String {
    let name = WorkspacePaths.name(of: path)
    return name.isEmpty || name == "." || name == ".." ? "file" : name
  }
}
#if os(macOS)
  @MainActor enum WorkspaceFileSaver {
    static func save(
      _ path: String, from source: any WorkspaceDataSource,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let panel = NSSavePanel()
      (panel.nameFieldStringValue, panel.canCreateDirectories, panel.allowsOtherFileTypes) = (
        WorkspaceFileExport.fileName(of: path), true, true
      )
      let response = await withCheckedContinuation { continuation in
        if let window = NSApplication.shared.keyWindow {
          panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        } else {
          panel.begin { continuation.resume(returning: $0) }
        }
      }
      guard response == .OK, let destination = panel.url else { return }
      await download(path, from: source, to: destination, report: report)
    }
    static func download(
      _ path: String, from source: any WorkspaceDataSource, to destination: URL,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let name = WorkspaceFileExport.fileName(of: path)
      let contents: WorkspaceFileContents
      do { contents = try await source.download(path) } catch {
        report("\(name) could not be downloaded: \(error.message)")
        return
      }
      do { try contents.data.write(to: destination, options: .atomic) } catch {
        report("\(name) could not be saved: \(error.localizedDescription)")
      }
    }
  }
#else
  enum WorkspaceFilePresenter {
    enum Presentation { case share, quickLook }
    private static var previewSource: PreviewSource?
    static func present(
      _ path: String, from source: any WorkspaceDataSource, as presentation: Presentation,
      report: @escaping @MainActor (String) -> Void
    ) async {
      let file: URL
      do {
        file = try WorkspaceFileExport.temporary.write(try await source.download(path))
      } catch let failure as WorkspaceFailure {
        report(failure.message)
        return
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
        report("No window is showing to share \(WorkspacePaths.name(of: path)) from.")
        return
      }
      let controller: UIViewController
      switch presentation {
      case .share:
        controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      case .quickLook:
        let (preview, dataSource) = (QLPreviewController(), PreviewSource(file: file))
        (previewSource, preview.dataSource) = (dataSource, dataSource)
        controller = preview
      }
      if let popover = controller.popoverPresentationController {
        let bounds = presenter.view.bounds
        (popover.sourceView, popover.permittedArrowDirections, popover.sourceRect) = (
          presenter.view, [], CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        )
      }
      presenter.present(controller, animated: true)
    }
    private final class PreviewSource: NSObject, QLPreviewControllerDataSource {
      let file: URL
      init(file: URL) { self.file = file }
      nonisolated func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
      nonisolated func previewController(
        _ controller: QLPreviewController, previewItemAt index: Int
      ) -> any QLPreviewItem {
        file as NSURL  // swiftlint:disable:this legacy_objc_type
      }
    }
  }
#endif
