import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import WebKit

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
struct ForkResultRoute {
  let open: @MainActor (String) -> Void
  let report: @MainActor (String) -> Void
}
@Observable final class ForkFlow {
  private(set) var requests = ForkRequests()
  private var owner: String?
  private var reattachedRoute: ForkResultRoute?
  @ObservationIgnored private var sourceLookup: UUID?
  private var directoryCheck: UUID?
  private var directoryProblem: String?
  private var rejectedDirectory: String?
  private var modelSelection: ForkSelection?
  private(set) var context: ForkContext?
  private(set) var store: ForkStore?
  var sandbox = SandboxChoices()
  var isSandboxSeeded = false
  var viewState: ForkViewState? {
    guard let context, let store, owner == requests.owner() else { return nil }
    // An unacknowledged uncertain fork blocks another until the sheet is dismissed.
    let models = store.models.value
    var state = ForkAdapter.state(
      context: context, plan: store.plan(for: context.source), models: models?.models ?? [],
      isForking: directoryCheck != nil || !store.canFork,
      errorMessage: directoryProblem ?? store.errorMessage ?? store.catalog.errorMessage)
    (state.isLoadingCatalog, state.isCreating, state.isCheckingDirectory, state.rejectedDirectory) =
      (store.catalog.isLoading, store.phase == .forking, directoryCheck != nil, rejectedDirectory)
    if let original = store.original {
      state.options.originalApprovalMode = original.configuration?.approvalMode
    }
    state.options.modelSelection = modelSelection
    state.options.isLoadingModels = store.models == .loading
    state.options.modelNotice =
      store.models.errorMessage.map { "Models unavailable: \($0)" } ?? models?.notice
    state.options.modelProblem = models?.blockedReason
    state.options.selectedModel = models?.selectedModel
    state.options.selectedEffort = models?.selectedEffort
    state.options.defaultEfforts = models?.defaultEfforts ?? []
    applySandboxOptions(to: &state.options, store: store, sourceID: context.source.id)
    return state
  }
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
    case .failure(let error): report(error.message)
    }
  }
  func begin(
    _ context: ForkContext, requests: ForkRequests? = nil, route: ForkResultRoute? = nil,
    makeStore: () -> ForkStore?
  ) async {
    cancel()
    if let requests { self.requests = requests }
    guard let owner = self.requests.owner() else { return }
    (self.owner, modelSelection, directoryProblem, rejectedDirectory) = (owner, nil, nil, nil)
    if let pending = self.requests.attach(context, owner: owner, to: self) {
      (reattachedRoute, self.store, self.context) = (route, pending, context)
      return
    }
    guard let store = makeStore() else { return }
    self.store = store
    store.reset()
    (sandbox, isSandboxSeeded, self.context) = (SandboxChoices(), false, context)
    await store.loadCatalog(for: context.source)
  }
  func fork(
    agentID: String, directory: String, start: Bool, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) async {
    await fork(
      ForkChoices(agentID: agentID, directory: directory, start: start), open: open, report: report)
  }
  func selectionChanged(_ selection: ForkSelection) async {
    guard context != nil, let store, owner == requests.owner() else { return }
    if modelSelection?.hostID != selection.hostID {
      (directoryProblem, rejectedDirectory) = (nil, nil)
    }
    modelSelection = selection
    await store.loadModels(
      agentID: selection.agentID, hostID: selection.hostID, newSandbox: selection.isSandbox,
      provider: selection.provider)
  }
  func fork(
    _ choices: ForkChoices, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) async {
    guard let context, let store, store.canFork, directoryCheck == nil, let owner,
      owner == requests.owner()
    else { return }
    let plan = store.plan(for: context.source)
    var choices = choices
    if context.kind == .anotherDirectory { choices.start = true }
    if choices.start || choices.isSandbox {
      guard let state = viewState else { return }
      if !choices.isSandbox { choices.hostID = choices.hostID ?? plan.hostId }
      (rejectedDirectory, directoryProblem) = (nil, state.startProblem(choices))
      guard directoryProblem == nil else { return }
    }
    if choices.start && !choices.isSandbox {
      guard let host = choices.hostID,
        let path = await checkedPath(choices.directory, on: host, store: store)
      else { return }
      choices.directory = path
    }
    let (coordinator, route) = (requests, ForkResultRoute(open: open, report: report))
    if let running = coordinator.attach(context, owner: owner, to: self) {
      (self.store, reattachedRoute) = (running, route)
      return
    }
    let pending = coordinator.start(context, owner: owner, store: store, flow: self)
    var request = ForkAdapter.request(context: context, plan: plan, choices: choices)
    if choices.isSandbox { request.sandbox = sandboxRequest(choices, store: store) }
    let sessionID = await store.fork(request) {
      coordinator.created(pending, sessionID: $0, route: route)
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
      (rejectedDirectory, directoryProblem) = (typed, error.message)
      return nil
    }
  }
  private func verifiedDirectory(_ typed: String, on host: String, store: ForkStore, check: UUID)
    async -> Result<String, FolderBrowseError>
  {
    var path = HostMoveRules.resolvedWorkspace(typed, home: nil)
    if path == nil {
      switch await store.probeDirectory(hostID: host, path: nil) {
      case .success(let home): path = HostMoveRules.resolvedWorkspace(typed, home: home)
      case .failure(let error): return .failure(FolderBrowseError(error))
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
    return await store.probeDirectory(hostID: host, path: path).map { _ in path }.mapError {
      FolderBrowseError(message: "Could not verify \(path) on this host: \($0.message)")
    }
  }
  func completed(_ sessionID: String, route: ForkResultRoute) -> ForkResultRoute {
    let destination = reattachedRoute ?? route
    (reattachedRoute, context) = (nil, nil)
    destination.open(sessionID)
    return destination
  }
  func actions(
    open: @escaping @MainActor (String) -> Void, report: @escaping @MainActor (String) -> Void
  ) -> ForkActions {
    let sheetStore = store
    var actions = ForkActions(
      forkWith: asyncAction {
        if self.store === sheetStore { await self.fork($0, open: open, report: report) }
      },
      selectionChanged: asyncAction {
        if self.store === sheetStore { await self.selectionChanged($0) }
      }, cancel: { if sheetStore == nil || self.store === sheetStore { self.cancel() } })
    sandboxActions(into: &actions)
    actions.disappeared = {
      if self.store === sheetStore, self.directoryCheck != nil || sheetStore?.phase == .forking {
        self.cancel()
      }
    }
    return actions
  }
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
    (context, reattachedRoute) = (nil, nil)
    if acknowledgeUncertain { store?.acknowledgeUncertain() }
    store?.reset()
  }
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
        sandbox.profile = profile
      }
      isSandboxSeeded = true
    case .failed:
      // The original could not be read: the copy inherits its repositories unchanged.
      isSandboxSeeded = true
    case .idle, .loading: break
    }
  }
  func applySandboxOptions(to options: inout ForkOptions, store: ForkStore, sourceID: String) {
    let catalog = store.catalog.value
    options.sandboxes = (catalog.map { sandboxProviderOptions(catalog: $0) } ?? []).map {
      ForkSandboxOption(provider: $0.provider, label: $0.label)
    }
    var repositories = sandbox.repositoriesState(catalog, sandboxes: store.sandboxes)
    switch store.sandboxes.forkDefaults[sourceID] {
    case .loaded(let defaults): repositories.notes = defaults.notes.keyed(by: \.url, value: \.note)
    case .failed(let error):
      repositories.githubError = "The original's repositories could not be read: \(error.message)"
    case .idle, .loading, nil: break
    }
    (options.repositories, options.isCheckingBranches) = (repositories, !isSandboxSeeded)
    options.profiles = sandbox.profilesState(catalog, sandboxes: store.sandboxes)
    options.sandboxProblem = sandbox.problem(catalog, sandboxes: store.sandboxes)
  }
  func sandboxRequest(_ choices: ForkChoices, store: ForkStore) -> ForkSandbox {
    let readOriginal = store.sandboxes.forkDefaults[context?.source.id ?? ""]?.value != nil
    return ForkSandbox(
      provider: choices.sandboxProvider,
      workspaces: readOriginal ? composeSandboxWorkspaces(repos: sandbox.repos) : nil,
      profile: sandbox.chosenProfile(store.catalog.value))
  }
  func sandboxActions(into actions: inout ForkActions) {
    guard let store else { return }
    actions.repositories = SandboxChoices.repositoryActions(store.sandboxes) { [self] in
      sandbox.repos = $0
    }
    actions.profiles = SandboxChoices.profileActions(
      sandbox.profileProvider(store.catalog.value), sandboxes: store.sandboxes
    ) { [self] in sandbox.profile = $0 }
    actions.sandboxSelected = asyncAction { [self] provider in
      if self.store === store { await sandboxSelected(provider) }
    }
    actions.browse = { [self] hostID, path in
      guard let hostID = hostID ?? context.flatMap({ store.plan(for: $0.source).hostId }) else {
        return .failure(FolderBrowseError(message: "Choose a host first."))
      }
      return await store.directory(hostID: hostID, path: path).mapError(FolderBrowseError.init)
    }
  }
}
@Observable final class ForkRequests {
  struct Key: Hashable {
    let owner: String
    let source: String
    let cutoff: String?
    let recovery: Bool
    init(_ context: ForkContext, owner: String) {
      (self.owner, source, cutoff, recovery) = (
        owner, context.source.id, context.upToResponseID, context.kind == .anotherDirectory
      )
    }
  }
  final class Pending {
    let key: Key
    let store: ForkStore
    weak var form: ForkFlow?
    var reportStartFailure: (@MainActor (String) -> Void)?
    init(key: Key, store: ForkStore, form: ForkFlow) {
      (self.key, self.store, self.form) = (key, store, form)
    }
  }
  enum NoticeKind { case creating, created, failed }
  struct Notice {
    let kind: NoticeKind
    let request: Pending
    let banner: TransientBanner
    let destination: String?
    var isUncertain: Bool { if case .uncertain = request.store.phase { true } else { false } }
  }
  let owner: @MainActor () -> String?
  private var pending: [Key: Pending] = [:]
  private var notices: [Notice] = []
  private let presentsBanners: Bool
  init(presentsBanners: Bool = false, owner: @escaping @MainActor () -> String? = { "" }) {
    (self.presentsBanners, self.owner) = (presentsBanners, owner)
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
        kind: .creating, request: request, banner: TransientBanner(message: "Creating session…"),
        destination: nil))
  }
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
    let message =
      if case .uncertain(let error) = request.store.phase {
        error.message
      } else {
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
  private func publish(_ request: Pending, kind: NoticeKind, message: String, destination: String?)
  {
    let notice = Notice(
      kind: kind, request: request,
      banner: TransientBanner(message: message, actionTitle: destination == nil ? nil : "Open"),
      destination: destination)
    notices.insert(notice, at: notices.firstIndex { $0.kind == .creating } ?? notices.endIndex)
  }
  func dismiss(_ banner: TransientBanner) {
    notices.removeAll { $0.banner.id == banner.id && $0.request.key.owner == owner() }
  }
  func open(_ banner: TransientBanner, using show: (String) -> Void) {
    guard let item = notice, item.banner.id == banner.id, let id = item.destination else { return }
    dismiss(banner)
    show(id)
  }
  private func forget(_ request: Pending) {
    if pending[request.key] === request { pending[request.key] = nil }
  }
  var currentBanner: NativeValue<TransientBanner?> {
    NativeValue(
      get: { [weak self] in
        guard let notice = self?.notice else { return nil }
        var banner = notice.banner
        banner.persists = notice.kind != .created
        banner.symbol =
          switch notice.kind {
          case .creating: "clock"
          case .failed: "exclamationmark.circle"
          case .created: banner.symbol
          }
        return banner
      },
      set: { [weak self] next in
        if next == nil, let notice = self?.notice { self?.dismiss(notice.banner) }
      })
  }
}
extension ForkSheet: PageContent {}
final class GadgetsPresentation {
  private let connection: ConnectionStore
  private let revision = NativeValue.local(0)
  private var context = NativeViewContext()
  private var websiteData: WKWebsiteDataStore?
  private var sheet: NativeSheet?
  private weak var current: GadgetLibrary?
  private var enabledAccount: String?
  init(connection: ConnectionStore) { self.connection = connection }
  private var account: String? {
    connection.pages?.offered?.gadgets == true ? connection.accountKey : nil
  }
  func update(in context: inout NativeViewContext) {
    let viewer = account
    if enabledAccount != viewer { stop() }
    (enabledAccount, self.context) = (viewer, context)
    context.openGadgets = viewer.map(opener)
    if let offered = connection.pages?.offered {
      current?.configure(
        shared: offered.gadgetSharedList, fromOpened: offered.gadgetSharedFromOpened)
    }
  }
  func stop() {
    sheet?.dismiss()
    (enabledAccount, current, sheet, websiteData) = (nil, nil, nil, nil)
  }
  private func opener(_ viewer: String) -> OpenGadgetsAction {
    OpenGadgetsAction(
      account: viewer, revision: revision.value,
      open: { [weak self] in self?.present(viewer, sessionID: $0, gadgetID: nil) },
      openPin: { [weak self] in self?.present(viewer, sessionID: nil, gadgetID: $0) },
      refresh: { [weak self] in self?.refresh(viewer) },
      loadPins: { [weak self] in
        guard self?.account == viewer, self?.enabledAccount == viewer,
          let core = self?.connection.core
        else { throw CancellationError() }
        return try await Self.pinnedGadgets(core)
      })
  }
  private func refresh(_ viewer: String) {
    if account == viewer, enabledAccount == viewer { revision.value += 1 }
  }
  private func present(_ viewer: String, sessionID: String?, gadgetID: String?) {
    guard viewer == enabledAccount, viewer == account, sheet == nil,
      let offered = connection.pages?.offered, let server = connection.connectedServer,
      let core = connection.core, let url = URL(string: server.baseUrl)
    else { return }
    let data = websiteData ?? WKWebsiteDataStore.nonPersistent()
    websiteData = data
    sheet = context.presentSheet(
      "Gadgets", size: .init(width: 860, height: 620),
      onDismiss: { [weak self] in
        guard let self, self.websiteData === data else { return }
        (sheet, current) = (nil, nil)
        refresh(viewer)
      },
      content: { local in
        let view = GadgetLibrary(
          core: core, server: url, sessionID: sessionID, websiteData: data, gadgetID: gadgetID,
          shared: offered.gadgetSharedList, fromOpened: offered.gadgetSharedFromOpened, in: local)
        self.current = view
        return view
      })
  }
  private struct RepeatedPage: LocalizedError {
    var errorDescription: String? {
      String(localized: "The server returned a repeated page of pinned gadgets.")
    }
  }
  static func pinnedGadgets(_ core: ClientCore) async throws -> [GadgetPin] {
    var (pins, seen, ids): ([GadgetPin], Set<String>, Set<String>) = ([], [], [])
    var cursor: String?
    repeat {
      let page = try await core.gadgetDirectory(directory: .pinned, after: cursor)
      try Task.checkCancellation()
      for entry in page.entries where ids.insert(entry.id).inserted {
        pins.append(GadgetPin(id: entry.id, name: entry.name))
      }
      cursor = page.nextCursor
      if let cursor, !seen.insert(cursor).inserted { throw RepeatedPage() }
    } while cursor != nil
    return pins
  }
}
private final class GadgetLibrary: NativeSlot {
  private let core: ClientCore
  private let server: URL
  private let sessionID: String?
  private let websiteData: WKWebsiteDataStore
  private let context: NativeViewContext
  private let sections = NativeSlot(content: nil)
  private let directory = NativeSlot(content: nil)
  private let list = NativeListView<Int, String>(style: .plain)
  private let footer = NativeSlot(content: nil)
  private var entriesByID: [String: GadgetEntry] = [:]
  private var order: [String] = []
  private var shared = false
  private var fromOpened = false
  private var choice: GadgetDirectory
  private var page: URL?
  private var loaded = false
  private var cursor: String?
  private var seen: Set<String> = []
  private var error: String?
  private var load: Task<Void, Never>?
  init(
    core: ClientCore, server: URL, sessionID: String?, websiteData: WKWebsiteDataStore,
    gadgetID: String?, shared: Bool, fromOpened: Bool, in context: NativeViewContext
  ) {
    (self.core, self.server, self.sessionID, self.websiteData, self.context) = (
      core, server, sessionID, websiteData, context
    )
    choice = sessionID.map { .session(id: $0) } ?? .owned
    super.init(frame: .zero)
    if AppPlatform.isMac {
      list.selectionMode = .single(allowsEmpty: true)
    } else {
      list.showsSeparators = true
    }
    list.rowHeight = .measured(estimated: 54) { [weak self] id, _ in
      guard let row = self?.entriesByID[id] else { return 54 }
      let subtitle =
        row.sharedSubtitle == nil
        ? 0 : NativeFont.preferredFont(forTextStyle: .caption1).lineHeight + 2
      return ceil(NativeFont.preferredFont(forTextStyle: .body).lineHeight + subtitle) + 16
    }
    list.makeRow = { _ in GadgetCell(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      if let row = self?.entriesByID[id], let cell = view as? GadgetCell { cell.show(row) }
    }
    list.activationPolicy = .singleClick
    list.onActivate = { [weak self] id, _ in self?.open(id) }
    list.tableView.identify("gadget-directory")
    directory.content = makeDirectory()
    configure(shared: shared, fromOpened: fromOpened)
    if let gadgetID {
      navigate(to: server.appending(components: "gadget", gadgetID))
    } else {
      content = directory
    }
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { stop() } else if page == nil, !loaded { read() }
    }
  }
  func configure(shared: Bool, fromOpened: Bool) {
    let rebuild = sections.content == nil || self.shared != shared
    guard rebuild || self.fromOpened != fromOpened else { return }
    (self.shared, self.fromOpened) = (shared, fromOpened)
    if !shared && choice == .shared { select(.owned) }
    if rebuild {
      var entries: [(String, GadgetDirectory)] = []
      if let sessionID { entries.append(("This session", .session(id: sessionID))) }
      entries.append(("Mine", .owned))
      if shared { entries.append(("Shared with you", .shared)) }
      let selection = NativeValue.local(entries.firstIndex { $0.1 == choice } ?? 0)
      sections.content = ContentSegments(
        "Show", labels: entries.map(\.0),
        selection: NativeValue(
          get: { selection.value },
          set: { [weak self] index in
            guard entries.indices.contains(index) else { return }
            selection.value = index
            self?.select(entries[index].1)
          }), in: context)
    }
    updateFooter()
  }
  private func makeDirectory() -> NativeView {
    let controls = NativeStack(.horizontal, spacing: 8, alignment: .center)
    controls.append(sections, share: 1)
    controls.append(
      ContentAction("Refresh", symbol: "arrow.clockwise", iconOnly: true, in: context) {
        [weak self] in self?.reset()
      })
    var buttons: [NativeView] = [
      ContentAction("New Gadget…", symbol: "plus", in: context) { [weak self] in
        if let self { navigate(to: server.appending(components: "gadget", "new")) }
      },
      ContentAction("Gadget Library", in: context) { [weak self] in
        if let self { navigate(to: server.appending(component: "gadget")) }
      },
    ]
    if let sessionID {
      buttons.append(
        ContentAction("Open Session Workspace", in: context) { [weak self] in
          if let self { navigate(to: server.appending(components: "c", sessionID)) }
        })
    }
    let actions = NativeStack(.horizontal, spacing: 12, alignment: .center, views: buttons)
    let body = NativeStack(spacing: 10, insets: .init(16))
    body.append(controls)
    body.append(NativeScrollPane(content: actions, axis: .horizontal))
    body.append(list, share: 1)
    body.append(footer)
    return body
  }
  private func select(_ directory: GadgetDirectory) {
    guard choice != directory else { return }
    choice = directory
    reset()
  }
  private func reset() {
    stop()
    (loaded, error, cursor) = (false, nil, nil)
    seen.removeAll()
    order.removeAll()
    entriesByID.removeAll()
    list.apply(rows: [])
    read()
  }
  private func open(_ id: String) {
    if case .session(let session) = choice {
      navigate(
        to: server.appending(components: "c", session).appending(queryItems: [
          URLQueryItem(name: "gadget", value: id)
        ]))
    } else {
      navigate(to: server.appending(components: "gadget", id))
    }
  }
  private func navigate(to url: URL) {
    stop()
    page = url
    let body = NativeStack(spacing: 8)
    body.append(
      ContentAction("Back to Gadgets", symbol: "chevron.backward", in: context) { [weak self] in
        guard let self else { return }
        (page, content) = (nil, directory)
        reset()
      })
    body.append(GadgetWebView(url: url, websiteData: websiteData, in: context), share: 1)
    content = body
  }
  private var emptyMessage: String {
    guard choice == .shared else { return "No gadgets in this list." }
    return fromOpened
      ? "Nothing yet. Gadgets shared with you show up here after you open their link."
      : "Nothing yet. Gadgets people share with you or your groups show up here."
  }
  private func updateFooter() {
    if load != nil || !loaded && error == nil {
      footer.content = LoadingCaptionView(title: "Loading gadgets…")
    } else if let error {
      footer.content = gadgetErrorView(error, in: context) { [weak self] in self?.read() }
    } else if cursor != nil {
      footer.content = ContentAction("Load More", in: context) { [weak self] in self?.read() }
    } else if order.isEmpty {
      footer.content = contentLabel(emptyMessage, font: context.font(.body), color: .secondaryText)
    } else {
      footer.content = nil
    }
  }
  private func stop() {
    load?.cancel()
    load = nil
  }
  private func read() {
    guard contentIsAttached, load == nil, page == nil else { return }
    load = Task { [weak self, core, choice, cursor] in
      defer {
        if !Task.isCancelled {
          self?.load = nil
          self?.updateFooter()
        }
      }
      do {
        let result = try await core.gadgetDirectory(directory: choice, after: cursor)
        guard let self, !Task.isCancelled else { return }
        if let next = result.nextCursor, !seen.insert(next).inserted {
          error = "The server returned a repeated gadget page. Refresh the list to try again."
          return
        }
        for entry in result.entries where entriesByID[entry.id] == nil {
          entriesByID[entry.id] = entry
          order.append(entry.id)
        }
        list.apply(rows: order)
        (self.cursor, loaded, error) = (result.nextCursor, true, nil)
      } catch { if !Task.isCancelled { self?.error = error.localizedDescription } }
    }
    updateFooter()
  }
}
private final class GadgetWebView: NativeSlot, WKNavigationDelegate {
  private let web: WKWebView
  private let url: URL
  private let error = NativeSlot(content: nil)
  private let context: NativeViewContext
  init(url: URL, websiteData: WKWebsiteDataStore, in context: NativeViewContext) {
    (self.url, self.context) = (url, context)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = websiteData
    web = WKWebView(frame: .zero, configuration: configuration)
    super.init(frame: .zero)
    web.navigationDelegate = self
    let body = NativeStack(views: [error])
    body.append(web, share: 1)
    content = body
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached { start() } else { web.stopLoading() }
    }
  }
  private func start() {
    error.content = nil
    web.load(URLRequest(url: url))
  }
  private func show(_ failure: any Error) {
    guard contentIsAttached, (failure as NSError).code != NSURLErrorCancelled else { return }
    error.content = gadgetErrorView(
      failure.localizedDescription, color: .secondaryText, in: context
    ) { [weak self] in self?.start() }
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation?,
    withError error: any Error
  ) { show(error) }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation?, withError error: any Error)
  { show(error) }
}
private func gadgetErrorView(
  _ message: String, color: NativeColor = .primaryText, in context: NativeViewContext,
  retry: @escaping @MainActor () -> Void
) -> NativeView {
  NativeStack(
    spacing: 6,
    views: [
      contentLabel(message, font: context.font(.body), color: color),
      ContentAction("Retry", in: context, action: retry),
    ])
}
private final class GadgetCell: NativeSlot {
  private let name = NativeLabel("", font: .preferredFont(forTextStyle: .body), lines: 1)
  private let detail = NativeLabel(
    "", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let permission = NativeLabel(
    "Read only", font: .preferredFont(forTextStyle: .caption1), secondary: true, lines: 1)
  private let line = NativeStack(
    .horizontal, spacing: 10, insets: .init(horizontal: 8, vertical: 4))
  override init(frame: CGRect) {
    super.init(frame: frame)
    line.append(NativeStack(spacing: 2, views: [name, detail]), share: 1)
    line.append(permission)
    content = line
    configureAccessibility(role: .button)
  }
  func show(_ row: GadgetEntry) {
    (name.value, detail.value) = (row.name, row.sharedSubtitle ?? "")
    (detail.isHidden, permission.isHidden) = (row.sharedSubtitle == nil, row.writeData != false)
    setToolTip(row.name)
    line.requestLayout()
  }
}
