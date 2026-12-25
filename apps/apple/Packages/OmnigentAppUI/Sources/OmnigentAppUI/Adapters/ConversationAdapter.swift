import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

enum ConversationAdapter {
  static let offlineStatus = "Offline \u{2014} showing saved messages"
  static let offlineEmptyStatus = "Offline \u{2014} no messages saved for this session"
  static func state(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> ConversationViewState
  {
    let paging = history(store)
    var state = liveState(store, summary: summary)
    state.revision = store.displayRevision
    state.rows =
      store.rows.map(OmnigentUIComponents.Row.init)
      + ConversationRowsProjection.pendingRows(
        store.pendingMessages, nativeQueue: store.composer.nativeQueue)
    (state.hasMoreHistory, state.isLoadingHistory, state.historyReads) = (
      paging.hasMore, paging.isLoading, paging.completedReads
    )
    return state
  }
  static func viewer(_ server: OmnigentCoreFFI.ConnectedServer?) -> String? {
    guard let user = server?.userId, !user.isEmpty, user != "local" else { return nil }
    return user
  }
  static func isShared(owner: String?, viewer: String?, grants: [OmnigentCoreFFI.SessionGrant])
    -> Bool
  {
    guard let viewer else { return false }
    return (owner != nil && owner != viewer) || grants.contains { $0.userId != viewer }
  }
  static func ownedByViewer(
    _ summary: OmnigentCoreFFI.SessionSummary?, server: OmnigentCoreFFI.ConnectedServer?
  ) -> Bool {
    guard let viewer = viewer(server) else { return false }
    return summary?.owner.map { $0 == viewer } ?? true
  }
  static func screenState(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> ConversationViewState
  {
    var state = liveState(store, summary: summary)
    state.transcriptStatus = transcriptStatus(store)
    return state
  }
  static func chromeState(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> ConversationViewState
  {
    var state = baseState(store, summary: summary)
    (state.errorMessage, state.summary, state.approvalModeTitle, state.effortTitle) = (
      errorMessage(store), summary.map(OmnigentUIComponents.SessionSummary.init),
      store.composer.approvalModeMenu.flatMap { ComposerAdapter.approvalModes($0).selected?.label },
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    )
    return state
  }
  static func statusLine(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> SessionStatusLine
  {
    var state = baseState(store, summary: summary)
    state.transcriptStatus = transcriptStatus(store)
    return SessionStatusLine(state)
  }
  private static func transcriptStatus(_ store: ConversationStore) -> TranscriptStatus {
    let digest = store.transcriptDigest
    return TranscriptStatus(
      isEmpty: digest.isEmpty, lastInterrupted: digest.lastInterrupted,
      activityTitle: digest.activityTitle)
  }
  private static func baseState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    let header: SessionHeader = {
      guard var header = store.header else {
        return SessionHeader(id: store.sessionID, title: summary?.title ?? "Loading\u{2026}")
      }
      if let settings = header.settings, !store.composer.acceptsTerminalSettings(settings) {
        header.settings = nil
      }
      return header
    }()
    return ConversationViewState(
      header: header, decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions), sections: store.sections)
  }
  private static func liveState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    var state = chromeState(store, summary: summary)
    (
      state.connectionStatus, state.turnDurations, state.turnStartedAt, state.isHydrating,
      state.sendCount
    ) = (
      connectionStatus(store), store.turnTimer.durations, store.turnTimer.startedAt,
      isHydrating(store), store.sendCount
    )
    return state
  }
  private static func history(_ store: ConversationStore) -> LiveTranscriptRows.History {
    LiveTranscriptRows.History(
      hasMore: store.hasOlderHistory && !store.isOffline, isLoading: store.isLoadingOlderHistory,
      completedReads: store.olderHistoryReads)
  }
  static func isHydrating(_ store: ConversationStore) -> Bool {
    !store.isHydrated && !store.isClosed && !store.isOffline && store.transcriptDigest.isEmpty
  }
  static func liveRows(_ store: ConversationStore, projection: ConversationRowsProjection = .init())
    -> LiveTranscriptRows
  {
    LiveTranscriptRows(history: { history(store) }, read: { projection.read(store) })
  }
  static func errorMessage(_ store: ConversationStore) -> String? {
    let current = store.errors.last { error in
      guard !error.isConnectivityProblem else { return false }
      return switch error {
      case .Link, .Transport: false
      default: true
      }
    }
    return current?.message ?? store.lastFailure
  }
  static func decisionPhases(_ decisions: DecisionStore) -> [String: DecisionPhase] {
    var phases: [String: DecisionPhase] = [:]
    for (id, error) in decisions.errors { phases[id] = .failed(message: error.message) }
    for (id, answer) in decisions.answers { phases[id] = answer.answeredPhase }
    return phases
  }
  static func connectionStatus(_ store: ConversationStore) -> String? {
    if store.isClosed { return "This session is no longer available." }
    if let target = store.supersededBy { return "This conversation continues in \(target)." }
    if store.isOffline {
      return store.transcriptDigest.isEmpty ? offlineEmptyStatus : offlineStatus
    }
    return switch store.link {
    case .live: nil
    case .idle, .connecting: store.hasLoaded ? nil : "Connecting\u{2026}"
    case .reconnecting(let reason, let failures, _):
      failures >= 2
        ? "Reconnecting\u{2026}\(failures > 1 ? " attempt \(failures)" : "") \u{00B7} \(ConnectionReason.text(reason))"
        : nil
    case .closed: "The stream closed."
    case .stopped: "Disconnected."
    case .failed(let error): "The stream failed: \(error.message)"
    }
  }
}
final class ConversationRowsProjection {
  typealias ViewRow = OmnigentUIComponents.Row
  private let project: (OmnigentCoreFFI.Row) -> ViewRow
  private weak var store: ConversationStore?
  private var changes: ConversationRowChanges?
  private var rowGeneration: UInt64?
  private var pendingGeneration: UInt64?
  private var lastNativeQueue: HarnessQueue?
  private var pendingCount = 0
  private var rows: [ViewRow] = []
  private var revision: UInt64 = 0
  init(project: @escaping (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init) {
    self.project = project
  }
  func read(_ source: ConversationStore) -> (rows: [ViewRow], revision: UInt64) {
    let switched = source !== store
    if switched { (store, changes) = (source, source.observeRowChanges()) }
    guard let changes else { return (rows, revision) }
    let (generation, pending) = (changes.generation, source.pendingMessages.generation)
    let queue = source.pendingMessages.rows.isEmpty ? nil : source.composer.nativeQueue
    let pendingChanged = pending != pendingGeneration || queue != lastNativeQueue
    guard switched || generation != rowGeneration || pendingChanged else {
      return (rows, revision)
    }
    switch changes.takeChanges() {
    case .patch(let operations):
      do {
        try applyRowOps(operations, to: &rows, id: \.id, project: project)
        if pendingChanged {
          rows.removeLast(pendingCount)
          appendPending(source)
        }
      } catch { rebuild(source) }
    case .reset: rebuild(source)
    }
    revision =
      rowGeneration == nil ? source.displayRevision : max(revision &+ 1, source.displayRevision)
    (rowGeneration, pendingGeneration, lastNativeQueue) = (generation, pending, queue)
    return (rows, revision)
  }
  private func rebuild(_ source: ConversationStore) {
    rows = source.rows.map(project)
    appendPending(source)
  }
  private func appendPending(_ source: ConversationStore) {
    let pending = Self.pendingRows(
      source.pendingMessages, nativeQueue: source.composer.nativeQueue, project: project)
    pendingCount = pending.count
    rows.append(contentsOf: pending)
  }
  static func pendingRows(
    _ pending: PendingMessages, nativeQueue: HarnessQueue? = nil,
    project: (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init
  ) -> [ViewRow] {
    let queued = pending.queuedRowIDs
    return pending.mapRows { row, sentAt in
      var result = project(row)
      result.awaitingAgentSince = sentAt
      result.isQueuedPending =
        queued.contains(row.id)
        || (nativeQueue.map {
          $0.scope != "pending" && pending.input(for: row.id, in: $0) != nil
        } == true)
      return result
    }
  }
}
nonisolated extension FormProblem {
  static func fromCore(
    cards: [OmnigentCoreFFI.DecisionCard], cardID: String, values: [String: ElicitationValue]
  ) -> Self? {
    guard case .form(let fields) = cards.first(where: { $0.id == cardID })?.kind else { return nil }
    return OmnigentCoreFFI.validateForm(fields: fields, values: values)
  }
}
final class MessageMediaEnvironment {
  private var sources: [ObjectIdentifier?] = []
  private var fileLinks: WorkspaceFileLinks?
  private var imageLinks: WorkspaceFileLinks?
  private var previews: (owner: ObjectIdentifier, reader: AttachmentPreviews)?
  func update(
    _ context: inout NativeViewContext, workspace: WorkspaceBrowserModel?,
    viewer: WorkspaceBrowserModel?, conversation: ConversationStore,
    report: @escaping @MainActor (String) -> Void
  ) {
    let identity = [workspace, viewer].map { $0.map(ObjectIdentifier.init) }
    if identity != sources {
      sources = identity
      imageLinks = workspace.map { Self.links($0, report: report) }
      fileLinks =
        viewer.flatMap { $0 === workspace ? nil : Self.links($0, report: report) } ?? imageLinks
    }
    if previews?.owner != ObjectIdentifier(conversation) {
      previews?.reader.invalidate()
      previews = (
        ObjectIdentifier(conversation),
        AttachmentPreviews { [conversation] in
          try await conversation.attachmentPreview(reference: $0)
        }
      )
    }
    (context.attachmentPreviews, context.workspaceFileLinks, context.workspaceImageLinks) = (
      previews?.reader, fileLinks, imageLinks
    )
  }
  func stop() {
    previews?.reader.invalidate()
    previews = nil
  }
  private static func links(
    _ workspace: WorkspaceBrowserModel, report: @escaping @MainActor (String) -> Void
  ) -> WorkspaceFileLinks {
    let source = workspace.source
    let store = source as? WorkspaceStore
    let readFamilyImage: (@MainActor (String) async throws -> Data)? =
      if let store { { try await store.readChatImage($0) } } else { nil }
    return WorkspaceFileLinks(
      root: { source.workingFolder }, home: { store?.environment?.home },
      loadLocations: { await store?.loadEnvironment() }, canBrowseHost: { source.canBrowseHost },
      report: report,
      listFolder: { folder in
        var (listing, cursor, pages) = (WorkspaceFolderListing(files: []), String?.none, 0)
        repeat {
          let page = try await source.listDirectory(folder, after: cursor)
          for entry in page.entries {
            if entry.kind == .directory {
              listing.folders.insert(entry.name)
            } else {
              listing.files.insert(entry.name)
            }
          }
          (cursor, pages) = (page.nextCursor, pages + 1)
        } while cursor != nil && pages < 20
        listing.isComplete = cursor == nil
        return listing
      },
      readImage: { path in
        if let store { return try await store.readChatImage(path) }
        guard case .image(_, let data) = try await source.readFile(path).preview else {
          throw WorkspaceImageError.notAnImage
        }
        return data
      }, readFamilyImage: readFamilyImage, videoSource: source,
      downloadVideo: WorkspaceActionsAdapter.actions(workspace, mention: nil, report: report)
        .download,
      open: { [weak workspace] target in
        guard let workspace else { return }
        Task {
          guard target.isFolder else {
            await workspace.open(.file(path: target.path, line: target.line.map { UInt64($0) }))
            return
          }
          workspace.hideDocument()
          if workspace.tab != .files { workspace.tab = .files }
          await workspace.tree.reveal(target.path, expandingFolder: true)
        }
      })
  }
}
enum AdvisorMapping {
  static func state(_ store: AdvisorStore?, info: ServerSettingsInfo?) -> AdvisorViewState? {
    guard let store, let info, info.advisor else { return nil }
    let prompt: AdvisorViewState.Prompt? =
      info.isAdmin || info.singleUser
      ? store.prompt.project(
        loading: .loading, failed: { .failed($0.message) }, loaded: { .ready($0) }) : nil
    return AdvisorViewState(
      settings: store.settings.project(
        loading: .loading, failed: { _ in .failed }, loaded: { .ready($0) }),
      isSavingSwitch: store.isSavingSwitch, switchError: store.switchError?.message, prompt: prompt,
      isSavingPrompt: store.isSavingPrompt, promptError: store.promptError?.message,
      isRunning: store.isRunning, runSummary: store.runs?.summary, runError: store.runError?.message
    )
  }
  static func actions(_ store: AdvisorStore?) -> AdvisorActions {
    var actions = AdvisorActions()
    guard let store else { return actions }
    (actions.setEnabled, actions.retry, actions.retryPrompt, actions.run) = (
      asyncAction(store.setEnabled), asyncAction(store.loadSettings), asyncAction(store.loadPrompt),
      asyncAction(store.run)
    )
    actions.savePrompt = { await store.savePrompt($0)?.prompt }
    return actions
  }
  static func load(_ store: AdvisorStore?, info: ServerSettingsInfo?, admin: Bool) async {
    guard let store, let info, info.advisor else { return }
    await store.loadSettings()
    if admin, info.isAdmin || info.singleUser { await store.loadPrompt() }
  }
}
enum LivenessAdapter {
  static func notice(_ store: ConversationStore, serverURL: String?) -> SessionLivenessNotice? {
    guard let header = store.header, !header.readOnly, !header.archived, !store.isClosed else {
      return nil
    }
    let liveness = liveness(header, runnerUnavailable: store.runnerUnavailable != nil)
    let launch = SandboxAdapter.launchNote(header.sandboxLaunch)
    let failedLaunch = launch?.standing == .failed ? launch : nil
    if liveness == .online || (liveness == .unknown && failedLaunch == nil) { return nil }
    var notice = SessionLivenessNotice(
      liveness: liveness, sessionID: store.sessionID, serverURL: serverURL ?? "",
      wrapper: header.settings?.wrapper, harness: header.settings?.harness)
    notice.failedLaunch = failedLaunch
    return notice
  }
  static func resumesOnMachine(_ header: OmnigentCoreFFI.SessionHeader) -> Bool {
    guard let settings = header.settings, !header.readOnly, !header.archived else { return false }
    return (header.permissionLevel.map { $0 >= 4 } ?? true) && isUnbound(settings)
  }
  static func isUnbound(_ settings: OmnigentCoreFFI.SessionSettings) -> Bool {
    (settings.hostId ?? "").isEmpty && settings.runnerBound == false
  }
  static func liveness(_ header: OmnigentCoreFFI.SessionHeader, runnerUnavailable: Bool)
    -> SessionLiveness
  {
    let settings = header.settings
    let unboundNative =
      settings.map { isUnbound($0) && isNativeTerminalHarness($0.harness) } ?? false
    return SessionLiveness.derive(
      SessionLiveness.Signals(
        sandbox: SandboxSignals(
          launch: SandboxAdapter.launchNote(header.sandboxLaunch), profile: nil, hostSandbox: nil,
          hostId: settings?.hostId, hostOnline: settings?.hostOnline,
          runnerOnline: unboundNative
            ? false : settings?.runnerOnline ?? (runnerUnavailable ? false : nil),
          hostResumable: settings?.hostResumable ?? false, turnActive: header.status == .running,
          canEdit: !header.readOnly && !header.archived,
          isOwner: header.permissionLevel.map { $0 >= 4 } ?? true),
        isSubagent: settings?.parentId != nil))
  }
}
enum DesignRequestAdapter {
  static func rows(_ outbox: DesignRequestOutbox?, in sessionID: String) -> [DesignRequestRow] {
    (outbox?.requests(in: sessionID) ?? []).map {
      let state: DesignRequestRow.State =
        switch $0.status {
        case .waiting: .waiting
        case .sending: $0.isSlow ? .slow : .sending
        case .failed(let message, let canRetry): .failed(message, canRetry: canRetry)
        }
      return DesignRequestRow(
        id: $0.id, tool: $0.tool == .annotate ? .annotate : .draw, label: $0.label, state: state)
    }
  }
  static func actions(_ outbox: DesignRequestOutbox?) -> DesignRequestActions? {
    outbox.map { DesignRequestActions(retry: $0.retry, remove: $0.remove) }
  }
}
enum NestedAgentGate {
  static func offered(_ connection: ConnectionStore) -> Bool {
    connection.pages?.offered?.siblingSessions == true
  }
}
enum SessionToolsAdapter {
  struct Routes {
    var openSession: @MainActor (String) -> Void
    var openNewSideChat: (@MainActor (String, Bool) -> Void)?
    var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
    var showPullRequests: @MainActor () -> Void
    var showGoal: @MainActor () -> Void
    var report: @MainActor (String) -> Void
    var showPullRequest: (@MainActor (String) -> Void)?
  }
  static func goalControl(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> GoalControl?
  {
    let settings = store.header?.settings
    if let settings, !store.composer.acceptsTerminalSettings(settings),
      let current = store.composer.configuration
    {
      return OmnigentCoreFFI.goalControl(
        wrapper: current.wrapper, harness: current.harness, agentName: nil,
        parentId: current.parentId)
    }
    return OmnigentCoreFFI.goalControl(
      wrapper: settings?.wrapper, harness: settings?.harness, agentName: summary?.agentName,
      parentId: settings?.parentId)
  }
  static func add(
    to extras: inout ComposerExtraActions, store: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?, routes: Routes
  ) {
    let (tools, readOnly) = (store.tools, ComposerAdapter.isReadOnly(store))
    extras.newSideChat = sideChat(store, routes: routes)
    switch goalControl(store, summary: summary) {
    case .managed: extras.setGoal = routes.showGoal
    case .command: if !readOnly || tools.goal != nil { extras.setGoal = routes.showGoal }
    case nil: break
    }
    if let isOn = codexPlanMode(
      wrapper: store.header?.settings?.wrapper,
      collaborationMode: store.sections.first { $0.id == "collaboration" }?.summary)
    {
      extras.isPlanOn = isOn
      if !readOnly {
        extras.togglePlan = asyncAction {
          guard !tools.isBusy else { return }
          await tools.setPlanMode(!isOn)
          if let error = tools.lastError {
            routes.report("Could not \(isOn ? "exit" : "enter") Plan mode: \(error.message)")
          }
        }
      }
    }
    extras.indicators = ComposerIndicatorActions(
      openPullRequests: routes.showPullRequests, openPullRequest: routes.showPullRequest,
      openSubagent: routes.openSession, openGoal: extras.setGoal)
  }
  static func sideChat(_ store: ConversationStore, routes: Routes) -> (@MainActor () -> Void)? {
    guard offersSideChat(store) else { return nil }
    return { _ = startSideChat(store, routes: routes) }
  }
  static func offersSideChat(_ store: ConversationStore) -> Bool {
    let settings = store.header?.settings
    return !ComposerAdapter.isReadOnly(store) && settings?.isSideChat != true
      && settings?.sideChatSourceId == nil
      && OmnigentCoreFFI.offersSideChat(
        harness: settings?.harness, sideChatAllowed: settings?.sideChatAllowed,
        permissionLevel: store.header?.permissionLevel)
  }
  static func send(_ store: ConversationStore, newSession: (@MainActor () -> Void)?, routes: Routes)
    async
  {
    store.composer.awaitSideChatFork = routes.awaitForkedSideChat
    switch await store.composer.send() {
    case .handled, .rewind: break
    case .newSession: newSession?()
    case .sideChat(let question):
      if startSideChat(store, routes: routes, question: question) { store.composer.text = "" }
    case .goal: routes.showGoal()
    case .openSession(let sessionID): routes.openSession(sessionID)
    }
  }
  static func watchForks(_ store: ConversationStore, routes: Routes) {
    store.composer.awaitSideChatFork = routes.awaitForkedSideChat
  }
  @discardableResult static func startSideChat(
    _ store: ConversationStore, routes: Routes, quote: String? = nil, question: String = ""
  ) -> Bool {
    guard let open = routes.openNewSideChat else {
      routes.report("Side chats open in tabs, which this window doesn't have.")
      return false
    }
    let start = sideChatStart(harness: store.header?.settings?.harness, quote: quote)
    open(question.isEmpty ? start.draft : question, !question.isEmpty)
    return true
  }
  static func addSelectionActions(
    to actions: inout ConversationActions, store: ConversationStore, routes: Routes
  ) {
    guard !ComposerAdapter.isReadOnly(store) else { return }
    let composer = store.composer
    actions.replyWithSelection = { composer.quote($0) }
    if sideChat(store, routes: routes) != nil {
      actions.askInSideChat = { startSideChat(store, routes: routes, quote: $0) }
    } else if let settings = store.header?.settings,
      settings.isSideChat || settings.sideChatSourceId != nil
    {
      actions.askInSideChat = { composer.text = replyQuote(draft: composer.text, selection: $0) }
    }
  }
  static func indicators(_ store: ConversationStore, screen: ConversationViewState)
    -> ComposerTaskIndicators
  {
    let background = store.sections.first { $0.id == "status" }?.details.first {
      $0.id == "background"
    }.flatMap { Int($0.text) }
    let details = store.sections.first { $0.id == "background-tasks" }?.details ?? []
    var indicators = ComposerTaskIndicators(
      backgroundTasks: background ?? 0,
      backgroundTaskList: details.filter { $0.id != "undetailed" }.map {
        ComposerBackgroundTask(id: $0.id, title: $0.title, command: $0.text.isEmpty ? nil : $0.text)
      }, backgroundTaskNote: details.first { $0.id == "undetailed" }?.text,
      subagents: SubagentGroup(state: screen)?.tally ?? [], goal: store.tools.goal.map(goal))
    indicators.agentWorking = screen.header.status == .running
    return indicators
  }
  static func setPullRequests(
    _ panel: SessionPanelStore?, label: String?, on tray: inout ComposerTray
  ) {
    let preview: [PullRequestSummary] =
      if let panel, case .loaded(let rows, _) = PullRequestAdapter.state(panel) {
        rows.enumerated().sorted {
          ($0.element.status.priority, $0.offset) < ($1.element.status.priority, $1.offset)
        }.map(\.element)
      } else { [] }
    (tray.pullRequest, tray.pullRequestPreview, tray.pullRequestStatus) = (
      label, preview, preview.first?.status
    )
  }
  static func pullRequestLabel(_ panel: SessionPanelStore?) -> String? {
    guard case .loaded(let list) = panel?.pullRequests else { return nil }
    return switch list.pullRequests.count {
    case 0: nil
    case 1: list.pullRequests.first.map { "\($0.numberPrefix)\($0.number)" }
    case let count: "\(count) PRs"
    }
  }
  static func goal(_ goal: SessionGoal) -> ComposerGoal {
    ComposerGoal(
      objective: goal.objective, status: goal.status,
      usage: ComposerGoal.usage(
        tokensUsed: goal.tokensUsed, tokenBudget: goal.tokenBudget, seconds: goal.timeUsedSeconds),
      tokenBudget: goal.tokenBudget, canPause: goal.canPause, canResume: goal.canResume)
  }
  static func goalSheet(_ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> GoalSheetState?
  {
    let tools = store.tools
    guard let control = goalControl(store, summary: summary) else { return nil }
    let mode: GoalSheetState.Mode =
      switch control {
      case .managed: .managed(goal: tools.goal.map(goal))
      case .command(let backend): .command(backend: backend, goal: tools.goal.map(goal))
      }
    return GoalSheetState(
      mode: mode, isBusy: tools.isBusy, errorMessage: tools.lastError?.message,
      isReadOnly: ComposerAdapter.isReadOnly(store))
  }
  static func goalActions(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?,
    dismiss: @escaping @MainActor () -> Void, report: @escaping @MainActor (String) -> Void
  ) -> GoalSheetActions {
    let tools = store.tools
    if case .command = goalControl(store, summary: summary) {
      let send: @MainActor (String) -> Void = { condition in
        guard !ComposerAdapter.isReadOnly(store), let command = goalCommand(condition: condition)
        else { return }
        let composer = store.composer
        guard composer.text.isEmpty, composer.attachments.items.isEmpty, composer.quotes.isEmpty,
          composer.mentions.isEmpty, composer.reviewComments.isEmpty
        else {
          report("Send or clear the message you are writing before changing the goal.")
          return
        }
        composer.text = command
        dismiss()
        Task { await composer.send() }
      }
      var actions = GoalSheetActions(submit: { condition, _ in send(condition) }, dismiss: dismiss)
      if goalControl(store, summary: nil) == .command(backend: "Claude"),
        !ComposerAdapter.isReadOnly(store)
      {
        actions.clear = { send("clear") }
      }
      return actions
    }
    return GoalSheetActions(
      submit: asyncAction { objective, budget in
        if await tools.saveGoal(
          objective: objective, tokenBudget: budget, activate: tools.goal == nil)
        {
          dismiss()
        }
      }, setActive: asyncAction(tools.setGoalActive),
      clear: asyncAction {
        await tools.clearGoal()
        if tools.lastError == nil { dismiss() }
      },
      dismiss: {
        tools.dismissError()
        dismiss()
      })
  }
}
struct SessionGoalPresenter {
  let conversation: ConversationStore
  let summary: OmnigentCoreFFI.SessionSummary?
  @NativeValue var isPresented: Bool
  var health: ConnectionHealth?
  let report: @MainActor (String) -> Void
  fileprivate struct FallbackRead: Equatable {
    var owner: ObjectIdentifier
    var active: Bool
    var reconnections: Int
    var running: Bool
  }
  fileprivate var currentSummary: OmnigentCoreFFI.SessionSummary? {
    summary?.id == conversation.sessionID ? summary : nil
  }
  fileprivate var control: GoalControl? {
    SessionToolsAdapter.goalControl(conversation, summary: currentSummary)
  }
  fileprivate func fallback(in context: NativeViewContext) -> FallbackRead? {
    guard control == .managed,
      !conversation.tools.acceptsGoal(currentSummary?.currentGoalObservation),
      !conversation.tools.acceptsGoal(conversation.header?.goalObservation),
      !context.isTabContentHidden, health?.reachability.isDisrupted != true
    else { return nil }
    return FallbackRead(
      owner: ObjectIdentifier(conversation), active: context.appearsActive,
      reconnections: health?.reconnections ?? 0, running: conversation.isRunning)
  }
}
final class SessionGoalObservation {
  private let changes = NativeObservation()
  private let form = NativeObservation()
  private let activity = VisibleActivity()
  private let presentation = PageAdapterSheet()
  private var read: SessionGoalPresenter.FallbackRead?
  private var control: GoalControl?
  private weak var owner: ConversationStore?
  private var loading: Task<Void, Never>?
  deinit { loading?.cancel() }
  func update(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let conversation = input.conversation
    if let owner, owner !== conversation {
      stop()
      input.isPresented = false
    }
    owner = conversation
    changes.start {
      (input.currentSummary?.currentGoalObservation, input.control, input.fallback(in: context))
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      conversation.tools.observeGoal(snapshot.0)
      let offers = snapshot.1 != nil
      if conversation.composer.offersGoal != offers { conversation.composer.offersGoal = offers }
      if control != nil, control != snapshot.1 { input.isPresented = false }
      control = snapshot.1
      guard read != snapshot.2 else { return }
      read = snapshot.2
      activity.update(nil, attached: false, in: context)
      guard read != nil else { return }
      activity.update(
        { _ in
          var seconds = 5
          while !Task.isCancelled {
            let available = await conversation.tools.refreshGoal(quietly: true)
            seconds = available ? 5 : min(seconds * 2, 60)
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
          }
        }, attached: true, in: context)
    }
    form.observe { [weak self] in self?.show(input, in: context) }
  }
  private func show(_ input: SessionGoalPresenter, in context: NativeViewContext) {
    let (store, summary) = (input.conversation, input.currentSummary)
    guard input.isPresented, let state = SessionToolsAdapter.goalSheet(store, summary: summary)
    else {
      loading?.cancel()
      loading = nil
      presentation.dismiss()
      return
    }
    let dismiss = { @MainActor in input.isPresented = false }
    presentation.show(
      GoalSheet(
        state: state,
        actions: SessionToolsAdapter.goalActions(
          store, summary: summary, dismiss: dismiss, report: input.report)),
      id: ObjectIdentifier(store), layout: ("Session Goal", CGSize(width: 490, height: 470)),
      in: context, onDismiss: dismiss)
    if input.control == .managed, loading == nil {
      loading = Task { await store.tools.refreshGoal(quietly: false) }
    }
  }
  func stop() {
    changes.cancel()
    form.cancel()
    presentation.dismiss()
    activity.update(nil, attached: false, in: .init())
    loading?.cancel()
    (loading, read, control, owner) = (nil, nil, nil, nil)
  }
}
final class SessionRewindPresenter {
  private let changes = NativeObservation()
  private let presentation = PageAdapterSheet()
  private weak var current: RewindPicker?
  private var loading: Task<Void, Never>?
  deinit { loading?.cancel() }
  func update(
    composer: ComposerStore, open: @escaping @MainActor (String) -> Void,
    report: @escaping @MainActor (String) -> Void, in context: NativeViewContext
  ) {
    changes.observe { [weak self] in
      guard let self else { return }
      guard let picker = composer.rewindPicker else { return close() }
      let phase: RewindPickerState.Phase =
        switch picker.phase {
        case .loading: .loading
        case .loaded: .loaded
        case .failed(let message): .failed(message)
        }
      let older: RewindPickerState.Older =
        switch picker.older {
        case .loading: .loading
        case .failed(let message): .failed(message)
        case .idle: picker.olderCursor == nil ? .none : .available
        }
      let sheet = RewindPickerSheet(
        state: RewindPickerState(
          phase: phase,
          prompts: picker.prompts.map { RewindPickerState.Prompt(id: $0.itemId, text: $0.text) },
          older: older),
        actions: RewindPickerActions(
          choose: asyncAction { id in
            guard let prompt = picker.prompts.first(where: { $0.itemId == id }),
              let outcome = await composer.rewind(to: prompt)
            else { return }
            open(outcome.sessionID)
            if let warning = outcome.warning { report(warning) }
          }, loadOlder: asyncAction(picker.loadOlder), dismiss: composer.dismissRewindPicker))
      presentation.show(
        sheet, id: ObjectIdentifier(picker), layout: ("Rewind", CGSize(width: 560, height: 540)),
        in: context
      ) { if composer.rewindPicker === picker { composer.dismissRewindPicker() } }
      if current !== picker {
        current = picker
        loading?.cancel()
        loading = Task { await picker.load() }
      }
    }
  }
  func stop() {
    changes.cancel()
    close()
  }
  private func close() {
    loading?.cancel()
    (current, loading) = (nil, nil)
    presentation.dismiss()
  }
}
