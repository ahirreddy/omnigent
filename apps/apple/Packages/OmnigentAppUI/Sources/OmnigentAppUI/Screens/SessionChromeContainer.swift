import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Provides session inputs without observing them in the whole window.
@MainActor
final class SessionChromeWiring {
  /// A session's chat as the window builds it; `nil` while the session is not open.
  var chat: @MainActor (String) -> ConversationContainer? = { _ in nil }
}

/// The shown session's toolbar controls and right panel, around the window's tabs
/// (``SessionChrome``): they show whichever tab or pane has the focus, the panel at the
/// window's trailing edge, and act on the session whose tabs the window shows.
final class SessionChromeContainer: NativeLayoutView {
  private let session: ServerSession
  private let wiring: SessionChromeWiring
  private let chrome: SessionChromeView
  private let commands = FocusedActionsRelay<SessionCommandActions>()
  private let display = NativeObservation()
  private let panel = ConversationPanelEffects()
  private let dialogs = ConversationDialogs()
  private var context = NativeViewContext()
  private var onContextChanged: (@MainActor (NativeViewContext) -> Void)?
  private var visibleSession: String?
  private var hasChat = false

  init(session: ServerSession, wiring: SessionChromeWiring, content: NativeView) {
    self.session = session
    self.wiring = wiring
    chrome = SessionChromeView(content: content)
    super.init(frame: .zero)
    addSubview(chrome)
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached {
        refresh()
      } else {
        display.cancel()
        panel.stop()
        dialogs.stop()
        _ = commands.publish(nil)
      }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(
    in context: NativeViewContext,
    onContextChanged: @escaping @MainActor (NativeViewContext) -> Void
  ) {
    self.context = context
    self.context.presentationAnchor = self
    self.onContextChanged = onContextChanged
    if contentIsAttached { refresh() }
  }

  private func refresh() {
    let tabs = session.tabs
    var initial = true
    display.start { [weak self] in
      let surface = self?.surface
      let active = surface != nil && (tabs.selected?.content.showsConversation ?? true)
      let model = surface?.chrome
      let shortcuts = active ? nil : surface?.commands(for: model)
      return (surface, active, model, shortcuts)
    } deliver: { [weak self] state in
      guard let self else { return }
      #if DEBUG
        FrameMonitor.count("chrome")
      #endif
      let (surface, active, model, shortcuts) = state
      var values = context
      let published = commands.publish(shortcuts)
      if !active {
        values.sessionCommands = published
        context.workspaceCommands?(values)
      }
      chrome.update(model, panelShown: tabs.shownPanel, in: values)
      if let surface {
        dialogs.update(surface.chat, kept: surface.kept, in: context)
      } else {
        dialogs.stop()
      }
      panel.update(surface?.chat, kept: surface?.kept)
      let id = surface?.chat.conversation.sessionID
      if initial || visibleSession != id || hasChat != active {
        visibleSession = id
        hasChat = active
        initial = false
        onContextChanged?(chrome.childContext)
      }
    }
  }

  private var surface: SessionSurface? {
    guard let sessionID = session.tabs.currentSessionID, var chat = wiring.chat(sessionID)
    else { return nil }
    let kept = session.tabs.chrome(sessionID)
    if let account = TabRestorationBinding.scope(for: session) {
      kept.panel.remember(
        sessionID: sessionID, account: account, defaults: context.settingsDefaults)
    }
    chat.context = context
    chat.workspaceViews = kept.views
    var linked: ConversationContainer?
    if let child = kept.linkedFileSessionID,
      session.tabs.selected?.content.discoverableChildID == child,
      var target = wiring.chat(child), target.workspace?.document != nil
    {
      target.context = context
      target.workspaceViews = session.tabs.chrome(child).views
      linked = target
    }
    return SessionSurface(chat: chat, kept: kept, linkedFileChat: linked)
  }
}

/// One session's chrome: its chat as the window builds it, read for what the toolbar and the
/// right panel show, over the state the window keeps for the session.
@MainActor
struct SessionSurface {
  /// The session's chat, for its inputs only: it is not the view on screen.
  let chat: ConversationContainer
  let kept: SessionChromeState
  let linkedFileChat: ConversationContainer?
  /// The session without its transcript: what the toolbar and the right panel read.
  let state: ConversationViewState

  init(
    chat: ConversationContainer, kept: SessionChromeState,
    linkedFileChat: ConversationContainer? = nil
  ) {
    self.linkedFileChat = linkedFileChat
    self.chat = chat
    self.kept = kept
    state = chat.adorned(ConversationAdapter.chromeState(chat.conversation, summary: chat.summary))
  }

  var chrome: SessionChrome {
    SessionChrome(
      state: state, extras: extras, actions: actions,
      mode: NativeValue(get: { kept.mode }, set: { kept.mode = $0 }),
      showsInspector: kept.panelIsShown, inspectorWidth: kept.panelWidth,
      inspectorTab: NativeValue(get: { kept.inspectorTab }, set: { kept.inspectorTab = $0 }),
      fork: NativeValue(get: { kept.forkFlow.sheet }, set: { kept.forkFlow.sheet = $0 }))
  }

  private var report: @MainActor (String) -> Void {
    { [failures = kept.failures] in failures.messages.append($0) }
  }

  private var open: @MainActor (String) -> Void { chat.tabRoutes?.openSession ?? chat.openSession }

  private var extras: ConversationExtras {
    let (kept, conversation, report) = (kept, chat.conversation, report)
    var sessionActions = chat.sessionActions
    if let fork = forkSession { sessionActions.fork = { _ in fork() } }
    var slots = chat.workspaceSlots(routes: toolRoutes)
    if let linkedFileChat {
      slots.documents = nil
      slots.linkedDocuments =
        linkedFileChat.workspaceSlots(routes: linkedFileChat.toolRoutes).documents
    }
    var extras = ConversationExtras(
      sessionActions: sessionActions, slots: slots,
      sandbox: chat.sandboxActions,
      share: chat.share(over: kept.shareStore),
      forkActions: { [flow = kept.forkFlow, open] in flow.actions(open: open, report: report) },
      menuContext: chat.menuContext,
      exportTranscript: {
        TranscriptExport.read(conversation, into: { kept.export = $0 }, report: report)
      },
      shareOpened: { Task { await kept.shareStore?.load() } })
    extras.agentCosts = AgentTreeAdapter.costSource(conversation)
    extras.overviewChanges = slots.showsWorkspaceFiles ? chat.workspace?.changes : nil
    extras.terminalSplit = chat.terminalSplitControls(isRegularWidth: true, report: report)
    extras.chooseBrowserTarget = BrowserTargetAdapter.chooser(chat.panel, report: report)
    return extras
  }

  /// The session menu's Fork copies the whole session; `nil` when this app cannot fork it.
  private var forkSession: (@MainActor () -> Void)? {
    guard let source = chat.forkSource, let makeStore = chat.makeForkStore else { return nil }
    let context = ForkContext(source: source, upToResponseID: nil, kind: .session)
    let route = ForkResultRoute(open: open, report: report)
    return { [flow = kept.forkFlow, requests = chat.forkRequests] in
      Task { await flow.begin(context, requests: requests, route: route, makeStore: makeStore) }
    }
  }

  /// What the right panel's "Open new" starts and where it reports.
  private var toolRoutes: SessionToolsAdapter.Routes {
    SessionToolsAdapter.Routes(
      openSession: open, openNewSideChat: chat.tabRoutes?.openNewSideChat,
      awaitForkedSideChat: chat.tabRoutes?.awaitForkedSideChat,
      showPullRequests: { [kept] in
        if chat.panel?.usesHostPullRequests == true, let open = chat.tabRoutes?.openPullRequest {
          open(nil)
        } else {
          kept.show(.pullRequests)
        }
      }, showGoal: {}, report: report,
      showPullRequest: { [kept, panel = chat.panel] url in
        if panel?.usesHostPullRequests == true, let open = chat.tabRoutes?.openPullRequest {
          open(url)
          return
        }
        kept.show(.pullRequests)
        Task { await panel?.showPullRequest(url) }
      })
  }

  /// What the right panel opens.
  private var actions: ConversationActions {
    let (conversation, opener, report) = (chat.conversation, chat.opener, report)
    return ConversationActions(
      openSession: open,
      openURL: { url in
        Task { if !(await opener.open(url)) { report("Could not open \(url.absoluteString).") } }
      },
      dismissError: { conversation.dismissErrors() })
  }

  /// The menu commands the session answers while the focused tab is not a conversation, which
  /// publishes its own: the right panel, Chat or Terminal, and the sessions beside this one.
  var commands: SessionCommandActions { commands(for: chrome) }

  func commands(for model: SessionChrome?) -> SessionCommandActions {
    let kept = kept
    var toggleMode: (@MainActor () -> Void)?
    if state.terminalAvailable {
      toggleMode = { kept.mode = kept.mode == .chat ? .terminal : .chat }
    }
    var openChanges: (@MainActor () -> Void)?
    if chat.showsWorkspaceFiles, let panel = chat.tabRoutes?.windowPanel {
      openChanges = { panel.show(.changes) }
    }
    var commands = SessionCommandActions(
      toggleInspector: { kept.panel.isShown.toggle() },
      previousSession: chat.navigation.previousSession, nextSession: chat.navigation.nextSession,
      toggleViewMode: toggleMode, openChanges: openChanges)
    commands.addNestedAgent = model?.addNestedAgentCommand
    return commands
  }

  /// The save panel closed: a file that couldn't be written goes in the session's alert.
  func exportFinished(_ result: Result<URL, any Error>) {
    TranscriptExport.finished(result, report: report)
  }

  /// Prepares the window’s session sharing controls and browser target.
  func load() async {
    if kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
    await chat.panel?.loadBrowserTarget()
  }
}

/// Publishes the session's menu commands while the focused tab is not a conversation: the
/// focused pane's conversation publishes its own. The focused tab is read here, so a tab
/// switch runs this body and not the chrome's.
extension AppTabContent {
  /// Whether the tab shows a conversation, which answers the Conversation menu itself.
  var showsConversation: Bool {
    switch self {
    case .chat, .harness, .subagent: true
    case .sideChatSession(_, let childID): childID != nil
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .extensionPage, .project, .grid, .terminal, .sideChat, .browser, .agentBrowser,
      .remoteBrowser, .pullRequest:
      false
    }
  }
}

// MARK: - Approval Link Sheet

/// An approval link to show: `…/approve/<session>/<request>`, the page a policy's URL-mode
/// approval names.
public struct ApprovalLinkRequest: Identifiable, Hashable, Sendable {
  /// The session the request belongs to.
  public let sessionID: String
  /// The request (elicitation) id.
  public let elicitationID: String

  /// The request's identity.
  public var id: String { "\(sessionID)/\(elicitationID)" }

  /// Creates a request.
  public init(sessionID: String, elicitationID: String) {
    self.sessionID = sessionID
    self.elicitationID = elicitationID
  }

  /// The request an approval link's route names; `nil` for any other route.
  public init?(_ route: OmnigentDeepLinks.DeepLinkRoute) {
    guard case .approval(let sessionID, let elicitationID) = route else { return nil }
    self.init(sessionID: sessionID, elicitationID: elicitationID)
  }
}

/// Reads one approval link's request fresh from the server and answers it, as the web's approve
/// page: pending (the chat's own card), resolved, answered, or the read's failure.
@MainActor @Observable
final class ApprovalLinkModel {
  private(set) var state = ApprovalLinkState.loading
  private let request: ApprovalLinkRequest
  private let source: any SupervisionDecisionSource

  init(request: ApprovalLinkRequest, source: any SupervisionDecisionSource) {
    self.request = request
    self.source = source
  }

  /// Reads the request: pending while the session still waits on it, else resolved.
  func load() async {
    do throws(SupervisionError) {
      state = try await current().map { .pending($0, .pending) } ?? .resolved
    } catch {
      state = .failed(Self.describe(error))
    }
  }

  /// Answers the request. A verdict the agent's terminal hasn't confirmed brings the card back
  /// to send again, as the chat's card does; otherwise the answer shows as approved or rejected.
  func respond(_ response: OmnigentUIComponents.DecisionResponse) async {
    guard case .pending(let card, _) = state else { return }
    state = .pending(card, .resolving)
    do throws(SupervisionError) {
      try await source.resolve(
        sessionID: request.sessionID, decisionID: request.elicitationID, response: response)
      if let again = try await current(), again.permissions.nativeDelivery?.state == .unconfirmed {
        state = .pending(again, .pending)
      } else {
        state = .submitted(approved: Self.approves(response))
      }
    } catch {
      state = .pending(card, .failed(message: Self.describe(error)))
    }
  }

  /// The core's or server's words for a failure; the others as the notifications word them.
  static func describe(_ error: SupervisionError) -> String {
    if case .failed(let message) = error { return message }
    return error.message
  }

  private func current() async throws(SupervisionError) -> OmnigentUIComponents.DecisionCard? {
    let cards = try await source.pendingDecisions(sessionID: request.sessionID)
    return cards.first { $0.id == request.elicitationID && !$0.answered }
      .map { OmnigentUIComponents.DecisionCard($0) }
  }

  /// Whether `response` accepts the request ("Approved") rather than declining it ("Rejected").
  static func approves(_ response: OmnigentUIComponents.DecisionResponse) -> Bool {
    switch response {
    case .decline, .cancel, .declineWithFeedback: false
    default: true
    }
  }
}

/// Shows ``ServerSession/approvalLink`` as a sheet over the window.
@MainActor
final class ApprovalLinkPresentation {
  let session: ServerSession
  let openSession: @MainActor (String) -> Void
  private var context = NativeViewContext()
  private var shown: ApprovalLinkRequest?
  private var sheet: NativeSheet?
  private var load: Task<Void, Never>?
  private let observation = NativeObservation()

  init(session: ServerSession, openSession: @escaping @MainActor (String) -> Void) {
    self.session = session
    self.openSession = openSession
  }

  isolated deinit { load?.cancel() }

  func update(in context: NativeViewContext) {
    self.context = context
    observation.bind { [session] in
      session.approvalLink
    } update: { [weak self] request in
      self?.present(request)
    }
  }

  private func present(_ request: ApprovalLinkRequest?) {
    guard request != shown else { return }
    if let sheet {
      sheet.dismiss()
      return
    }
    guard let request else { return }
    let model = ApprovalLinkModel(request: request, source: session.connection)
    sheet = context.presentSheet(
      "Approval", showsDone: false, onDismiss: { [weak self] in self?.closed(request) },
      content: { [session, openSession] values in
        ObservedContent(
          reading: { model.state },
          render: { state in
            ApprovalLinkView(
              state: state,
              respond: { response in Task { await model.respond(response) } },
              openSession: {
                session.approvalLink = nil
                values.dismiss()
                openSession(request.sessionID)
              }, done: values.dismiss
            ).makeView(in: values)
          })
      })
    guard sheet != nil else { return }
    shown = request
    load = Task { await model.load() }
  }

  private func closed(_ request: ApprovalLinkRequest) {
    load?.cancel()
    load = nil
    sheet = nil
    shown = nil
    if session.approvalLink == request {
      session.approvalLink = nil
    } else {
      present(session.approvalLink)
    }
  }
}

// MARK: - Project Board Container

extension ProjectBoardView: PageContent {}

/// A project's board over the session list: the core files the project's loaded sessions into
/// lanes and cards, its folder's pages load as the board shows, each card's reply preview is read
/// once per finished turn, and new sessions are outlined for a moment. With boards off (the
/// server or Settings), the project's New session page opens instead, as the web's project link.
struct ProjectBoardContainer: PageAdapter {
  let session: ServerSession
  let folderID: String
  /// The sidebar's project and session actions, for the header's and cards' menus.
  let sidebarActions: SidebarActions
  /// The row details each card shows.
  let details: Set<SessionRowDetail>
  /// Opens a session in full.
  let open: @MainActor (String) -> Void
  /// Opens the project's full New session page (phones, and boards turned off).
  let newSession: @MainActor (SessionProject) -> Void
  /// A session's chat, for the quick view.
  let chat: (String) -> NativeView

  var local = BoardState()
  var identity: AnyHashable { Owner(session: ObjectIdentifier(session), folderID: folderID) }

  private struct Owner: Hashable {
    let session: ObjectIdentifier
    let folderID: String
  }

  @Observable final class BoardState {
    var filter = ""
    var isComposerShown = false
    let arrivals = ProjectBoardArrivals()
    @ObservationIgnored var previews: ProjectBoardPreviews?
    @ObservationIgnored var showing = false

    @ObservationIgnored lazy var boardsOn = StoredPreference(
      InterfacePreferences.projectBoardKey, default: true)
    @ObservationIgnored lazy var harness = StoredPreference(
      InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default)
  }

  private var list: SessionListStore { session.connection.sessionList }

  func render(in page: PageAdapterContent<Self>) {
    let offered = session.connection.pages?.offered
    let project = list.projects.first { projectFolderId(project: $0) == folderID }
    if let project, offered?.projectKanban == true, local.boardsOn.value {
      let status = list.paging.projects[folderID]
      if page.isVisible, !local.showing {
        local.showing = true
        list.paging.setBoardShown(folderID, true)
        if status?.isLoaded != true { list.paging.loadProject(project) }
      }
      page.show(board(project, in: page))
      return
    }
    stop()
    if let project, offered != nil {
      page.load("new session", key: folderID) { newSession(ProjectBoardAdapter.folder(project)) }
    } else if offered != nil, list.projectSortMode != nil || list.projectsError != nil {
      page.unavailable(
        "Project Not Found", symbol: "folder.badge.questionmark",
        message: "It may have been renamed or deleted.")
      return
    }
    page.show(LoadingCaptionView(title: "Opening the project\u{2026}"))
  }

  func stop() {
    guard local.showing else { return }
    local.showing = false
    list.paging.setBoardShown(folderID, false)
    session.tabs.quickViewSessionID = nil
  }

  private func board(
    _ project: ProjectSummary, in page: PageAdapterContent<Self>
  ) -> ProjectBoardView {
    let folder = ProjectBoardAdapter.folder(project)
    let previews = local.previews ?? ProjectBoardPreviews(core: session.connection.core)
    local.previews = previews
    let filter = local.filter
    let board = ProjectBoardAdapter.board(
      project: project, list: list, filter: filter, previews: previews.previews)
    var state = ProjectBoardViewState(
      project: folder, columns: board.columns,
      phase: ProjectBoardAdapter.phase(folderID, paging: list.paging))
    let pages = list.paging.projects[folderID]
    state.hasMore = pages?.isLoaded == true && pages?.hasMoreAfter == true
    state.isLoadingMore = pages?.isLoaded == true && pages?.isLoading == true
    state.filter = filter
    state.details = details
    state.harnessIcon = local.harness.value
    if page.isVisible, state.phase == .loaded {
      local.arrivals.update(board.sessionIDs, sessions: board.sessions)
    }
    state.arrivals = local.arrivals.highlighted
    state.quickViewID = session.tabs.quickViewSessionID
    state.isComposerShown = local.isComposerShown
    state.projects = list.projects.map(ProjectBoardAdapter.folder)
    let context = page.context
    #if os(iOS)
      let compact = page.traitCollection.horizontalSizeClass == .compact
    #else
      let compact = false
    #endif
    return ProjectBoardView(
      state: state,
      actions: actions(project, folder: folder, previews: previews, compact: compact),
      projectActions: sidebarActions,
      composer: {
        NewSessionContainer(
          connection: session.connection, open: { _ in local.isComposerShown = false },
          project: project, isFloating: true
        ).makeView(in: context)
      }, quickView: chat)
  }

  private func actions(
    _ project: ProjectSummary, folder: SessionProject,
    previews: ProjectBoardPreviews, compact: Bool
  ) -> ProjectBoardActions {
    let tabs = session.tabs
    let list = list
    let open = open
    var actions = ProjectBoardActions { id in
      tabs.quickViewSessionID = nil
      open(id)
    }
    if !compact {
      actions.quickView = { tabs.quickViewSessionID = $0 }
    }
    actions.setFilter = { local.filter = $0 }
    actions.accepts = { from, to in
      boardDropAction(from: ProjectBoardAdapter.lane(from), to: ProjectBoardAdapter.lane(to)) != nil
    }
    let setUnread: @MainActor (ProjectBoardCard, Bool) -> Void = { card, unread in
      for id in ProjectBoardAdapter.readMarks(card, unread: unread, list: list) {
        Task { await list.setUnread(id, unread) }
      }
    }
    actions.setUnread = setUnread
    actions.drop = { card, lane in
      let action = boardDropAction(
        from: ProjectBoardAdapter.lane(card.lane), to: ProjectBoardAdapter.lane(lane))
      guard let action else { return }
      setUnread(card, action == .markUnread)
    }
    actions.loadPreview = { card in
      await previews.load(
        card.id, updatedAt: card.session.updatedAt, isWorking: card.session.attention == .working)
    }
    actions.loadMore = { list.paging.loadProject(project) }
    actions.retry = { list.paging.loadProject(project) }
    // A phone has no room over the lanes; New session opens the project's full composer.
    let newSession = newSession
    if compact {
      actions.toggleComposer = { newSession(folder) }
    } else {
      actions.toggleComposer = { local.isComposerShown.toggle() }
    }
    actions.sessions = sidebarActions.sessions
    return actions
  }
}

/// The sessions that just joined a board, outlined for two seconds as the web's.
@Observable
final class ProjectBoardArrivals {
  /// The cards outlined now.
  private(set) var highlighted: Set<String> = []
  /// The sessions on the board since it first loaded.
  @ObservationIgnored private var known: Set<String> = []
  /// The board loaded: sessions new to it since are arrivals.
  @ObservationIgnored private var isLoaded = false

  /// How long a new card stays outlined.
  static let duration: Duration = .seconds(2)

  /// Notes the board's sessions now: those new to it and created within the last minute
  /// (the core's rule) are outlined. Sessions present when it first loads are not.
  func update(_ ids: Set<String>, sessions: [OmnigentCoreFFI.SessionSummary]) {
    guard isLoaded else {
      isLoaded = true
      known = ids
      return
    }
    guard !ids.isSubset(of: known) else { return }
    let now = Int64(Date().timeIntervalSince1970)
    let arrived = Set(boardArrivals(sessions: sessions, knownIds: Array(known), now: now))
    known.formUnion(ids)
    guard !arrived.isEmpty else { return }
    highlighted.formUnion(arrived)
    Task { [weak self] in
      do {
        try await Task.sleep(for: Self.duration)
      } catch {
        // Cancelled with its window: nothing is left to outline.
        return
      }
      self?.highlighted.subtract(arrived)
    }
  }
}

// MARK: - Project Settings Flow

/// One open Project settings sheet: the store, the fields being edited, and the agent's models,
/// re-read when the agent or host changes.
@Observable
final class ProjectSettingsFlow: Identifiable {
  let id = UUID()
  let store: ProjectSettingsStore
  private(set) var draft = ProjectSettingsDraft()
  private let alwaysUseWorktree: Bool

  init(store: ProjectSettingsStore, alwaysUseWorktree: Bool) {
    self.store = store
    self.alwaysUseWorktree = alwaysUseWorktree
  }

  var state: ProjectSettingsViewState {
    var state = ProjectSettingsAdapter.state(
      projectName: store.project.name, settings: store.settings, catalog: store.catalog,
      models: store.models, draft: draft)
    state.isSaving = store.isSaving
    state.saveError = store.saveError?.message
    return state
  }

  /// The fields; picking another agent clears its model and effort, as the web.
  var draftBinding: NativeValue<ProjectSettingsDraft> {
    NativeValue(get: { self.draft }, set: { self.edit($0) })
  }

  /// Reads the stored settings and the catalog, fills in the fields, then lists the models.
  func load() async {
    await store.load()
    if let settings = store.settings.value {
      draft = ProjectSettingsAdapter.draft(settings, alwaysUseWorktree: alwaysUseWorktree)
    }
    await loadModels()
  }

  /// Saves the fields; returns whether they were saved.
  func save() async -> Bool {
    await store.save(
      ProjectSettingsAdapter.settings(draft, state: state), alwaysUseWorktree: alwaysUseWorktree)
  }

  private func edit(_ next: ProjectSettingsDraft) {
    guard next != draft else { return }
    var next = next
    let agentChanged = next.agentID != draft.agentID
    if agentChanged {
      next.model = nil
      next.effort = nil
    }
    let reloads = agentChanged || next.hostID != draft.hostID
    draft = next
    if reloads { Task { await loadModels() } }
  }

  private func loadModels() async {
    await store.loadModels(
      agentID: draft.agentID,
      hostID: ProjectSettingsAdapter.modelHost(draft, catalog: store.catalog.value))
  }
}
