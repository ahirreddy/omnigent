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

@MainActor
final class SessionChromeWiring {
  var chat: @MainActor (String) -> ConversationContainer? = { _ in nil }
}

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

@MainActor
struct SessionSurface {
  let chat: ConversationContainer
  let kept: SessionChromeState
  let linkedFileChat: ConversationContainer?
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
    return chat.makeBaseExtras(
      sessionActions: sessionActions, slots: slots, shareStore: kept.shareStore,
      forkActions: { [flow = kept.forkFlow, open] in flow.actions(open: open, report: report) },
      exportTranscript: {
        TranscriptExport.read(conversation, into: { kept.export = $0 }, report: report)
      },
      isRegularWidth: true, report: report)
  }

  private var forkSession: (@MainActor () -> Void)? {
    guard let source = chat.forkSource, let makeStore = chat.makeForkStore else { return nil }
    let context = ForkContext(source: source, upToResponseID: nil, kind: .session)
    let route = ForkResultRoute(open: open, report: report)
    return { [flow = kept.forkFlow, requests = chat.forkRequests] in
      Task { await flow.begin(context, requests: requests, route: route, makeStore: makeStore) }
    }
  }

  private var toolRoutes: SessionToolsAdapter.Routes {
    chat.makeToolRoutes(
      open: open, showPullRequestsPanel: { [kept] in kept.show(.pullRequests) },
      showGoal: {}, report: report)
  }

  private var actions: ConversationActions {
    let conversation = chat.conversation
    return ConversationActions(
      openSession: open, openURL: chat.openURLAction(report: report),
      dismissError: { conversation.dismissErrors() })
  }

  var commands: SessionCommandActions { commands(for: chrome) }

  func commands(for model: SessionChrome?) -> SessionCommandActions {
    let kept = kept
    let toggleViewMode: (@MainActor () -> Void)? =
      state.terminalAvailable ? { @MainActor in kept.mode = kept.mode == .chat ? .terminal : .chat } : nil
    let openChanges: (@MainActor () -> Void)? =
      if chat.showsWorkspaceFiles, let panel = chat.tabRoutes?.windowPanel {
        { panel.show(.changes) }
      } else {
        nil
      }
    var commands = SessionCommandActions(
      toggleInspector: { kept.panel.isShown.toggle() },
      previousSession: chat.navigation.previousSession, nextSession: chat.navigation.nextSession,
      toggleViewMode: toggleViewMode,
      openChanges: openChanges)
    commands.addNestedAgent = model?.addNestedAgentCommand
    return commands
  }

  func load() async {
    if kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
    await chat.panel?.loadBrowserTarget()
  }
}

extension AppTabContent {
  var showsConversation: Bool {
    switch self {
    case .chat, .harness, .subagent: true
    case .sideChatSession(_, let childID): childID != nil
    default: false
    }
  }
}

// MARK: - Approval Link Sheet

/// An approval link to show.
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

@MainActor @Observable
final class ApprovalLinkModel {
  private(set) var state = ApprovalLinkState.loading
  private let request: ApprovalLinkRequest
  private let source: any SupervisionDecisionSource

  init(request: ApprovalLinkRequest, source: any SupervisionDecisionSource) {
    self.request = request
    self.source = source
  }

  func load() async {
    do throws(SupervisionError) {
      state = try await current().map { .pending($0, .pending) } ?? .resolved
    } catch {
      state = .failed(Self.describe(error))
    }
  }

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

  static func describe(_ error: SupervisionError) -> String {
    if case .failed(let message) = error { return message }
    return error.message
  }

  private func current() async throws(SupervisionError) -> OmnigentUIComponents.DecisionCard? {
    let cards = try await source.pendingDecisions(sessionID: request.sessionID)
    return cards.first { $0.id == request.elicitationID && !$0.answered }
      .map { OmnigentUIComponents.DecisionCard($0) }
  }

  static func approves(_ response: OmnigentUIComponents.DecisionResponse) -> Bool {
    switch response {
    case .decline, .cancel, .declineWithFeedback: false
    default: true
    }
  }
}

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
    } update: { [weak self] in
      self?.present($0)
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
        ObservedContent(reading: { model.state }) { state in
          ApprovalLinkView(
            state: state,
            respond: { response in Task { await model.respond(response) } },
            openSession: {
              session.approvalLink = nil
              values.dismiss()
              openSession(request.sessionID)
            }, done: values.dismiss
          ).makeView(in: values)
        }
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

struct ProjectBoardContainer: PageAdapter {
  let session: ServerSession
  let folderID: String
  let sidebarActions: SidebarActions
  let details: Set<SessionRowDetail>
  let open: @MainActor (String) -> Void
  let newSession: @MainActor (SessionProject) -> Void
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
    let compact = page.isCompactHorizontal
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
    let (tabs, list, open) = (session.tabs, list, open)
    var actions = ProjectBoardActions { id in
      tabs.quickViewSessionID = nil
      open(id)
    }
    if !compact { actions.quickView = { tabs.quickViewSessionID = $0 } }
    actions.setFilter = { local.filter = $0 }
    actions.accepts = { boardDropAction(from: $0, to: $1) != nil }
    let setUnread: @MainActor (ProjectBoardCard, Bool) -> Void = { card, unread in
      for id in ProjectBoardAdapter.readMarks(card, unread: unread, list: list) {
        Task { await list.setUnread(id, unread) }
      }
    }
    actions.setUnread = setUnread
    actions.drop = { card, lane in
      if let action = boardDropAction(from: card.lane, to: lane) {
        setUnread(card, action == .markUnread)
      }
    }
    actions.loadPreview = { card in
      await previews.load(
        card.id, updatedAt: card.session.updatedAt, isWorking: card.session.attention == .working)
    }
    let loadProject: @MainActor () -> Void = { list.paging.loadProject(project) }
    actions.loadMore = loadProject
    actions.retry = loadProject
    // A phone has no room over the lanes; New session opens the project's full composer.
    actions.toggleComposer =
      compact ? { @MainActor in newSession(folder) } : { @MainActor in local.isComposerShown.toggle() }
    actions.sessions = sidebarActions.sessions
    return actions
  }
}

@Observable
final class ProjectBoardArrivals {
  private(set) var highlighted: Set<String> = []
  @ObservationIgnored private var known: Set<String> = []
  @ObservationIgnored private var isLoaded = false

  static let duration: Duration = .seconds(2)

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
      // Cancelled with its window: nothing is left to outline.
      if (try? await Task.sleep(for: Self.duration)) != nil { self?.highlighted.subtract(arrived) }
    }
  }
}

// MARK: - Project Settings Flow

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

  var draftBinding: NativeValue<ProjectSettingsDraft> {
    NativeValue(get: { self.draft }, set: { self.edit($0) })
  }

  func load() async {
    await store.load()
    if let settings = store.settings.value {
      draft = ProjectSettingsDraft(settings, alwaysUseWorktree: alwaysUseWorktree)
    }
    await loadModels()
  }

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
