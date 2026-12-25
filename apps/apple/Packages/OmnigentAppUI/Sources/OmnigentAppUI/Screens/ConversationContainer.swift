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
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

@Observable final class ConversationFailures { var messages: [String] = [] }
struct TranscriptExport: Sendable {
  static let contentType = UTType(filenameExtension: "jsonl") ?? .json
  let text: String
  @MainActor static func read(
    _ conversation: ConversationStore, into take: @escaping @MainActor (Self) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) {
    Task {
      do throws(CoreError) {
        take(Self(text: try await conversation.exportTranscript()))
      } catch { report("Could not export the transcript: \(error.message)") }
    }
  }
  @MainActor
  static func finished(_ result: Result<URL, any Error>, report: @MainActor (String) -> Void) {
    if case .failure(let error) = result {
      report("Could not save the transcript: \(error.localizedDescription)")
    }
  }
  @MainActor func save(
    _ name: String, in context: NativeViewContext,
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
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  let terminals: TerminalStore?
  let workspace: WorkspaceBrowserModel?
  let panel: SessionPanelStore?
  var tasks: SessionTasksStore?
  var workflows: TasksAdapter.Workflows?
  var transcriptFocus: TranscriptFocus?
  let changedFilesRevision: @MainActor () -> Int
  let navigation: SessionCommandActions
  let opener: ExternalURLOpener
  var signInOpener = ExternalURLOpener.system
  let openSession: @MainActor (String) -> Void
  let retry: @MainActor () -> Void
  var server: OmnigentCoreFFI.ConnectedServer?
  var connectionHealth: ConnectionHealth?
  var hostEnvironment: @MainActor (String) -> SessionEnvironment? = { _ in nil }
  var sessionTitle: @MainActor (String) -> String? = { _ in nil }
  var nameRequesters: ((inout [OmnigentUIComponents.DecisionCard]) -> Void)?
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
  var openAutomationSharing: (@MainActor (String) -> Void)?
  var offersTerminalSplit = false
  var terminalSplits = TerminalSplitRegistry.shared
  var useThisMachine: UseThisMachineAction? { context.useThisMachine }
  var linkedWorkspace: WorkspaceBrowserModel?
  var designOutbox: DesignRequestOutbox?
  var modeRoute = ConversationModeRoute()
  var failureList = ConversationFailures()
  var forkFlow = ForkFlow()
  var livenessSheets = SessionLivenessSheets()
  var markerLinks = TaskMarkerLinks()
  var context = NativeViewContext()
  var workspaceViews = WorkspacePanelViews()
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
  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = NativeSlot(content: nil)
    update(host, in: context)
    return host
  }
  func update(_ view: NativeView, in context: NativeViewContext) {
    guard let host = view as? NativeSlot else { return }
    if let mounted = host.content as? ConversationHost, mounted.input.conversation === conversation
    {
      mounted.apply(self, in: context)
    } else {
      host.content = ConversationHost(self, in: context)
    }
  }
  func keepingState(of previous: Self) -> Self {
    var next = self
    (next.modeRoute, next.failureList, next.forkFlow, next.livenessSheets) = (
      previous.modeRoute, previous.failureList, previous.forkFlow, previous.livenessSheets
    )
    (next.markerLinks, next.workspaceViews, next.local) = (
      previous.markerLinks, previous.workspaceViews, previous.local
    )
    return next
  }
  func screen(_ screen: ConversationViewState) -> ConversationScreen {
    ConversationScreen(
      state: screen, composer: composerState(screen),
      draft: local.draft(for: conversation.composer), showsInspector: showsInspector,
      inspectorTab: local.inspectorTab,
      mode: modeRoute.mode(tabRoutes?.viewChoice, .constant(modeRoute)),
      fork: NativeValue.bind(forkFlow, \.sheet), actions: routed(forkable(actions)),
      composerActions: composerActions, extras: extras(sharing: local.shareStore),
      liveRows: ConversationAdapter.liveRows(conversation, projection: local.rowProjection),
      updateTerminal: { harnessTerminal.update($0, in: $1) },
      terminal: { harnessTerminal.makeView(in: $0) })
  }
  var showsInspector: NativeValue<Bool> {
    local.panelRoute.isShown(
      default: local.panelDefault, isSheet: !AppPlatform.isMac && context.layoutWidth == .compact,
      .constant(local.panelRoute))
  }
  private func composerState(_ screen: ConversationViewState) -> ComposerViewState {
    var composer = ComposerAdapter.state(
      conversation, isStopping: local.isStopping, dismissedError: local.dismissedSendError,
      server: server,
      submitWithCommandReturn: local.composerPreferences.value.submitWithCommandReturn,
      windowShowsOutage: connectionHealth.map(ConnectionIssuesBanner.showsOutage) ?? false)
    applyTerminalQueue(local.legacyQueue, to: &composer)
    (composer.prefersSteer, composer.designRequests) = (
      local.composerPreferences.value.alwaysSteer,
      DesignRequestAdapter.rows(designOutbox, in: conversation.sessionID)
    )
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
    return composer
  }
  func makeToolRoutes(
    open: @escaping @MainActor (String) -> Void,
    showPullRequestsPanel: @escaping @MainActor () -> Void,
    showGoal: @escaping @MainActor () -> Void, report: @escaping @MainActor (String) -> Void
  ) -> SessionToolsAdapter.Routes {
    SessionToolsAdapter.Routes(
      openSession: open, openNewSideChat: tabRoutes?.openNewSideChat,
      awaitForkedSideChat: tabRoutes?.awaitForkedSideChat,
      showPullRequests: { if !showPullRequestTab(nil) { showPullRequestsPanel() } },
      showGoal: showGoal, report: report,
      showPullRequest: { [panel] url in
        if showPullRequestTab(url) { return }
        showPullRequestsPanel()
        Task { await panel?.showPullRequest(url) }
      })
  }
  var toolRoutes: SessionToolsAdapter.Routes {
    makeToolRoutes(
      open: tabRoutes?.openSession ?? openSession,
      showPullRequestsPanel: { if showsWorkspaceFiles { showPanel(.pullRequests) } },
      showGoal: { local.showsGoal.value = true }, report: { failures.append($0) })
  }
  func showTasks() { showPanel(.tasks) }
  private func showPanel(_ tab: InspectorTab) {
    if let panel = tabRoutes?.windowPanel {
      panel.show(tab)
    } else {
      (local.inspectorTab.value, local.panelRoute.choice) = (tab, .open)
    }
  }
  func routed(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    if let tabRoutes {
      actions.openSideChat = { tabRoutes.openSideChat($0.id, $0.activity?.detail("question")) }
      (actions.openChild, actions.openSession) = (
        tabRoutes.openChild ?? tabRoutes.openSession, tabRoutes.openSession
      )
    }
    SessionToolsAdapter.addSelectionActions(to: &actions, store: conversation, routes: toolRoutes)
    return actions
  }
  var actions: ConversationActions {
    let (conversation, opener) = (conversation, opener)
    var actions = ConversationActions(
      openSession: openSession,
      openAttachment: {
        if let url = $0.reference.flatMap(URL.init(string:)) { open(url, with: opener) }
      }, openURL: { open($0, with: opener) },
      respond: asyncAction { card, response in
        if let original = conversation.decisions.cards.first(where: { $0.id == card.id }) {
          await conversation.decisions.resolve(original, with: response)
        }
      },
      validateForm: { .fromCore(cards: conversation.decisions.cards, cardID: $0.id, values: $1) },
      dismissError: conversation.dismissErrors, retry: retry,
      resume: asyncAction { await conversation.recoverTurn(.resume) })
    (actions.loadOlder, actions.openSignIn, actions.sessionTitle) = (
      conversation.loadOlderHistory, openSignIn, sessionTitle
    )
    if !ComposerAdapter.isReadOnly(conversation) {
      let composer = conversation.composer
      actions.editSentMessage = { composer.editSentMessage($0.text) }
      actions.pendingSubmission = { pendingSubmission(for: $0) }
      actions.viewerID = server?.userId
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
      send: { [livenessSheets] in if !holdsSendForResume(livenessSheets) { sendDraft() } },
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
  func addHostMoves(to actions: inout SessionLivenessActions, sheets: SessionLivenessSheets)
  {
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
        actions: hostMoveActions { await resumeOnHost($0, sheets: sheets) })
    }
  }
  private func holdsSendForResume(_ sheets: SessionLivenessSheets) -> Bool {
    guard let header = conversation.header, LivenessAdapter.resumesOnMachine(header),
      LivenessAdapter.liveness(header, runnerUnavailable: conversation.runnerUnavailable != nil)
        == .stranded
    else { return false }
    (sheets.sendsDraftOnResume, sheets.shown) = (true, .resume)
    return true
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
  private func resumeOnHost(_ choice: HostMoveChoice, sheets: SessionLivenessSheets) async
    -> HostMoveOutcome
  {
    let git =
      choice.branch.isEmpty
      ? nil
      : CreationGit(
        branchName: choice.branch, baseBranch: choice.baseBranch.isEmpty ? nil : choice.baseBranch,
        existingWorktree: false)
    do throws(CoreError) {
      try await conversation.resume(onHost: choice.hostID, workspace: choice.workspace, git: git)
    } catch { return .failed(error.message) }
    if sheets.sendsDraftOnResume {
      sheets.sendsDraftOnResume = false
      sendDraft()
    }
    return .moved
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
    return { await panel.watch(.composer, resumed: $0) }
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
    if let panel {
      let composer = conversation.composer
      extras.openReviewComment = { id in
        guard let comment = composer.reviewComments.first(where: { $0.id == id }) else { return }
        if showsWorkspaceFiles { showPanel(.pullRequests) }
        Task { await panel.revealLocalComment(comment) }
      }
      extras.deleteReviewComment = asyncAction(panel.deleteLocalComment)
    }
    if !ComposerAdapter.isReadOnly(conversation), let workflows {
      extras.runWorkflow = WorkflowComposerAdapter.runSource(
        composer: conversation.composer, store: workflows.store, sharing: workflows.sharing,
        blockedReason: { TasksAdapter.blockedReason(conversation) })
    }
    extras.designRequests = DesignRequestAdapter.actions(designOutbox)
    let fork = forkSession
    extras.liveness.fork = fork
    if !conversation.isClosed, !conversation.isOffline, let header = conversation.header,
      !header.isPlaceholder, header.settings?.closed != true, header.readOnly,
      (header.permissionLevel ?? 1) >= 1
    {
      extras.forkToContinue = fork
    }
    addHostMoves(to: &extras.liveness, sheets: livenessSheets)
    let (signInOpener, serverURL) = (signInOpener, server?.baseUrl)
    extras.dismissQuickAnswer = ComposerAdapter.dismissQuickAnswer(conversation)
    extras.shellHint = {
      conversation.composer.shellInput(
        text: $0, permissionLevel: conversation.header?.permissionLevel)
    }
    let openSettings: (@MainActor (ServerSettingsPane) -> Void)? =
      if let open = openSettingsAt { { open(.server(url: serverURL, pane: $0)) } } else { nil }
    let openHarness: (@MainActor (HarnessSettingsFocus) -> Void)? =
      if let open = openSettingsAt { { open(.harness(url: serverURL, focus: $0)) } } else { nil }
    extras.mcp = ComposerAdapter.mcpActions(
      conversation.composer.mcp, signIn: { await signInOpener.open($0) },
      openSettings: openSettings, openHarness: openHarness)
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
    switch terminals.terminals.harness {
    case .notTerminalFirst, .ready: return nil
    case .startingUp, .unavailable: break
    }
    let panes = terminalSplits.panes(of: conversation.sessionID)
    let listed = Set(terminals.terminals.rows.map(\.terminal.id))
    let shells = panes.state?.layout.keys.compactMap(\.shellID) ?? []
    return shells.contains(where: listed.contains) ? panes : nil
  }
  func terminalSplitControls(
    isRegularWidth: Bool, report: @escaping @MainActor (String) -> Void
  ) -> TerminalSplitControls? {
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
  private func showPullRequestTab(_ url: String?) -> Bool {
    guard panel?.usesHostPullRequests == true, let open = tabRoutes?.openPullRequest else {
      return false
    }
    open(url)
    return true
  }
  static func mentionSearch(_ workspace: WorkspaceBrowserModel)
    -> @MainActor (String) async throws -> [String]
  {
    let source = workspace.source
    let entry: (OmnigentWorkspaceUI.WorkspaceEntry) -> MentionEntry = {
      MentionEntry(path: $0.path, name: $0.name, isDirectory: $0.kind == .directory)
    }
    return { query in
      let slash = query.lastIndex(of: "/")
      let folder = slash.map { String(query[..<$0]) } ?? ""
      let filter = slash.map { String(query[query.index(after: $0)...]) } ?? query
      do throws(WorkspaceFailure) {
        let listing = try await source.listDirectory(folder, after: nil).entries
        let matches = filter.isEmpty ? [] : try await source.searchPaths(query).entries
        return ComposerStore.mentionRows(
          query: query, listing: listing.map(entry), matches: matches.map(entry))
      } catch { throw CoreError.InvalidState(message: error.message) }
    }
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
    (state.shareUnavailableReason, state.viewerName, state.isShared) = (
      shareUnavailableReason, viewer,
      ConversationAdapter.isShared(
        owner: summary?.owner, viewer: viewer, grants: local.shareStore?.grants.value ?? [])
    )
    state.sandbox = SandboxAdapter.state(conversation, environment: hostEnvironment)
    if state.sandbox != nil, manageRuntime != nil {
      state.sandbox?.operations.append(SandboxAdapter.runtime)
    }
    (state.chatPullRequestReferences, state.browserTarget) = (
      PullRequestAdapter.chatReferences(panel),
      BrowserTargetAdapter.state(panel, isShared: state.isShared)
    )
    if let terminals { state.terminal = TerminalAdapter.status(terminals.terminals.harness) }
    (state.terminalKeepsPanes, state.agentInfo) = (
      keptTerminalSplit(isRegularWidth: isRegularWidth) != nil, conversation.agentInfo
    )
    return state
  }
  func workspaceSlots(routes: SessionToolsAdapter.Routes) -> WorkspaceSlots {
    let adapter = AgentTreePanelHost(conversation: conversation, open: routes.openSession)
    let agents =
      workspaceViews.agents.map {
        adapter.update($0, in: context)
        return $0
      } ?? adapter.makeView(in: context)
    workspaceViews.agents = agents
    let fileSandbox: WorkspaceListSandbox =
      if let launch = SandboxAdapter.launchNote(conversation.header?.sandboxLaunch) {
        launch.standing == .progress ? .starting : .available
      } else {
        switch PullRequestSandbox.of(conversation.header) {
        case .awake: .available
        case .asleep: .asleep
        case .starting: .starting
        }
      }
    let (tasks, conversation, summary, workflows, focus) = (
      tasks, conversation, summary, workflows, transcriptFocus
    )
    let taskRoutes = TasksAdapter.Routes(
      showRow: { focus?.focus($0, in: conversation.sessionID) }, report: routes.report)
    let tasksSlot = TasksSlot(
      isShown: { TasksAdapter.showsTab(tasks: tasks, conversation: conversation) },
      content: {
        var content = TasksAdapter.content(
          tasks: tasks, conversation: conversation, summary: summary, routes: taskRoutes)
        TasksAdapter.addWorkflows(
          to: &content, tasks: tasks, conversation: conversation, summary: summary,
          workflows: workflows)
        return content
      })
    return WorkspacePanelSlots(
      workspace: workspace,
      sessionURL: SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID),
      panel: panel, terminals: terminals, tabRoutes: tabRoutes, terminalNames: terminalNames,
      permissionLevel: conversation.header?.permissionLevel,
      showsWorkspaceFiles: showsWorkspaceFiles, canEdit: !(conversation.header?.readOnly ?? false),
      pullRequestSandbox: .of(conversation.header), fileSandbox: fileSandbox,
      newSideChat: SessionToolsAdapter.sideChat(conversation, routes: routes), agents: agents,
      tasks: tasksSlot, composer: conversation.composer, report: routes.report, context: context,
      views: workspaceViews
    ).slots
  }
  var taskMarkerLinks: TaskMarkerLinks {
    TasksAdapter.point(markerLinks, tasks: tasks, conversation: conversation, showTasks: showTasks)
  }
  func makeBaseExtras(
    sessionActions: SessionListActions, slots: WorkspaceSlots, shareStore: ShareStore?,
    forkActions: @escaping @MainActor () -> ForkActions,
    navigation: SessionCommandActions = .init(), exportTranscript: @escaping @MainActor () -> Void,
    isRegularWidth: Bool, report: @escaping @MainActor (String) -> Void
  ) -> ConversationExtras {
    let share: (state: ShareViewState, actions: ShareActions)? =
      if offersShare, let shareStore {
        {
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
        }()
      } else { nil }
    var extras = ConversationExtras(
      sessionActions: sessionActions, slots: slots, sandbox: sandboxActions, share: share,
      forkActions: forkActions, navigation: navigation, menuContext: menuContext,
      exportTranscript: exportTranscript, shareOpened: asyncAction { await shareStore?.load() })
    (extras.agentCosts, extras.overviewChanges, extras.chooseBrowserTarget, extras.terminalSplit) =
      (
        AgentTreeAdapter.costSource(conversation),
        slots.showsWorkspaceFiles ? workspace?.changes : nil,
        BrowserTargetAdapter.chooser(panel, report: report),
        terminalSplitControls(isRegularWidth: isRegularWidth, report: report)
      )
    return extras
  }
  var forkActions: ForkActions {
    forkFlow.actions(open: tabRoutes?.openSession ?? openSession) { failures.append($0) }
  }
  func extras(sharing shareStore: ShareStore? = nil) -> ConversationExtras {
    let slots: WorkspaceSlots =
      if tabRoutes?.windowPanel != nil {
        {
          var empty = WorkspaceSlots()
          empty.showsWorkspaceFiles = showsWorkspaceFiles
          return empty
        }()
      } else { workspaceSlots(routes: toolRoutes) }
    var sessionActs = sessionActions
    if let fork = forkSession { sessionActs.fork = { _ in fork() } }
    var extras = makeBaseExtras(
      sessionActions: sessionActs, slots: slots, shareStore: shareStore,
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
      extras.togglePanel = { [route = panel.chrome.panel] in route.isShown.toggle() }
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
  var forkSource: OmnigentCoreFFI.SessionSummary? {
    guard makeForkStore != nil, let summary, forkUnavailableReason(source: summary) == nil else {
      return nil
    }
    return summary
  }
  var forkSession: (@MainActor () -> Void)? {
    guard let source = forkSource else { return nil }
    return { beginFork(ForkContext(source: source, upToResponseID: nil, kind: .session)) }
  }
  func forkable(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    func ctx(_ source: OmnigentCoreFFI.SessionSummary, _ elsewhere: Bool) -> ForkContext {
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
  private func open(_ url: URL, with opener: ExternalURLOpener) {
    openURLAction(with: opener, report: { failures.append($0) })(url)
  }
  func openURLAction(
    with opener: ExternalURLOpener? = nil, report: @escaping @MainActor (String) -> Void
  ) -> @MainActor (URL) -> Void {
    let opener = opener ?? self.opener
    return asyncAction { url in
      if !(await opener.open(url)) { report("Could not open \(url.absoluteString).") }
    }
  }
}
@Observable final class ConversationLocals {
  let panelRoute = ConversationPanelRoute()
  let panelDefault = WorkspacePanelDefault.stored()
  let inspectorTab = NativeValue.local(DefaultWorkspaceTab.stored().inspectorTab)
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
  private let exports = NativeObservation()
  private let alerts = NativeObservation()
  private var presenting = false
  func update(
    _ chat: ConversationContainer, kept: SessionChromeState? = nil, in context: NativeViewContext
  ) {
    let (failures, sessionID) = (kept?.failures ?? chat.failureList, chat.conversation.sessionID)
    exports.start {
      kept.map(\.export) ?? chat.export
    } deliver: { document in
      guard let document else { return }
      if let kept { kept.export = nil } else { chat.export = nil }
      document.save("\(sessionID).jsonl", in: context) {
        TranscriptExport.finished($0) { failures.messages.append($0) }
      }
    }
    alerts.bind {
      failures.messages
    } update: { [weak self] _ in
      self?.present(failures, in: context)
    }
  }
  private func present(_ failures: ConversationFailures, in context: NativeViewContext) {
    guard !presenting, !failures.messages.isEmpty else { return }
    let shown = failures.messages
    presenting = context.acknowledge("Something Went Wrong", message: shown.joined(separator: "\n"))
    { [weak self] in
      self?.presenting = false
      if failures.messages.starts(with: shown) { failures.messages.removeFirst(shown.count) }
    }
  }
  func stop() {
    alerts.cancel()
    exports.cancel()
  }
}
final class ConversationRead<Key: Equatable> {
  private var key: Key?
  private var task: Task<Void, Never>?
  deinit { task?.cancel() }
  func update(_ next: Key?, read: @escaping @MainActor (Key) async -> Void) {
    guard key != next else { return }
    stop()
    guard let next else { return }
    key = next
    task = Task { if !Task.isCancelled { await read(next) } }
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
@Observable final class ConversationPanelRoute {
  var choice: WorkspacePanelDefault? { didSet { if choice != oldValue { savePanel() } } }
  @ObservationIgnored private var storage: (defaults: UserDefaults, key: String)?
  @ObservationIgnored var preferredWidth: CGFloat? {
    didSet { if preferredWidth != oldValue { savePanel() } }
  }
  func remember(sessionID: String, account: TabRestorationBinding.Scope, defaults: UserDefaults) {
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
final class ConversationPanelEffects {
  private let reader = WorkspacePanelReader()
  private let defaults = WorkspacePanelDefaults()
  private let fileChanges = NativeObservation()
  private let fileRefresh = ConversationRead<Int>()
  private weak var watchedWorkspace: WorkspaceBrowserModel?
  private var previousRevision: Int?
  private let workspaces = NativeObservation()
  private let turns = NativeObservation()
  private let browser = ConversationRead<ObjectIdentifier>()
  private var wasRunning = false
  private weak var store: ConversationStore?
  func update(_ chat: ConversationContainer?, kept: SessionChromeState? = nil) {
    if store !== chat?.conversation { stop() }
    guard let chat else { return }
    store = chat.conversation
    let choice = kept?.panelChoice ?? NativeValue.bind(chat.local.panelRoute, \.choice)
    reader.update(chat: chat, kept: kept)
    workspaces.bind {
      chat.showsWorkspaceFiles
    } update: { [weak self] showsFiles in
      guard let self else { return }
      let workspace = showsFiles ? chat.workspace : nil
      defaults.update(
        workspace: kept == nil ? workspace : chat.workspace, choice: choice,
        defaults: chat.context.settingsDefaults)
      if workspace !== watchedWorkspace {
        fileChanges.cancel()
        fileRefresh.stop()
        (previousRevision, watchedWorkspace) = (nil, workspace)
      }
      if let workspace {
        fileChanges.bind(chat.changedFilesRevision) { [weak self] value in
          guard let self else { return }
          defer { previousRevision = value }
          if let previousRevision, previousRevision != value {
            fileRefresh.update(value) { _ in await workspace.changedFilesInvalidated() }
          }
        }
      }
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
    fileChanges.cancel()
    fileRefresh.stop()
    defaults.stop()
    workspaces.cancel()
    browser.stop()
    turns.cancel()
    (previousRevision, watchedWorkspace, wasRunning, store) = (nil, nil, false, nil)
  }
}
nonisolated struct StoredComposerPreferences: Equatable {
  var submitWithCommandReturn: Bool
  var alwaysSteer: Bool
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
extension PullRequestAdapter {
  static func chatReferences(_ panel: SessionPanelStore?) -> ChatPullRequestReferences {
    let linked = panel?.pullRequests.value?.pullRequests ?? panel?.referenceInfo?.linked ?? []
    return ChatPullRequestReferences(
      workspaceHost: panel?.referenceInfo?.workspaceHost,
      links: linked.filter(\.hashReferences).map { ($0.number, $0.url) })
  }
}
