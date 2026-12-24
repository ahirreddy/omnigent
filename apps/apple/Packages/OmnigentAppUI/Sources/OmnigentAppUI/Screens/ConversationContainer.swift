import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentTerminalStores
import OmnigentTerminalUI
import OmnigentUIComponents
import OmnigentWorkspaceUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
  var harnessSurface: TerminalSurfaceController? {
    get { local.harnessSurface }
    nonmutating set { local.harnessSurface = newValue }
  }
  var export: TranscriptExport? {
    get { local.export }
    nonmutating set { local.export = newValue }
  }
  var loadedGrants: [OmnigentCoreFFI.SessionGrant] { local.shareStore?.grants.value ?? [] }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let host = NativeSlot(frame: .zero)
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
    next.modeRoute = previous.modeRoute
    next.failureList = previous.failureList
    next.forkFlow = previous.forkFlow
    next.livenessSheets = previous.livenessSheets
    next.markerLinks = previous.markerLinks
    next.workspaceViews = previous.workspaceViews
    next.local = previous.local
    return next
  }

  func screen(_ screen: ConversationViewState) -> ConversationScreen {
    ConversationScreen(
      state: screen, composer: composerState(screen),
      draft: local.textSource.draft(conversation.composer, .constant(local.textSource)),
      showsInspector: showsInspector, inspectorTab: local.inspectorTab,
      mode: modeRoute.mode(tabRoutes?.viewChoice, .constant(modeRoute)),
      fork: NativeValue(get: { forkFlow.sheet }, set: { forkFlow.sheet = $0 }),
      actions: routed(forkable(actions)), composerActions: composerActions,
      extras: extras(sharing: local.shareStore),
      liveRows: ConversationAdapter.liveRows(conversation, projection: local.rowProjection),
      updateTerminal: { harnessTerminal.update($0, in: $1) },
      terminal: { harnessTerminal.makeView(in: $0) })
  }

  var showsInspector: NativeValue<Bool> {
    let isSheet = !AppPlatform.isMac && context.layoutWidth == .compact
    return local.panelRoute.isShown(
      default: local.panelDefault, isSheet: isSheet, .constant(local.panelRoute))
  }

  private func composerState(_ screen: ConversationViewState) -> ComposerViewState {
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
    let indicators = SessionToolsAdapter.indicators(conversation, screen: screen)
    let filePanel = showsWorkspaceFiles ? panel : nil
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
    showGoal: @escaping @MainActor () -> Void,
    report: @escaping @MainActor (String) -> Void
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
      showPullRequestsPanel: showPullRequestInspector,
      showGoal: { local.showsGoal.value = true },
      report: { failures.append($0) })
  }

  func showTasks() { showPanel(.tasks) }

  func showPullRequestInspector() {
    if showsWorkspaceFiles { showPanel(.pullRequests) }
  }

  private func showPanel(_ tab: InspectorTab) {
    if let panel = tabRoutes?.windowPanel {
      panel.show(tab)
    } else {
      local.inspectorTab.value = tab
      local.panelRoute.choice = .open
    }
  }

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
    let (conversation, opener) = (conversation, opener)
    var actions = ConversationActions(
      openSession: openSession,
      openAttachment: { attachment in
        if let url = attachment.reference.flatMap(URL.init(string:)) { open(url, with: opener) }
      },
      openURL: { open($0, with: opener) },
      respond: { card, response in
        if let original = conversation.decisions.cards.first(where: { $0.id == card.id }) {
          Task { await conversation.decisions.resolve(original, with: response) }
        }
      },
      validateForm: { .fromCore(cards: conversation.decisions.cards, cardID: $0.id, values: $1) },
      dismissError: conversation.dismissErrors, retry: retry,
      resume: { Task { await conversation.recoverTurn(.resume) } })
    actions.loadOlder = conversation.loadOlderHistory
    actions.openSignIn = openSignIn
    actions.sessionTitle = sessionTitle
    // Edit and resend, wherever the viewer could type the message.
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
      interrupt: {
        local.isStopping = true
        Task {
          await conversation.interrupt()
          local.isStopping = false
        }
      },
      addAttachments: { inputs in
        Task { failures.append(contentsOf: await ComposerAdapter.add(inputs, to: composer)) }
      },
      removeAttachment: { if let id = UInt64($0.id) { composer.removeAttachment(id) } },
      retryAttachment: { if let id = UInt64($0.id) { Task { await composer.upload(id) } } },
      selectModel: { model in Task { await composer.selectModel(model) } },
      selectEffort: { effort in Task { await composer.selectEffort(effort) } },
      selectAgent: switchHarness(to:),
      acknowledgeUncertainDelivery: composer.acknowledgeUncertainSend,
      dismissDeliveryError: {
        local.dismissedSendError = composer.lastError
        composer.dismissConfigurationError()
        // Dismissing also drops a message the banner offered to restore.
        composer.discardUnsent()
      },
      extras: nativeQueueActions(extras, local.legacyQueue))
  }

  func sendDraft() {
    local.dismissedSendError = nil
    let (conversation, newSession, routes) = (conversation, sessionActions.newSession, toolRoutes)
    Task { await SessionToolsAdapter.send(conversation, newSession: newSession, routes: routes) }
  }
}

@Observable
final class ConversationLocals {
  let panelRoute = ConversationPanelRoute()
  let panelDefault = WorkspacePanelDefault.stored()
  let inspectorTab = NativeValue.local(DefaultWorkspaceTab.stored().inspectorTab)
  let showsGoal = NativeValue.local(false)
  let rowProjection = ConversationRowsProjection()
  let textSource = ComposerTextSource()
  let composerPreferences = NativeValue.local(StoredComposerPreferences.stored())
  let legacyQueue = ClaudeQueuePresentation()
  var isStopping = false
  var dismissedSendError: CoreError?
  var harnessSurface: TerminalSurfaceController?
  var export: TranscriptExport?
  var shareStore: ShareStore?
}

// MARK: - Hosts, Composer & Terminal Split

extension ConversationContainer {
  func addHostMoves(to actions: inout SessionLivenessActions, sheets: SessionLivenessSheets) {
    actions.sheets = sheets
    guard let header = conversation.header else { return }
    let liveness = LivenessAdapter.liveness(
      header, runnerUnavailable: conversation.runnerUnavailable != nil)
    let isOwnerOffline = if case .hostOffline(isOwner: true) = liveness { true } else { false }
    if isOwnerOffline || (Self.switchesOnlineHost(header) && !hasSandbox) {
      actions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: header.settings?.hostId),
        actions: hostMoveActions(offersSandboxes: true) {
          await switchHost($0, stoppingFirst: !isOwnerOffline)
        })
      if isOwnerOffline {
        actions.reconnectThisMachine = reconnectThisMachine(header.settings?.hostId)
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

  private func reconnectThisMachine(_ hostID: String?) -> (@MainActor () async -> String?)? {
    guard let hostID, hostEnvironment(hostID) == .thisMachine, let useThisMachine,
      let url = server.flatMap({ URL(string: $0.baseUrl) })
    else { return nil }
    return { await useThisMachine(url) }
  }

  static func switchesOnlineHost(_ header: OmnigentCoreFFI.SessionHeader) -> Bool {
    (header.permissionLevel ?? 4) >= 4 && !header.readOnly && !header.archived
      && header.settings?.hostId != nil
  }

  private var hasSandbox: Bool {
    SandboxAdapter.state(conversation, environment: hostEnvironment) != nil
  }

  func holdsSendForResume(_ sheets: SessionLivenessSheets) -> Bool {
    guard let header = conversation.header, LivenessAdapter.resumesOnMachine(header),
      LivenessAdapter.liveness(header, runnerUnavailable: conversation.runnerUnavailable != nil)
        == .stranded
    else { return false }
    sheets.sendsDraftOnResume = true
    sheets.shown = .resume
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
        } catch {
          return .failure(FolderBrowseError(error))
        }
      },
      // Without the home the directory starts empty for the user to type or browse.
      home: { try? await conversation.hostDirectory(hostID: $0, path: nil).path },
      browse: { hostID, path in
        do throws(CoreError) {
          return .success(try await conversation.hostDirectory(hostID: hostID, path: path))
        } catch {
          return .failure(FolderBrowseError(error))
        }
      },
      submit: submit,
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

  private func resumeOnHost(
    _ choice: HostMoveChoice, sheets: SessionLivenessSheets
  ) async -> HostMoveOutcome {
    let git =
      choice.branch.isEmpty
      ? nil
      : CreationGit(
        branchName: choice.branch, baseBranch: choice.baseBranch.isEmpty ? nil : choice.baseBranch,
        existingWorktree: false)
    do throws(CoreError) {
      try await conversation.resume(onHost: choice.hostID, workspace: choice.workspace, git: git)
    } catch {
      return .failed(error.message)
    }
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

  func addRecoveryFork(to actions: inout ConversationActions) {
    func context(for source: OmnigentCoreFFI.SessionSummary, elsewhere: Bool) -> ForkContext {
      ForkContext(
        source: source, upToResponseID: nil, kind: elsewhere ? .anotherDirectory : .session)
    }
    if let source = forkSource {
      actions.forkToRecover = { beginFork(context(for: source, elsewhere: $0)) }
    } else if summary == nil, let header = conversation.header,
      !conversation.isClosed, (header.permissionLevel ?? 1) >= 1,
      makeForkStore != nil, let recoverySourceStore
    {
      let id = conversation.sessionID
      let coordinator = forkRequests ?? forkFlow.requests
      guard let owner = coordinator.owner() else { return }
      actions.forkToRecover = { elsewhere in
        guard owner == coordinator.owner(), let sourceStore = recoverySourceStore() else { return }
        Task {
          await forkFlow.resolveRecoverySource(
            id, isCurrent: { !conversation.isClosed && owner == coordinator.owner() },
            load: sourceStore.nestedSource, report: { failures.append($0) },
            use: { await openFork(context(for: $0, elsewhere: elsewhere)) })
        }
      }
    }
  }

  var composerWatch: (@MainActor (Bool) async -> Void)? {
    guard showsWorkspaceFiles, let panel else { return nil }
    return { await panel.watch(.composer, resumed: $0) }
  }

  var extras: ComposerExtraActions {
    let conversation = conversation
    var extras = ComposerAdapter.extras(
      conversation.composer, isRunning: { conversation.isRunning }, reconnect: retry,
      prompts: { ComposerAdapter.prompts(conversation) })
    if let settings = conversation.header?.settings, !settings.isSideChat,
      settings.sideChatSourceId == nil
    {
      let composer = conversation.composer
      extras.pasteTarget = ComposerPasteTarget(owner: composer) {
        composer.stagePastedFile(filename: $0, mediaType: $1, data: $2, isTextPaste: $3)
          .map(String.init)
      }
    }
    SessionToolsAdapter.add(to: &extras, store: conversation, summary: summary, routes: toolRoutes)
    if let panel {
      let (composer, showPullRequests) = (conversation.composer, showPullRequestInspector)
      extras.openReviewComment = { id in
        guard let comment = composer.reviewComments.first(where: { $0.id == id }) else { return }
        showPullRequests()
        Task { await panel.revealLocalComment(comment) }
      }
      extras.deleteReviewComment = { id in Task { await panel.deleteLocalComment(id) } }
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

  func forkable(_ actions: SessionListActions) -> SessionListActions {
    var actions = actions
    if let fork = forkSession { actions.fork = { _ in fork() } }
    return actions
  }

  var harnessTerminal: ConversationHarnessTerminal {
    ConversationHarnessTerminal(
      surface: harnessSurface, harness: conversation.header?.settings?.harness,
      error: terminals?.lastError, terminals: terminals,
      split: terminalSplitPanes(isRegularWidth: isRegularWidth)
        ?? keptTerminalSplit(isRegularWidth: isRegularWidth),
      attachShell: { [terminals, conversation] in
        terminals?.controller(
          for: $0, permissionLevel: conversation.header?.permissionLevel,
          hostID: conversation.header?.settings?.hostId)
      },
      report: { failures.append($0) }, opener: TerminalLinkOpener(opener.open))
  }

  func attachHarness() {
    guard let terminals else { return }
    if terminals.terminals.harness != .notTerminalFirst { tabRoutes?.applyDefaultView?() }
    harnessSurface = terminals.harnessController(
      permissionLevel: conversation.header?.permissionLevel,
      hostID: conversation.header?.settings?.hostId)
    // The split menus list the shells the agent declares.
    let store = terminals.terminals
    if terminalSplitPanes(isRegularWidth: true) != nil, !store.knowsDeclaredTerminalNames {
      Task { await store.loadDeclaredTerminalNames() }
    }
  }

  var isRegularWidth: Bool { AppPlatform.isMac || context.layoutWidth != .compact }

  private func eligibleTerminalSplit(isRegularWidth: Bool) -> (
    terminals: TerminalStore, panes: TerminalSplitPanes
  )? {
    guard offersTerminalSplit, isRegularWidth, let terminals, isSessionOwner else { return nil }
    return (terminals, terminalSplits.panes(of: conversation.sessionID))
  }

  func terminalSplitPanes(isRegularWidth: Bool) -> TerminalSplitPanes? {
    guard let (terminals, panes) = eligibleTerminalSplit(isRegularWidth: isRegularWidth),
      case .ready = terminals.terminals.harness
    else { return nil }
    return panes
  }

  func keptTerminalSplit(isRegularWidth: Bool) -> TerminalSplitPanes? {
    guard let (terminals, panes) = eligibleTerminalSplit(isRegularWidth: isRegularWidth) else {
      return nil
    }
    switch terminals.terminals.harness {
    case .notTerminalFirst, .ready: return nil
    case .startingUp, .unavailable: break
    }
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
      split: { axis, shell in
        defaults.set(shell, forKey: PreferredTerminal.key)
        Task {
          guard let created = await store.create(shell) else {
            report("Couldn\u{2019}t open a shell: \(store.lastError?.message ?? "unknown error")")
            return
          }
          panes.split(with: created.id, axis: axis)
        }
      },
      close: { key in
        guard let id = key.shellID else { return }
        // A shell the list no longer holds has nothing to end: its pane just goes.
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

  var isSessionOwner: Bool { (conversation.header?.permissionLevel ?? 4) >= 4 }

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

  func showPullRequestTab(_ url: String?) -> Bool {
    guard panel?.usesHostPullRequests == true, let open = tabRoutes?.openPullRequest else {
      return false
    }
    open(url)
    return true
  }
}

// MARK: - Dialogs

final class ConversationDialogs {
  private let exports = NativeObservation()
  private let alerts = NativeObservation()
  private var presenting = false

  func update(
    _ chat: ConversationContainer, kept: SessionChromeState? = nil, in context: NativeViewContext
  ) {
    let failures = kept?.failures ?? chat.failureList
    let sessionID = chat.conversation.sessionID
    exports.start {
      kept.map(\.export) ?? chat.export
    } deliver: { document in
      guard let document else { return }
      if let kept { kept.export = nil } else { chat.export = nil }
      document.save("\(sessionID).jsonl", in: context) { result in
        TranscriptExport.finished(result) { failures.messages.append($0) }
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
    presenting = context.acknowledge(
      "Something Went Wrong", message: shown.joined(separator: "\n")
    ) { [weak self] in
      self?.presenting = false
      if failures.messages.starts(with: shown) { failures.messages.removeFirst(shown.count) }
    }
  }

  func stop() {
    alerts.cancel()
    exports.cancel()
  }
}

// MARK: - Read Tracking

final class ConversationRead<Key: Equatable> {
  private var key: Key?
  private var task: Task<Void, Never>?

  deinit { task?.cancel() }

  func update(_ next: Key?, read: @escaping @MainActor (Key) async -> Void) {
    guard key != next else { return }
    stop()
    guard let next else { return }
    key = next
    task = Task {
      if !Task.isCancelled { await read(next) }
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    key = nil
  }
}

extension FolderBrowseError {
  init(_ error: CoreError) { self.init(message: error.message) }
}
