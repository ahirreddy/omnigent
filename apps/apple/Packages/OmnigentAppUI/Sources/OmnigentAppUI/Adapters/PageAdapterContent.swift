import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The screen owns its native view. A refreshed model updates the mounted controls in place.
protocol PageContent {
  func makeView(in context: NativeViewContext) -> NativeView
  func update(_ view: NativeView, in context: NativeViewContext)
}

extension UsageView: PageContent {}
extension AgentTreePanel: PageContent {}
extension CanvasView: PageContent {}
extension ExtensionPageView: PageContent {}
extension WorkflowsView: PageContent {}
extension WorkflowDetailView: PageContent {}
extension AutomationsView: PageContent {}
extension AutomationDetailView: PageContent {}
extension AutomationEditorSheet: PageContent {}
extension AutomationShareSheet: PageContent {}
extension AutomationsIntro: PageContent {}
extension PullRequestChangesView: PageContent {}
extension HarnessCredentialForm: PageContent {}
extension PaneArrangerButton: PageContent {}
extension SessionGridPaneBar: PageContent {}
extension ConversationScreen: PageContent {}
extension ImportReviewView: PageContent {}
extension TabSplitView: PageContent {}
extension AppShell: PageContent {}
extension ConnectedServerView: PageContent {}

extension NativeView {
  var isCompactHorizontal: Bool {
    #if os(iOS)
      traitCollection.horizontalSizeClass == .compact
    #else
      false
    #endif
  }
}

extension NativeSlot {
  func mount<Screen: PageContent>(_ screen: Screen, in context: NativeViewContext) {
    if let view = content {
      screen.update(view, in: context)
    } else {
      content = screen.makeView(in: context)
    }
  }
}

extension NativeStack {
  static func dialogButtonBar(
    cancel: ContentAction, save: ContentAction, spacing: CGFloat = 12
  ) -> NativeStack {
    #if os(macOS)
      for action in [cancel, save] {
        action.isBordered = true
        action.bezelStyle = .push
      }
      cancel.keyEquivalent = "\u{1b}"
      save.keyEquivalent = "\r"
    #endif
    let controls = NativeStack(.horizontal, spacing: spacing, alignment: .center)
    controls.appendSpace()
    controls.append(cancel)
    controls.append(save)
    return controls
  }
}

extension ConnectionStore {
  var accountStorageScope: String {
    "\(connectedServer?.baseUrl ?? "").\(connectedServer?.userId ?? "")"
  }
}

extension SessionPanelStore {
  var isPullRequestBusy: Bool { pendingEdit != nil || hasUnconfirmedPullRequestWrite }
}

extension CreationLoad {
  /// The load's failure.
  var error: CoreError? {
    if case .failed(let error) = self { return error }
    return nil
  }

  /// In flight.
  var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }

  /// Waiting for the first read to finish.
  var isPending: Bool {
    switch self {
    case .idle, .loading: true
    case .loaded, .failed: false
    }
  }

  /// The failure message, when failed.
  var errorMessage: String? { error?.message }

  /// Projects a load into a target representation.
  func project<Target>(
    loading: Target, failed: (CoreError) -> Target, loaded: (Value) -> Target
  ) -> Target {
    switch self {
    case .idle, .loading: loading
    case .failed(let error): failed(error)
    case .loaded(let value): loaded(value)
    }
  }

  /// Projects an optional load, treating `nil` as pending.
  static func project<Target>(
    _ load: Self?, loading: Target, failed: (CoreError) -> Target, loaded: (Value) -> Target
  ) -> Target {
    load?.project(loading: loading, failed: failed, loaded: loaded) ?? loading
  }
}

nonisolated protocol PagedListState {
  associatedtype Row
  var rows: [Row] { get set }
  var hasAny: Bool { get set }
  var isLoading: Bool { get set }
  var loadError: String? { get set }
  var hasMore: Bool { get set }
  var isLoadingMore: Bool { get set }
  init()
}

extension WorkflowListState: PagedListState {}
extension SharedAutomationsState: PagedListState {}

enum PagedListProjection {
  static func make<State: PagedListState, Item>(
    _ load: CreationLoad<[Item]>, cursor: String?, isLoadingMore: Bool,
    rows map: ([Item]) -> [State.Row]
  ) -> State {
    let all = load.value ?? []
    var state = State()
    state.rows = map(all)
    state.hasAny = !all.isEmpty
    state.isLoading = load.isPending
    state.loadError = load.errorMessage
    state.hasMore = cursor != nil
    state.isLoadingMore = isLoadingMore
    return state
  }
}

extension AutomationShareSheet {
  static func make(
    grants: CreationLoad<[AutomationGrant]>?, continuesSession: Bool = false,
    subject: AutomationShareState.Subject = .automation, isSaving: Bool, error: CoreError?,
    add: @escaping @MainActor (String) async -> Void,
    remove: @escaping @MainActor (String) async -> Void,
    done: @escaping @MainActor () -> Void
  ) -> Self {
    let state = AutomationShareState(
      people: (grants?.value ?? []).map {
        AutomationShareState.Person(id: $0.userId, name: $0.displayName)
      },
      continuesSession: continuesSession, isLoading: grants?.isLoading == true,
      isSaving: isSaving, errorMessage: error?.message ?? grants?.errorMessage, subject: subject)
    return Self(
      state: state, add: { person in Task { await add(person) } },
      remove: { person in Task { await remove(person) } }, done: done)
  }
}

/// Adapters keep their local state across snapshots from the same connection.
protocol PageAdapter: PageContent {
  associatedtype Local
  var local: Local { get set }
  var identity: AnyHashable { get }
  func render(in page: PageAdapterContent<Self>)
  func stop()
}

extension PageAdapter {
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    PageAdapterContent(self, in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? PageAdapterContent<Self>)?.apply(self, in: context)
  }

  func stop() {}
}

private struct PageLoad {
  let key: AnyHashable
  let task: Task<Void, Never>
}

/// Each named read runs once per key while its page is attached and visible.
final class PageAdapterContent<Model: PageAdapter>: NativeSlot {
  private var model: Model
  private(set) var context: NativeViewContext
  private let changes = NativeObservation()
  private var owner: AnyHashable
  private var loads: [String: PageLoad] = [:]
  private var requested: Set<String> = []
  private var observing = false
  private var attached = false
  private var pageID: AnyHashable?
  private var pageType: ObjectIdentifier?
  private let main = NativeSlot()
  private var retained: [ObjectIdentifier: NativeView] = [:]
  private var bannerInstalled = false
  private let presentation = PageAdapterSheet()

  init(_ model: Model, in context: NativeViewContext) {
    self.model = model
    self.context = context
    owner = model.identity
    super.init(frame: .zero)
    self.context.presentationAnchor = self
    content = main
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      self.attached = attached
      if attached { self.refresh() } else { self.stop() }
    }
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func apply(_ next: Model, in context: NativeViewContext) {
    if owner == next.identity {
      let prior = model.local
      model = next
      model.local = prior
    } else {
      stop()
      model = next
      owner = next.identity
      pageType = nil
      retained.removeAll()
      main.content = nil
      content = main
      bannerInstalled = false
    }
    self.context = context
    self.context.presentationAnchor = self
    refresh()
  }

  private func refresh() {
    if !isVisible && observing { stop() }
    guard !context.isTabContentHidden else { return }
    changes.observe { [weak self] in
      guard let self else { return }
      self.observing = self.isVisible
      self.requested.removeAll(keepingCapacity: true)
      self.model.render(in: self)
      for (name, load) in self.loads where !self.requested.contains(name) {
        load.task.cancel()
        self.loads[name] = nil
      }
    }
  }

  var isVisible: Bool { attached && !context.isTabContentHidden }

  private func stop() {
    changes.cancel()
    observing = false
    for load in loads.values { load.task.cancel() }
    loads.removeAll()
    presentation.dismiss()
    model.stop()
  }

  func load<Key: Hashable>(
    _ name: String, key: Key, operation: @escaping @MainActor () async -> Void
  ) {
    guard isVisible else { return }
    requested.insert(name)
    if loads[name]?.key == AnyHashable(key) { return }
    loads[name]?.task.cancel()
    loads[name] = PageLoad(
      key: key,
      task: Task {
        guard !Task.isCancelled else { return }
        await operation()
      })
  }

  func show<Screen: PageContent>(_ screen: Screen, id: AnyHashable? = nil, retain: Bool = false) {
    let type = ObjectIdentifier(Screen.self)
    if pageType == type, pageID == id, let mounted = main.content {
      screen.update(mounted, in: context)
    } else {
      pageType = type
      pageID = id
      if retain, let saved = retained[type] {
        screen.update(saved, in: context)
        main.content = saved
      } else {
        let view = screen.makeView(in: context)
        main.content = view
        if retain { retained[type] = view }
      }
    }
  }

  func show(_ view: NativeView) {
    pageType = nil
    pageID = nil
    main.content = view
  }

  func banner(_ binding: NativeValue<TransientBanner?>) {
    guard !bannerInstalled else { return }
    content = nil
    content = main.transientBanner(binding, in: context)
    bannerInstalled = true
  }

  func unavailable(
    _ title: String, symbol: String, message: String? = nil,
    actions: [NativeView] = [], identifier: String? = nil
  ) {
    let column = NativeStack(spacing: 12, insets: .init(24), alignment: .center)
    column.appendSpace()
    column.append(contentIcon(symbol, size: 34))
    column.append(contentLabel(title, font: context.font(.headline)))
    if let message {
      column.append(contentLabel(message, font: context.font(.body), color: .secondaryText))
    }
    if !actions.isEmpty { column.append(NativeStack(.horizontal, spacing: 8, views: actions)) }
    column.appendSpace()
    column.identify(identifier)
    show(column)
  }

  func present<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, title: String, size: CGSize,
    onDismiss: @escaping @MainActor () -> Void
  ) {
    guard isVisible else { return }
    presentation.show(screen, id: id, layout: (title, size), in: context, onDismiss: onDismiss)
  }

  func dismissSheet() { presentation.dismiss() }
}

/// The presented sheet keeps a separate context, so nested alerts and pickers belong to it.
final class PageAdapterSheet {
  private var sheet: NativeSheet?
  private var identity: AnyHashable?
  private var context: NativeViewContext?
  private weak var view: NativeView?

  func show<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, layout: (title: String, size: CGSize),
    in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void
  ) {
    if identity == id, let view, let context = self.context {
      screen.update(view, in: context)
      return
    }
    guard sheet == nil else { return }
    identity = id
    sheet = context.presentSheet(
      layout.title, size: layout.size, showsDone: false,
      onDismiss: { [weak self] in
        guard let self else { return }
        self.sheet = nil
        self.identity = nil
        self.context = nil
        self.view = nil
        onDismiss()
      },
      content: { context in
        let view = screen.makeView(in: context)
        self.context = context
        self.view = view
        return view
      })
  }

  func dismiss() { sheet?.dismiss() }
}

// MARK: - Canvas Adapter

/// The Canvas page over ``CanvasStore``, offered when the server enables the `canvas` feature.
/// Cards take live status and titles from the session list between reloads. Where there is room
/// a card's session opens beside the board (the window's quick view, as project boards use).
struct CanvasAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
  /// Starts a session, in the board's project when it is one.
  let newSession: (SessionProject?) -> Void
  /// The window's tabs, whose quick view shows a session beside the board; `nil` opens it.
  var tabs: SessionTabGroups?
  /// A session's chat for the quick view.
  var chat: ((String) -> NativeView)?
  /// New project, from the "+" after the boards.
  var projectActions: SidebarActions?
  var local = Layout()
  var identity: AnyHashable { ObjectIdentifier(connection) }

  final class Layout {
    var key: String?
    var projects: [String] = []
    var compact = false
  }

  /// How often the sessions are read again while the page is open, as the web.
  static let refreshInterval: Duration = .seconds(30)
  var readsAgainEvery = Self.refreshInterval

  private var layoutKey: String { "omnigent.canvas.\(connection.accountStorageScope)" }

  /// What a relayout depends on besides the sessions.
  private var projectSignature: [String] {
    connection.sessionList.projects.map { "\($0.id ?? ""):\($0.name)" }
      + [connection.sessionList.viewerID ?? ""]
  }

  func render(in page: PageAdapterContent<Self>) {
    guard connection.pages?.offered?.canvas == true, let canvas = connection.canvas else {
      page.unavailable(
        "Canvas is not enabled on this server", symbol: "square.grid.2x2",
        message: "Ask the server's administrator to turn on the Canvas feature.")
      return
    }
    local.compact = page.isCompactHorizontal
    if page.isVisible {
      if local.key != layoutKey {
        local.key = layoutKey
        canvas.bind(key: layoutKey)
      }
      if let request = canvas.requestedLink {
        canvas.requestedLink = nil
        follow(request, canvas: canvas)
      }
      let projects = projectSignature
      if local.projects != projects {
        local.projects = projects
        canvas.relayout(
          projects: connection.sessionList.projects, viewerID: connection.sessionList.viewerID)
      }
    }
    page.show(
      CanvasView(
        state: state(canvas), actions: actions(canvas), quickView: chat,
        projectActions: projectActions))
    page.load("sessions", key: "\(layoutKey)#\(connection.health.reconnections)") {
      if connection.sessionList.projects.isEmpty { await connection.sessionList.loadProjects() }
      while !Task.isCancelled {
        await canvas.load(
          viewerID: connection.sessionList.viewerID,
          preview: CanvasMapping.preview(connection.sessionList))
        do { try await Task.sleep(for: readsAgainEvery) } catch { return }
      }
    }
  }

  func stop() {
    tabs?.quickViewSessionID = nil
    local.key = nil
    local.projects = []
  }

  /// A `/canvas` link: its board (Main when it names none), and its session beside the board
  /// where there is room, else opened.
  private func follow(_ request: CanvasLinkRequest, canvas: CanvasStore) {
    canvas.bind(key: layoutKey)
    canvas.select(board: request.board ?? CanvasMapping.mainBoardID)
    guard let sessionID = request.sessionID else { return }
    if let tabs, !local.compact {
      tabs.quickViewSessionID = sessionID
    } else {
      open(sessionID)
    }
  }

  private func state(_ canvas: CanvasStore) -> CanvasViewState {
    var state = CanvasMapping.state(canvas, list: connection.sessionList)
    state.quickViewID = tabs?.quickViewSessionID
    return state
  }

  func actions(_ canvas: CanvasStore) -> CanvasActions {
    let tabs = tabs
    var actions = CanvasActions { id in
      tabs?.quickViewSessionID = nil
      open(id)
    }
    if let tabs, !local.compact {
      actions.quickView = { tabs.quickViewSessionID = $0 }
    }
    actions.selectBoard = { canvas.select(board: $0) }
    actions.move = { id, left, top in canvas.move(id, left: Int64(left), top: Int64(top)) }
    actions.resetLayout = { canvas.resetLayout() }
    actions.newSession = {
      newSession(
        CanvasMapping.project(of: canvas.activeBoard, canvas: canvas, list: connection.sessionList))
    }
    actions.retry = {
      Task {
        await canvas.load(
          viewerID: connection.sessionList.viewerID,
          preview: CanvasMapping.preview(connection.sessionList))
      }
    }
    return actions
  }
}

/// Maps the canvas store and live session list to the page's view state.
enum CanvasMapping {
  static func state(_ canvas: CanvasStore, list: SessionListStore) -> CanvasViewState {
    let main = mainBoardID
    let boards =
      [CanvasBoard(id: main, name: "Main")]
      + zip(list.projects, canvas.projectBoards).map { project, id in
        CanvasBoard(id: id, name: project.name, icon: project.icon)
      }
    let active = boards.contains { $0.id == canvas.activeBoard } ? canvas.activeBoard : main
    let sessions = canvas.sessions.value ?? []
    let onBoard = sessions.filter { (canvas.boardOf[$0.id] ?? main) == active }
    let cards = onBoard.compactMap { session -> CanvasCard? in
      guard let position = canvas.positions[session.id] else { return nil }
      let current = list.session(session.id) ?? session
      guard isCanvasSession(session: current, viewerId: list.viewerID) else { return nil }
      return card(current, position: position, list: list)
    }
    var state = CanvasViewState(boards: boards, activeBoard: active, cards: cards)
    state.isLoading = canvas.sessions.isPending
    state.isRefreshing = canvas.isRefreshing
    state.loadError = canvas.sessions.errorMessage
    state.refreshError = canvas.refreshError?.message
    if let project = boards.first(where: { $0.id == active && $0.id != main }) {
      state.emptyTitle = "No sessions in \(project.name)"
    } else if !list.projects.isEmpty {
      state.emptyTitle = "No sessions outside projects"
    }
    return state
  }

  /// Main's id, read once: the core's constant.
  static let mainBoardID = mainCanvasId()

  /// How many of the sidebar's rows a first visit paints before the full list, as the web's.
  static let previewLimit = 25

  /// The sidebar's canvas sessions, newest first: what a first visit paints at once.
  static func preview(_ list: SessionListStore) -> [OmnigentCoreFFI.SessionSummary] {
    let rows = list.sessionsByID.values.filter {
      isCanvasSession(session: $0, viewerId: list.viewerID)
    }
    let newest = rows.sorted { left, right in
      left.updatedAt != right.updatedAt ? left.updatedAt > right.updatedAt : left.id < right.id
    }
    return Array(newest.prefix(previewLimit))
  }

  /// The project a board shows; `nil` for Main.
  static func project(of board: String, canvas: CanvasStore, list: SessionListStore)
    -> SessionProject?
  {
    let pair = zip(list.projects, canvas.projectBoards).first { _, id in id == board }
    return pair.map { project, _ in ProjectBoardAdapter.folder(project) }
  }

  static func card(
    _ session: OmnigentCoreFFI.SessionSummary, position: CanvasPosition, list: SessionListStore
  )
    -> CanvasCard
  {
    let workspace = session.workspace.trimmingCharacters(in: .whitespacesAndNewlines)
    var card = CanvasCard(
      id: session.id, title: session.title, state: cardState(session, list: list),
      workspace: workspace.isEmpty ? "No working directory" : workspace,
      branch: session.configuration?.gitBranch, left: Int(position.x), top: Int(position.y))
    card.requests = max(1, Int(session.pendingRequests))
    card.pullRequest = session.pullRequest.flatMap { pullRequest($0) }
    return card
  }

  /// The card's PR link, as the web's: "#212 Ship it", the title and stored state with its age
  /// as the tooltip; none without an https page.
  static func pullRequest(_ pullRequest: RowPullRequest, now: Date = .now) -> CanvasPullRequest? {
    guard let url = URL(string: pullRequest.url), url.scheme?.lowercased() == "https" else {
      return nil
    }
    let number = "\(pullRequest.numberPrefix)\(pullRequest.number)"
    let title = pullRequest.title ?? ""
    return CanvasPullRequest(
      text: title.isEmpty ? number : "\(number) \(title)", url: url,
      tooltip: CanvasPullRequest.tooltip(
        title: title.isEmpty ? number : title, SessionRowPullRequest(pullRequest), now: now),
      accessibilityLabel: "Open \(pullRequest.requestName ?? "pull request") \(number)")
  }

  static func cardState(_ session: OmnigentCoreFFI.SessionSummary, list: SessionListStore)
    -> CanvasCard.State
  {
    switch session.status {
    case .needsResponse: return .needsYou
    case .running: return .running
    case .idle: break
    }
    if session.failureMessage != nil { return .failed }
    return list.unreadIDs.contains(session.id) ? .unread : .idle
  }
}

// MARK: - Usage Adapter

/// The Usage page over ``PagesStore``: the report narrowed to the chosen days by the core.
struct UsageAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: (String) -> Void
  var local = NativeValue.local(UsageMapping.Window(range: .month, start: nil, end: nil))
  var identity: AnyHashable { ObjectIdentifier(connection) }

  func render(in page: PageAdapterContent<Self>) {
    guard let pages = connection.pages else {
      page.unavailable("Usage is unavailable", symbol: "creditcard")
      return
    }
    let state = UsageMapping.state(pages.usage, window: local.value, now: .now)
    page.show(UsageView(state: state, actions: actions(pages)))
    page.load("usage", key: ObjectIdentifier(pages)) { await pages.loadUsage() }
  }

  func actions(_ pages: PagesStore) -> UsageActions {
    var actions = UsageActions()
    actions.setRange = { range, start, end in
      local.value = UsageMapping.Window(range: range, start: start, end: end)
    }
    actions.openSession = { open($0) }
    actions.retry = { Task { await pages.loadUsage() } }
    return actions
  }
}

/// Maps the usage report to the page's view state.
enum UsageMapping {
  /// The chosen range; custom days are local calendar days.
  struct Window: Equatable {
    var range: UsageRange
    var start: Date?
    var end: Date?
  }

  static func state(_ load: CreationLoad<UsageReport>, window: Window, now: Date) -> UsageViewState
  {
    load.project(
      loading: UsageViewState(isLoading: true, loadError: nil),
      failed: { UsageViewState(isLoading: false, loadError: $0.message) }
    ) { report in
      let (since, until) = bounds(window, now: now)
      return UsageViewState(report: report, since: since, until: until)
    }
  }

  /// The inclusive `YYYY-MM-DD` days the window covers; `nil` is open-ended.
  static func bounds(_ window: Window, now: Date) -> (String?, String?) {
    let seconds = Int64(now.timeIntervalSince1970)
    if let days = window.range.days {
      return (usageWindowStart(days: UInt32(days), now: seconds), nil)
    }
    guard window.range == .custom, let start = window.start, let end = window.end else {
      return (nil, nil)
    }
    return (localDay(start), localDay(end))
  }

  private static func localDay(_ date: Date) -> String {
    let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
    let pad = { (value: Int?) in (value ?? 1) < 10 ? "0\(value ?? 1)" : "\(value ?? 1)" }
    return "\(parts.year ?? 1970)-\(pad(parts.month))-\(pad(parts.day))"
  }
}
