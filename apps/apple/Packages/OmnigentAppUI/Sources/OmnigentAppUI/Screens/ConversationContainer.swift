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

/// One open conversation: `ConversationScreen` over a ``ConversationStore``, failures included.
struct ConversationContainer: PageContent {
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  let terminals: TerminalStore?
  let workspace: WorkspaceBrowserModel?
  let panel: SessionPanelStore?
  /// The Tasks tab's journal.
  var tasks: SessionTasksStore?
  /// The saved workflows Run a workflow offers, where the server keeps them.
  var workflows: TasksAdapter.Workflows?
  /// The window's message focus, where a task's Show in the chat scrolls.
  var transcriptFocus: TranscriptFocus?
  /// The file changes that reached this chat's workspace, read by ``ChangedFilesFollower`` and
  /// not here.
  let changedFilesRevision: @MainActor () -> Int
  let navigation: SessionCommandActions
  let opener: ExternalURLOpener
  /// Opens a sign-in page: always the system browser, whatever the in-app links setting says,
  /// because identity providers refuse embedded browsers.
  var signInOpener = ExternalURLOpener.system
  let openSession: @MainActor (String) -> Void
  let retry: @MainActor () -> Void
  /// The connected server, for the composer's execution context.
  var server: OmnigentCoreFFI.ConnectedServer?
  /// The server connection's health: while the window's line shows an outage, the composer's
  /// line does not repeat it.
  var connectionHealth: ConnectionHealth?
  /// Where a session on a host runs, for the titlebar's sandbox status.
  var hostEnvironment: @MainActor (String) -> SessionEnvironment? = { _ in nil }
  /// A session's title, for the line over a message another session sent.
  var sessionTitle: @MainActor (String) -> String? = { _ in nil }
  /// Names of linked sub-agents from this account's open conversations and sidebar.
  var nameRequesters: ((inout [OmnigentUIComponents.DecisionCard]) -> Void)?
  var answerSessions: AnswerSessionDirectory?
  var tabRoutes: ConversationTabRoutes?
  /// The terminals the agent declares, for New Terminal.
  var terminalNames: DeclaredTerminals = .unknown
  /// The session menu's Pin, Archive and the other row actions, as in the sidebar.
  var sessionActions = SessionListActions()
  /// Creates the fork sheet's store; `nil` hides Fork.
  var makeForkStore: (@MainActor () -> ForkStore?)?
  var forkRequests: ForkRequests?
  var recoverySourceStore: (@MainActor () -> CreationStore?)?
  /// Projects and sharing, for the session menu's Move and owner-only items.
  var menuContext = SessionMenuContext()
  /// Creates the Share sheet's store; `nil` hides Share.
  var makeShareStore: (@MainActor () -> ShareStore?)?
  /// The server shares sessions, or turned sharing off (multi-user); `false` hides Share.
  var offersShare = true
  /// Why Share shows disabled (sharing turned off on this server).
  var shareUnavailableReason: String?
  /// Opens an automation's page on its share sheet.
  var openAutomationSharing: (@MainActor (String) -> Void)?
  /// The server splits Terminal views (`splittable_terminal_view_ui`).
  var offersTerminalSplit = false
  /// Where sessions' splits are kept.
  var terminalSplits = TerminalSplitRegistry.shared
  /// Connects this Mac as a host, where the edition can; the reconnect sheet's one click.
  var useThisMachine: UseThisMachineAction? { context.useThisMachine }
  /// The workspace the window's right panel shows, where a side chat's or sub-agent's file
  /// links open; `nil` opens them in the chat's own workspace.
  var linkedWorkspace: WorkspaceBrowserModel?
  /// The window's Browser design tool requests, listed above the composer until sent.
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
      updateTerminal: { view, context in harnessTerminal.update(view, in: context) },
      terminal: { context in harnessTerminal.makeView(in: context) })
  }

  var ownPanelWorkspace: WorkspaceBrowserModel? {
    tabRoutes?.windowPanel == nil && showsWorkspaceFiles ? workspace : nil
  }

  /// The chat's own panel: whether it shows, by the chat's choice or else the default where
  /// it is a column. The window's panel is not this one.
  var showsInspector: NativeValue<Bool> {
    #if os(iOS)
      let isSheet = context.layoutWidth == .compact
    #else
      let isSheet = false
    #endif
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

  /// What the Add menu and the tray's indicators open.
  var toolRoutes: SessionToolsAdapter.Routes {
    let showPullRequests: @MainActor () -> Void = {
      if !showPullRequestTab(nil) { showPullRequestInspector() }
    }
    return SessionToolsAdapter.Routes(
      openSession: tabRoutes?.openSession ?? openSession,
      openNewSideChat: tabRoutes?.openNewSideChat,
      awaitForkedSideChat: tabRoutes?.awaitForkedSideChat,
      showPullRequests: showPullRequests,
      showGoal: { local.showsGoal.value = true },
      report: { failures.append($0) },
      showPullRequest: { [panel] url in
        if showPullRequestTab(url) { return }
        showPullRequests()
        Task { await panel?.showPullRequest(url) }
      })
  }

  /// Shows the right panel on the Tasks tab: the window's, or this chat's own.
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

  /// Side questions and sub-agents open in tabs beside this chat; the "Back to the parent
  /// session" capsule shows the parent's chat.
  func routed(_ actions: ConversationActions) -> ConversationActions {
    var actions = actions
    if let tabRoutes {
      actions.openSideChat = { row in
        tabRoutes.openSideChat(row.id, row.activity?.detail("question"))
      }
      actions.openChild = tabRoutes.openChild ?? tabRoutes.openSession
      actions.openSession = tabRoutes.openSession
    }
    SessionToolsAdapter.addSelectionActions(to: &actions, store: conversation, routes: toolRoutes)
    return actions
  }

}

extension ConversationContainer {
  var actions: ConversationActions {
    let conversation = conversation
    let opener = opener
    var actions = ConversationActions(
      openSession: openSession,
      openAttachment: { attachment in
        guard let reference = attachment.reference, let url = URL(string: reference) else {
          return
        }
        open(url, with: opener)
      },
      openURL: { url in open(url, with: opener) },
      respond: { card, response in
        guard let original = conversation.decisions.cards.first(where: { $0.id == card.id })
        else { return }
        Task {
          await conversation.decisions.resolve(original, with: response)
        }
      },
      validateForm: { card, values in
        .fromCore(cards: conversation.decisions.cards, cardID: card.id, values: values)
      },
      dismissError: { conversation.dismissErrors() },
      retry: retry,
      resume: { Task { await conversation.recoverTurn(.resume) } })
    actions.loadOlder = { conversation.loadOlderHistory() }
    actions.openSignIn = openSignIn
    actions.sessionTitle = sessionTitle
    // Edit and resend, wherever the viewer could type the message.
    if !ComposerAdapter.isReadOnly(conversation) {
      let composer = conversation.composer
      actions.editSentMessage = { row in composer.editSentMessage(row.text) }
      actions.pendingSubmission = { pendingSubmission(for: $0) }
      actions.viewerID = server?.userId
    }
    let link = SidebarAdapter.webURL(server: server, sessionID: conversation.sessionID)
    actions.messageURL = { row in Self.messageURL(row, in: link) }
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
    let conversation = conversation
    let composer = conversation.composer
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
      removeAttachment: { attachment in
        guard let id = UInt64(attachment.id) else { return }
        composer.removeAttachment(id)
      },
      retryAttachment: { attachment in
        if let id = UInt64(attachment.id) { Task { await composer.upload(id) } }
      },
      selectModel: { model in Task { await composer.selectModel(model) } },
      selectEffort: { effort in Task { await composer.selectEffort(effort) } },
      selectAgent: { agentID in switchHarness(to: agentID) },
      acknowledgeUncertainDelivery: { composer.acknowledgeUncertainSend() },
      dismissDeliveryError: {
        local.dismissedSendError = composer.lastError
        composer.dismissConfigurationError()
        // Dismissing also drops a message the banner offered to restore.
        composer.discardUnsent()
      },
      extras: nativeQueueActions(extras, local.legacyQueue))
  }

  /// Sends the composer's draft.
  func sendDraft() {
    local.dismissedSendError = nil
    let (conversation, newSession, routes) = (conversation, sessionActions.newSession, toolRoutes)
    Task {
      await SessionToolsAdapter.send(conversation, newSession: newSession, routes: routes)
    }
  }
}

/// Observable state belongs to the mounted chat, independent of the parent’s snapshots.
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

// MARK: - Hosts

/// The reconnect sheet's ways out (Switch Host, Resume on a Machine) and the error card's
/// sign-in link and recovery fork.
extension ConversationContainer {
  /// Adds Switch Host for an owned session on a host, Resume on a Machine for an owned session
  /// bound to no host, and the conversation's sheet state. As the web, a switch away from a host
  /// that may still run the session stops it there first.
  func addHostMoves(to actions: inout SessionLivenessActions, sheets: SessionLivenessSheets) {
    actions.sheets = sheets
    guard let header = conversation.header else { return }
    let liveness = LivenessAdapter.liveness(
      header, runnerUnavailable: conversation.runnerUnavailable != nil)
    if case .hostOffline(isOwner: true) = liveness {
      actions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: header.settings?.hostId),
        actions: hostMoveActions(offersSandboxes: true) {
          await switchHost($0, stoppingFirst: false)
        })
      actions.reconnectThisMachine = reconnectThisMachine(header.settings?.hostId)
    } else if Self.switchesOnlineHost(header), !hasSandbox {
      actions.switchHost = HostMoveRoute(
        kind: .switchHost(currentHostID: header.settings?.hostId),
        actions: hostMoveActions(offersSandboxes: true) {
          await switchHost($0, stoppingFirst: true)
        })
    }
    if LivenessAdapter.resumesOnMachine(header) {
      let workspace = summary?.workspace
      actions.resume = HostMoveRoute(
        kind: .resume(
          preferredHostID: nil, workspace: workspace?.hasPrefix("/") == true ? workspace : nil),
        actions: hostMoveActions { await resumeOnHost($0, sheets: sheets) })
    }
  }

  /// One click starts this Mac's host again when the offline host is this Mac, as the web's
  /// desktop app reconnects "this machine"; `nil` elsewhere or where the edition can't host.
  private func reconnectThisMachine(_ hostID: String?) -> (@MainActor () async -> String?)? {
    guard let hostID, hostEnvironment(hostID) == .thisMachine, let useThisMachine,
      let url = server.flatMap({ URL(string: $0.baseUrl) })
    else { return nil }
    return { await useThisMachine(url) }
  }

  /// An owned, editable session bound to a host can move to another one (the web's host badge
  /// offers it whether the host is online or not).
  static func switchesOnlineHost(_ header: OmnigentCoreFFI.SessionHeader) -> Bool {
    let isOwner = header.permissionLevel.map { $0 >= 4 } ?? true
    return isOwner && !header.readOnly && !header.archived && header.settings?.hostId != nil
  }

  /// The session runs in a managed sandbox, which can't switch hosts yet.
  private var hasSandbox: Bool {
    SandboxAdapter.state(conversation, environment: hostEnvironment) != nil
  }

  /// A send into a session bound to no host opens Resume on a Machine first, as the web's
  /// does; the draft stays and is sent once the session starts.
  /// - Returns: Whether the send waits for the sheet.
  func holdsSendForResume(_ sheets: SessionLivenessSheets) -> Bool {
    guard let header = conversation.header, LivenessAdapter.resumesOnMachine(header),
      LivenessAdapter.liveness(header, runnerUnavailable: conversation.runnerUnavailable != nil)
        == .stranded
    else { return false }
    sheets.sendsDraftOnResume = true
    sheets.shown = .resume
    return true
  }

  /// The sheets' reads; Switch Host (`offersSandboxes`) also lists the new sandboxes the
  /// server moves sessions into (`managed_sandboxes_enabled`, `move_to_managed_sandbox`).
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
          return .failure(FolderBrowseError(message: error.message))
        }
      },
      home: { hostID in
        do throws(CoreError) {
          return try await conversation.hostDirectory(hostID: hostID, path: nil).path
        } catch {
          // Without the home the directory starts empty for the user to type or browse.
          return nil
        }
      },
      browse: { hostID, path in
        do throws(CoreError) {
          return .success(
            NewSessionAdapter.listing(
              try await conversation.hostDirectory(hostID: hostID, path: path)))
        } catch {
          return .failure(FolderBrowseError(message: error.message))
        }
      },
      submit: submit,
      sandboxProblem: { repository, branch in
        sandboxMoveProblem(repository: repository, branch: branch).map {
          HostMoveRepoProblem(isBranch: $0.field == .branch, message: $0.message)
        }
      })
  }

  /// Moves the session to a host, or into a new sandbox, as the web's Switch Host: stops it
  /// where it may still run, releases it, then starts it on the target.
  private func switchHost(_ choice: HostMoveChoice, stoppingFirst: Bool) async -> HostMoveOutcome {
    if stoppingFirst {
      do throws(CoreError) {
        try await conversation.stopForHostSwitch()
      } catch {
        return .failed(
          "\(error.message) Check the current host and stop the session there, then try again.")
      }
    }
    do throws(CoreError) {
      if let sandbox = choice.sandbox {
        let moved = try await conversation.moveToSandbox(
          provider: sandbox.provider, repository: sandbox.repository, branch: sandbox.branch)
        if case .unconfirmed(let error) = moved { return .unconfirmed(error.message) }
        return .moved
      }
      let launch = try await conversation.switchHost(
        to: choice.hostID, workspace: choice.workspace)
      if case .failed(let error) = launch { return .stranded(error.message) }
      return .moved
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

  /// The error card's Open Sign-In Link: asks the host for the live prompt and opens its page
  /// in the browser.
  var openSignIn: @MainActor () async -> SignInOutcome {
    let conversation = conversation
    return {
      let link: SessionSignInLink
      do throws(CoreError) {
        link = try await conversation.signInLink()
      } catch {
        return .failed(error.message)
      }
      guard link.pending, let url = link.url.flatMap(URL.init(string:)) else { return .notPending }
      guard await signInOpener.open(url) else {
        return .failed("The browser did not open \(url.absoluteString).")
      }
      return .opened(code: link.code)
    }
  }

  /// The error card's fork past a failure only a new session gets past.
  func addRecoveryFork(to actions: inout ConversationActions) {
    if let source = forkSource {
      actions.forkToRecover = { elsewhere in
        beginFork(
          ForkContext(
            source: source, upToResponseID: nil, kind: elsewhere ? .anotherDirectory : .session))
      }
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
            use: { source in
              await openFork(
                ForkContext(
                  source: source, upToResponseID: nil,
                  kind: elsewhere ? .anotherDirectory : .session)
              )
            })
        }
      }
    }
  }
}

// MARK: - Composer

/// The composer's session tools: side chats, goals, PR review comments and the liveness row.
extension ConversationContainer {
  /// Keeps the composer chip's PRs current while the chat shows.
  var composerWatch: (@MainActor (Bool) async -> Void)? {
    guard showsWorkspaceFiles, let panel else { return nil }
    return { resumed in await panel.watch(.composer, resumed: resumed) }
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
      extras.pasteTarget = ComposerPasteTarget(owner: composer) { name, type, data, isTextPaste in
        composer.stagePastedFile(
          filename: name, mediaType: type, data: data, isTextPaste: isTextPaste
        ).map { String($0) }
      }
    }
    SessionToolsAdapter.add(to: &extras, store: conversation, summary: summary, routes: toolRoutes)
    if let panel {
      let composer = conversation.composer
      let showPullRequests = showPullRequestInspector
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
    let signInOpener = signInOpener
    let serverURL = server?.baseUrl
    var openSettings: (@MainActor (ServerSettingsPane) -> Void)?
    var openHarness: (@MainActor (HarnessSettingsFocus) -> Void)?
    if let openSettingsAt {
      openSettings = { pane in openSettingsAt(.server(url: serverURL, pane: pane)) }
      openHarness = { focus in openSettingsAt(.harness(url: serverURL, focus: focus)) }
    }
    extras.dismissQuickAnswer = ComposerAdapter.dismissQuickAnswer(conversation)
    extras.shellHint = { draft in ComposerAdapter.shellHint(conversation, draft: draft) }
    extras.mcp = ComposerAdapter.mcpActions(
      conversation.composer.mcp, signIn: { url in await signInOpener.open(url) },
      openSettings: openSettings, openHarness: openHarness)
    return extras
  }

  /// The session menu's Fork copies the whole session.
  func forkable(_ actions: SessionListActions) -> SessionListActions {
    var actions = actions
    if let fork = forkSession { actions.fork = { _ in fork() } }
    return actions
  }
}

// MARK: - Terminal Split

/// The session's Terminal view, split where its owner split it (`splittable_terminal_view_ui`):
/// Split Right and Split Down with a declared shell, Close Pane, kept per session on this device.
extension ConversationContainer {
  /// The harness's terminal, and the shells split off beside it.
  var harnessTerminal: ConversationHarnessTerminal {
    ConversationHarnessTerminal(
      surface: harnessSurface, harness: conversation.header?.settings?.harness,
      error: terminals?.lastError, terminals: terminals,
      split: terminalSplitPanes(isRegularWidth: isRegularWidth)
        ?? keptTerminalSplit(isRegularWidth: isRegularWidth),
      attachShell: { [terminals, conversation] id in
        terminals?.controller(
          for: id, permissionLevel: conversation.header?.permissionLevel,
          hostID: conversation.header?.settings?.hostId)
      },
      report: { failures.append($0) }, opener: TerminalLinkOpener(opener.open)
    )
  }

  /// Attaches the harness TUI once ready (the store keeps it), applying the default view.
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

  /// Wide enough for a split Terminal view: always on a Mac.
  var isRegularWidth: Bool {
    #if os(iOS)
      context.layoutWidth != .compact
    #else
      true
    #endif
  }

  /// The session's split, where its owner may split the Terminal view: the server offers it,
  /// the session is terminal-first with its agent's pane up, and the width is not compact.
  /// - Parameter isRegularWidth: The window is wide enough for panes (always on a Mac).
  /// - Returns: The split, or `nil` to show the agent's pane alone.
  func terminalSplitPanes(isRegularWidth: Bool) -> TerminalSplitPanes? {
    guard offersTerminalSplit, isRegularWidth, let terminals, isSessionOwner,
      case .ready = terminals.terminals.harness
    else { return nil }
    return terminalSplits.panes(of: conversation.sessionID)
  }

  /// The split kept on screen while the agent's terminal is down, as the web keeps its saved
  /// panes: one whose shell the session still lists. Its agent pane says it's unavailable.
  /// - Parameter isRegularWidth: The window is wide enough for panes (always on a Mac).
  /// - Returns: The split, or `nil` to show the stopped state alone.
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

  /// The toolbar's and menus' split actions; `nil` where the split isn't offered or the agent
  /// declares no shells.
  /// - Parameters:
  ///   - isRegularWidth: The window is wide enough for panes.
  ///   - report: Shows a failure.
  /// - Returns: The controls.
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

  /// The declared shells with the remembered one first, as the web's split menus list them.
  static func splitShells(_ declared: [String], preferred: String?) -> [String] {
    guard let first = PreferredTerminal.resolve(declared, preferred: preferred) else { return [] }
    return [first] + declared.filter { $0 != first }
  }

  /// The viewer owns the session, so its terminals take their typing.
  var isSessionOwner: Bool {
    conversation.header?.permissionLevel.map { $0 >= 4 } ?? true
  }
}

// MARK: - Browser Handoff

extension ConversationContainer {
  var decisionBrowserAction: DecisionBrowserAction? {
    guard let open = tabRoutes?.openBrowserHandoff else { return nil }
    return DecisionBrowserAction { id in
      guard let card = conversation.decisions.cards.first(where: { $0.id == id }),
        let page = card.browserHandoff
      else { return }
      open(card.targetSessionId, page.tabId, page.remote)
    }
  }
}

// MARK: - Pull Request Tabs

extension ConversationContainer {
  func showPullRequestTab(_ url: String?) -> Bool {
    guard panel?.usesHostPullRequests == true, let open = tabRoutes?.openPullRequest else {
      return false
    }
    open(url)
    return true
  }
}

// MARK: - Dialogs

/// Both a session’s title bar and its transcript can export and report errors.
final class ConversationDialogs {
  private let exports = NativeObservation()
  private let alerts = NativeObservation()
  private var presenting = false

  func update(
    _ chat: ConversationContainer, kept: SessionChromeState? = nil,
    in context: NativeViewContext
  ) {
    let failures = kept?.failures ?? chat.failureList
    let sessionID = chat.conversation.sessionID
    exports.start {
      kept.map { $0.export } ?? chat.export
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

/// Cancels a read when its owner or inputs change. Identical updates keep the current task.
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
      guard !Task.isCancelled else { return }
      await read(next)
    }
  }

  func stop() {
    task?.cancel()
    task = nil
    key = nil
  }
}
