import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif
typealias ViewContext = NativeViewContext
typealias VoidAction = @MainActor () -> Void
typealias IDAction = @MainActor (String) -> Void
typealias AsyncVoid = @MainActor () async -> Void
typealias CoreSession = OmnigentCoreFFI.SessionSummary
typealias CoreCatalog = OmnigentCoreFFI.CreationCatalog
typealias CoreAgent = OmnigentCoreFFI.CreationAgent
typealias CoreHeader = OmnigentCoreFFI.SessionHeader
typealias CoreFilter = OmnigentCoreFFI.SessionFilter
typealias UISession = OmnigentUIComponents.SessionSummary
typealias UIDecision = OmnigentUIComponents.DecisionCard
typealias Watch = NativeObservation
typealias Slot = NativeSlot
typealias PanelStore = SessionPanelStore
typealias ChatStore = ConversationStore
typealias ListStore = SessionListStore
typealias BrowserHost = any BrowserTabHosting
typealias NavTarget = SidebarDestination
typealias Load<Value: Sendable & Equatable> = CreationLoad<Value>
protocol PageContent {
  func makeView(in context: ViewContext) -> NativeView
  func update(_ view: NativeView, in context: ViewContext)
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
extension SideChatTabView: PageContent {}
extension ConnectedServerView: PageContent {}
extension GoalSheet: PageContent {}
extension RewindPickerSheet: PageContent {}
extension ProjectBoardView: PageContent {}
extension PullRequestFileActionsView: PageContent {}
extension PullRequestUnavailableCommentsView: PageContent {}
extension PullRequestReviewThreadsView: PageContent {}
func cancelAll(_ items: Watch...) { for item in items { item.cancel() } }
final class HeaderBodySlot: NativeSlot {
  let (header, body) = (Slot(), Slot())
  weak var owner: AnyObject?
  init(fixedHeader: CGFloat? = nil) {
    super.init(frame: .zero)
    let column = NativeStack()
    if let fixedHeader { column.append(header, fixed: fixedHeader) } else { column.append(header) }
    column.append(body, share: 1)
    content = column
  }
}
func asyncAction<Res>(_ body: @escaping @MainActor () async -> Res) -> VoidAction {
  { Task { _ = await body() } }
}
func asyncAction<Arg, Res>(_ body: @escaping @MainActor (Arg) async -> Res)
  -> @MainActor (Arg) -> Void
{ { arg in Task { _ = await body(arg) } } }
func asyncAction<First, Second, Res>(_ body: @escaping @MainActor (First, Second) async -> Res)
  -> @MainActor (First, Second) -> Void
{ { first, second in Task { _ = await body(first, second) } } }
func asyncAction<First, Second, Third, Res>(
  _ body: @escaping @MainActor (First, Second, Third) async -> Res
) -> @MainActor (First, Second, Third) -> Void {
  { first, second, third in Task { _ = await body(first, second, third) } }
}
func callbackAction<Arg, Res>(_ body: @escaping @MainActor (Arg) async -> Res)
  -> @MainActor (Arg, @escaping @MainActor (Res) -> Void) -> Void
{ { arg, done in Task { done(await body(arg)) } } }
func callbackAction<First, Second, Res>(_ body: @escaping @MainActor (First, Second) async -> Res)
  -> @MainActor (First, Second, @escaping @MainActor (Res) -> Void) -> Void
{ { first, second, done in Task { done(await body(first, second)) } } }
nonisolated extension Int64 {
  var unixDate: Date { Date(timeIntervalSince1970: TimeInterval(self)) }
}
nonisolated extension UInt64 {
  var unixDate: Date { Date(timeIntervalSince1970: TimeInterval(self)) }
}
nonisolated extension Double { var unixDate: Date { Date(timeIntervalSince1970: self) } }
nonisolated extension Result where Failure == CoreError {
  var errorMessage: String? { if case .failure(let error) = self { error.message } else { nil } }
}
nonisolated extension String {
  var trimmedNonEmpty: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
  func strippingPrefix(_ prefix: String) -> String? {
    hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
  }
}
nonisolated extension Sequence {
  func keyed<Key: Hashable>(by key: (Element) -> Key) -> [Key: Element] {
    Dictionary(map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
  }
  func keyed<Key: Hashable, Value>(by key: (Element) -> Key, value: (Element) -> Value) -> [Key:
    Value]
  { Dictionary(map { (key($0), value($0)) }, uniquingKeysWith: { first, _ in first }) }
}
nonisolated extension Sequence where Element == CoreSession {
  var sortedNewestFirst: [Element] {
    sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }
  }
}
nonisolated extension Sequence where Element == UInt8 {
  var lowerHexString: String {
    map { $0 < 16 ? "0\(String($0, radix: 16))" : String($0, radix: 16) }.joined()
  }
}
extension NativeValue {
  static func bind<Root: AnyObject>(_ root: Root, _ keyPath: ReferenceWritableKeyPath<Root, Value>)
    -> Self
  { Self(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 }) }
}
extension OmnigentCoreFFI.EventSection {
  func detail(_ id: String) -> String? { details.first { $0.id == id }?.text }
}
extension ContentAction { func setEnabled(_ flag: Bool) { isEnabled = flag } }
extension NativeColor { static var errorRed: NativeColor { .systemRed } }
extension NativeViewContext {
  func enabled(_ flag: Bool) -> Self { setting(\.isEnabled, isEnabled && flag) }
  func secondaryLabel(_ text: String, style: NativeFont.TextStyle = .body) -> ContentLabel {
    contentLabel(text, font: font(style), color: .secondaryText)
  }
}
#if os(macOS)
  extension NativeView { var isCompactHorizontal: Bool { false } }
  extension NativeListView { func dismissKeyboardOnDrag() {} }
  extension NativeViewContext {
    mutating func setWorkspaceComposerOwner(_ owner: AnyObject?) { workspaceComposerOwner = owner }
  }
  func toggleApplicationSidebar(_ sidebarToggle: SidebarToggle) {
    NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
  }
  func saveExportedData(
    _ data: Data, name: String, type: UTType, from view: NativeView,
    finished: @escaping @MainActor (Result<URL, any Error>) -> Void
  ) { MessageTextExport.save(data, name: name, type: type, from: view, finished: finished) }
  func observeMemoryWarning(_ target: AnyObject, action: Selector) {}
  func configureTabPreviewCapture(_ context: inout ViewContext, previews: TabPreviewCapture) {}
  private func styleDialogButtons(_ cancel: ContentAction, _ save: ContentAction) {
    for action in [cancel, save] { (action.isBordered, action.bezelStyle) = (true, .push) }
    (cancel.keyEquivalent, save.keyEquivalent) = ("\u{1b}", "\r")
  }
#else
  extension NativeView {
    var isCompactHorizontal: Bool { traitCollection.horizontalSizeClass == .compact }
  }
  extension NativeListView {
    func dismissKeyboardOnDrag() { tableView.keyboardDismissMode = .onDrag }
  }
  extension NativeViewContext { mutating func setWorkspaceComposerOwner(_ owner: AnyObject?) {} }
  func toggleApplicationSidebar(_ sidebarToggle: SidebarToggle) { sidebarToggle() }
  func saveExportedData(
    _ data: Data, name: String, type: UTType, from view: NativeView,
    finished: @escaping @MainActor (Result<URL, any Error>) -> Void
  ) { do { try view.exportDocument(data, filename: name) } catch { finished(.failure(error)) } }
  func observeMemoryWarning(_ target: AnyObject, action: Selector) {
    NotificationCenter.default.addObserver(
      target, selector: action, name: UIApplication.didReceiveMemoryWarningNotification, object: nil
    )
  }
  func configureTabPreviewCapture(_ context: inout ViewContext, previews: TabPreviewCapture) {
    context.tabPreviewCapture = previews
  }
  private func styleDialogButtons(_ cancel: ContentAction, _ save: ContentAction) {}
#endif
extension PageContent {
  func update(_ view: NativeView, in context: ViewContext) {}
  func mount(in existing: NativeView?, context: ViewContext) -> NativeView {
    guard let existing else { return makeView(in: context) }
    update(existing, in: context)
    return existing
  }
}
extension NativeSlot {
  convenience init() { self.init(frame: .zero) }
  func mount<Screen: PageContent>(_ screen: Screen, in context: ViewContext) {
    content = screen.mount(in: content, context: context)
  }
}
extension NativeStack {
  static func filling(
    _ axis: Axis = .vertical, spacing: CGFloat = 0, insets: ContentInsets = .zero,
    alignment: Alignment? = nil, head: [NativeView] = [], fill: NativeView, tail: [NativeView] = []
  ) -> NativeStack {
    let stack = NativeStack(
      axis, spacing: spacing, insets: insets, alignment: alignment, views: head)
    stack.append(fill, share: 1)
    for view in tail { stack.append(view) }
    return stack
  }
  static func centered(
    spacing: CGFloat = 12, insets: ContentInsets = .init(24), views: [NativeView]
  ) -> NativeStack {
    let column = NativeStack(spacing: spacing, insets: insets, alignment: .center)
    column.appendSpace()
    for view in views { column.append(view) }
    column.appendSpace()
    return column
  }
  static func dialogButtonBar(cancel: ContentAction, save: ContentAction, spacing: CGFloat = 12)
    -> NativeStack
  {
    styleDialogButtons(cancel, save)
    let controls = NativeStack(.horizontal, spacing: spacing, alignment: .center)
    controls.appendSpace()
    for button in [cancel, save] { controls.append(button) }
    return controls
  }
}
extension ConnectionStore {
  var accountKey: String? { connectedServer.map { $0.baseUrl + "\n" + $0.userId } }
  var accountStorageScope: String {
    "\(connectedServer?.baseUrl ?? "").\(connectedServer?.userId ?? "")"
  }
  func applyWorkflowControl(
    _ control: WorkflowRunControl, run: WorkflowRun, planName: String?, workflowID: String?
  ) async {
    switch control {
    case .stop: await stopWorkflowRun(run, planName: planName, workflowID: workflowID)
    case .play: await workflows?.continuePlan(run, planName: planName, workflowID: workflowID)
    case .stopping: break
    }
  }
}
extension SessionPanelStore {
  var isPullRequestBusy: Bool { pendingEdit != nil || hasUnconfirmedPullRequestWrite }
  var openPR: PullRequestDetail? { detail.value?.pullRequest }
  func serves(_ method: String) -> Bool { servesPullRequestMethod(method) }
}
extension CreationLoad {
  var error: CoreError? { if case .failed(let error) = self { error } else { nil } }
  var isLoading: Bool { if case .loading = self { true } else { false } }
  var isPending: Bool { if case .idle = self { true } else { isLoading } }
  var errorMessage: String? { error?.message }
  func project<Target>(loading: Target, failed: (CoreError) -> Target, loaded: (Value) -> Target)
    -> Target
  {
    switch self {
    case .idle, .loading: loading
    case .failed(let error): failed(error)
    case .loaded(let value): loaded(value)
    }
  }
  static func project<Target>(
    _ load: Self?, loading: Target, failed: (CoreError) -> Target, loaded: (Value) -> Target
  ) -> Target { load?.project(loading: loading, failed: failed, loaded: loaded) ?? loading }
}
extension PagedListViewState {
  static func from<Item>(
    _ load: Load<[Item]>, cursor: String?, isLoadingMore: Bool, rows map: ([Item]) -> [Row]
  ) -> Self {
    let all = load.value ?? []
    var state = Self()
    (state.rows, state.hasAny, state.isLoading) = (map(all), !all.isEmpty, load.isPending)
    (state.loadError, state.hasMore) = (load.errorMessage, cursor != nil)
    state.isLoadingMore = isLoadingMore
    return state
  }
}
extension AutomationShareSheet {
  static func make(
    grants: Load<[AutomationGrant]>?, continuesSession: Bool = false,
    subject: AutomationShareState.Subject = .automation, isSaving: Bool, error: CoreError?,
    add: @escaping @MainActor (String) async -> Void,
    remove: @escaping @MainActor (String) async -> Void, done: @escaping VoidAction
  ) -> Self {
    let people = (grants?.value ?? []).map {
      AutomationShareState.Person(id: $0.userId, name: $0.displayName)
    }
    return Self(
      state: AutomationShareState(
        people: people, continuesSession: continuesSession, isLoading: grants?.isLoading == true,
        isSaving: isSaving, errorMessage: error?.message ?? grants?.errorMessage, subject: subject),
      add: asyncAction(add), remove: asyncAction(remove), done: done)
  }
}
protocol PageAdapter: PageContent {
  associatedtype Local = Void
  var local: Local { get set }
  var identity: AnyHashable { get }
  func render(in page: PageAdapterContent<Self>)
  func stop()
}
extension PageAdapter {
  func makeView(in context: ViewContext = .init()) -> NativeView {
    PageAdapterContent(self, in: context)
  }
  func update(_ view: NativeView, in context: ViewContext) {
    (view as? PageAdapterContent<Self>)?.apply(self, in: context)
  }
  func stop() {}
}
extension PageAdapter where Local == Void {
  var local: Void {
    get { () }
    set {}
  }
}
final class PageAdapterContent<Model: PageAdapter>: NativeSlot {
  private var model: Model
  private(set) var context: ViewContext
  private let (changes, main, presentation) = (Watch(), Slot(), PageAdapterSheet())
  private var (owner, pageID): (AnyHashable, AnyHashable?)
  private var loads: [String: (key: AnyHashable, task: Task<Void, Never>)] = [:]
  private var requested: Set<String> = []
  private var (observing, attached, bannerInstalled) = (false, false, false)
  private var pageType: ObjectIdentifier?
  private var retained: [ObjectIdentifier: NativeView] = [:]
  init(_ model: Model, in context: ViewContext) {
    (self.model, self.context, owner, pageID) = (model, context, model.identity, nil)
    super.init(frame: .zero)
    (self.context.presentationAnchor, content) = (self, main)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      self.attached = attached
      if attached { self.refresh() } else { self.stop() }
    }
    refresh()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { nil }
  func apply(_ next: Model, in context: ViewContext) {
    if owner == next.identity {
      let prior = model.local
      (model, model.local) = (next, prior)
    } else {
      stop()
      (model, owner, pageType, bannerInstalled) = (next, next.identity, nil, false)
      retained.removeAll()
      (main.content, content) = (nil, main)
    }
    (self.context, self.context.presentationAnchor) = (context, self)
    refresh()
  }
  private func refresh() {
    if !isVisible && observing { stop() }
    guard !context.isTabContentHidden else { return }
    changes.observe { [weak self] in
      guard let self else { return }
      observing = isVisible
      requested.removeAll(keepingCapacity: true)
      model.render(in: self)
      for (name, load) in loads where !requested.contains(name) {
        load.task.cancel()
        loads[name] = nil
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
  func load<Key: Hashable>(_ name: String, key: Key, operation: @escaping AsyncVoid) {
    guard isVisible else { return }
    requested.insert(name)
    if loads[name]?.key == AnyHashable(key) { return }
    loads[name]?.task.cancel()
    loads[name] = (AnyHashable(key), Task { if !Task.isCancelled { await operation() } })
  }
  func poll<Key: Hashable>(
    _ name: String, key: Key, every interval: Duration, immediately: Bool = true,
    operation: @escaping AsyncVoid
  ) {
    load(name, key: key) {
      if immediately { await operation() }
      while !Task.isCancelled {
        guard (try? await Task.sleep(for: interval)) != nil, !Task.isCancelled else { return }
        await operation()
      }
    }
  }
  func show<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable? = nil, retain: Bool = false, in override: ViewContext? = nil
  ) {
    let (values, type) = (override ?? context, ObjectIdentifier(Screen.self))
    if pageType == type, pageID == id, let mounted = main.content {
      screen.update(mounted, in: values)
      return
    }
    (pageType, pageID) = (type, id)
    if retain, let saved = retained[type] {
      screen.update(saved, in: values)
      main.content = saved
    } else {
      let view = screen.makeView(in: values)
      main.content = view
      if retain { retained[type] = view }
    }
  }
  func show(_ view: NativeView) { (pageType, pageID, main.content) = (nil, nil, view) }
  func banner(_ binding: NativeValue<TransientBanner?>) {
    guard !bannerInstalled else { return }
    content = nil
    (content, bannerInstalled) = (main.transientBanner(binding, in: context), true)
  }
  func unavailable(
    _ title: String, symbol: String, message: String? = nil, actions: [NativeView] = [],
    identifier: String? = nil
  ) {
    let rows = [
      contentIcon(symbol, size: 34), contentLabel(title, font: context.font(.headline)),
      message.map { contentLabel($0, font: context.font(.body), color: .secondaryText) },
      actions.isEmpty ? nil : NativeStack(.horizontal, spacing: 8, views: actions),
    ].compactMap(\.self)
    let column = NativeStack.centered(views: rows)
    column.identify(identifier)
    show(column)
  }
  func present<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, title: String, size: CGSize, onDismiss: @escaping VoidAction
  ) {
    if isVisible {
      presentation.show(screen, id: id, layout: (title, size), in: context, onDismiss: onDismiss)
    }
  }
  func dismissSheet() { presentation.dismiss() }
}
final class PageAdapterSheet {
  private var (sheet, identity, context): (NativeSheet?, AnyHashable?, ViewContext?) = (
    nil, nil, nil
  )
  private weak var view: NativeView?
  func show<Screen: PageContent>(
    _ screen: Screen, id: AnyHashable, layout: (title: String, size: CGSize),
    in context: ViewContext, onDismiss: @escaping VoidAction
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
        (self.sheet, self.identity, self.context, self.view) = (nil, nil, nil, nil)
        onDismiss()
      },
      content: { context in
        let view = screen.makeView(in: context)
        (self.context, self.view) = (context, view)
        return view
      })
  }
  func dismiss() { sheet?.dismiss() }
}
struct CanvasAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: IDAction
  let newSession: (SessionProject?) -> Void
  var tabs: SessionTabGroups?
  var chat: ((String) -> NativeView)?
  var projectActions: SidebarActions?
  var local = Layout()
  var identity: AnyHashable { ObjectIdentifier(connection) }
  final class Layout { var (key, projects, compact): (String?, [String], Bool) = (nil, [], false) }
  static let refreshInterval: Duration = .seconds(30)
  var readsAgainEvery = Self.refreshInterval
  private var layoutKey: String { "omnigent.canvas.\(connection.accountStorageScope)" }
  func render(in page: PageAdapterContent<Self>) {
    guard connection.pages?.offered?.canvas == true, let canvas = connection.canvas else {
      page.unavailable(
        "Canvas is not enabled on this server", symbol: "square.grid.2x2",
        message: "Ask the server's administrator to turn on the Canvas feature.")
      return
    }
    local.compact = page.isCompactHorizontal
    let list = connection.sessionList
    if page.isVisible {
      if local.key != layoutKey {
        local.key = layoutKey
        canvas.bind(key: layoutKey)
      }
      if let request = canvas.requestedLink {
        canvas.requestedLink = nil
        canvas.bind(key: layoutKey)
        canvas.select(board: request.board ?? CanvasMapping.mainBoardID)
        if let sessionID = request.sessionID {
          if let tabs, !local.compact {
            tabs.quickViewSessionID = sessionID
          } else {
            open(sessionID)
          }
        }
      }
      let projects = list.projects.map { "\($0.id ?? ""):\($0.name)" } + [list.viewerID ?? ""]
      if local.projects != projects {
        local.projects = projects
        canvas.relayout(projects: list.projects, viewerID: list.viewerID)
      }
    }
    var viewState = CanvasMapping.state(canvas, list: list)
    viewState.quickViewID = tabs?.quickViewSessionID
    page.show(
      CanvasView(
        state: viewState, actions: actions(canvas), quickView: chat, projectActions: projectActions)
    )
    page.poll(
      "sessions", key: "\(layoutKey)#\(connection.health.reconnections)", every: readsAgainEvery
    ) {
      if list.projects.isEmpty { await list.loadProjects() }
      await canvas.load(viewerID: list.viewerID, preview: CanvasMapping.preview(list))
    }
  }
  func stop() {
    tabs?.quickViewSessionID = nil
    (local.key, local.projects) = (nil, [])
  }
  func actions(_ canvas: CanvasStore) -> CanvasActions {
    let (tabs, list) = (tabs, connection.sessionList)
    var actions = CanvasActions { id in
      tabs?.quickViewSessionID = nil
      open(id)
    }
    if let tabs, !local.compact { actions.quickView = { tabs.quickViewSessionID = $0 } }
    actions.selectBoard = { canvas.select(board: $0) }
    actions.move = { canvas.move($0, left: Int64($1), top: Int64($2)) }
    actions.resetLayout = canvas.resetLayout
    actions.newSession = {
      newSession(CanvasMapping.project(of: canvas.activeBoard, canvas: canvas, list: list))
    }
    actions.retry = asyncAction {
      await canvas.load(viewerID: list.viewerID, preview: CanvasMapping.preview(list))
    }
    return actions
  }
}
enum CanvasMapping {
  static let mainBoardID = mainCanvasId()
  static let previewLimit = 25
  static func state(_ canvas: CanvasStore, list: ListStore) -> CanvasViewState {
    let main = mainBoardID
    let boards =
      [CanvasBoard(id: main, name: "Main")]
      + zip(list.projects, canvas.projectBoards).map {
        CanvasBoard(id: $1, name: $0.name, icon: $0.icon)
      }
    let active = boards.contains { $0.id == canvas.activeBoard } ? canvas.activeBoard : main
    let cards = (canvas.sessions.value ?? []).compactMap { session -> CanvasCard? in
      guard (canvas.boardOf[session.id] ?? main) == active,
        let position = canvas.positions[session.id]
      else { return nil }
      let current = list.session(session.id) ?? session
      return isCanvasSession(session: current, viewerId: list.viewerID)
        ? card(current, position: position, list: list) : nil
    }
    var state = CanvasViewState(boards: boards, activeBoard: active, cards: cards)
    (state.isLoading, state.isRefreshing) = (canvas.sessions.isPending, canvas.isRefreshing)
    state.loadError = canvas.sessions.errorMessage
    state.refreshError = canvas.refreshError?.message
    if let project = boards.first(where: { $0.id == active && $0.id != main }) {
      state.emptyTitle = "No sessions in \(project.name)"
    } else if !list.projects.isEmpty {
      state.emptyTitle = "No sessions outside projects"
    }
    return state
  }
  static func preview(_ list: ListStore) -> [CoreSession] {
    Array(
      list.sessionsByID.values.filter { isCanvasSession(session: $0, viewerId: list.viewerID) }
        .sortedNewestFirst.prefix(previewLimit))
  }
  static func project(of board: String, canvas: CanvasStore, list: ListStore) -> SessionProject? {
    zip(list.projects, canvas.projectBoards).first { $1 == board }.map {
      ProjectBoardAdapter.folder($0.0)
    }
  }
  static func card(_ session: CoreSession, position: CanvasPosition, list: ListStore) -> CanvasCard
  {
    var card = CanvasCard(
      id: session.id, title: session.title, state: cardState(session, list: list),
      workspace: session.workspace.trimmedNonEmpty ?? "No working directory",
      branch: session.configuration?.gitBranch, left: Int(position.x), top: Int(position.y))
    card.requests = max(1, Int(session.pendingRequests))
    card.pullRequest = session.pullRequest.flatMap { pullRequest($0) }
    return card
  }
  static func pullRequest(_ pullRequest: RowPullRequest, now: Date = .now) -> CanvasPullRequest? {
    guard let url = URL(string: pullRequest.url), url.scheme?.lowercased() == "https" else {
      return nil
    }
    let (number, title) = (
      "\(pullRequest.numberPrefix)\(pullRequest.number)", pullRequest.title ?? ""
    )
    return CanvasPullRequest(
      text: title.isEmpty ? number : "\(number) \(title)", url: url,
      tooltip: CanvasPullRequest.tooltip(
        title: title.isEmpty ? number : title, SessionRowPullRequest(pullRequest), now: now),
      accessibilityLabel: "Open \(pullRequest.requestName ?? "pull request") \(number)")
  }
  static func cardState(_ session: CoreSession, list: ListStore) -> CanvasCard.State {
    switch session.status {
    case .needsResponse: .needsYou
    case .running: .running
    case .idle:
      session.failureMessage != nil
        ? .failed : (list.unreadIDs.contains(session.id) ? .unread : .idle)
    }
  }
}
struct UsageAdapter: PageAdapter {
  let connection: ConnectionStore
  let open: IDAction
  var local = NativeValue.local(UsageMapping.Window(range: .month, start: nil, end: nil))
  var identity: AnyHashable { ObjectIdentifier(connection) }
  func render(in page: PageAdapterContent<Self>) {
    guard let pages = connection.pages else {
      page.unavailable("Usage is unavailable", symbol: "creditcard")
      return
    }
    page.show(
      UsageView(
        state: UsageMapping.state(pages.usage, window: local.value, now: .now),
        actions: actions(pages)))
    page.load("usage", key: ObjectIdentifier(pages)) { await pages.loadUsage() }
  }
  func actions(_ pages: PagesStore) -> UsageActions {
    var actions = UsageActions()
    actions.setRange = { local.value = UsageMapping.Window(range: $0, start: $1, end: $2) }
    (actions.openSession, actions.retry) = (open, asyncAction(pages.loadUsage))
    return actions
  }
}
enum UsageMapping {
  struct Window: Equatable {
    var range: UsageRange
    var start, end: Date?
  }
  static func state(_ load: Load<UsageReport>, window: Window, now: Date) -> UsageViewState {
    load.project(
      loading: UsageViewState(isLoading: true, loadError: nil),
      failed: { UsageViewState(isLoading: false, loadError: $0.message) },
      loaded: {
        let (since, until) = bounds(window, now: now)
        return UsageViewState(report: $0, since: since, until: until)
      })
  }
  static func bounds(_ window: Window, now: Date) -> (String?, String?) {
    if let days = window.range.days {
      return (usageWindowStart(days: UInt32(days), now: Int64(now.timeIntervalSince1970)), nil)
    }
    guard window.range == .custom, let start = window.start, let end = window.end else {
      return (nil, nil)
    }
    let localDay: (Date) -> String = { date in
      let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
      let pad = { (value: Int?) in (value ?? 1) < 10 ? "0\(value ?? 1)" : "\(value ?? 1)" }
      return "\(parts.year ?? 1970)-\(pad(parts.month))-\(pad(parts.day))"
    }
    return (localDay(start), localDay(end))
  }
}
