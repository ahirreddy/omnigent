import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentUIComponents
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@Observable
final class ConversationFailures {
  var messages: [String] = []
}

struct TranscriptExport: Sendable {
  static let contentType = UTType(filenameExtension: "jsonl") ?? .json

  let text: String
  var fileContents: Data { Data(text.utf8) }

  @MainActor
  static func read(
    _ conversation: ConversationStore, into take: @escaping @MainActor (Self) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) {
    Task {
      do throws(CoreError) {
        take(Self(text: try await conversation.exportTranscript()))
      } catch {
        report("Could not export the transcript: \(error.message)")
      }
    }
  }

  @MainActor
  static func finished(_ result: Result<URL, any Error>, report: @MainActor (String) -> Void) {
    if case .failure(let error) = result {
      report("Could not save the transcript: \(error.localizedDescription)")
    }
  }

  @MainActor
  func save(
    _ name: String, in context: NativeViewContext,
    finished: @escaping @MainActor (Result<URL, any Error>) -> Void
  ) {
    guard let view = context.presentationAnchor else {
      finished(.failure(CocoaError(.fileWriteUnknown)))
      return
    }
    #if os(macOS)
      MessageTextExport.save(
        fileContents, name: name, type: Self.contentType, from: view, finished: finished)
    #else
      do { try view.exportDocument(fileContents, filename: name) } catch {
        finished(.failure(error))
      }
    #endif
  }
}

extension ConversationContainer {
  var failures: [String] {
    get { failureList.messages }
    nonmutating set { failureList.messages = newValue }
  }

  static func mentionSearch(_ workspace: WorkspaceBrowserModel)
    -> @MainActor (String) async throws -> [String]
  {
    let source = workspace.source
    return { query in
      let slash = query.lastIndex(of: "/")
      let folder = slash.map { String(query[..<$0]) } ?? ""
      let filter = slash.map { String(query[query.index(after: $0)...]) } ?? query
      do throws(WorkspaceFailure) {
        let listing = try await source.listDirectory(folder, after: nil).entries
        let matches = filter.isEmpty ? [] : try await source.searchPaths(query).entries
        return ComposerStore.mentionRows(
          query: query, listing: listing.map(mentionEntry), matches: matches.map(mentionEntry))
      } catch {
        throw CoreError.InvalidState(message: error.message)
      }
    }
  }

  private static func mentionEntry(_ entry: OmnigentWorkspaceUI.WorkspaceEntry) -> MentionEntry {
    MentionEntry(path: entry.path, name: entry.name, isDirectory: entry.kind == .directory)
  }

  static func messageURL(_ row: OmnigentUIComponents.Row, in session: URL?) -> URL? {
    guard let session, !row.isEphemeral,
      var components = URLComponents(url: session, resolvingAgainstBaseURL: false)
    else { return nil }
    let id = row.role == .user ? row.id : (row.responseId ?? row.id)
    components.queryItems =
      (components.queryItems ?? []).filter { $0.name != "message" }
      + [URLQueryItem(name: "message", value: id)]
    return components.url
  }

  static func menuContext(
    _ list: SessionListStore, session: OmnigentCoreFFI.SessionSummary?,
    sideChatOf source: String? = nil
  ) -> SessionMenuContext {
    func ref(_ id: String?) -> CreatingSession? {
      id.map { CreatingSession(id: $0, title: list.sessionWithoutActivity($0)?.title) }
    }
    if let source { return SessionMenuContext(parent: ref(source)) }
    guard let session else { return SessionMenuContext() }
    let groups = list.members(of: [session])
    let projects = list.projects.map {
      SessionProject(
        id: $0.id ?? "label:\($0.name)", name: $0.name, sessionIds: [],
        projectID: $0.id, icon: $0.icon, isMuted: $0.muted)
    }
    let current = zip(projects, groups).first { $0.1.contains(session.id) }?.0
    return SessionMenuContext(
      projects: projects, projectID: current?.id, isShared: !list.isOwned(session),
      createdBy: ref(session.createdBySessionId), parent: ref(list.parent(of: session.id)),
      branch: session.configuration?.gitBranch)
  }

  var state: ConversationViewState {
    adorned(ConversationAdapter.screenState(conversation, summary: summary))
  }

  func adorned(_ state: ConversationViewState) -> ConversationViewState {
    var state = state
    nameRequesters?(&state.decisions)
    state.shareUnavailableReason = shareUnavailableReason
    let viewer = ConversationAdapter.viewer(server)
    state.viewerName = viewer
    state.isShared = ConversationAdapter.isShared(
      owner: summary?.owner, viewer: viewer, grants: loadedGrants)
    state.sandbox = SandboxAdapter.state(conversation, environment: hostEnvironment)
    if state.sandbox != nil, manageRuntime != nil {
      state.sandbox?.operations.append(SandboxAdapter.runtime)
    }
    state.chatPullRequestReferences = PullRequestAdapter.chatReferences(panel)
    state.browserTarget = BrowserTargetAdapter.state(panel, isShared: state.isShared)
    if let terminals { state.terminal = TerminalAdapter.status(terminals.terminals.harness) }
    state.terminalKeepsPanes = keptTerminalSplit(isRegularWidth: isRegularWidth) != nil
    state.agentInfo = conversation.agentInfo
    return state
  }

  func share(over shareStore: ShareStore?) -> (state: ShareViewState, actions: ShareActions)? {
    guard offersShare, let shareStore else { return nil }
    let link = SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID)
    var actions = ShareAdapter.actions(shareStore, openAutomation: openAutomationSharing)
    if let link, let workspace {
      actions.mobileFile = {
        guard case .file(let path, _) = workspace.document,
          let url = OmnigentDeepLinks.DeepLinkRoute.mobileShareURL(session: link, file: path)
        else { return nil }
        return (path, url)
      }
    }
    return (ShareAdapter.state(shareStore, link: link), actions)
  }

  func exportTranscript() {
    TranscriptExport.read(conversation, into: { export = $0 }, report: { failures.append($0) })
  }

  var workspaceSlots: WorkspaceSlots {
    guard tabRoutes?.windowPanel != nil else { return workspaceSlots(routes: toolRoutes) }
    var slots = WorkspaceSlots()
    slots.showsWorkspaceFiles = showsWorkspaceFiles
    return slots
  }

  func workspaceSlots(routes: SessionToolsAdapter.Routes) -> WorkspaceSlots {
    let adapter = AgentTreePanelHost(conversation: conversation, open: routes.openSession)
    let agents =
      workspaceViews.agents.map {
        adapter.update($0, in: context)
        return $0
      } ?? adapter.makeView(in: context)
    workspaceViews.agents = agents
    return WorkspacePanelSlots(
      workspace: workspace,
      sessionURL: SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID),
      panel: panel, terminals: terminals, tabRoutes: tabRoutes,
      terminalNames: terminalNames, permissionLevel: conversation.header?.permissionLevel,
      showsWorkspaceFiles: showsWorkspaceFiles, canEdit: !(conversation.header?.readOnly ?? false),
      pullRequestSandbox: .of(conversation.header), fileSandbox: fileSandbox,
      newSideChat: SessionToolsAdapter.sideChat(conversation, routes: routes),
      agents: agents, tasks: tasksSlot(report: routes.report),
      composer: conversation.composer, report: routes.report, context: context,
      views: workspaceViews
    ).slots
  }

  private var fileSandbox: WorkspaceListSandbox {
    if let launch = SandboxAdapter.launchNote(conversation.header?.sandboxLaunch) {
      return launch.standing == .progress ? .starting : .available
    }
    return switch PullRequestSandbox.of(conversation.header) {
    case .awake: .available
    case .asleep: .asleep
    case .starting: .starting
    }
  }

  func tasksSlot(report: @escaping @MainActor (String) -> Void) -> TasksSlot {
    let (tasks, conversation, summary, workflows) = (tasks, conversation, summary, workflows)
    let (focus, sessionID) = (transcriptFocus, conversation.sessionID)
    let routes = TasksAdapter.Routes(showRow: { focus?.focus($0, in: sessionID) }, report: report)
    return TasksSlot(
      isShown: { TasksAdapter.showsTab(tasks: tasks, conversation: conversation) },
      content: {
        var content = TasksAdapter.content(
          tasks: tasks, conversation: conversation, summary: summary, routes: routes)
        TasksAdapter.addWorkflows(
          to: &content, tasks: tasks, conversation: conversation, summary: summary,
          workflows: workflows)
        return content
      })
  }

  var taskMarkerLinks: TaskMarkerLinks {
    TasksAdapter.point(markerLinks, tasks: tasks, conversation: conversation, showTasks: showTasks)
  }

  var windowLoadsPanel: Bool { tabRoutes?.windowPanel?.isSessionChat == true }

  func makeBaseExtras(
    sessionActions: SessionListActions, slots: WorkspaceSlots, shareStore: ShareStore?,
    forkActions: @escaping @MainActor () -> ForkActions,
    navigation: SessionCommandActions = .init(),
    exportTranscript: @escaping @MainActor () -> Void, isRegularWidth: Bool,
    report: @escaping @MainActor (String) -> Void
  ) -> ConversationExtras {
    var extras = ConversationExtras(
      sessionActions: sessionActions, slots: slots, sandbox: sandboxActions,
      share: share(over: shareStore), forkActions: forkActions, navigation: navigation,
      menuContext: menuContext, exportTranscript: exportTranscript,
      shareOpened: { Task { await shareStore?.load() } })
    extras.agentCosts = AgentTreeAdapter.costSource(conversation)
    extras.overviewChanges = slots.showsWorkspaceFiles ? workspace?.changes : nil
    extras.chooseBrowserTarget = BrowserTargetAdapter.chooser(panel, report: report)
    extras.terminalSplit = terminalSplitControls(isRegularWidth: isRegularWidth, report: report)
    return extras
  }

  func extras(sharing shareStore: ShareStore?) -> ConversationExtras {
    var extras = makeBaseExtras(
      sessionActions: forkable(sessionActions), slots: workspaceSlots, shareStore: shareStore,
      forkActions: { self.forkActions }, navigation: navigation, exportTranscript: exportTranscript,
      isRegularWidth: isRegularWidth, report: { failures.append($0) })
    var liveness = SessionLivenessActions()
    addHostMoves(to: &liveness, sheets: livenessSheets)
    extras.switchHost = liveness.switchHost
    extras.executionLogs = ExecutionLogsAdapter.source(conversation)
    extras.tasksPreview = { [tasks, conversation, summary] in
      TasksAdapter.preview(tasks: tasks, conversation: conversation, summary: summary)
    }
    extras.showTasks = showTasks
    if let panel = tabRoutes?.windowPanel {
      extras.showPanelTab = panel.show
      extras.togglePanel = { [route = panel.chrome.panel] in route.isShown.toggle() }
    }
    return extras
  }

  var forkActions: ForkActions {
    forkFlow.actions(open: tabRoutes?.openSession ?? openSession) { failures.append($0) }
  }

  func beginFork(_ context: ForkContext) { Task { await openFork(context) } }

  func openFork(_ context: ForkContext) async {
    guard let makeForkStore else { return }
    await forkFlow.begin(
      context, requests: forkRequests,
      route: ForkResultRoute(
        open: tabRoutes?.openSession ?? openSession, report: { failures.append($0) }),
      makeStore: makeForkStore)
  }

  var forkSource: OmnigentCoreFFI.SessionSummary? {
    guard makeForkStore != nil, let summary, forkUnavailableReason(source: summary) == nil else {
      return nil
    }
    return summary
  }

  func forkable(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    addRecoveryFork(to: &actions)
    guard makeForkStore != nil, let source = summary else { return actions }
    if let reason = forkUnavailableReason(source: source) {
      actions.forkUnavailableReason = reason
      return actions
    }
    actions.forkFrom = { row in
      if let responseID = ForkAdapter.forkPoint(row) {
        beginFork(
          ForkContext(source: source, upToResponseID: responseID, kind: .fromMessage(rowID: row.id))
        )
      }
    }
    return actions
  }

  func switchHarness(to agentID: String) {
    let composer = conversation.composer
    if let reason = composer.harnessOptions.first(where: { $0.id == agentID })?.unavailableReason {
      failures.append(reason)
      return
    }
    Task { await composer.switchHarness(to: agentID) }
  }

  var forkSession: (@MainActor () -> Void)? {
    guard let source = forkSource else { return nil }
    return { beginFork(ForkContext(source: source, upToResponseID: nil, kind: .session)) }
  }

  func open(_ url: URL, with opener: ExternalURLOpener) {
    openURLAction(with: opener, report: { failures.append($0) })(url)
  }

  func openURLAction(
    with opener: ExternalURLOpener? = nil, report: @escaping @MainActor (String) -> Void
  ) -> @MainActor (URL) -> Void {
    let opener = opener ?? self.opener
    return { url in
      Task { if !(await opener.open(url)) { report("Could not open \(url.absoluteString).") } }
    }
  }
}

// MARK: - Mode & Panel Routes

@Observable
final class ConversationModeRoute {
  private var stored: SessionViewMode = .chat
  @ObservationIgnored var remembered: SessionViewChoice?

  var mode: SessionViewMode {
    get { remembered.map { $0.mode ?? .chat } ?? stored }
    set {
      if let remembered {
        if remembered.mode != newValue { remembered.mode = newValue }
      } else if stored != newValue {
        stored = newValue
      }
    }
  }

  func mode(
    _ remembered: SessionViewChoice?, _ source: NativeValue<ConversationModeRoute>
  ) -> NativeValue<SessionViewMode> {
    self.remembered = remembered
    return source.mode
  }
}

@Observable
final class ConversationPanelRoute {
  var choice: WorkspacePanelDefault? {
    didSet { if choice != oldValue { savePanel() } }
  }
  @ObservationIgnored private var storage: (defaults: UserDefaults, key: String)?
  @ObservationIgnored var preferredWidth: CGFloat? {
    didSet { if preferredWidth != oldValue { savePanel() } }
  }

  func remember(
    sessionID: String, account: TabRestorationBinding.Scope, defaults: UserDefaults
  ) {
    guard storage == nil else { return }
    let key =
      "omnigent:workspace-panel:\(TabPersistence.key(account.server, viewerID: account.viewerID)):\(sessionID)"
    let saved = defaults.dictionary(forKey: key)
    if let width = saved?["width"] as? Double, width.isFinite, width > 0 { preferredWidth = width }
    if choice == nil, let shown = saved?["shown"] as? Bool { choice = shown ? .open : .collapsed }
    storage = (defaults, key)
    if (saved?["shown"] as? Bool) != isShown { savePanel() }
  }

  private func savePanel() {
    guard let storage else { return }
    var record: [String: Any] = ["shown": isShown]
    if let preferredWidth { record["width"] = Double(preferredWidth) }
    storage.defaults.set(record, forKey: storage.key)
  }

  private(set) var showsByDefault = false

  var isShown: Bool {
    get { choice.map { $0 == .open } ?? showsByDefault }
    set { if newValue != isShown { choice = newValue ? .open : .collapsed } }
  }

  func isShown(
    default preference: WorkspacePanelDefault, isSheet: Bool,
    _ source: NativeValue<ConversationPanelRoute>
  ) -> NativeValue<Bool> {
    startsShown(preference.showsPanel(isSheet: isSheet))
    return source.isShown
  }

  func startsShown(_ shows: Bool) {
    if storage == nil, showsByDefault != shows { showsByDefault = shows }
  }
}

// MARK: - Panel Effects

final class ConversationPanelEffects {
  private let reader = WorkspacePanelReader()
  private let defaults = WorkspacePanelDefaults()
  private let files = ChangedFilesFollower()
  private let workspaces = NativeObservation()
  private let turns = NativeObservation()
  private let browser = ConversationRead<ObjectIdentifier>()
  private var wasRunning = false
  private weak var store: ConversationStore?

  func update(_ chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    if store !== chat?.conversation { stop() }
    guard let chat else { return }
    store = chat.conversation
    let choice =
      kept?.panelChoice
      ?? NativeValue<WorkspacePanelDefault?>(
        get: { chat.local.panelRoute.choice }, set: { chat.local.panelRoute.choice = $0 })
    reader.update(chat: chat, kept: kept)
    workspaces.bind {
      chat.showsWorkspaceFiles
    } update: { [weak self] showsFiles in
      guard let self else { return }
      let workspace = showsFiles ? chat.workspace : nil
      defaults.update(
        workspace: kept == nil ? workspace : chat.workspace, choice: choice,
        defaults: chat.context.settingsDefaults)
      files.update(revision: chat.changedFilesRevision, workspace: workspace)
    }
    browser.update(chat.panel.map(ObjectIdentifier.init)) { _ in
      if let kept, kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
      await chat.panel?.loadBrowserTarget()
    }
    turns.bind {
      chat.conversation.isRunning
    } update: { [weak self] running in
      guard let self else { return }
      if wasRunning, !running {
        if chat.showsWorkspaceFiles { Task { await chat.panel?.refreshPullRequestsIfShown() } }
        Task { await chat.panel?.loadBrowserTarget() }
      }
      wasRunning = running
    }
  }

  func stop() {
    reader.stop()
    files.stop()
    defaults.stop()
    workspaces.cancel()
    browser.stop()
    turns.cancel()
    wasRunning = false
    store = nil
  }
}

// MARK: - Composer Preferences & Text Source

nonisolated struct StoredComposerPreferences: Equatable {
  var submitWithCommandReturn: Bool
  var alwaysSteer: Bool

  @MainActor
  static func stored(in defaults: UserDefaults = .standard) -> Self {
    Self(
      submitWithCommandReturn: defaults.bool(
        forKey: ComposerPreferences.submitWithCommandReturnKey),
      alwaysSteer: defaults.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool ?? true)
  }
}

@MainActor
final class ComposerPreferencesReader {
  private let monitor = SettingsDefaultsMonitor()

  init(preferences: NativeValue<StoredComposerPreferences>, defaults: UserDefaults = .standard) {
    func refresh() {
      let stored = StoredComposerPreferences.stored(in: defaults)
      if preferences.value != stored { preferences.value = stored }
    }
    monitor.watch(defaults, action: refresh)
    refresh()
  }
}

@Observable
final class ComposerTextSource {
  @ObservationIgnored private var composer: ComposerStore?

  var text: String {
    get { composer?.text ?? "" }
    set { if composer?.text != newValue { composer?.text = newValue } }
  }

  func draft(_ composer: ComposerStore, _ source: NativeValue<ComposerTextSource>) -> ComposerDraft
  {
    self.composer = composer
    return ComposerDraft { source.text }
  }
}

// MARK: - Changed Files Follower

final class ChangedFilesFollower {
  private let changes = NativeObservation()
  private let refresh = ConversationRead<Int>()
  private weak var current: WorkspaceBrowserModel?
  private var previous: Int?

  func update(revision: @escaping @MainActor () -> Int, workspace: WorkspaceBrowserModel?) {
    if workspace !== current { stop() }
    guard let workspace else { return }
    current = workspace
    changes.bind(revision) { [weak self] value in
      guard let self else { return }
      defer { previous = value }
      if let previous, previous != value {
        refresh.update(value) { _ in await workspace.changedFilesInvalidated() }
      }
    }
  }

  func stop() {
    changes.cancel()
    refresh.stop()
    previous = nil
    current = nil
  }
}

// MARK: - Perf Conversation Hooks

#if DEBUG
  struct PerfConversationHooks {
    let showPanel: @MainActor (InspectorTab?) -> Void
    let openBrowser: (@MainActor () -> Void)?
    var openSideChat: (@MainActor (String, Bool) -> Void)?

    static var names: [String] {
      ["panel.close", "browser", "sidechat.open", "sidechat.ask"]
        + InspectorTab.allCases.map { "panel.\($0.rawValue)" }
    }

    static func showingPanel(
      window: SessionChromeState?, ownPanel: NativeValue<Bool>, ownTab: NativeValue<InspectorTab>
    ) -> @MainActor (InspectorTab?) -> Void {
      { tab in
        if let window {
          if let tab { window.inspectorTab = tab }
          window.panel.isShown = tab != nil
        } else {
          if let tab { ownTab.wrappedValue = tab }
          ownPanel.wrappedValue = tab != nil
        }
      }
    }

    func perform(_ hook: String) {
      switch hook {
      case "panel.close": showPanel(nil)
      case "browser": openBrowser?()
      case "sidechat.open": openSideChat?("", false)
      case "sidechat.ask": openSideChat?("What does a side chat see?", true)
      default:
        if let tab = InspectorTab(rawValue: String(hook.dropFirst("panel.".count))) {
          showPanel(tab)
        }
      }
    }
  }
#endif

// MARK: - Chat Pull Request Info Reader

struct ChatPullRequestInfoReader {
  let conversation: ConversationStore
  let panel: SessionPanelStore?

  var needsInfo: Bool {
    guard let panel, panel.referenceInfo == nil else { return false }
    if ComposerAdapter.quickAnswer(conversation)?.answer.contains("#") == true { return true }
    return conversation.displayRows.reversed().contains {
      ($0.role == .assistant || $0.role == .user) && $0.text.contains("#")
    }
  }
}

extension PullRequestAdapter {
  static func chatReferences(_ panel: SessionPanelStore?) -> ChatPullRequestReferences {
    let linked = panel?.pullRequests.value?.pullRequests ?? panel?.referenceInfo?.linked ?? []
    return ChatPullRequestReferences(
      workspaceHost: panel?.referenceInfo?.workspaceHost,
      links: linked.filter(\.hashReferences).map { ($0.number, $0.url) })
  }
}

final class ChatPullRequestEnvironment {
  private let changes = NativeObservation()
  private let loading = ConversationRead<ObjectIdentifier>()

  func update(panel: SessionPanelStore?, conversation: ConversationStore) {
    let reader = ChatPullRequestInfoReader(conversation: conversation, panel: panel)
    changes.bind {
      reader.needsInfo
    } update: { [weak self] needed in
      self?.loading.update(needed ? panel.map(ObjectIdentifier.init) : nil) { _ in
        await panel?.loadChatReferenceInfo()
      }
    }
  }

  func stop() {
    changes.cancel()
    loading.stop()
  }
}
