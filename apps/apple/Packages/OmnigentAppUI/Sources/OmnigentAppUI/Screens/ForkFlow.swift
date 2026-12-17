import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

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
