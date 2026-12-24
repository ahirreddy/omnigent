import Foundation
public import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
public import OmnigentUIComponents

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

final class WindowTabEffects: NSObject {
  let anchor = NativeLayoutView(frame: .zero)
  private let overview = NativeSlot(frame: .zero)
  private let picker = NativeSlot(frame: .zero)
  private let presenter = TabOverviewPresenter()
  private let showingOverview = NativeValue.local(
    ProcessInfo.processInfo.arguments.contains("-OmnigentShowTabOverview"))
  private let choosingSession = NativeValue.local(false)
  private let commands = NativeObservation()
  private let relay = FocusedActionsRelay<TabCommandActions>()
  private var published: TabCommandActions?
  private var reportCommands: (@MainActor (TabCommandActions?) -> Void)?
  private let viewed = ViewedSessionReport()
  private let navigation = WindowPageNavigation()
  private let closing = NativeObservation()
  private var closeTarget: TabPageOwner?
  private var closeTask: Task<Void, Never>?
  private weak var owner: ServerSession?
  private var restoration: Task<Void, Never>?

  override init() {
    super.init()
    anchor.addSubview(overview)
    anchor.addSubview(picker)
    presenter.open = { [weak self] in self?.showOverview() }
    installPlatformObservers()
  }

  deinit {
    closeTask?.cancel()
    restoration?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  func showOverview() { showingOverview.value = true }
  func chooseNewTabSession() { choosingSession.value = true }

  func newTabButton(in context: NativeViewContext) -> NativeView {
    let button = ContentAction(
      "New Tab", symbol: "plus", iconOnly: true, in: context,
      action: { [weak self] in self?.chooseNewTabSession() })
    button.explain("New tab (Command-T)")
    return button.named("tab-new-without-session")
  }

  struct Actions {
    let restored: @MainActor (SidebarDestination?) -> Void
    let report: @MainActor () -> Void
    let rename: @MainActor (String) -> Void
  }

  func update(
    tabs: WindowTabs, selection: NativeValue<SidebarDestination?>, focused: Bool,
    context: inout NativeViewContext, actions: Actions
  ) {
    if owner != nil, owner !== tabs.session { stop() }
    owner = tabs.session
    syncNavigation(
      tabs, selection: selection, focused: focused, owned: context.windowRestoresTabs,
      actions: actions)
    reportCommands = tabs.context.reportCommands
    commands.observe { [weak self] in
      guard let self else { return }
      let fresh = self.relay.publish(tabs.commands)
      if self.published?.menuSignature != fresh?.menuSignature {
        self.published = fresh
        self.reportCommands?(fresh)
      }
    }
    context.tabCommands = published
    context.tabOverviewPresenter = presenter
    configurePlatform(&context, tabs: tabs)
    let values = context
    closing.observe { [weak self] in self?.confirmClosures(tabs, in: values) }
    overview.mount(
      WindowTabOverview(tabs: tabs, isPresented: showingOverview, renameSession: actions.rename),
      in: values)
    picker.mount(SessionlessNewTab(tabs: tabs, isPresented: choosingSession), in: values)
  }

  private func syncNavigation(
    _ tabs: WindowTabs, selection: NativeValue<SidebarDestination?>, focused: Bool,
    owned: Bool, actions: Actions
  ) {
    if owned {
      navigation.stop()
      restoration?.cancel()
      restoration = nil
    } else {
      navigation.update(selection: selection, tabs: tabs.groups, report: actions.report)
      if restoration == nil {
        let binding = TabRestorationBinding(
          session: tabs.session, context: tabs.context, restored: actions.restored)
        restoration = Task { await binding.observe() }
      }
    }
    let connection = tabs.session.connection
    viewed.update(tabs: tabs.groups, focused: focused, initial: owned) { id, focused in
      connection.setView(sessionID: id, focused: focused)
    }
  }

  private func confirmClosures(_ tabs: WindowTabs, in context: NativeViewContext) {
    if let failure = tabs.groups.sideChatStopFailure {
      tabs.groups.sideChatStopFailure = nil
      tabs.fail(failure)
    }
    let target = tabs.store?.closingShell.map { TabPageOwner(tabs.store, "", $0) }
    guard target != closeTarget else { return }
    closeTask?.cancel()
    closeTarget = target
    guard target != nil else { return }
    let prompt = CloseShellConfirmation(session: tabs.session, fail: tabs.fail)
    closeTask = Task { await prompt.present(in: context) }
  }

  func stop() {
    commands.cancel()
    _ = relay.publish(nil)
    published = nil
    reportCommands?(nil)
    reportCommands = nil
    closing.cancel()
    closeTask?.cancel()
    closeTask = nil
    closeTarget = nil
    viewed.stop()
    navigation.stop()
    restoration?.cancel()
    restoration = nil
    if !showingOverview.value { owner?.tabs.previews.clear() }
    owner = nil
    overview.content = nil
    picker.content = nil
    showingOverview.value = false
    choosingSession.value = false
  }

  #if os(iOS)
    private func installPlatformObservers() {
      NotificationCenter.default.addObserver(
        self, selector: #selector(memoryWarning),
        name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    }

    private func configurePlatform(_ context: inout NativeViewContext, tabs: WindowTabs) {
      context.tabPreviewCapture = tabs.groups.previews
    }

    @objc private func memoryWarning() { owner?.tabs.previews.removePictures() }
  #else
    private func installPlatformObservers() {}
    private func configurePlatform(_ context: inout NativeViewContext, tabs: WindowTabs) {}
  #endif
}

extension TabOverviewPresentation: PageContent {}

struct WindowTabOverview: PageAdapter {
  let tabs: WindowTabs
  let isPresented: NativeValue<Bool>
  let renameSession: @MainActor (String) -> Void
  var local: Void = ()
  var identity: AnyHashable { ObjectIdentifier(tabs.groups) }

  func render(in page: PageAdapterContent<Self>) {
    let strip = isPresented.value ? tabs.strip : nil
    var actions = strip?.actions ?? TabActions()
    actions.renameSession = { tabID in
      isPresented.value = false
      renameSession(tabID)
    }
    page.show(
      TabOverviewPresentation(
        isPresented: isPresented, state: strip?.state ?? TabsState(), actions: actions))
  }
}

final class ViewedSessionReport {
  private let observation = NativeObservation()
  private var previous: Viewed?

  private struct Viewed: Equatable {
    let sessionID: String?
    let focused: Bool
  }

  func update(
    tabs: SessionTabGroups, focused: Bool, initial: Bool,
    report: @escaping @MainActor (String?, Bool) -> Void
  ) {
    observation.bind {
      Viewed(sessionID: tabs.viewedSessionID, focused: focused)
    } update: { [weak self] current in
      guard let self, previous != current else { return }
      let shouldReport = initial || previous != nil
      previous = current
      if shouldReport { report(current.sessionID, current.focused) }
    }
  }

  func stop() {
    observation.cancel()
    previous = nil
  }
}

final class WindowPageNavigation {
  private let observation = NativeObservation()
  private var previous: WindowPages?

  func update(
    selection: NativeValue<SidebarDestination?>, tabs: SessionTabGroups,
    report: @escaping @MainActor () -> Void
  ) {
    observation.bind {
      WindowPages(selected: selection.value, shown: tabs.page)
    } update: { [weak self] current in
      guard let self else { return }
      let prior = previous
      previous = current
      guard let prior, prior != current else { return }
      current.reconcile(from: prior, tabs: tabs) { destination in
        selection.value = destination
        // A second tab change can arrive before the selection observer runs again.
        previous = WindowPages(selected: selection.value, shown: current.shown)
      }
      if current.shown == tabs.page, current.shown != prior.shown { report() }
    }
  }

  func stop() {
    observation.cancel()
    previous = nil
  }
}

extension SessionTabGroups {
  var viewedSessionID: String? {
    if currentGrid != nil { return currentSessionID }
    guard let tabs = current else { return quickViewSessionID }
    let visible = tabs.visibleIDs.compactMap(tabs.tab)
    return visible.lazy.compactMap { tab -> String? in
      if case .chat(let id) = tab.content { return id }
      return nil
    }.first
  }
}

// MARK: - Session Chrome State

@Observable
final class SessionChromeState {
  static let isWindowHosted = AppPlatform.isMac

  let panel: ConversationPanelRoute
  let views = WorkspacePanelViews()
  let panelIsShown: NativeValue<Bool>
  let panelWidth: NativeValue<CGFloat?>
  let panelChoice: NativeValue<WorkspacePanelDefault?>
  var linkedFileSessionID: String?
  var inspectorTab = DefaultWorkspaceTab.stored().inspectorTab
  let forkFlow = ForkFlow()
  let failures = ConversationFailures()
  var export: TranscriptExport?
  var shareStore: ShareStore?
  @ObservationIgnored var hasReadPullRequests = false
  private let viewChoice: SessionViewChoice
  private let revealChat: @MainActor () -> Void

  init(viewChoice: SessionViewChoice, revealChat: @escaping @MainActor () -> Void) {
    self.viewChoice = viewChoice
    self.revealChat = revealChat
    let panel = ConversationPanelRoute()
    panel.startsShown(WorkspacePanelDefault.stored().showsPanel(isSheet: false))
    self.panel = panel
    panelIsShown = NativeValue(get: { panel.isShown }, set: { panel.isShown = $0 })
    panelWidth = NativeValue(get: { panel.preferredWidth }, set: { panel.preferredWidth = $0 })
    panelChoice = NativeValue(get: { panel.choice }, set: { panel.choice = $0 })
  }

  var mode: SessionViewMode {
    get { viewChoice.mode ?? .chat }
    set {
      if viewChoice.mode != newValue { viewChoice.mode = newValue }
      revealChat()
    }
  }

  func show(_ tab: InspectorTab) {
    if inspectorTab != tab { inspectorTab = tab }
    panel.isShown = true
  }
}

extension SessionTabGroups {
  func chrome(_ sessionID: String) -> SessionChromeState {
    if let chrome = chromes[sessionID] { return chrome }
    let chrome = SessionChromeState(viewChoice: viewChoice(sessionID)) { [weak self] in
      self?.revealChat(sessionID)
    }
    chromes[sessionID] = chrome
    return chrome
  }

  var shownPanel: NativeValue<Bool> {
    guard let sessionID = currentSessionID else { return .constant(false) }
    return chrome(sessionID).panelIsShown
  }

  func revealChat(_ sessionID: String) {
    if currentGrid?.sessions.contains(sessionID) == true {
      focusGridCell(sessionID)
      return
    }
    let chat = AppTabContent.chat(sessionID: sessionID)
    let isShown = groups[sessionID]?.shownTabs.contains { $0.content == chat } ?? false
    if !isShown { showChat(sessionID) }
  }
}

// MARK: - Window Tab Restoration

extension NativeViewContext {
  /// Set by a window that owns tab restoration for its whole lifetime.
  public var windowRestoresTabs: Bool {
    get { self[WindowRestorationKey.self] }
    set { self[WindowRestorationKey.self] = newValue }
  }
  private enum WindowRestorationKey: NativeContextKey {
    static let defaultValue = false
  }
}

/// The host's selection survives a change of server or replacement of the content view.
@Observable public final class WindowPageSelection {
  /// The destination chosen by the sidebar, a command or a deep link.
  public var selection: SidebarDestination?

  func reconcile(with tabs: SessionTabGroups, previous: inout WindowPages?) {
    let current = WindowPages(selected: selection, shown: tabs.page)
    if let previous, previous != current {
      current.reconcile(from: previous, tabs: tabs) { selection = $0 }
    }
    previous = WindowPages(selected: selection, shown: tabs.page)
  }
}

struct WindowPages: Equatable {
  let selected: SidebarDestination?
  let shown: SidebarDestination?

  func reconcile(
    from previous: Self, tabs: SessionTabGroups, select: (SidebarDestination?) -> Void
  ) {
    guard selected != shown else { return }
    // Explicit navigation wins over a tab change in the same turn.
    if selected != previous.selected {
      tabs.show(selected)
    } else {
      select(shown)
    }
  }
}

/// Tracks tab restoration and live sessions for the lifetime of one window or scene.
public final class WindowTabRestoration {
  /// Shared by the native window and any hosted controls.
  public let navigation = WindowPageSelection()
  private weak var session: ServerSession?
  private var task: Task<Void, Never>?

  /// Creates a window's restoration owner.
  public init() {}

  deinit { task?.cancel() }

  /// Starts observing a session once, independently of connected content mounting or focus.
  public func start(session: ServerSession, context: TabWindowContext) {
    guard self.session !== session else { return }
    stop()
    self.session = session
    let navigation = navigation
    let binding = TabRestorationBinding(session: session, context: context) { saved in
      session.restoreTabPage(saved, current: navigation.selection) { navigation.selection = $0 }
    }
    task = Task { await binding.observe(navigation: navigation) }
  }

  /// Stops before the window releases its persisted page and browser registrations.
  public func stop() {
    task?.cancel()
    task = nil
    session = nil
  }
}

// MARK: - Shell Close Prompt

struct ShellCloseTarget {
  let store: TerminalStore
  let terminalID: String
  let name: String?

  var lastInput: ContinuousClock.Instant? {
    (store.controllers[terminalID]?.connection as? CoreTerminalConnection)?.lastInput
  }
}

struct ShellClosePrompt {
  let pending: NativeValue<String?>
  let targets: @MainActor (String) -> [ShellCloseTarget?]
  let close: @MainActor (String) -> Void

  func present(in context: NativeViewContext) async {
    guard let id = pending.value, !Task.isCancelled else { return }
    let targets = targets(id)
    let started = ContinuousClock.now
    var finished = false
    let reader = Task {
      let readings = await Self.read(targets)
      guard !Task.isCancelled, pending.value == id else { return }
      finished = true
      let fresh =
        started.duration(to: .now) < .milliseconds(500)
        && targets.allSatisfy { $0?.lastInput.map { $0 < started } ?? true }
      let idle =
        !readings.isEmpty && readings.allSatisfy { if case .idle = $0 { true } else { false } }
      if fresh && idle {
        close(id)
      } else {
        confirm(id, message: Self.message(targets, readings: fresh ? readings : []), in: context)
      }
    }
    await withTaskCancellationHandler {
      guard (try? await Task.sleep(for: .milliseconds(500))) != nil,
        !finished, !reader.isCancelled, pending.value == id
      else { return }
      reader.cancel()
      confirm(id, message: Self.message(targets, readings: []), in: context)
    } onCancel: {
      reader.cancel()
    }
  }

  private func confirm(_ id: String, message: String, in context: NativeViewContext) {
    let asked = context.confirm(
      "Close shell?", message: message, accept: "Close Shell", destructive: true,
      onCancel: { if pending.value == id { pending.value = nil } },
      action: { if pending.value == id { close(id) } })
    if !asked, pending.value == id { pending.value = nil }
  }

  private static func read(_ targets: [ShellCloseTarget?]) async -> [ShellActivity] {
    var readings: [ShellActivity] = []
    let tasks = targets.map { target in
      Task { () -> ShellActivity in
        if let target {
          await target.store.terminals.shellActivity(target.terminalID)
        } else {
          .unknown
        }
      }
    }
    await withTaskCancellationHandler {
      for task in tasks { readings.append(await task.value) }
    } onCancel: {
      for task in tasks { task.cancel() }
    }
    return readings
  }

  static func message(_ targets: [ShellCloseTarget?], readings: [ShellActivity]) -> String {
    if targets.count == 1 {
      return message(targets.first.flatMap { $0 }?.name, activity: readings.first ?? .unknown)
    }
    return "This terminates \(targets.count) shells and ends any processes running in them."
  }

  static func message(_ name: String?, activity: ShellActivity) -> String {
    let shell = name ?? "the shell"
    if case .busy(let command, let jobs) = activity {
      let background = jobs.flatMap { $0 == 0 ? nil : "\($0) background job\($0 == 1 ? "" : "s")" }
      let processes = [command, background].compactMap { $0 }.joined(separator: " and ")
      if !processes.isEmpty { return "Closing \(shell) will stop \(processes)." }
    }
    return "This terminates \(shell) and ends any process running in it. This can’t be undone."
  }
}

// MARK: - Close Shell Confirmation

struct CloseShellConfirmation {
  let session: ServerSession
  let fail: @MainActor (String) -> Void

  private var tabs: TabStore? { session.tabs.current }

  func present(in context: NativeViewContext) async {
    guard let group = tabs else { return }
    let prompt = ShellClosePrompt(
      pending: NativeValue(
        get: { tabs === group ? group.closingShell : nil },
        set: { group.closingShell = $0 }),
      targets: { id in
        group.requestedTabs(id).filter {
          if case .terminal = $0.content { true } else { false }
        }.map { tab in
          guard case .terminal(let sessionID, let terminalID) = tab.content,
            let store = session.terminals(of: sessionID)
          else { return nil }
          return ShellCloseTarget(store: store, terminalID: terminalID, name: tab.title)
        }
      }, close: { id in if tabs === group, group.closingShell == id { closeShell() } })
    await prompt.present(in: context)
  }

  func closeShell() {
    guard let tabs, let id = tabs.closingShell else { return }
    let requested = tabs.requestedTabs(id)
    for tab in requested {
      guard let shell = tabs.closeShell(tab.id),
        let terminals = session.terminals(of: shell.sessionID)?.terminals
      else { continue }
      Task {
        await terminals.delete(shell.terminalID)
        if let error = terminals.lastError {
          fail("The shell could not be closed: \(error.message)")
        }
      }
    }
    tabs.closingShell = nil
  }
}

// MARK: - Shared Tab Change

struct SharedTabChange {
  var removed: Set<String>
  var positioned: Set<String>
  var order: [String]
  var content: [String: AppTab]
  var pins: [String: Bool]
  var closed: [AppTab]
  var dismissed: Set<String>

  init?(from before: TabWindowSnapshot, to after: TabWindowSnapshot) {
    let stackChanged = before.closed != after.closed
    let dismissalChanged = before.dismissedSideChats != after.dismissedSideChats
    guard before.tabs != after.tabs || stackChanged || dismissalChanged else { return nil }
    closed = after.closed
    dismissed = after.dismissedSideChats
    let previous = Dictionary(uniqueKeysWithValues: before.tabs.map { ($0.id, $0) })
    order = after.tabs.map(\.id)
    let beforeIDs = before.tabs.map(\.id)
    let remaining = Set(order)
    removed = Set(beforeIDs).subtracting(remaining)
    positioned = remaining.subtracting(previous.keys)
    // Changing panes regroups the local strip. Only explicit order edits move existing peers.
    let common = remaining.intersection(previous.keys)
    let oldTrailing = Set(before.split?.trailingIDs ?? []).intersection(common)
    let newTrailing = Set(after.split?.trailingIDs ?? []).intersection(common)
    if oldTrailing == newTrailing, beforeIDs != order {
      for case .insert(_, let id, _) in order.difference(from: beforeIDs).insertions {
        positioned.insert(id)
      }
    }
    content = [:]
    pins = [:]
    for tab in after.tabs {
      if previous[tab.id]?.content != tab.content { content[tab.id] = tab }
      if let old = previous[tab.id], old.isPinned != tab.isPinned { pins[tab.id] = tab.isPinned }
    }
    guard
      !removed.isEmpty || !positioned.isEmpty || !content.isEmpty || !pins.isEmpty
        || stackChanged || dismissalChanged
    else { return nil }
  }
}

extension TabStore {
  func receive(_ change: SharedTabChange, release: (AppTab) -> Void) {
    for index in tabs.indices.reversed() where change.removed.contains(tabs[index].id) {
      let tab = tabs[index]
      if closingShell == tab.id { closingShell = nil }
      release(tab)
      remove(at: index, remember: false, retiring: false, notify: false)
    }
    for index in tabs.indices {
      let id = tabs[index].id
      if let replacement = change.content[id] {
        previews?.forget(id)
        release(tabs[index])
        finishRemoteBrowserLaunch(id)
        clearRemoteBrowserLaunchError(id)
        tabs[index] = Self.copyForWindow(replacement)
      }
      if let pinned = change.pins[id] { tabs[index].isPinned = pinned }
    }
    positionTabs(change)
    let ordered = arranged(tabs)
    if ordered != tabs { tabs = ordered }
    if closed != change.closed { closed = change.closed }
    if dismissedSideChats != change.dismissed { dismissedSideChats = change.dismissed }
    changed(locally: false)
  }

  private func positionTabs(_ change: SharedTabChange) {
    guard !change.positioned.isEmpty else { return }
    var following: String?
    for id in change.order.reversed() {
      if change.positioned.contains(id) {
        let existing = tabs.firstIndex { $0.id == id }.map { tabs.remove(at: $0) }
        if let tab = existing ?? change.content[id].map(Self.copyForWindow) {
          let index = following.flatMap { next in tabs.firstIndex { $0.id == next } }
          tabs.insert(tab, at: index ?? tabs.endIndex)
        }
      }
      following = id
    }
  }

  private static func copyForWindow(_ tab: AppTab) -> AppTab {
    var copy = tab
    if case .browser = tab.content { copy.content = .browser(browserID: UUID()) }
    return copy
  }
}

extension SessionTabGroups {
  func retire(_ group: TabStore) {
    group.onChange = nil
    for tab in group.tabs { _ = group.retire(tab) }
  }

  func releaseGroup(_ group: TabStore) {
    if let releaseOnReset {
      group.onChange = nil
      for tab in group.tabs { releaseOnReset(tab) }
    } else {
      retire(group)
    }
  }

  func restoreUntouchedGroups() {
    for (id, group) in groups where group.changedAt == nil && Self.isDefault(group.snapshot) {
      guard let saved = loadSaved?(id) else { continue }
      var initial = Self.normalized(saved, for: id)
      if let pageInUse { initial = Self.reassigningPages(initial, inUse: pageInUse) }
      if initial != group.snapshot { group.restore(initial) }
    }
  }

  func observe(_ group: TabStore, sessionID: String) {
    var previous = group.snapshot
    group.onChange = { [weak self, weak group] in
      guard let self, let group else { return }
      let (before, current) = (previous, group.snapshot)
      previous = current
      if readingPlaces[sessionID] != nil, before.tabs != current.tabs {
        let open = Set(current.tabs.map(\.id))
        readingPlaces[sessionID] = readingPlaces[sessionID]?.filter { open.contains($0.key) }
      }
      if let shareTabs, !receivingSharedTabs,
        let change = SharedTabChange(from: before, to: current)
      {
        shareTabs(sessionID, change)
      }
      groupChanged(sessionID)
    }
  }

  nonisolated static func reassigningPages(
    _ snapshot: TabWindowSnapshot, inUse: (UUID) -> Bool
  ) -> TabWindowSnapshot {
    var snapshot = snapshot
    for index in snapshot.tabs.indices {
      if case .browser(let pageID) = snapshot.tabs[index].content, inUse(pageID) {
        snapshot.tabs[index].content = .browser(browserID: UUID())
      }
    }
    return snapshot
  }

  nonisolated static func isDefault(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.count == 1 && snapshot.tabs[0].content.isPrimaryChat
      && !snapshot.tabs[0].isPinned && snapshot.closed.isEmpty && snapshot.split == nil
      && snapshot.dismissedSideChats.isEmpty
  }
}

extension TabPersistence {
  func connectTabs(
    _ tabs: SessionTabGroups, window: UUID, server: String, viewerID: String? = nil,
    release: @escaping @MainActor (AppTab) -> Void
  ) {
    let key = Self.key(server, viewerID: viewerID)
    tabs.releaseOnReset = release
    sharedReceivers[key, default: [:]][window] = { [weak tabs] sessionID, change in
      guard let tabs, let group = tabs.groups[sessionID] else { return }
      tabs.receivingSharedTabs = true
      defer { tabs.receivingSharedTabs = false }
      group.receive(change, release: release)
    }
    tabs.shareTabs = { [weak self] sessionID, change in
      guard let receivers = self?.sharedReceivers[key], receivers[window] != nil else { return }
      for (peer, receive) in receivers where peer != window { receive(sessionID, change) }
    }
    tabs.onChange = { [weak self] _ in self?.scheduleSave(server: server, viewerID: viewerID) }
  }
}
