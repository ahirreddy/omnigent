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

/// What the conversation's alert reports. An object, so closures made in an earlier render add
/// to the same list.
@Observable
final class ConversationFailures {
  var messages: [String] = []
}

extension ConversationContainer {
  /// What the alert reports.
  var failures: [String] {
    get { failureList.messages }
    nonmutating set { failureList.messages = newValue }
  }
}

/// A transcript in the web's `.jsonl` export format, for the save panel.
struct TranscriptExport: Sendable {
  static let contentType = contentType(forExtension: "jsonl")
  static var readableContentTypes: [UTType] { [contentType] }

  let text: String

  /// The file's bytes.
  var fileContents: Data { Data(text.utf8) }

  init(text: String) {
    self.text = text
  }

  /// A transcript read from a file's bytes.
  init(fileContents: Data?) throws {
    guard let fileContents, let text = String(bytes: fileContents, encoding: .utf8) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.text = text
  }

  /// The system's type for an extension, or JSON where it has none.
  static func contentType(forExtension fileExtension: String) -> UTType {
    UTType(filenameExtension: fileExtension) ?? .json
  }

  /// Reads `conversation`'s whole transcript and hands it to `take`, for the save panel.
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

  /// The save panel closed: a file that couldn't be written is reported.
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
  /// The `@` menu over the session's workspace: the browsed folder's files and folders, then
  /// deeper paths that contain the typed filter (`src/ma` browses `src` for `ma`).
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

  /// The web's link to one message (`?message=<id>`): a user message by its item id, an answer
  /// by its turn. Live previews have no stable id yet.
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

  /// The session menu's context from the session list: the viewer's projects, the one the
  /// session is in, whether someone else shared it, and the session that created it. A side
  /// chat, which the list leaves out, links to the session it was forked from.
  static func menuContext(
    _ list: SessionListStore, session: OmnigentCoreFFI.SessionSummary?,
    sideChatOf source: String? = nil
  ) -> SessionMenuContext {
    if let source {
      let title = list.sessionWithoutActivity(source)?.title
      return SessionMenuContext(parent: CreatingSession(id: source, title: title))
    }
    guard let session else { return SessionMenuContext() }
    let groups = list.members(of: [session])
    let projects = list.projects.map { project in
      SessionProject(
        id: project.id ?? "label:\(project.name)", name: project.name, sessionIds: [],
        projectID: project.id, icon: project.icon, isMuted: project.muted)
    }
    let current = zip(projects, groups).first { $0.1.contains(session.id) }?.0
    let creator = session.createdBySessionId.map {
      CreatingSession(id: $0, title: list.sessionWithoutActivity($0)?.title)
    }
    let parent = list.parent(of: session.id).map {
      CreatingSession(id: $0, title: list.sessionWithoutActivity($0)?.title)
    }
    return SessionMenuContext(
      projects: projects, projectID: current?.id, isShared: !list.isOwned(session),
      createdBy: creator, parent: parent, branch: session.configuration?.gitBranch)
  }
}

extension ConversationContainer {
  /// The conversation's state around the transcript, with what its header and toolbar show.
  var state: ConversationViewState {
    adorned(ConversationAdapter.screenState(conversation, summary: summary))
  }

  /// `state` with Share's reason, the agent's terminal and its tools and policies.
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

  /// The Share sheet over the session's grants, once its store exists.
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

  /// Reads the whole transcript, then asks where to save it.
  func exportTranscript() {
    TranscriptExport.read(conversation, into: { export = $0 }, report: { failures.append($0) })
  }

  /// The save panel closed: a file that couldn't be written goes in the alert.
  func exportFinished(_ result: Result<URL, any Error>) {
    TranscriptExport.finished(result) { failures.append($0) }
  }

  /// The right panel's tabs, open files and "Open new" menu; none where the window shows the
  /// session's panel beside every tab.
  var workspaceSlots: WorkspaceSlots {
    guard tabRoutes?.windowPanel != nil else { return workspaceSlots(routes: toolRoutes) }
    var slots = WorkspaceSlots()
    slots.showsWorkspaceFiles = showsWorkspaceFiles
    return slots
  }

  /// The right panel's content, with a side chat started and failures reported through `routes`.
  func workspaceSlots(routes: SessionToolsAdapter.Routes) -> WorkspaceSlots {
    let adapter = AgentTreePanelHost(conversation: conversation, open: routes.openSession)
    let agents: NativeView
    if let view = workspaceViews.agents {
      adapter.update(view, in: context)
      agents = view
    } else {
      agents = adapter.makeView(in: context)
      workspaceViews.agents = agents
    }
    return WorkspacePanelSlots(
      workspace: workspace,
      sessionURL: SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID),
      panel: panel, terminals: terminals, tabRoutes: tabRoutes,
      terminalNames: terminalNames, permissionLevel: conversation.header?.permissionLevel,
      showsWorkspaceFiles: showsWorkspaceFiles, canEdit: !(conversation.header?.readOnly ?? false),
      pullRequestSandbox: .of(conversation.header),
      fileSandbox: fileSandbox,
      newSideChat: SessionToolsAdapter.sideChat(conversation, routes: routes),
      agents: agents,
      tasks: tasksSlot(report: routes.report),
      composer: conversation.composer, report: routes.report, context: context,
      views: workspaceViews
    ).slots
  }

  private var fileSandbox: WorkspaceListSandbox {
    if let launch = SandboxAdapter.launchNote(conversation.header?.sandboxLaunch) {
      return launch.standing == .progress ? .starting : .available
    }
    switch PullRequestSandbox.of(conversation.header) {
    case .awake: return .available
    case .asleep: return .asleep
    case .starting: return .starting
    }
  }

  /// The Tasks tab, read when the panel draws, so the tasks do not redraw the chat.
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

  /// The chat's task marker links, pointed at this session; its markers read the tasks.
  var taskMarkerLinks: TaskMarkerLinks {
    TasksAdapter.point(markerLinks, tasks: tasks, conversation: conversation, showTasks: showTasks)
  }

  /// The window loads what its panel shows of this chat's session, so the chat does not.
  var windowLoadsPanel: Bool { tabRoutes?.windowPanel?.isSessionChat == true }

  /// The title menu, the right panel's content, Share and navigation.
  func extras(sharing shareStore: ShareStore?) -> ConversationExtras {
    var extras = ConversationExtras(
      sessionActions: forkable(sessionActions), slots: workspaceSlots, sandbox: sandboxActions,
      share: share(over: shareStore), forkActions: { self.forkActions }, navigation: navigation,
      menuContext: menuContext, exportTranscript: exportTranscript,
      shareOpened: { Task { await shareStore?.load() } })
    var liveness = SessionLivenessActions()
    addHostMoves(to: &liveness, sheets: livenessSheets)
    extras.switchHost = liveness.switchHost
    extras.executionLogs = ExecutionLogsAdapter.source(conversation)
    extras.agentCosts = AgentTreeAdapter.costSource(conversation)
    extras.overviewChanges = showsWorkspaceFiles ? workspace?.changes : nil
    extras.tasksPreview = { [tasks, conversation, summary] in
      TasksAdapter.preview(tasks: tasks, conversation: conversation, summary: summary)
    }
    extras.showTasks = showTasks
    extras.chooseBrowserTarget = BrowserTargetAdapter.chooser(panel) { failures.append($0) }
    extras.terminalSplit = terminalSplitControls(isRegularWidth: isRegularWidth) {
      failures.append($0)
    }
    if let panel = tabRoutes?.windowPanel {
      extras.showPanelTab = panel.show
      extras.togglePanel = { [route = panel.chrome.panel] in route.isShown.toggle() }
    }
    return extras
  }

  /// The fork opens as a chat tab next to this one, focused.
  var forkActions: ForkActions {
    forkFlow.actions(open: tabRoutes?.openSession ?? openSession) { failures.append($0) }
  }
}

extension ConversationContainer {
  func beginFork(_ context: ForkContext) {
    Task { await openFork(context) }
  }

  func openFork(_ context: ForkContext) async {
    guard let makeForkStore else { return }
    await forkFlow.begin(
      context, requests: forkRequests,
      route: ForkResultRoute(
        open: tabRoutes?.openSession ?? openSession, report: { failures.append($0) }),
      makeStore: makeForkStore)
  }

  /// The session's forkable summary, when this app can fork it.
  var forkSource: OmnigentCoreFFI.SessionSummary? {
    guard makeForkStore != nil, let summary, forkUnavailableReason(source: summary) == nil else {
      return nil
    }
    return summary
  }

  /// "Fork from here" on settled assistant messages; when the session can't be forked it stays,
  /// disabled with the reason, as on the web.
  func forkable(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    addRecoveryFork(to: &actions)
    guard makeForkStore != nil, let source = summary else { return actions }
    if let reason = forkUnavailableReason(source: source) {
      actions.forkUnavailableReason = reason
      return actions
    }
    actions.forkFrom = { row in
      guard let responseID = ForkAdapter.forkPoint(row) else { return }
      beginFork(
        ForkContext(source: source, upToResponseID: responseID, kind: .fromMessage(rowID: row.id)))
    }
    return actions
  }

  /// Changes the session's agent, or says why that one isn't available.
  func switchHarness(to agentID: String) {
    let composer = conversation.composer
    if let reason = composer.harnessOptions.first(where: { $0.id == agentID })?.unavailableReason {
      failures.append(reason)
      return
    }
    Task { await composer.switchHarness(to: agentID) }
  }

  /// Forks the whole session (the session menu's Fork, the reconnect sheet's way out); `nil`
  /// when this app cannot fork it.
  var forkSession: (@MainActor () -> Void)? {
    guard let source = forkSource else { return nil }
    let context = ForkContext(source: source, upToResponseID: nil, kind: .session)
    return { beginFork(context) }
  }
}

extension ConversationContainer {
  func open(_ url: URL, with opener: ExternalURLOpener) {
    Task {
      if !(await opener.open(url)) { failures.append("Could not open \(url.absoluteString).") }
    }
  }
}

// MARK: - Mode & Panel Routes

/// A chat with tabs remembers its Chat/Terminal choice in the window.
@Observable
final class ConversationModeRoute {
  private var stored: SessionViewMode = .chat
  /// The window's memory of the choice; `nil` without tabs.
  @ObservationIgnored var remembered: SessionViewChoice?

  /// The mode the screen shows.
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

  /// The screen's binding.
  /// - Parameters:
  ///   - remembered: The window's memory of the choice; `nil` without tabs.
  ///   - source: This object’s binding, whose `mode` projection compares equal.
  /// - Returns: The binding.
  func mode(
    _ remembered: SessionViewChoice?, _ source: NativeValue<ConversationModeRoute>
  ) -> NativeValue<SessionViewMode> {
    self.remembered = remembered
    return source.mode
  }
}

/// Whether a conversation's right panel shows, for a key-path binding (`$route.isShown`) that
/// compares equal across updates, so the screen re-renders only when the panel changes.
@Observable
final class ConversationPanelRoute {
  /// The chat's own choice; `nil` until it shows or hides the panel.
  var choice: WorkspacePanelDefault? {
    didSet {
      if choice != oldValue { savePanel() }
    }
  }
  @ObservationIgnored private var storage: (defaults: UserDefaults, key: String)?
  @ObservationIgnored var preferredWidth: CGFloat? {
    didSet {
      if preferredWidth != oldValue { savePanel() }
    }
  }

  /// A visited session keeps its panel even if another chat changes the new-chat default.
  func remember(
    sessionID: String, account: TabRestorationBinding.Scope, defaults: UserDefaults
  ) {
    guard storage == nil else { return }
    let scope = TabPersistence.key(account.server, viewerID: account.viewerID)
    let key = "omnigent:workspace-panel:\(scope):\(sessionID)"
    let saved = defaults.dictionary(forKey: key)
    if let width = saved?["width"] as? Double, width.isFinite, width > 0 {
      preferredWidth = width
    }
    if choice == nil, let shown = saved?["shown"] as? Bool {
      choice = shown ? .open : .collapsed
    }
    storage = (defaults, key)
    if (saved?["shown"] as? Bool) != isShown { savePanel() }
  }

  private func savePanel() {
    guard let storage else { return }
    var record: [String: Any] = ["shown": isShown]
    if let preferredWidth { record["width"] = Double(preferredWidth) }
    storage.defaults.set(record, forKey: storage.key)
  }

  /// Whether the panel shows before the chat chooses.
  private(set) var showsByDefault = false

  /// Whether the panel shows; showing or hiding it records the chat's choice. A write that
  /// changes nothing (a panel presentation syncing its binding) records none.
  var isShown: Bool {
    get { choice.map { $0 == .open } ?? showsByDefault }
    set {
      guard newValue != isShown else { return }
      choice = newValue ? .open : .collapsed
    }
  }

  /// The screen's binding, after updating what shows before the chat chooses (only a change is
  /// written, so the first render already has the right default).
  /// - Parameters:
  ///   - preference: The stored default (Settings).
  ///   - isSheet: The panel is a sheet (compact width), where it starts closed.
  ///   - source: This object’s binding, whose `isShown` projection compares equal.
  /// - Returns: The binding.
  func isShown(
    default preference: WorkspacePanelDefault, isSheet: Bool,
    _ source: NativeValue<ConversationPanelRoute>
  ) -> NativeValue<Bool> {
    startsShown(preference.showsPanel(isSheet: isSheet))
    return source.isShown
  }

  /// Sets whether the panel shows before the chat chooses; only a change is written.
  /// - Parameter shows: Whether it shows.
  func startsShown(_ shows: Bool) {
    if storage == nil, showsByDefault != shows { showsByDefault = shows }
  }
}

// MARK: - Panel Effects

/// The shell owns these reads on Mac, the conversation on iOS.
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

// MARK: - Composer Preferences Reader

/// The composer's stored preferences, as the screen that builds a composer holds them.
nonisolated struct StoredComposerPreferences: Equatable {
  /// Return inserts a newline and Command-Return sends.
  var submitWithCommandReturn: Bool
  /// A message sent mid-turn goes into the running turn.
  var alwaysSteer: Bool

  /// The stored values, for a screen's first render.
  @MainActor
  static func stored(in defaults: UserDefaults = .standard) -> Self {
    Self(
      submitWithCommandReturn: defaults.bool(
        forKey: ComposerPreferences.submitWithCommandReturnKey),
      alwaysSteer: defaults.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool ?? true)
  }
}

/// Only the two relevant settings can invalidate a mounted composer.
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

// MARK: - Composer Text Source

/// Only the editor observes draft text. Streaming changes don't replace its input.
@Observable
final class ComposerTextSource {
  @ObservationIgnored private var composer: ComposerStore?

  /// The draft.
  var text: String {
    get { composer?.text ?? "" }
    set {
      if composer?.text != newValue { composer?.text = newValue }
    }
  }

  /// The draft for the screen, without reading the text here.
  /// - Parameters:
  ///   - composer: The conversation's composer.
  ///   - source: This object’s binding, whose `text` projection compares equal.
  /// - Returns: The draft.
  func draft(_ composer: ComposerStore, _ source: NativeValue<ComposerTextSource>) -> ComposerDraft
  {
    self.composer = composer
    return ComposerDraft { source.text }
  }
}

// MARK: - Changed Files Follower

/// File revisions refresh the workspace independently of the transcript.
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
  /// The shown conversation's measurement hooks (docs/performance.md): the right panel's tabs
  /// (`ai.omnigent.perf.panel.<tab>`, `panel.close`), a browser tab (`browser`), and a new side
  /// chat, empty (`sidechat.open`) or asking a question at once (`sidechat.ask`).
  struct PerfConversationHooks {
    /// Shows the right panel on a tab, or hides it (`nil`). A closure, not bindings: a binding
    /// reads its value as it is made, so the chat would render as the window's panel changes.
    let showPanel: @MainActor (InspectorTab?) -> Void
    let openBrowser: (@MainActor () -> Void)?
    var openSideChat: (@MainActor (String, Bool) -> Void)?

    /// The hooks a shown conversation answers.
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

    /// Does what `hook` measures.
    func perform(_ hook: String) {
      switch hook {
      case "panel.close": showPanel(nil)
      case "browser": openBrowser?()
      case "sidechat.open": openSideChat?("", false)
      case "sidechat.ask": openSideChat?("What does a side chat see?", true)
      default:
        guard let tab = InspectorTab(rawValue: String(hook.dropFirst("panel.".count))) else {
          return
        }
        showPanel(tab)
      }
    }
  }
#endif

// MARK: - Chat Pull Request Info Reader

/// Observes transcript changes independently of the rest of the screen until a PR reference appears.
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
