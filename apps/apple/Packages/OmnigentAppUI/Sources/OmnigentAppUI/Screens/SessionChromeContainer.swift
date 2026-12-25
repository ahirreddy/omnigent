import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

@MainActor final class SessionChromeWiring {
  var chat: @MainActor (String) -> ConversationContainer? = { _ in nil }
}
final class SessionChromeContainer: NativeSlot {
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
    (self.session, self.wiring) = (session, wiring)
    chrome = SessionChromeView(content: content)
    super.init(frame: .zero)
    self.content = chrome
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
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    CGSize(width: limit.width ?? 0, height: limit.height ?? 0)
  }
  func update(
    in context: NativeViewContext,
    onContextChanged: @escaping @MainActor (NativeViewContext) -> Void
  ) {
    (self.context, self.onContextChanged) = (context, onContextChanged)
    self.context.presentationAnchor = self
    if contentIsAttached { refresh() }
  }
  private func refresh() {
    let tabs = session.tabs
    var initial = true
    display.start {
      [weak self] () -> (
        (
          chat: ConversationContainer, kept: SessionChromeState, model: SessionChrome,
          commands: SessionCommandActions
        )?, Bool
      ) in
      guard let self, let sessionID = tabs.currentSessionID, var chat = wiring.chat(sessionID)
      else { return (nil, false) }
      let kept = tabs.chrome(sessionID)
      if let account = TabRestorationBinding.scope(for: session) {
        kept.panel.remember(
          sessionID: sessionID, account: account, defaults: context.settingsDefaults)
      }
      (chat.context, chat.workspaceViews) = (context, kept.views)
      var linked: ConversationContainer?
      if let child = kept.linkedFileSessionID,
        tabs.selected?.content.discoverableChildID == child, var target = wiring.chat(child),
        target.workspace?.document != nil
      {
        (target.context, target.workspaceViews) = (context, tabs.chrome(child).views)
        linked = target
      }
      let state = chat.adorned(
        ConversationAdapter.chromeState(chat.conversation, summary: chat.summary))
      let report: @MainActor (String) -> Void = { [failures = kept.failures] in
        failures.messages.append($0)
      }
      let open: @MainActor (String) -> Void = chat.tabRoutes?.openSession ?? chat.openSession
      var sessionActions = chat.sessionActions
      if let source = chat.forkSource, let makeStore = chat.makeForkStore {
        let forkCtx = ForkContext(source: source, upToResponseID: nil, kind: .session)
        let route = ForkResultRoute(open: open, report: report)
        sessionActions.fork = { [flow = kept.forkFlow, requests = chat.forkRequests] _ in
          Task { await flow.begin(forkCtx, requests: requests, route: route, makeStore: makeStore) }
        }
      }
      var slots = chat.workspaceSlots(
        routes: chat.makeToolRoutes(
          open: open, showPullRequestsPanel: { [kept] in kept.show(.pullRequests) }, showGoal: {},
          report: report))
      if let linked {
        slots.documents = nil
        slots.linkedDocuments = linked.workspaceSlots(routes: linked.toolRoutes).documents
      }
      let extras = chat.makeBaseExtras(
        sessionActions: sessionActions, slots: slots, shareStore: kept.shareStore,
        forkActions: { [flow = kept.forkFlow] in flow.actions(open: open, report: report) },
        exportTranscript: { [conversation = chat.conversation] in
          TranscriptExport.read(conversation, into: { kept.export = $0 }, report: report)
        }, isRegularWidth: true, report: report)
      let model = SessionChrome(
        state: state, extras: extras,
        actions: ConversationActions(
          openSession: open, openURL: chat.openURLAction(report: report),
          dismissError: { [conversation = chat.conversation] in conversation.dismissErrors() }),
        mode: NativeValue.bind(kept, \.mode), showsInspector: kept.panelIsShown,
        inspectorWidth: kept.panelWidth, inspectorTab: NativeValue.bind(kept, \.inspectorTab),
        fork: NativeValue.bind(kept.forkFlow, \.sheet))
      let toggleViewMode: (@MainActor () -> Void)? =
        state.terminalAvailable ? { @MainActor in kept.mode = kept.mode == .chat ? .terminal : .chat } : nil
      let openChanges: (@MainActor () -> Void)? =
        if chat.showsWorkspaceFiles, let panel = chat.tabRoutes?.windowPanel {
          { @MainActor in panel.show(.changes) }
        } else {
          nil
        }
      var commands = SessionCommandActions(
        toggleInspector: { kept.panel.isShown.toggle() },
        previousSession: chat.navigation.previousSession, nextSession: chat.navigation.nextSession,
        toggleViewMode: toggleViewMode, openChanges: openChanges)
      commands.addNestedAgent = model.addNestedAgentCommand
      return ((chat, kept, model, commands), tabs.selected?.content.showsConversation ?? true)
    } deliver: { [weak self] built, active in
      guard let self else { return }
      #if DEBUG
        FrameMonitor.count("chrome")
      #endif
      var values = context
      let published = commands.publish(active ? nil : built?.commands)
      if !active {
        values.sessionCommands = published
        context.workspaceCommands?(values)
      }
      chrome.update(built?.model, panelShown: tabs.shownPanel, in: values)
      if let built {
        dialogs.update(built.chat, kept: built.kept, in: context)
      } else {
        dialogs.stop()
      }
      panel.update(built?.chat, kept: built?.kept)
      let id = built?.chat.conversation.sessionID
      if initial || visibleSession != id || hasChat != active {
        (visibleSession, hasChat, initial) = (id, active, false)
        onContextChanged?(chrome.childContext)
      }
    }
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
    (self.sessionID, self.elicitationID) = (sessionID, elicitationID)
  }
  /// The request an approval link's route names; `nil` for any other route.
  public init?(_ route: OmnigentDeepLinks.DeepLinkRoute) {
    guard case .approval(let sessionID, let elicitationID) = route else { return nil }
    self.init(sessionID: sessionID, elicitationID: elicitationID)
  }
}
@MainActor final class ApprovalLinkPresentation {
  let session: ServerSession
  let openSession: @MainActor (String) -> Void
  private var context = NativeViewContext()
  private var shown: ApprovalLinkRequest?
  private var sheet: NativeSheet?
  private var load: Task<Void, Never>?
  private let observation = NativeObservation()
  init(session: ServerSession, openSession: @escaping @MainActor (String) -> Void) {
    (self.session, self.openSession) = (session, openSession)
  }
  isolated deinit { load?.cancel() }
  func update(in context: NativeViewContext) {
    self.context = context
    observation.bind(
      { [session] in session.approvalLink }, update: { [weak self] in self?.present($0) })
  }
  private func present(_ request: ApprovalLinkRequest?) {
    guard request != shown else { return }
    if let sheet {
      sheet.dismiss()
      return
    }
    guard let request else { return }
    let state = NativeValue<ApprovalLinkState>.local(.loading)
    let source: any SupervisionDecisionSource = session.connection
    func describe(_ error: SupervisionError) -> String {
      if case .failed(let message) = error { return message }
      return error.message
    }
    func current() async throws(SupervisionError) -> OmnigentUIComponents.DecisionCard? {
      try await source.pendingDecisions(sessionID: request.sessionID).first {
        $0.id == request.elicitationID && !$0.answered
      }.map(OmnigentUIComponents.DecisionCard.init)
    }
    sheet = context.presentSheet(
      "Approval", showsDone: false,
      onDismiss: { [weak self] in
        guard let self else { return }
        load?.cancel()
        (load, sheet, shown) = (nil, nil, nil)
        if session.approvalLink == request {
          session.approvalLink = nil
        } else {
          present(session.approvalLink)
        }
      },
      content: { [session, openSession] values in
        ObservedContent(reading: { state.value }) { currentState in
          ApprovalLinkView(
            state: currentState,
            respond: asyncAction { response in
              guard case .pending(let card, _) = state.value else { return }
              state.value = .pending(card, .resolving)
              do throws(SupervisionError) {
                try await source.resolve(
                  sessionID: request.sessionID, decisionID: request.elicitationID,
                  response: response)
                if let again = try await current(),
                  again.permissions.nativeDelivery?.state == .unconfirmed
                {
                  state.value = .pending(again, .pending)
                } else {
                  let approved: Bool =
                    switch response {
                    case .decline, .cancel, .declineWithFeedback: false
                    default: true
                    }
                  state.value = .submitted(approved: approved)
                }
              } catch { state.value = .pending(card, .failed(message: describe(error))) }
            },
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
    load = Task {
      do throws(SupervisionError) {
        state.value = try await current().map { .pending($0, .pending) } ?? .resolved
      } catch { state.value = .failed(describe(error)) }
    }
  }
}
struct ProjectBoardContainer: PageAdapter {
  let session: ServerSession
  let folderID: String
  let sidebarActions: SidebarActions
  let details: Set<SessionRowDetail>
  let open: @MainActor (String) -> Void
  let newSession: @MainActor (SessionProject) -> Void
  let chat: (String) -> NativeView
  var local = BoardState()
  var identity: AnyHashable { [AnyHashable(ObjectIdentifier(session)), AnyHashable(folderID)] }
  @Observable final class BoardState {
    var filter = ""
    var isComposerShown = false
    var highlighted: Set<String> = []
    @ObservationIgnored var known: Set<String> = []
    @ObservationIgnored var arrivalsLoaded = false
    @ObservationIgnored var previews: ProjectBoardPreviews?
    @ObservationIgnored var showing = false
    @ObservationIgnored lazy var boardsOn = StoredPreference(
      InterfacePreferences.projectBoardKey, default: true)
    @ObservationIgnored lazy var harness = StoredPreference(
      InterfacePreferences.harnessIconKey, default: HarnessIconStyle.default)
    func noteArrivals(_ ids: Set<String>, sessions: [OmnigentCoreFFI.SessionSummary]) {
      guard arrivalsLoaded else {
        (arrivalsLoaded, known) = (true, ids)
        return
      }
      guard !ids.isSubset(of: known) else { return }
      let arrived = Set(
        boardArrivals(
          sessions: sessions, knownIds: Array(known), now: Int64(Date().timeIntervalSince1970)))
      known.formUnion(ids)
      guard !arrived.isEmpty else { return }
      highlighted.formUnion(arrived)
      Task { [weak self] in
        if (try? await Task.sleep(for: .seconds(2))) != nil { self?.highlighted.subtract(arrived) }
      }
    }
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
      (state.hasMore, state.isLoadingMore) = (
        pages?.isLoaded == true && pages?.hasMoreAfter == true,
        pages?.isLoaded == true && pages?.isLoading == true
      )
      (state.filter, state.details, state.harnessIcon) = (filter, details, local.harness.value)
      if page.isVisible, state.phase == .loaded {
        local.noteArrivals(board.sessionIDs, sessions: board.sessions)
      }
      (state.arrivals, state.quickViewID, state.isComposerShown, state.projects) = (
        local.highlighted, session.tabs.quickViewSessionID, local.isComposerShown,
        list.projects.map(ProjectBoardAdapter.folder)
      )
      let (context, compact, tabs, list, open) = (
        page.context, page.isCompactHorizontal, session.tabs, list, open
      )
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
      actions.loadPreview = {
        await previews.load(
          $0.id, updatedAt: $0.session.updatedAt, isWorking: $0.session.attention == .working)
      }
      let loadProject: @MainActor () -> Void = { list.paging.loadProject(project) }
      (actions.loadMore, actions.retry, actions.sessions) = (
        loadProject, loadProject, sidebarActions.sessions
      )
      actions.toggleComposer = {
        if compact { newSession(folder) } else { local.isComposerShown.toggle() }
      }
      page.show(
        ProjectBoardView(
          state: state, actions: actions, projectActions: sidebarActions,
          composer: {
            NewSessionContainer(
              connection: session.connection, open: { _ in local.isComposerShown = false },
              project: project, isFloating: true
            ).makeView(in: context)
          }, quickView: chat))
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
}
@Observable final class ProjectSettingsFlow: Identifiable {
  let id = UUID()
  let store: ProjectSettingsStore
  private(set) var draft = ProjectSettingsDraft()
  private let alwaysUseWorktree: Bool
  init(store: ProjectSettingsStore, alwaysUseWorktree: Bool) {
    (self.store, self.alwaysUseWorktree) = (store, alwaysUseWorktree)
  }
  var state: ProjectSettingsViewState {
    var state = ProjectSettingsAdapter.state(
      projectName: store.project.name, settings: store.settings, catalog: store.catalog,
      models: store.models, draft: draft)
    (state.isSaving, state.saveError) = (store.isSaving, store.saveError?.message)
    return state
  }
  var draftBinding: NativeValue<ProjectSettingsDraft> {
    NativeValue(
      get: { self.draft },
      set: { next in
        guard next != self.draft else { return }
        var next = next
        let agentChanged = next.agentID != self.draft.agentID
        if agentChanged { (next.model, next.effort) = (nil, nil) }
        let reloads = agentChanged || next.hostID != self.draft.hostID
        self.draft = next
        if reloads { Task { await self.loadModels() } }
      })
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
  private func loadModels() async {
    await store.loadModels(
      agentID: draft.agentID,
      hostID: ProjectSettingsAdapter.modelHost(draft, catalog: store.catalog.value))
  }
}
