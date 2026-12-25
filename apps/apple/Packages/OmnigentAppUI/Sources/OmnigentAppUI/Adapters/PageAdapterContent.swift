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
extension AgentTreePanel: PageContent {}
extension ExtensionPageView: PageContent {}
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
