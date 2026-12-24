import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Where a visible form opens the fork and reports a separate start failure.
struct ForkResultRoute {
  let open: @MainActor (String) -> Void
  let report: @MainActor (String) -> Void
}

/// One conversation's fork sheet: what it copies, the request through a ``ForkStore``, and
/// opening the fork once it exists.
@Observable
final class ForkFlow {
  private(set) var requests = ForkRequests()
  private var owner: String?
  private var reattachedRoute: ForkResultRoute?
  @ObservationIgnored private var sourceLookup: UUID?
  private var directoryCheck: UUID?
  private var directoryProblem: String?
  private var rejectedDirectory: String?
  private var modelSelection: ForkSelection?

  /// What the open sheet copies; `nil` when no sheet shows.
  private(set) var context: ForkContext?
  private(set) var store: ForkStore?
  /// A new sandbox's provider, repositories and profile.
  var sandbox = SandboxChoices()
  /// The new sandbox's repositories start from the original's, once read.
  var isSandboxSeeded = false

  /// The sheet's state, while one shows.
  var viewState: ForkViewState? {
    guard let context, let store, owner == requests.owner() else { return nil }
    let catalogError: String? =
      if case .failed(let error) = store.catalog { error.message } else { nil }
    // An unacknowledged uncertain fork blocks another until the sheet is dismissed.
    let modelsError: String? =
      if case .failed(let error) = store.models { "Models unavailable: \(error.message)" } else {
        nil
      }
    var state = ForkAdapter.state(
      context: context, plan: store.plan(for: context.source),
      models: store.models.value?.models ?? [],
      isForking: directoryCheck != nil || !store.canFork,
      errorMessage: directoryProblem ?? store.errorMessage ?? catalogError)
    state.isLoadingCatalog = store.catalog == .loading
    state.isCreating = store.phase == .forking
    state.isCheckingDirectory = directoryCheck != nil
    state.rejectedDirectory = rejectedDirectory
    if let original = store.original {
      state.options.originalApprovalMode = original.configuration?.approvalMode
    }
    state.options.modelSelection = modelSelection
    state.options.isLoadingModels = store.models == .loading
    state.options.modelNotice = modelsError ?? store.models.value?.notice
    state.options.modelProblem = store.models.value?.blockedReason
    state.options.selectedModel = store.models.value?.selectedModel
    state.options.selectedEffort = store.models.value?.selectedEffort
    state.options.defaultEfforts = store.models.value?.defaultEfforts ?? []
    applySandboxOptions(to: &state.options, store: store, sourceID: context.source.id)
    return state
  }

  /// A directly opened child may have no sidebar row. Resolve its own source and read grant.
  func resolveRecoverySource(
    _ sessionID: String, isCurrent: () -> Bool,
    load: @MainActor (String) async -> Result<OmnigentCoreFFI.SessionSummary, CoreError>,
    report: (String) -> Void, use: (OmnigentCoreFFI.SessionSummary) async -> Void
  ) async {
    guard context == nil, sourceLookup == nil, isCurrent() else { return }
    let token = UUID()
    sourceLookup = token
    let result = await load(sessionID)
    guard sourceLookup == token else { return }
    sourceLookup = nil
    guard isCurrent() else { return }
    switch result {
    case .success(let source):
      guard source.id == sessionID else { return }
      if let reason = forkUnavailableReason(source: source) {
        report(reason)
        return
      }
      await use(source)
    case .failure(let error):
      report(error.message)
    }
  }

  /// Opens the sheet for `context` and loads the agents and hosts it offers.
  /// - Parameters:
  ///   - context: What to copy.
  ///   - requests: The owning window’s submitted forks.
  ///   - route: Where a reattached form opens its result or reports a failed start.
  ///   - makeStore: Creates the store for a new form.
  func begin(
    _ context: ForkContext, requests: ForkRequests? = nil,
    route: ForkResultRoute? = nil, makeStore: () -> ForkStore?
  ) async {
    cancel()
    if let requests { self.requests = requests }
    guard let owner = self.requests.owner() else { return }
    self.owner = owner
    modelSelection = nil
    directoryProblem = nil
    rejectedDirectory = nil
    if let pending = self.requests.attach(context, owner: owner, to: self) {
      reattachedRoute = route
      self.store = pending
      self.context = context
      return
    }
    guard let store = makeStore() else { return }
    self.store = store
    store.reset()
    sandbox = SandboxChoices()
    isSandboxSeeded = false
    self.context = context
    await store.loadCatalog(for: context.source)
  }

  /// Forks with the sheet's choices. Once the fork exists the sheet closes and `open` shows it;
  /// a start that failed is passed to `report`. Other failures stay in the sheet.
  /// - Parameters:
  ///   - agentID: The chosen agent.
  ///   - directory: The chosen directory.
  ///   - start: Whether to start the fork on the source's host.
  ///   - open: Opens a session.
  ///   - report: Shows a failure outside the sheet.
  func fork(
    agentID: String, directory: String, start: Bool, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) async {
    await fork(
      ForkChoices(agentID: agentID, directory: directory, start: start), open: open,
      report: report)
  }

  /// Each provider and host advertises a separate catalog, even for the same agent.
  func selectionChanged(_ selection: ForkSelection) async {
    guard context != nil, let store, owner == requests.owner() else { return }
    if modelSelection?.hostID != selection.hostID {
      directoryProblem = nil
      rejectedDirectory = nil
    }
    modelSelection = selection
    await store.loadModels(
      agentID: selection.agentID, hostID: selection.hostID, newSandbox: selection.isSandbox,
      provider: selection.provider)
  }

  /// Forks with every choice in the sheet; otherwise as ``fork(agentID:directory:start:open:report:)``.
  func fork(
    _ choices: ForkChoices, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) async {
    guard let context, let store, store.canFork, directoryCheck == nil,
      let owner, owner == requests.owner()
    else {
      return
    }
    let plan = store.plan(for: context.source)
    var choices = choices
    if context.kind == .anotherDirectory { choices.start = true }
    if choices.start || choices.isSandbox {
      guard let state = viewState else { return }
      if !choices.isSandbox { choices.hostID = choices.hostID ?? plan.hostId }
      rejectedDirectory = nil
      directoryProblem = state.startProblem(choices)
      guard directoryProblem == nil else { return }
    }
    if choices.start && !choices.isSandbox {
      guard let host = choices.hostID,
        let path = await checkedPath(choices.directory, on: host, store: store)
      else { return }
      choices.directory = path
    }
    let coordinator = requests
    let route = ForkResultRoute(open: open, report: report)
    if let running = coordinator.attach(context, owner: owner, to: self) {
      self.store = running
      reattachedRoute = route
      return
    }
    let pending = coordinator.start(context, owner: owner, store: store, flow: self)
    var request = ForkAdapter.request(context: context, plan: plan, choices: choices)
    if choices.isSandbox { request.sandbox = sandboxRequest(choices, store: store) }
    let sessionID = await store.fork(request) { id in
      coordinator.created(pending, sessionID: id, route: route)
    }
    coordinator.finish(pending, sessionID: sessionID)
  }

  private func checkedPath(_ typed: String, on host: String, store: ForkStore) async -> String? {
    let check = UUID()
    directoryCheck = check
    let result = await verifiedDirectory(typed, on: host, store: store, check: check)
    guard directoryCheck == check else { return nil }
    directoryCheck = nil
    guard owner == requests.owner() else { return nil }
    switch result {
    case .success(let path): return path
    case .failure(let error):
      rejectedDirectory = typed
      directoryProblem = error.message
      return nil
    }
  }

  /// Resolve the path on the selected host and check that it is listable before creating the copy.
  private func verifiedDirectory(_ typed: String, on host: String, store: ForkStore, check: UUID)
    async
    -> Result<String, FolderBrowseError>
  {
    var path = HostMoveRules.resolvedWorkspace(typed, home: nil)
    if path == nil {
      switch await store.probeDirectory(hostID: host, path: nil) {
      case .success(let home): path = HostMoveRules.resolvedWorkspace(typed, home: home)
      case .failure(let error): return .failure(FolderBrowseError(message: error.message))
      }
    }
    guard directoryCheck == check, owner == requests.owner() else {
      return .failure(FolderBrowseError(message: "The fork dialog was closed."))
    }
    guard let path else {
      return .failure(
        FolderBrowseError(
          message: "The host's home could not be resolved. Enter an absolute directory."))
    }
    return await store.probeDirectory(hostID: host, path: path).map { _ in path }
      .mapError {
        FolderBrowseError(message: "Could not verify \(path) on this host: \($0.message)")
      }
  }

  func completed(_ sessionID: String, route: ForkResultRoute) -> ForkResultRoute {
    let destination = reattachedRoute ?? route
    reattachedRoute = nil
    context = nil
    destination.open(sessionID)
    return destination
  }

  /// The sheet's actions. The fork opens through `open`; a start that failed goes to `report`.
  func actions(
    open: @escaping @MainActor (String) -> Void, report: @escaping @MainActor (String) -> Void
  ) -> ForkActions {
    let sheetStore = store
    var actions = withSandboxActions(
      ForkActions(
        forkWith: { choices in
          Task {
            guard self.store === sheetStore else { return }
            await self.fork(choices, open: open, report: report)
          }
        },
        selectionChanged: { selection in
          Task {
            guard self.store === sheetStore else { return }
            await self.selectionChanged(selection)
          }
        },
        cancel: { if sheetStore == nil || self.store === sheetStore { self.cancel() } }))
    actions.disappeared = {
      if self.store === sheetStore, self.directoryCheck != nil || sheetStore?.phase == .forking {
        self.cancel()
      }
    }
    return actions
  }

  /// Closes the sheet. An uncertain fork's warning has been seen, so another may start.
  /// The sheet, for a key-path binding (`$flow.sheet`): dismissing it cancels. Unlike a closure
  /// binding it compares equal across updates, so it does not re-render the screen on its own.
  var sheet: ForkViewState? {
    get { viewState }
    set { if newValue == nil { cancel() } }
  }

  func cancel(acknowledgeUncertain: Bool = true) {
    // A sheet binding can write `nil` while nothing shows; writing state then would loop.
    sourceLookup = nil
    guard context != nil else { return }
    directoryCheck = nil
    if let store { requests.detach(store, from: self) }
    context = nil
    reattachedRoute = nil
    if acknowledgeUncertain { store?.acknowledgeUncertain() }
    store?.reset()
  }
}

// MARK: - Sandbox

/// The fork sheet's new sandbox, as the web's ForkSessionDialog offers it: one row per
/// provider, the original's repositories moved to their current pushed branches, and the
/// profile (the original's when it launched with one).
extension ForkFlow {
  /// A provider was chosen: read its profiles, the caller's GitHub repositories, and once the
  /// original's repositories on their current branches.
  func sandboxSelected(_ provider: String?) async {
    guard let context, let store else { return }
    if sandbox.provider != provider { sandbox.profile = nil }
    sandbox.provider = provider
    async let offers: Void = sandbox.load(store.catalog.value, sandboxes: store.sandboxes)
    async let repos: Void = seedRepos(store, sourceID: context.source.id)
    _ = await (offers, repos)
    guard self.store === store, self.context == context, sandbox.provider == provider else {
      return
    }
    // The original's profile may be past the first page, or changed since it launched.
    await sandbox.checkChosenProfile(store.catalog.value, sandboxes: store.sandboxes)
  }

  private func seedRepos(_ store: ForkStore, sourceID: String) async {
    await store.sandboxes.loadForkDefaults(sourceID)
    guard self.store === store, context?.source.id == sourceID, !isSandboxSeeded,
      let defaults = store.sandboxes.forkDefaults[sourceID]
    else { return }
    switch defaults {
    case .loaded(let value):
      sandbox.repos = value.repos.map { SandboxRepoChoice(url: $0.url, branch: $0.branch) }
      if sandbox.profile == nil, let profile = value.profile,
        profile.provider == sandbox.profileProvider(store.catalog.value)
      {
        sandbox.profile = SandboxChoices.profileOption(profile)
      }
      isSandboxSeeded = true
    case .failed:
      // The original could not be read: the copy inherits its repositories unchanged.
      isSandboxSeeded = true
    case .idle, .loading: break
    }
  }

  /// Fills the sheet's sandbox rows, repositories and profile.
  func applySandboxOptions(to options: inout ForkOptions, store: ForkStore, sourceID: String) {
    let catalog = store.catalog.value
    options.sandboxes = (catalog.map { sandboxProviderOptions(catalog: $0) } ?? []).map {
      ForkSandboxOption(provider: $0.provider, label: $0.label)
    }
    var repositories = sandbox.repositoriesState(catalog, sandboxes: store.sandboxes)
    switch store.sandboxes.forkDefaults[sourceID] {
    case .loaded(let defaults):
      repositories.notes = Dictionary(
        defaults.notes.map { ($0.url, $0.note) }, uniquingKeysWith: { first, _ in first })
    case .failed(let error):
      repositories.githubError = "The original's repositories could not be read: \(error.message)"
    case .idle, .loading, nil: break
    }
    options.repositories = repositories
    options.isCheckingBranches = !isSandboxSeeded
    options.profiles = sandbox.profilesState(catalog, sandboxes: store.sandboxes)
    options.sandboxProblem = sandbox.problem(catalog, sandboxes: store.sandboxes)
  }

  /// The sandbox part of the request: the chosen provider, the repositories (the original's
  /// unchanged when they could not be read) and the profile.
  func sandboxRequest(_ choices: ForkChoices, store: ForkStore) -> ForkSandbox {
    let catalog = store.catalog.value
    let readOriginal = store.sandboxes.forkDefaults[context?.source.id ?? ""]?.value != nil
    return ForkSandbox(
      provider: choices.sandboxProvider,
      workspaces: readOriginal
        ? composeSandboxWorkspaces(repos: sandbox.repos.map(SandboxChoices.repo)) : nil,
      profile: sandbox.chosenProfile(catalog))
  }

  /// `actions` with the sandbox pickers' and the folder browser's, editing this sheet.
  func withSandboxActions(_ actions: ForkActions) -> ForkActions {
    var actions = actions
    sandboxActions(into: &actions)
    return actions
  }

  /// The sandbox pickers' actions, editing this sheet's choices.
  func sandboxActions(into actions: inout ForkActions) {
    guard let store else { return }
    actions.repositories = SandboxChoices.repositoryActions(store.sandboxes) { [self] in
      sandbox.repos = $0
    }
    actions.profiles = SandboxChoices.profileActions(
      sandbox.profileProvider(store.catalog.value), sandboxes: store.sandboxes
    ) { [self] in sandbox.profile = $0 }
    actions.sandboxSelected = { [self] provider in
      Task {
        guard self.store === store else { return }
        await sandboxSelected(provider)
      }
    }
    actions.browse = { [self] hostID, path in
      guard let hostID = hostID ?? context.flatMap({ store.plan(for: $0.source).hostId }) else {
        return .failure(FolderBrowseError(message: "Choose a host first."))
      }
      return await store.directory(hostID: hostID, path: path)
        .map(NewSessionAdapter.listing)
        .mapError { FolderBrowseError(message: $0.message) }
    }
  }
}

// MARK: - Fork Requests

/// Submitted forks belong to the window and account even when their sheets disappear.
@Observable
final class ForkRequests {
  struct Key: Hashable {
    let owner: String
    let source: String
    let cutoff: String?
    let recovery: Bool

    init(_ context: ForkContext, owner: String) {
      self.owner = owner
      source = context.source.id
      cutoff = context.upToResponseID
      recovery = context.kind == .anotherDirectory
    }
  }

  final class Pending {
    let key: Key
    let store: ForkStore
    weak var form: ForkFlow?
    var reportStartFailure: (@MainActor (String) -> Void)?

    init(key: Key, store: ForkStore, form: ForkFlow) {
      self.key = key
      self.store = store
      self.form = form
    }
  }

  enum NoticeKind { case creating, created, failed }

  struct Notice {
    let kind: NoticeKind
    let request: Pending
    let banner: TransientBanner
    let destination: String?

    var isUncertain: Bool {
      if case .uncertain = request.store.phase { return true }
      return false
    }
  }

  let owner: @MainActor () -> String?
  private var pending: [Key: Pending] = [:]
  private var notices: [Notice] = []

  private let presentsBanners: Bool

  init(presentsBanners: Bool = false, owner: @escaping @MainActor () -> String? = { "" }) {
    self.presentsBanners = presentsBanners
    self.owner = owner
  }

  var notice: Notice? { notices.first { $0.request.key.owner == owner() } }

  func start(_ context: ForkContext, owner: String, store: ForkStore, flow: ForkFlow) -> Pending {
    let key = Key(context, owner: owner)
    let request = Pending(key: key, store: store, form: flow)
    pending[key] = request
    return request
  }

  func attach(_ context: ForkContext, owner: String, to form: ForkFlow) -> ForkStore? {
    let key = Key(context, owner: owner)
    guard let request = pending[key] else {
      // Reopening a clone with a lost receipt keeps its existing retry acknowledgement.
      guard let index = notices.firstIndex(where: { $0.request.key == key && $0.isUncertain })
      else { return nil }
      return notices.remove(at: index).request.store
    }
    if let other = request.form, other !== form { other.cancel() }
    request.form = form
    notices.removeAll { $0.request === request }
    return request.store
  }

  func detach(_ store: ForkStore, from form: ForkFlow) {
    guard let request = pending.values.first(where: { $0.store === store && $0.form === form })
    else { return }
    request.form = nil
    notices.append(
      Notice(
        kind: .creating, request: request,
        banner: TransientBanner(message: "Creating session…"), destination: nil))
  }

  /// An acknowledged copy can open even while the host is creating a worktree.
  func created(_ request: Pending, sessionID: String, route: ForkResultRoute) {
    forget(request)
    notices.removeAll { $0.request === request }
    if let form = attachedForm(request) {
      let destination = form.completed(sessionID, route: route)
      if !presentsBanners { request.reportStartFailure = destination.report }
      return
    }
    releaseForm(request)
    publish(request, kind: .created, message: "Session created", destination: sessionID)
  }

  func finish(_ request: Pending, sessionID: String?) {
    if let sessionID {
      guard case .forked(_, let error?) = request.store.phase else { return }
      let warning = "The fork was created but did not start: \(error.message)"
      if let report = request.reportStartFailure, request.key.owner == owner() {
        report(warning)
      } else {
        // The source chat may be gone. The window can always reopen the existing copy.
        notices.removeAll { $0.request === request }
        publish(request, kind: .failed, message: warning, destination: sessionID)
      }
      return
    }
    forget(request)
    notices.removeAll { $0.request === request }
    guard attachedForm(request) == nil else { return }
    let message: String
    if case .uncertain(let error) = request.store.phase {
      message = error.message
    } else {
      message =
        "Couldn’t create the session: \(request.store.errorMessage ?? "The host did not confirm the request.")"
    }
    releaseForm(request)
    publish(request, kind: .failed, message: message, destination: nil)
  }

  private func attachedForm(_ request: Pending) -> ForkFlow? {
    guard let form = request.form, form.store === request.store, form.context != nil,
      request.key.owner == owner()
    else { return nil }
    return form
  }

  private func releaseForm(_ request: Pending) {
    if let form = request.form, form.store === request.store {
      form.cancel(acknowledgeUncertain: false)
    }
  }

  private func publish(
    _ request: Pending, kind: NoticeKind, message: String, destination: String?
  ) {
    let notice = Notice(
      kind: kind, request: request,
      banner: TransientBanner(message: message, actionTitle: destination == nil ? nil : "Open"),
      destination: destination)
    let position = notices.firstIndex { $0.kind == .creating } ?? notices.endIndex
    notices.insert(notice, at: position)
  }

  func dismiss(_ banner: TransientBanner) {
    guard
      let item = notices.first(where: {
        $0.banner.id == banner.id && $0.request.key.owner == owner()
      })
    else { return }
    notices.removeAll { $0.banner.id == item.banner.id }
  }

  func open(_ banner: TransientBanner, using show: (String) -> Void) {
    guard let item = notice, item.banner.id == banner.id, let id = item.destination else { return }
    dismiss(banner)
    show(id)
  }

  private func forget(_ request: Pending) {
    if pending[request.key] === request { pending[request.key] = nil }
  }
}

/// Reads only while drawing the notice, leaving the window's other views untouched.
extension ForkSheet: PageContent {}

extension ForkRequests {
  var currentBanner: NativeValue<TransientBanner?> {
    NativeValue(
      get: { [weak self] in
        guard let notice = self?.notice else { return nil }
        var banner = notice.banner
        banner.persists = notice.kind != .created
        switch notice.kind {
        case .creating: banner.symbol = "clock"
        case .failed: banner.symbol = "exclamationmark.circle"
        case .created: break
        }
        return banner
      },
      set: { [weak self] next in
        if next == nil, let notice = self?.notice { self?.dismiss(notice.banner) }
      })
  }
}
