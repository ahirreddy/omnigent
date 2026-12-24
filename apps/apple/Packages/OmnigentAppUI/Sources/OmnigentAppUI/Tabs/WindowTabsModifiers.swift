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

/// Commands and presentation follow the window, independent of the selected tab's lifetime.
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
    #if os(iOS)
      NotificationCenter.default.addObserver(
        self, selector: #selector(memoryWarning),
        name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
    #endif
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
    #if os(iOS)
      context.tabPreviewCapture = tabs.groups.previews
    #endif
    let values = context
    closing.observe { [weak self] in self?.confirmClosures(tabs, in: values) }
    mount(
      WindowTabOverview(tabs: tabs, isPresented: showingOverview, renameSession: actions.rename),
      on: overview, in: values)
    mount(SessionlessNewTab(tabs: tabs, isPresented: choosingSession), on: picker, in: values)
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

  private func mount(
    _ content: some PageContent, on host: NativeSlot, in context: NativeViewContext
  ) {
    if let view = host.content {
      content.update(view, in: context)
    } else {
      host.content = content.makeView(in: context)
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

  #if os(iOS)
    @objc private func memoryWarning() { owner?.tabs.previews.removePictures() }
  #endif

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
    #if os(iOS)
      if !showingOverview.value { owner?.tabs.previews.clear() }
    #endif
    owner = nil
    overview.content = nil
    picker.content = nil
    showingOverview.value = false
    choosingSession.value = false
  }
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

/// Reports only changes to the visible chat or to the window's focus.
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

/// Standalone hosts supply their own selection without a native restoration owner.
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
  /// The session whose chat is on screen, for notification suppression.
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

/// What a window keeps of a session's toolbar controls and right panel: whether the panel shows
/// and on which tab, and the session menu's Fork, Share and Export. Kept for the window's life,
/// so a session that shows again has its panel as it was left.
@Observable
final class SessionChromeState {
  /// Whether a window shows its session's toolbar controls and right panel around its tabs, as
  /// a Mac window does. Elsewhere each conversation shows its own: the panel is a column of the
  /// chat on iPad and a sheet on iPhone.
  static let isWindowHosted: Bool = {
    #if os(macOS)
      return true
    #else
      return false
    #endif
  }()

  /// Whether the right panel shows.
  let panel: ConversationPanelRoute
  let views = WorkspacePanelViews()
  /// Keep projecting the panel’s bindings from making the whole window follow its visibility.
  let panelIsShown: NativeValue<Bool>
  let panelWidth: NativeValue<CGFloat?>
  let panelChoice: NativeValue<WorkspacePanelDefault?>
  /// A linked file can belong to a child while the window shows its parent’s strip.
  var linkedFileSessionID: String?
  /// The right panel's tab.
  var inspectorTab = DefaultWorkspaceTab.stored().inspectorTab
  /// The session menu's Fork.
  let forkFlow = ForkFlow()
  /// What the session's alert reports.
  let failures = ConversationFailures()
  /// The transcript the save panel is asking where to put.
  var export: TranscriptExport?
  /// The Share sheet's grants, once the session is open.
  var shareStore: ShareStore?
  /// The right panel's pull requests were read once; after that a turn's end reads them.
  @ObservationIgnored var hasReadPullRequests = false
  /// The session chat's Chat or Terminal choice.
  private let viewChoice: SessionViewChoice
  /// Brings the session's chat on screen when no pane shows it.
  private let revealChat: @MainActor () -> Void

  /// Creates the state.
  /// - Parameters:
  ///   - viewChoice: The session chat's Chat or Terminal choice.
  ///   - revealChat: Brings the session's chat on screen when no pane shows it.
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

  /// Whether the session's chat shows its transcript or its agent's terminal. Choosing one
  /// from another tab also shows the chat, so the choice is never made out of sight.
  var mode: SessionViewMode {
    get { viewChoice.mode ?? .chat }
    set {
      if viewChoice.mode != newValue { viewChoice.mode = newValue }
      revealChat()
    }
  }

  /// Shows the right panel on `tab`.
  func show(_ tab: InspectorTab) {
    if inspectorTab != tab { inspectorTab = tab }
    panel.isShown = true
  }
}

extension SessionTabGroups {
  /// A session's toolbar and right-panel state in this window, for the window's life.
  /// - Parameter sessionID: The session whose tabs the window shows.
  /// - Returns: The state.
  func chrome(_ sessionID: String) -> SessionChromeState {
    if let chrome = chromes[sessionID] { return chrome }
    let chrome = SessionChromeState(viewChoice: viewChoice(sessionID)) { [weak self] in
      self?.revealChat(sessionID)
    }
    chromes[sessionID] = chrome
    return chrome
  }

  /// The window panel's binding: the shown session's own choice, so whatever the panel writes
  /// back through it reaches that session and no other; on a page without a session, a panel
  /// that never shows.
  var shownPanel: NativeValue<Bool> {
    guard let sessionID = currentSessionID else { return .constant(false) }
    return chrome(sessionID).panelIsShown
  }

  /// Brings a session's chat on screen unless a pane already shows it.
  /// - Parameter sessionID: The session.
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

/// Resolve both inputs together. Separate observers can trade stale destinations indefinitely.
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

  /// An idle check never holds up a prompt for longer than half a second.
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
      do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      guard !finished, !reader.isCancelled, pending.value == id else { return }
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
        guard let target else { return .unknown }
        return await target.store.terminals.shellActivity(target.terminalID)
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

/// "Close shell?" before a shell tab closes, as the web asks: closing ends the shell and any
/// process in it, so Close Shell deletes the terminal as well as the tab.
struct CloseShellConfirmation {
  let session: ServerSession
  /// Reports a terminal that could not be ended.
  let fail: @MainActor (String) -> Void

  /// The shown session's tabs, where a shell close is asked.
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

/// The strip edits made by a window. A peer retains its selection, pane assignments and
/// local browser pages, even when the editing window has a different split.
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
        #if os(iOS)
          previews?.forget(id)
        #endif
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
  /// Releases a dropped group's live content (browser pages, remote tabs).
  func retire(_ group: TabStore) {
    group.onChange = nil
    for tab in group.tabs { _ = group.retire(tab) }
  }

  func releaseGroup(_ group: TabStore) {
    if let releaseOnReset {
      group.onChange = nil
      group.tabs.forEach(releaseOnReset)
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
      let current = group.snapshot
      let before = previous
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

extension SessionTabGroups {
  /// Gives browser tabs whose page another window shows a new page id, restored from the saved
  /// state, so one page is never in two windows.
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

  /// Whether the group holds just its primary chat, selected, with nothing to reopen: what a
  /// session shows by default, so there is nothing worth saving.
  nonisolated static func isDefault(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.count == 1 && snapshot.tabs[0].content.isPrimaryChat
      && !snapshot.tabs[0].isPinned && snapshot.closed.isEmpty && snapshot.split == nil
      && snapshot.dismissedSideChats.isEmpty
  }
}
