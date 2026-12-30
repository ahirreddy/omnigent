import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentDeepLinks
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import OmnigentUIComponents
import UniformTypeIdentifiers

@Observable final class ConversationFailures { var messages: [String] = [] }
struct TranscriptExport: Sendable {
  static let contentType = UTType(filenameExtension: "jsonl") ?? .json
  let text: String
  @MainActor static func read(
    _ conversation: ChatStore, into take: @escaping @MainActor (Self) -> Void,
    report: @escaping IDAction
  ) {
    Task {
      do throws(CoreError) { take(Self(text: try await conversation.exportTranscript())) } catch {
        report("Could not export the transcript: \(error.message)")
      }
    }
  }
  @MainActor static func finished(_ result: Result<URL, any Error>, report: IDAction) {
    if case .failure(let error) = result {
      report("Could not save the transcript: \(error.localizedDescription)")
    }
  }
  @MainActor func save(
    _ name: String, in context: ViewContext,
    finished: @escaping @MainActor (Result<URL, any Error>) -> Void
  ) {
    guard let view = context.presentationAnchor else {
      finished(.failure(CocoaError(.fileWriteUnknown)))
      return
    }
    saveExportedData(
      Data(text.utf8), name: name, type: Self.contentType, from: view, finished: finished)
  }
}
struct ConversationContainer: PageContent {
  let conversation: ChatStore
  let summary: CoreSession?
  let terminals: TerminalStore?
  let workspace: WorkspaceStore?
  let panel: PanelStore?
  var tasks: SessionTasksStore?
  var workflows: TasksAdapter.Workflows?
  var transcriptFocus: TranscriptFocus?
  let changedFilesRevision: @MainActor () -> Int
  let navigation: SessionCommandActions
  let opener: ExternalURLOpener
  var signInOpener = ExternalURLOpener.system
  let openSession: IDAction
  let retry: VoidAction
  var server: OmnigentCoreFFI.ConnectedServer?
  var connectionHealth: ConnectionHealth?
  var hostEnvironment: @MainActor (String) -> SessionEnvironment? = { _ in nil }
  var sessionTitle: @MainActor (String) -> String? = { _ in nil }
  var nameRequesters: ((inout [UIDecision]) -> Void)?
  var answerSessions: AnswerSessionDirectory?
  var tabRoutes: ConversationTabRoutes?
  var terminalNames: DeclaredTerminals = .unknown
  var sessionActions = SessionListActions()
  var makeForkStore: (@MainActor () -> ForkStore?)?
  var forkRequests: ForkRequests?
  var recoverySourceStore: (@MainActor () -> CreationStore?)?
  var menuContext = SessionMenuContext()
  var makeShareStore: (@MainActor () -> ShareStore?)?
  var offersShare = true
  var shareUnavailableReason: String?
  var openAutomationSharing: IDAction?
  var offersTerminalSplit = false
  var terminalSplits = TerminalSplitRegistry.shared
  var useThisMachine: UseThisMachineAction? { context.useThisMachine }
  var designOutbox: DesignRequestOutbox?
  var modeRoute = ConversationModeRoute()
  var failureList = ConversationFailures()
  var forkFlow = ForkFlow()
  var livenessSheets = SessionLivenessSheets()
  var markerLinks = TaskMarkerLinks()
  var context = ViewContext()
  var local = ConversationLocals()
  var openSettingsAt: OpenSettingsDestinationAction? { context.openSettingsAt }
  var failures: [String] {
    get { failureList.messages }
    nonmutating set { failureList.messages = newValue }
  }
  var harnessSurface: TerminalSurfaceController? {
    get { local.harnessSurface }
    nonmutating set { local.harnessSurface = newValue }
  }
  var export: TranscriptExport? {
    get { local.export }
    nonmutating set { local.export = newValue }
  }
  var isRegularWidth: Bool { AppPlatform.isMac || context.layoutWidth != .compact }
  var isSessionOwner: Bool { (conversation.header?.permissionLevel ?? 4) >= 4 }
  var windowLoadsPanel: Bool { tabRoutes?.windowPanel?.isSessionChat == true }
  func makeView(in context: ViewContext = .init()) -> NativeView {
    let host = Slot()
    update(host, in: context)
    return host
  }
  func update(_ view: NativeView, in context: ViewContext) {
    guard let host = view as? Slot else { return }
    if let mounted = host.content as? ConversationHost, mounted.input.conversation === conversation
    {
      mounted.apply(self, in: context)
    } else {
      host.content = ConversationHost(self, in: context)
    }
  }
  func keepingState(of previous: Self) -> Self {
    var next = self
    (next.modeRoute, next.failureList) = (previous.modeRoute, previous.failureList)
    (next.forkFlow, next.livenessSheets) = (previous.forkFlow, previous.livenessSheets)
    next.markerLinks = previous.markerLinks
    next.local = previous.local
    return next
  }
  func screen(_ screen: ConversationViewState) -> ConversationScreen {
    var composer = ComposerAdapter.state(
      conversation, isStopping: local.isStopping, dismissedError: local.dismissedSendError,
      server: server,
      submitWithCommandReturn: local.composerPreferences.value.submitWithCommandReturn,
      windowShowsOutage: connectionHealth.map(ConnectionIssuesBanner.showsOutage) ?? false)
    applyTerminalQueue(local.legacyQueue, to: &composer)
    composer.prefersSteer = local.composerPreferences.value.alwaysSteer
    composer.designRequests = DesignRequestAdapter.rows(designOutbox, in: conversation.sessionID)
    if conversation.header?.settings?.sideChatSourceId != nil {
      composer.placeholder = SideChatCopy.placeholder
    }
    let (indicators, filePanel) = (
      SessionToolsAdapter.indicators(conversation, screen: screen),
      showsWorkspaceFiles ? panel : nil
    )
    let pullRequest = SessionToolsAdapter.pullRequestLabel(filePanel)
    if !indicators.isEmpty || pullRequest != nil {
      var tray = composer.tray ?? ComposerTray()
      tray.indicators = indicators
      SessionToolsAdapter.setPullRequests(filePanel, label: pullRequest, on: &tray)
      composer.tray = tray
    }
    return ConversationScreen(
      state: screen, composer: composer, draft: local.draft(for: conversation.composer),
      showsInspector: showsInspector,
      mode: modeRoute.mode(tabRoutes?.viewChoice, .constant(modeRoute)),
      fork: NativeValue.bind(forkFlow, \.sheet), actions: routed(forkable(actions)),
      composerActions: composerActions, extras: extras(sharing: local.shareStore),
      liveRows: ConversationAdapter.liveRows(conversation, projection: local.rowProjection),
      updateTerminal: { harnessTerminal.update($0, in: $1) },
      terminal: { harnessTerminal.makeView(in: $0) })
  }
  var showsInspector: NativeValue<Bool> {
    if let route = tabRoutes?.windowPanel {
      return NativeValue(get: { route.isShown() }, set: { _ in route.toggle() })
    }
    return .constant(false)
  }
  func makeToolRoutes(
    open: @escaping IDAction, showPullRequestsPanel: @escaping VoidAction,
    showGoal: @escaping VoidAction, report: @escaping IDAction
  ) -> SessionToolsAdapter.Routes {
    SessionToolsAdapter.Routes(
      openSession: open, openNewSideChat: tabRoutes?.openNewSideChat,
      awaitForkedSideChat: tabRoutes?.awaitForkedSideChat,
      showPullRequests: { if !showPullRequestTab(nil) { showPullRequestsPanel() } },
      showGoal: showGoal, report: report,
      showPullRequest: { url in
        if !showPullRequestTab(url) { showPullRequestsPanel() }
      })
  }
  var toolRoutes: SessionToolsAdapter.Routes {
    makeToolRoutes(
      open: tabRoutes?.openSession ?? openSession,
      showPullRequestsPanel: { if showsWorkspaceFiles { showPanel(.pullRequests) } },
      showGoal: { local.showsGoal.value = true }, report: { failures.append($0) })
  }
  func showTasks() { showPanel(.tasks) }
  func openWorkspaceFile(_ target: WorkspaceFileTarget) {
    if let open = tabRoutes?.openWorkspaceFile {
      open(target)
    } else {
      showPanel(.files)
    }
  }
  private func showPanel(_ tab: InspectorTab) { tabRoutes?.windowPanel?.show(tab) }
  func routed(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    if let tabRoutes {
      actions.openSideChat = { tabRoutes.openSideChat($0.id, $0.activity?.detail("question")) }
      actions.openChild = tabRoutes.openChild ?? tabRoutes.openSession
      actions.openSession = tabRoutes.openSession
    }
    SessionToolsAdapter.addSelectionActions(to: &actions, store: conversation, routes: toolRoutes)
    return actions
  }
  var actions: ConversationActions {
    let (conversation, openURL) = (
      conversation, openURLAction(with: opener, report: { failures.append($0) })
    )
    var actions = ConversationActions(
      openSession: openSession,
      openAttachment: { if let url = $0.reference.flatMap(URL.init(string:)) { openURL(url) } },
      openURL: openURL,
      respond: asyncAction { card, response in
        if let original = conversation.decisions.cards.first(where: { $0.id == card.id }) {
          await conversation.decisions.resolve(original, with: response)
        }
      },
      validateForm: { .fromCore(cards: conversation.decisions.cards, cardID: $0.id, values: $1) },
      dismissError: conversation.dismissErrors, retry: retry,
      resume: asyncAction { await conversation.recoverTurn(.resume) })
    (actions.loadOlder, actions.openSignIn) = (conversation.loadOlderHistory, openSignIn)
    actions.sessionTitle = sessionTitle
    if !ComposerAdapter.isReadOnly(conversation) {
      let composer = conversation.composer
      (actions.editSentMessage, actions.pendingSubmission, actions.viewerID) = (
        { composer.editSentMessage($0.text) }, { pendingSubmission(for: $0) }, server?.userId
      )
    }
    let link = SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID)
    actions.messageURL = { Self.messageURL($0, in: link) }
    actions.retryFailedTurn = { row in
      guard let recovery = row.activity?.recovery else { return }
      guard !conversation.isRunning else {
        failures.append("Wait for the current turn to finish before retrying.")
        return
      }
      Task { await conversation.recoverTurn(recovery == .continue ? .continue : .resume) }
    }
    return actions
  }
  var composerActions: ComposerActions {
    let (conversation, composer) = (conversation, conversation.composer)
    return ComposerActions(
      send: { [livenessSheets] in
        if let header = conversation.header, LivenessAdapter.resumesOnMachine(header),
          LivenessAdapter.liveness(header, runnerUnavailable: conversation.runnerUnavailable != nil)
            == .stranded
        {
          (livenessSheets.sendsDraftOnResume, livenessSheets.shown) = (true, .resume)
          return
        }
        sendDraft()
      },
      interrupt: asyncAction {
        local.isStopping = true
        await conversation.interrupt()
        local.isStopping = false
      },
      addAttachments: asyncAction {
        failures.append(contentsOf: await ComposerAdapter.add($0, to: composer))
      }, removeAttachment: { if let id = UInt64($0.id) { composer.removeAttachment(id) } },
      retryAttachment: asyncAction { if let id = UInt64($0.id) { await composer.upload(id) } },
      selectModel: asyncAction(composer.selectModel),
      selectEffort: asyncAction(composer.selectEffort),
      selectAgent: { agentID in
        if let reason = composer.harnessOptions.first(where: { $0.id == agentID })?
          .unavailableReason
        {
          failures.append(reason)
        } else {
          Task { await composer.switchHarness(to: agentID) }
        }
      }, acknowledgeUncertainDelivery: composer.acknowledgeUncertainSend,
      dismissDeliveryError: {
        local.dismissedSendError = composer.lastError
        composer.dismissConfigurationError()
        composer.discardUnsent()
      }, extras: nativeQueueActions(composerExtras, local.legacyQueue))
  }
  private func sendDraft() {
    local.dismissedSendError = nil
    let (conversation, newSession, routes) = (conversation, sessionActions.newSession, toolRoutes)
    Task { await SessionToolsAdapter.send(conversation, newSession: newSession, routes: routes) }
  }
  func addHostMoves(to actions: inout SessionLivenessActions, sheets: SessionLivenessSheets) {
    actions.sheets = sheets
    guard let header = conversation.header else { return }
    let liveness = LivenessAdapter.liveness(
      header, runnerUnavailable: conversation.runnerUnavailable != nil)
    let isOwnerOffline = if case .hostOffline(isOwner: true) = liveness { true } else { false }
    let switchesOnline =
      (header.permissionLevel ?? 4) >= 4 && !header.readOnly && !header.archived
      && header.settings?.hostId != nil
    if isOwnerOffline
      || (switchesOnline && SandboxAdapter.state(conversation, environment: hostEnvironment) == nil)
    {
      actions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: header.settings?.hostId),
        actions: hostMoveActions(offersSandboxes: true) {
          await switchHost($0, stoppingFirst: !isOwnerOffline)
        })
      if isOwnerOffline, let hostID = header.settings?.hostId,
        hostEnvironment(hostID) == .thisMachine, let useThisMachine,
        let url = server.flatMap({ URL(string: $0.baseUrl) })
      {
        actions.reconnectThisMachine = { await useThisMachine(url) }
      }
    }
    if LivenessAdapter.resumesOnMachine(header) {
      let workspace = summary?.workspace
      actions.resume = HostMoveRoute(
        kind: .resume(
          preferredHostID: nil, workspace: workspace?.hasPrefix("/") == true ? workspace : nil),
        actions: hostMoveActions { choice in
          let git =
            choice.branch.isEmpty
            ? nil
            : CreationGit(
              branchName: choice.branch,
              baseBranch: choice.baseBranch.isEmpty ? nil : choice.baseBranch,
              existingWorktree: false)
          do throws(CoreError) {
            try await conversation.resume(
              onHost: choice.hostID, workspace: choice.workspace, git: git)
          } catch { return .failed(error.message) }
          if sheets.sendsDraftOnResume {
            sheets.sendsDraftOnResume = false
            sendDraft()
          }
          return .moved
        })
    }
  }
  private func hostMoveActions(
    offersSandboxes: Bool = false,
    submit: @escaping @MainActor (HostMoveChoice) async -> HostMoveOutcome
  ) -> HostMoveActions {
    let conversation = conversation
    return HostMoveActions(
      loadHosts: {
        do throws(CoreError) {
          let hosts = try await conversation.hosts().map {
            HostMoveTarget(id: $0.hostId, name: $0.name, isOnline: $0.isAvailable)
          }
          guard offersSandboxes else { return .success(hosts) }
          let sandboxes = try await conversation.sandboxMoveOptions().compactMap { option in
            option.provider.map { HostMoveTarget.sandbox($0, name: option.label) }
          }
          return .success(sandboxes + hosts)
        } catch { return .failure(FolderBrowseError(error)) }
      }, home: { try? await conversation.hostDirectory(hostID: $0, path: nil).path },
      browse: { hostID, path in
        do throws(CoreError) {
          return .success(try await conversation.hostDirectory(hostID: hostID, path: path))
        } catch { return .failure(FolderBrowseError(error)) }
      }, submit: submit,
      sandboxProblem: { repository, branch in
        sandboxMoveProblem(repository: repository, branch: branch).map {
          HostMoveRepoProblem(isBranch: $0.field == .branch, message: $0.message)
        }
      })
  }
  private func switchHost(_ choice: HostMoveChoice, stoppingFirst: Bool) async -> HostMoveOutcome {
    if stoppingFirst {
      do throws(CoreError) { try await conversation.stopForHostSwitch() } catch {
        return .failed(
          "\(error.message) Check the current host and stop the session there, then try again.")
      }
    }
    do throws(CoreError) {
      if let sandbox = choice.sandbox {
        let moved = try await conversation.moveToSandbox(
          provider: sandbox.provider, repository: sandbox.repository, branch: sandbox.branch)
        return if case .unconfirmed(let error) = moved { .unconfirmed(error.message) } else {
          .moved
        }
      }
      let launch = try await conversation.switchHost(to: choice.hostID, workspace: choice.workspace)
      return if case .failed(let error) = launch { .stranded(error.message) } else { .moved }
    } catch {
      guard stoppingFirst else { return .failed(error.message) }
      return .stranded(
        "The session stopped, but the move didn't finish. Pick a host \u{2014} including the one "
          + "it came from \u{2014} and try again.\n\(error.message)")
    }
  }
  var openSignIn: @MainActor () async -> SignInOutcome {
    let conversation = conversation
    return {
      let link: SessionSignInLink
      do throws(CoreError) { link = try await conversation.signInLink() } catch {
        return .failed(error.message)
      }
      guard link.pending, let url = link.url.flatMap(URL.init(string:)) else { return .notPending }
      guard await signInOpener.open(url) else {
        return .failed("The browser did not open \(url.absoluteString).")
      }
      return .opened(code: link.code)
    }
  }
  var composerWatch: (@MainActor (Bool) async -> Void)? {
    guard showsWorkspaceFiles, let panel else { return nil }
    return { await panel.watchComposer(resumed: $0) }
  }
  var composerExtras: ComposerExtraActions {
    let conversation = conversation
    var extras = ComposerAdapter.extras(
      conversation.composer, isRunning: { conversation.isRunning }, reconnect: retry,
      prompts: { ComposerAdapter.prompts(conversation) })
    if let settings = conversation.header?.settings, !settings.isSideChat,
      settings.sideChatSourceId == nil
    {
      let composer = conversation.composer
      extras.pasteTarget = ComposerPasteTarget(owner: composer) {
        composer.stagePastedFile(filename: $0, mediaType: $1, data: $2, isTextPaste: $3).map(
          String.init)
      }
    }
    SessionToolsAdapter.add(to: &extras, store: conversation, summary: summary, routes: toolRoutes)
    if !ComposerAdapter.isReadOnly(conversation), let workflows {
      extras.runWorkflow = WorkflowComposerAdapter.runSource(
        composer: conversation.composer, store: workflows.store, sharing: workflows.sharing,
        blockedReason: { TasksAdapter.blockedReason(conversation) })
    }
    extras.designRequests = DesignRequestAdapter.actions(designOutbox)
    extras.liveness.fork = forkSession
    extras.dismissQuickAnswer = ComposerAdapter.dismissQuickAnswer(conversation)
    if !conversation.isClosed, !conversation.isOffline, let header = conversation.header,
      !header.isPlaceholder, header.settings?.closed != true, header.readOnly,
      (header.permissionLevel ?? 1) >= 1
    {
      extras.forkToContinue = extras.liveness.fork
    }
    addHostMoves(to: &extras.liveness, sheets: livenessSheets)
    let (signInOpener, serverURL) = (signInOpener, server?.baseUrl)
    extras.shellHint = {
      conversation.composer.shellInput(
        text: $0, permissionLevel: conversation.header?.permissionLevel)
    }
    extras.mcp = ComposerAdapter.mcpActions(
      conversation.composer.mcp, signIn: { await signInOpener.open($0) },
      openSettings: openSettingsAt.map { open in
        { @MainActor pane in open(.server(url: serverURL, pane: pane)) }
      },
      openHarness: openSettingsAt.map { open in
        { @MainActor focus in open(.harness(url: serverURL, focus: focus)) }
      })
    return extras
  }
  private var harnessTerminal: ConversationHarnessTerminal {
    ConversationHarnessTerminal(
      surface: harnessSurface, harness: conversation.header?.settings?.harness,
      error: terminals?.lastError, terminals: terminals,
      split: terminalSplitPanes(isRegularWidth: isRegularWidth)
        ?? keptTerminalSplit(isRegularWidth: isRegularWidth),
      attachShell: { [terminals, conversation] in
        terminals?.controller(
          for: $0, permissionLevel: conversation.header?.permissionLevel,
          hostID: conversation.header?.settings?.hostId)
      }, report: { failures.append($0) }, opener: TerminalLinkOpener(opener.open))
  }
  func attachHarness() {
    guard let terminals else { return }
    if terminals.terminals.harness != .notTerminalFirst { tabRoutes?.applyDefaultView?() }
    harnessSurface = terminals.harnessController(
      permissionLevel: conversation.header?.permissionLevel,
      hostID: conversation.header?.settings?.hostId)
    let store = terminals.terminals
    if terminalSplitPanes(isRegularWidth: true) != nil, !store.knowsDeclaredTerminalNames {
      Task { await store.loadDeclaredTerminalNames() }
    }
  }
}
extension ConversationContainer {
  func terminalSplitPanes(isRegularWidth: Bool) -> TerminalSplitPanes? {
    guard offersTerminalSplit, isRegularWidth, let terminals, isSessionOwner,
      case .ready = terminals.terminals.harness
    else { return nil }
    return terminalSplits.panes(of: conversation.sessionID)
  }
  func keptTerminalSplit(isRegularWidth: Bool) -> TerminalSplitPanes? {
    guard offersTerminalSplit, isRegularWidth, let terminals, isSessionOwner else { return nil }
    let harness = terminals.terminals.harness
    if case .notTerminalFirst = harness { return nil }
    if case .ready = harness { return nil }
    let panes = terminalSplits.panes(of: conversation.sessionID)
    let listed = Set(terminals.terminals.rows.map(\.terminal.id))
    let shells = panes.state?.layout.keys.compactMap(\.shellID) ?? []
    return shells.contains(where: listed.contains) ? panes : nil
  }
  func terminalSplitControls(isRegularWidth: Bool, report: @escaping IDAction)
    -> TerminalSplitControls?
  {
    guard let panes = terminalSplitPanes(isRegularWidth: isRegularWidth),
      let store = terminals?.terminals
    else { return nil }
    let defaults = terminalSplits.defaults
    let shells = Self.splitShells(
      store.declaredTerminalNames, preferred: PreferredTerminal.stored(in: defaults))
    guard !shells.isEmpty else { return nil }
    return TerminalSplitControls(
      panes: panes, shells: shells, isBusy: store.isBusy,
      split: asyncAction { axis, shell in
        defaults.set(shell, forKey: PreferredTerminal.key)
        guard let created = await store.create(shell) else {
          report("Couldn\u{2019}t open a shell: \(store.lastError?.message ?? "unknown error")")
          return
        }
        panes.split(with: created.id, axis: axis)
      },
      close: { key in
        guard let id = key.shellID else { return }
        if store.rows.contains(where: { $0.terminal.id == id }) {
          panes.closingShell = id
        } else {
          panes.remove(key)
        }
      })
  }
  static func splitShells(_ declared: [String], preferred: String?) -> [String] {
    guard let first = PreferredTerminal.resolve(declared, preferred: preferred) else { return [] }
    return [first] + declared.filter { $0 != first }
  }
  var decisionBrowserAction: DecisionBrowserAction? {
    tabRoutes?.openBrowserHandoff.map { open in
      DecisionBrowserAction { id in
        guard let card = conversation.decisions.cards.first(where: { $0.id == id }),
          let page = card.browserHandoff
        else { return }
        open(card.targetSessionId, page.tabId, page.remote)
      }
    }
  }
  var showsWorkspaceFiles: Bool {
    conversation.header?.workspaceFilesAllowed == true && workspace?.environmentIsAbsent != true
  }
  private func showPullRequestTab(_ url: String?) -> Bool {
    guard let open = tabRoutes?.openPullRequest else { return false }
    open(url)
    return true
  }
  static func mentionSearch(_ workspace: WorkspaceStore)
    -> @MainActor (String) async throws -> [String]
  {
    let entry: (OmnigentCoreFFI.WorkspaceEntry) -> MentionEntry = {
      MentionEntry(path: $0.path, name: $0.name, isDirectory: $0.kind == .directory)
    }
    return { query in
      let slash = query.lastIndex(of: "/")
      let folder = slash.map { String(query[..<$0]) } ?? ""
      let filter = slash.map { String(query[query.index(after: $0)...]) } ?? query
      let listing = try await workspace.listDirectory(folder, after: nil).entries
      let matches = filter.isEmpty ? [] : try await workspace.searchPaths(query).entries
      return ComposerStore.mentionRows(
        query: query, listing: listing.map(entry), matches: matches.map(entry))
    }
  }
  static func messageURL(_ row: OmnigentUIComponents.Row, in session: URL?) -> URL? {
    guard let session, !row.isEphemeral,
      var components = URLComponents(url: session, resolvingAgainstBaseURL: false)
    else { return nil }
    let id = row.role == .user ? row.id : (row.responseId ?? row.id)
    components.queryItems =
      (components.queryItems ?? []).filter { $0.name != "message" } + [
        URLQueryItem(name: "message", value: id)
      ]
    return components.url
  }
  static func menuContext(
    _ list: ListStore, session: CoreSession?, sideChatOf source: String? = nil
  ) -> SessionMenuContext {
    func ref(_ id: String?) -> CreatingSession? {
      id.map { CreatingSession(id: $0, title: list.title(of: $0)) }
    }
    if let source { return SessionMenuContext(parent: ref(source)) }
    guard let session else { return SessionMenuContext() }
    let groups = list.members(of: [session])
    let projects = list.projects.map {
      SessionProject(
        id: $0.id ?? "label:\($0.name)", name: $0.name, sessionIds: [], projectID: $0.id,
        icon: $0.icon, isMuted: $0.muted)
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
    let viewer = ConversationAdapter.viewer(server)
    (state.shareUnavailableReason, state.viewerName) = (shareUnavailableReason, viewer)
    state.isShared = ConversationAdapter.isShared(
      owner: summary?.owner, viewer: viewer, grants: local.shareStore?.grants.value ?? [])
    state.sandbox = SandboxAdapter.state(conversation, environment: hostEnvironment)
    if state.sandbox != nil, manageRuntime != nil {
      state.sandbox?.operations.append(SandboxAdapter.runtime)
    }
    state.executionContext = ComposerAdapter.context(conversation, server: server)
    let filePanel = showsWorkspaceFiles ? panel : nil
    let pullRequest = SessionToolsAdapter.pullRequestLabel(filePanel)
    var prTray = ComposerTray()
    SessionToolsAdapter.setPullRequests(filePanel, label: pullRequest, on: &prTray)
    (state.pullRequestLabel, state.pullRequestStatus, state.pullRequestPreview) = (
      prTray.pullRequest, prTray.pullRequestStatus, prTray.pullRequestPreview
    )
    state.backgroundIndicators = SessionToolsAdapter.indicators(conversation, screen: state)
    (state.chatPullRequestReferences, state.browserTarget) = (
      PullRequestAdapter.chatReferences(panel),
      BrowserTargetAdapter.state(panel, isShared: state.isShared)
    )
    if let terminals { state.terminal = TerminalAdapter.status(terminals.terminals.harness) }
    state.terminalKeepsPanes = keptTerminalSplit(isRegularWidth: isRegularWidth) != nil
    state.agentInfo = conversation.agentInfo
    return state
  }
  var taskMarkerLinks: TaskMarkerLinks {
    TasksAdapter.point(markerLinks, tasks: tasks, conversation: conversation, showTasks: showTasks)
  }
  func makeBaseExtras(
    sessionActions: SessionListActions, shareStore: ShareStore?,
    forkActions: @escaping @MainActor () -> ForkActions,
    navigation: SessionCommandActions = .init(), exportTranscript: @escaping VoidAction,
    isRegularWidth: Bool, report: @escaping IDAction
  ) -> ConversationExtras {
    let share: (state: ShareViewState, actions: ShareActions)? =
      if offersShare, let shareStore {
        {
          let link = SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID)
          let actions = ShareAdapter.actions(shareStore, openAutomation: openAutomationSharing)
          return (ShareAdapter.state(shareStore, link: link), actions)
        }()
      } else { nil }
    var extras = ConversationExtras(
      sessionActions: sessionActions, sandbox: sandboxActions, share: share,
      forkActions: forkActions, navigation: navigation, menuContext: menuContext,
      exportTranscript: exportTranscript, shareOpened: asyncAction { await shareStore?.load() })
    extras.showsWorkspaceFiles = showsWorkspaceFiles
    extras.agentCosts = AgentTreeAdapter.costSource(conversation)
    extras.overviewChanges =
      showsWorkspaceFiles
      ? workspace.map { store in
        SessionChangesSummarySource(id: conversation.sessionID) { try? await store.changes() }
      } : nil
    extras.chooseBrowserTarget = BrowserTargetAdapter.chooser(panel, report: report)
    extras.terminalSplit = terminalSplitControls(isRegularWidth: isRegularWidth, report: report)
    let routes = toolRoutes
    (extras.openPullRequests, extras.openPullRequest) = (
      routes.showPullRequests, routes.showPullRequest
    )
    var liveness = SessionLivenessActions()
    addHostMoves(to: &liveness, sheets: livenessSheets)
    extras.switchHost = liveness.switchHost
    if liveness.sheets != nil {
      extras.reconnectHost = { [livenessSheets] in livenessSheets.shown = .reconnect }
    }
    return extras
  }
  var forkActions: ForkActions {
    forkFlow.actions(open: tabRoutes?.openSession ?? openSession) { failures.append($0) }
  }
  func extras(sharing shareStore: ShareStore? = nil) -> ConversationExtras {
    var sessionActs = sessionActions
    if let fork = forkSession { sessionActs.fork = { _ in fork() } }
    var extras = makeBaseExtras(
      sessionActions: sessionActs, shareStore: shareStore,
      forkActions: { forkActions }, navigation: navigation,
      exportTranscript: {
        TranscriptExport.read(conversation, into: { export = $0 }, report: { failures.append($0) })
      }, isRegularWidth: isRegularWidth, report: { failures.append($0) })
    var liveness = SessionLivenessActions()
    addHostMoves(to: &liveness, sheets: livenessSheets)
    (extras.switchHost, extras.executionLogs, extras.showTasks) = (
      liveness.switchHost, ExecutionLogsAdapter.source(conversation), showTasks
    )
    extras.tasksPreview = { [tasks, conversation, summary] in
      TasksAdapter.preview(tasks: tasks, conversation: conversation, summary: summary)
    }
    if let panel = tabRoutes?.windowPanel {
      extras.showPanelTab = panel.show
      extras.togglePanel = panel.toggle
    }
    return extras
  }
  private func beginFork(_ context: ForkContext) { Task { await openFork(context) } }
  private func openFork(_ context: ForkContext) async {
    guard let makeForkStore else { return }
    await forkFlow.begin(
      context, requests: forkRequests,
      route: ForkResultRoute(
        open: tabRoutes?.openSession ?? openSession, report: { failures.append($0) }),
      makeStore: makeForkStore)
  }
  var forkSource: CoreSession? {
    guard makeForkStore != nil, let summary, forkUnavailableReason(source: summary) == nil else {
      return nil
    }
    return summary
  }
  var forkSession: VoidAction? {
    forkSource.map { source in
      { @MainActor in beginFork(ForkContext(source: source, upToResponseID: nil, kind: .session)) }
    }
  }
  func forkable(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    func ctx(_ source: CoreSession, _ elsewhere: Bool) -> ForkContext {
      ForkContext(
        source: source, upToResponseID: nil, kind: elsewhere ? .anotherDirectory : .session)
    }
    if let source = forkSource {
      actions.forkToRecover = { beginFork(ctx(source, $0)) }
    } else if summary == nil, let header = conversation.header, !conversation.isClosed,
      (header.permissionLevel ?? 1) >= 1, makeForkStore != nil, let recoverySourceStore
    {
      let (id, coordinator) = (conversation.sessionID, forkRequests ?? forkFlow.requests)
      if let owner = coordinator.owner() {
        actions.forkToRecover = asyncAction { elsewhere in
          guard owner == coordinator.owner(), let sourceStore = recoverySourceStore() else {
            return
          }
          await forkFlow.resolveRecoverySource(
            id, isCurrent: { !conversation.isClosed && owner == coordinator.owner() },
            load: sourceStore.nestedSource, report: { failures.append($0) },
            use: { await openFork(ctx($0, elsewhere)) })
        }
      }
    }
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
  func openURLAction(with opener: ExternalURLOpener? = nil, report: @escaping IDAction)
    -> @MainActor (URL) -> Void
  {
    let opener = opener ?? self.opener
    return asyncAction { url in
      if !(await opener.open(url)) { report("Could not open \(url.absoluteString).") }
    }
  }
}
@Observable final class ConversationLocals {
  let showsGoal = NativeValue.local(false)
  let rowProjection = ConversationRowsProjection()
  let composerPreferences = NativeValue.local(StoredComposerPreferences.stored())
  let legacyQueue = ClaudeQueuePresentation()
  var isStopping = false
  var dismissedSendError: CoreError?
  var harnessSurface: TerminalSurfaceController?
  var export: TranscriptExport?
  var shareStore: ShareStore?
  @ObservationIgnored private var boundComposer: ComposerStore?
  private var draftText: String {
    get { boundComposer?.text ?? "" }
    set { if boundComposer?.text != newValue { boundComposer?.text = newValue } }
  }
  func draft(for composer: ComposerStore) -> ComposerDraft {
    boundComposer = composer
    return ComposerDraft { NativeValue.bind(self, \.draftText) }
  }
}
final class ConversationDialogs {
  private struct ExportKey: Hashable {
    let sessionID: String
    let kept: ObjectIdentifier?
  }
  private let (exports, alerts) = (Watch(), Watch())
  private var presenting = false
  func update(
    _ chat: ConversationContainer, kept: SessionChromeState? = nil, in context: ViewContext
  ) {
    let (failures, sessionID) = (kept?.failures ?? chat.failureList, chat.conversation.sessionID)
    exports.start(
      key: ExportKey(sessionID: sessionID, kept: kept.map(ObjectIdentifier.init)),
      { kept.map(\.export) ?? chat.export },
      deliver: { document in
        guard let document else { return }
        if let kept { kept.export = nil } else { chat.export = nil }
        document.save("\(sessionID).jsonl", in: context) {
          TranscriptExport.finished($0) { failures.messages.append($0) }
        }
      })
    alerts.bind(
      key: ObjectIdentifier(failures),
      { failures.messages },
      update: { [weak self] _ in
        guard let self, !presenting, !failures.messages.isEmpty else { return }
        let shown = failures.messages
        presenting = context.acknowledge(
          "Something Went Wrong", message: shown.joined(separator: "\n")
        ) { [weak self] in
          self?.presenting = false
          if failures.messages.starts(with: shown) { failures.messages.removeFirst(shown.count) }
        }
      })
  }
  func stop() { cancelAll(alerts, exports) }
}
final class ConversationRead<Key: Equatable> {
  private var (key, task): (Key?, Task<Void, Never>?) = (nil, nil)
  deinit { task?.cancel() }
  func update(_ next: Key?, read: @escaping @MainActor (Key) async -> Void) {
    guard key != next else { return }
    stop()
    guard let next else { return }
    (key, task) = (next, Task { if !Task.isCancelled { await read(next) } })
  }
  func stop() {
    task?.cancel()
    (task, key) = (nil, nil)
  }
}
extension FolderBrowseError { init(_ error: CoreError) { self.init(message: error.message) } }
@Observable final class ConversationModeRoute {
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
  func mode(_ remembered: SessionViewChoice?, _ source: NativeValue<ConversationModeRoute>)
    -> NativeValue<SessionViewMode>
  {
    self.remembered = remembered
    return source.mode
  }
}
final class WorkspacePanelReader {
  private let (changes, loading) = (Watch(), ConversationRead<Read>())
  private struct Read: Equatable {
    let session: ObjectIdentifier
    let reconnections: Int
  }
  private struct ReaderKey: Hashable {
    let conversation, health: ObjectIdentifier?
  }
  func update(chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    let key = ReaderKey(
      conversation: chat.map { ObjectIdentifier($0.conversation) },
      health: chat?.connectionHealth.map(ObjectIdentifier.init))
    changes.bind(key: key) { () -> Read? in
      chat.flatMap { chat in
        guard chat.conversation.header?.workspaceFilesAllowed == true,
          chat.connectionHealth?.reachability.isDisrupted != true
        else { return nil }
        return Read(
          session: ObjectIdentifier(chat.conversation),
          reconnections: chat.connectionHealth?.reconnections ?? 0)
      }
    } update: { [weak self] key in
      self?.loading.update(key) { read in
        guard let chat else { return }
        await chat.workspace?.checkPanelEnvironment(reconnections: read.reconnections)
        guard !Task.isCancelled, chat.showsWorkspaceFiles, kept?.hasReadPullRequests != true else {
          return
        }
        kept?.hasReadPullRequests = true
        await chat.panel?.reloadPullRequests()
      }
    }
  }
  func stop() {
    loading.stop()
    changes.cancel()
  }
}
final class ConversationPanelEffects {
  private let (reader, browser) = (WorkspacePanelReader(), ConversationRead<ObjectIdentifier>())
  private let turns = Watch()
  private var wasRunning = false
  private weak var store: ChatStore?
  func update(_ chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    if store !== chat?.conversation { stop() }
    guard let chat else { return }
    store = chat.conversation
    reader.update(chat: chat, kept: kept)
    browser.update(chat.panel.map(ObjectIdentifier.init)) { _ in
      if let kept, kept.shareStore == nil { kept.shareStore = chat.makeShareStore?() }
      await chat.panel?.loadBrowserTarget()
    }
    turns.bind(
      key: ObjectIdentifier(chat.conversation),
      { chat.conversation.isRunning },
      update: { [weak self] running in
        guard let self else { return }
        if wasRunning, !running {
          if chat.showsWorkspaceFiles { Task { await chat.panel?.reloadPullRequests() } }
          Task { await chat.panel?.loadBrowserTarget() }
        }
        wasRunning = running
      })
  }
  func stop() {
    reader.stop()
    browser.stop()
    turns.cancel()
    (wasRunning, store) = (false, nil)
  }
}
nonisolated struct StoredComposerPreferences: Equatable {
  var submitWithCommandReturn, alwaysSteer: Bool
  @MainActor static func stored(in defaults: UserDefaults = .standard) -> Self {
    Self(
      submitWithCommandReturn: defaults.bool(
        forKey: ComposerPreferences.submitWithCommandReturnKey),
      alwaysSteer: defaults.object(forKey: ComposerPreferences.alwaysSteerKey) as? Bool ?? true)
  }
}
@MainActor final class ComposerPreferencesReader {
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
extension PullRequestAdapter {
  static func chatReferences(_ panel: PanelStore?) -> ChatPullRequestReferences {
    let linked = panel?.pullRequests.value?.pullRequests ?? panel?.referenceInfo?.linked ?? []
    return ChatPullRequestReferences(
      workspaceHost: panel?.referenceInfo?.workspaceHost,
      links: linked.filter(\.hashReferences).map { ($0.number, $0.url) })
  }
}
