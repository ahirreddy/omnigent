import CoreGraphics
import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum ConversationAdapter {
  static let (offlineStatus, offlineEmptyStatus) = (
    "Offline \u{2014} showing saved messages", "Offline \u{2014} no messages saved for this session"
  )
  static func viewer(_ server: OmnigentCoreFFI.ConnectedServer?) -> String? {
    guard let id = server?.userId, !id.isEmpty, id != "local" else { return nil }
    return id
  }
  static func isShared(owner: String?, viewer: String?, grants: [OmnigentCoreFFI.SessionGrant])
    -> Bool
  {
    viewer.map { user in
      (owner != nil && owner != user) || grants.contains { $0.userId != user }
    } ?? false
  }
  static func ownedByViewer(_ summary: CoreSession?, server: OmnigentCoreFFI.ConnectedServer?)
    -> Bool
  {
    viewer(server).map { user in summary?.owner.map { $0 == user } ?? true } ?? false
  }
  static func screenState(_ store: ChatStore, summary: CoreSession?) -> ConversationViewState {
    var state = liveState(store, summary: summary)
    state.transcriptStatus = transcriptStatus(store)
    return state
  }
  static func chromeState(_ store: ChatStore, summary: CoreSession?) -> ConversationViewState {
    var out = baseState(store, summary: summary)
    (out.errorMessage, out.summary) = (errorMessage(store), summary.map(UISession.init))
    out.approvalModeTitle = store.composer.approvalModeMenu.flatMap {
      ComposerAdapter.approvalModes($0).selected?.label
    }
    out.effortTitle =
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    return out
  }
  static func statusLine(_ store: ChatStore, summary: CoreSession?) -> SessionStatusLine {
    var state = baseState(store, summary: summary)
    state.transcriptStatus = transcriptStatus(store)
    return SessionStatusLine(state)
  }
  private static func transcriptStatus(_ store: ChatStore) -> TranscriptStatus {
    let digest = store.transcriptDigest
    return TranscriptStatus(
      isEmpty: digest.isEmpty, lastInterrupted: digest.lastInterrupted,
      activityTitle: digest.activityTitle)
  }
  private static func baseState(_ store: ChatStore, summary: CoreSession?) -> ConversationViewState
  {
    var header =
      store.header ?? SessionHeader(id: store.sessionID, title: summary?.title ?? "Loading\u{2026}")
    if let settings = header.settings, !store.composer.acceptsTerminalSettings(settings) {
      header.settings = nil
    }
    return ConversationViewState(
      header: header, decisions: store.decisions.cards.map(UIDecision.init),
      decisionPhases: decisionPhases(store.decisions), sections: store.sections)
  }
  private static func liveState(_ store: ChatStore, summary: CoreSession?) -> ConversationViewState
  {
    var out = chromeState(store, summary: summary)
    (out.connectionStatus, out.isHydrating, out.sendCount) = (
      connectionStatus(store), isHydrating(store), store.sendCount
    )
    (out.turnDurations, out.turnStartedAt) = (store.turnTimer.durations, store.turnTimer.startedAt)
    return out
  }
  private static func history(_ store: ChatStore) -> LiveTranscriptRows.History {
    LiveTranscriptRows.History(
      hasMore: store.hasOlderHistory && !store.isOffline, isLoading: store.isLoadingOlderHistory,
      completedReads: store.olderHistoryReads)
  }
  static func isHydrating(_ store: ChatStore) -> Bool {
    !store.hasLoaded && !store.isHydrated && !store.isClosed && !store.isOffline
      && store.transcriptDigest.isEmpty
  }
  static func liveRows(_ store: ChatStore, projection: ConversationRowsProjection = .init())
    -> LiveTranscriptRows
  {
    LiveTranscriptRows(history: { history(store) }, read: { projection.read(store) })
  }
  static func errorMessage(_ store: ChatStore) -> String? {
    let current = store.errors.last {
      guard !$0.isConnectivityProblem else { return false }
      return switch $0 {
      case .Link, .Transport: false
      default: true
      }
    }
    return current?.message ?? store.lastFailure
  }
  static func decisionPhases(_ decisions: DecisionStore) -> [String: DecisionPhase] {
    var phases = decisions.errors.mapValues { DecisionPhase.failed(message: $0.message) }
    for (id, answer) in decisions.answers { phases[id] = answer.answeredPhase }
    return phases
  }
  static func connectionStatus(_ store: ChatStore) -> String? {
    if store.isClosed { return "This session is no longer available." }
    if let target = store.supersededBy { return "This conversation continues in \(target)." }
    if store.visibleOffline {
      return store.transcriptDigest.isEmpty ? offlineEmptyStatus : offlineStatus
    }
    switch store.link {
    case .live: return nil
    case .idle, .connecting: return store.hasLoaded ? nil : "Connecting\u{2026}"
    case .reconnecting, .closed, .stopped, .failed:
      guard let disruption = store.visibleLinkDisruption else { return nil }
      return switch disruption {
      case .reconnecting(let reason, let attempt, _):
        "Reconnecting\u{2026} attempt \(attempt) \u{00B7} \(ConnectionReason.text(reason))"
      case .closed: "The stream closed."
      case .stopped: "Disconnected."
      case .failed(let error): "The stream failed: \(error.message)"
      case .live, .idle, .connecting: nil
      }
    }
  }
}
final class ConversationRowsProjection {
  typealias ViewRow = OmnigentUIComponents.Row
  private let project: (OmnigentCoreFFI.Row) -> ViewRow
  private weak var store: ChatStore?
  private var (changes, lastNativeQueue): (ConversationRowChanges?, HarnessQueue?) = (nil, nil)
  private var (rowGeneration, pendingGeneration): (UInt64?, UInt64?) = (nil, nil)
  private var (pendingCount, revision, rows): (Int, UInt64, [ViewRow]) = (0, 0, [])
  init(project: @escaping (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init) {
    self.project = project
  }
  func read(_ source: ChatStore) -> (rows: [ViewRow], revision: UInt64) {
    let switched = source !== store
    if switched { (store, changes) = (source, source.observeRowChanges()) }
    guard let changes else { return (rows, revision) }
    let (generation, pending) = (changes.generation, source.pendingMessages.generation)
    let queue = source.pendingMessages.rows.isEmpty ? nil : source.composer.nativeQueue
    let pendingChanged = pending != pendingGeneration || queue != lastNativeQueue
    guard switched || generation != rowGeneration || pendingChanged else { return (rows, revision) }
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
  private func rebuild(_ source: ChatStore) {
    rows = source.rows.map(project)
    appendPending(source)
  }
  private func appendPending(_ source: ChatStore) {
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
      var out = project(row)
      out.awaitingAgentSince = sentAt
      out.isQueuedPending =
        queued.contains(row.id)
        || (nativeQueue.map { $0.scope != "pending" && pending.input(for: row.id, in: $0) != nil }
          == true)
      return out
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
  private var sourceID: ObjectIdentifier?
  private var links: WorkspaceFileLinks?
  private var previews: (owner: ObjectIdentifier, reader: AttachmentPreviews)?
  func update(
    _ context: inout ViewContext, workspace: WorkspaceStore?, conversation: ChatStore,
    openFile: @escaping @MainActor (WorkspaceFileTarget) -> Void, report: @escaping IDAction
  ) {
    let identity = workspace.map(ObjectIdentifier.init)
    if identity != sourceID {
      sourceID = identity
      links = workspace.map { Self.links($0, openFile: openFile, report: report) }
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
      previews?.reader, links, links
    )
  }
  func stop() {
    previews?.reader.invalidate()
    previews = nil
  }
  private static func links(
    _ store: WorkspaceStore, openFile: @escaping @MainActor (WorkspaceFileTarget) -> Void,
    report: @escaping IDAction
  ) -> WorkspaceFileLinks {
    let download: (@MainActor (String) -> Void)?
    #if os(macOS)
      download = asyncAction { await WorkspaceFileSaver.save($0, from: store, report: report) }
    #else
      download = asyncAction {
        await WorkspaceFilePresenter.present($0, from: store, report: report)
      }
    #endif
    return WorkspaceFileLinks(
      root: { store.workingFolder }, home: { store.environment?.home },
      loadLocations: { await store.loadEnvironment() }, canBrowseHost: { store.canBrowseHost },
      report: report,
      listFolder: { folder in
        var listing = WorkspaceFolderListing(files: [])
        var cursor: String?
        var pages = 0
        repeat {
          let page = try await store.listDirectory(folder, after: cursor)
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
      readImage: { try await store.readChatImage($0) },
      readFamilyImage: { try await store.readChatImage($0) },
      readVideo: { path, offset, length in
        let part = try await store.readVideo(path, offset: offset, length: length)
        return ChatVideoChunk(
          data: part.data, offset: part.offset, totalLength: part.totalLength,
          videoType: part.videoType)
      },
      downloadVideo: download,
      open: openFile)
  }
}
enum PullRequestAdapter {
  private static let freshness: TimeInterval = 5 * 60
  private static let relativeFormatter: RelativeDateTimeFormatter = {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return formatter
  }()
  static func summaries(_ panel: PanelStore, now: Date = .now) -> [PullRequestSummary] {
    guard panel.offersPullRequests, case .loaded(let list) = panel.pullRequests else { return [] }
    return list.pullRequests.map { item in
      let stored: PullRequestSummary.Status =
        switch item.status {
        case .open: .open
        case .draft: .draft
        case .merged: .merged
        case .closed: .closed
        case .unknown: .unknown
        }
      let settled = stored == .merged || stored == .closed
      let liveStatus: PullRequestSummary.Status? =
        panel.liveConditions[item.url].map {
          switch $0 {
          case .merged: .merged
          case .closed: .closed
          case .conflict: .conflicts
          case .checksFailing: .failing
          case .checksRunning: .running
          case .ready: .ready
          case .draft: .draft
          case .open: .open
          case .unknown: .unknown
          }
        }
      let status = settled ? stored : (liveStatus ?? stored)
      let relation: String? =
        switch item.relationship {
        case "created": "Created in this session"
        case "worked_on": "Worked on in this session"
        case "attached": "Linked to this session"
        case "inferred": "From the session's branch"
        default: nil
        }
      let checked: String? = (item.stateCheckedAt?.unixDate).flatMap { date in
        guard now.timeIntervalSince(date) >= freshness else { return nil }
        return "Checked \(relativeFormatter.localizedString(for: date, relativeTo: now))"
      }
      let detail = [relation, checked].compactMap(\.self).joined(separator: " \u{00B7} ")
      let number = "\(item.numberPrefix)\(item.number)"
      var summary = PullRequestSummary(
        id: item.url, number: Int(clamping: item.number),
        title: item.title ?? "Pull request \(number)", repo: item.repository, url: item.url,
        status: status, detail: detail.isEmpty ? nil : detail)
      summary.numberPrefix = item.numberPrefix
      return summary
    }
  }
}
enum AdvisorMapping {
  static func state(_ store: AdvisorStore?, info: ServerSettingsInfo?) -> AdvisorViewState? {
    guard let store, let info, info.advisor else { return nil }
    return AdvisorViewState(
      settings: store.settings.project(
        loading: .loading, failed: { _ in .failed }, loaded: { .ready($0) }),
      isSavingSwitch: store.isSavingSwitch, switchError: store.switchError?.message)
  }
  static func actions(_ store: AdvisorStore?) -> AdvisorActions {
    var acts = AdvisorActions()
    guard let store else { return acts }
    (acts.setEnabled, acts.retry) = (asyncAction(store.setEnabled), asyncAction(store.loadSettings))
    return acts
  }
  static func load(_ store: AdvisorStore?, info: ServerSettingsInfo?) async {
    guard let store, let info, info.advisor else { return }
    await store.loadSettings()
  }
}
enum LivenessAdapter {
  static func notice(_ store: ChatStore, serverURL: String?) -> SessionLivenessNotice? {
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
  static func resumesOnMachine(_ header: CoreHeader) -> Bool {
    guard let settings = header.settings, !header.readOnly, !header.archived else { return false }
    return (header.permissionLevel.map { $0 >= 4 } ?? true) && isUnbound(settings)
  }
  static func isUnbound(_ settings: OmnigentCoreFFI.SessionSettings) -> Bool {
    (settings.hostId ?? "").isEmpty && settings.runnerBound == false
  }
  static func liveness(_ header: CoreHeader, runnerUnavailable: Bool) -> SessionLiveness {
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
    var openSession: IDAction
    var openNewSideChat: (@MainActor (String, Bool) -> Void)?
    var awaitForkedSideChat: (@MainActor () -> ForkedSideChats.Withdraw?)?
    var showPullRequests, showGoal: VoidAction
    var report: IDAction
    var showPullRequest: IDAction?
  }
  static func goalControl(_ store: ChatStore, summary: CoreSession?) -> GoalControl? {
    let settings = store.header?.settings
    if let settings, !store.composer.acceptsTerminalSettings(settings),
      let config = store.composer.configuration
    {
      return OmnigentCoreFFI.goalControl(
        wrapper: config.wrapper, harness: config.harness, agentName: nil, parentId: config.parentId)
    }
    return OmnigentCoreFFI.goalControl(
      wrapper: settings?.wrapper, harness: settings?.harness, agentName: summary?.agentName,
      parentId: settings?.parentId)
  }
  static func add(
    to extras: inout ComposerExtraActions, store: ChatStore, summary: CoreSession?, routes: Routes
  ) {
    let (tools, readOnly) = (store.tools, ComposerAdapter.isReadOnly(store))
    extras.newSideChat = sideChat(store, routes: routes)
    if let control = goalControl(store, summary: summary),
      control == .managed || !readOnly || tools.goal != nil
    {
      extras.setGoal = routes.showGoal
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
  static func sideChat(_ store: ChatStore, routes: Routes) -> VoidAction? {
    offersSideChat(store) ? { @MainActor in _ = startSideChat(store, routes: routes) } : nil
  }
  static func offersSideChat(_ store: ChatStore) -> Bool {
    let settings = store.header?.settings
    return !ComposerAdapter.isReadOnly(store) && settings?.isSideChat != true
      && settings?.sideChatSourceId == nil
      && OmnigentCoreFFI.offersSideChat(
        harness: settings?.harness, sideChatAllowed: settings?.sideChatAllowed,
        permissionLevel: store.header?.permissionLevel)
  }
  static func send(_ store: ChatStore, newSession: VoidAction?, routes: Routes) async {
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
  static func watchForks(_ store: ChatStore, routes: Routes) {
    store.composer.awaitSideChatFork = routes.awaitForkedSideChat
  }
  @discardableResult static func startSideChat(
    _ store: ChatStore, routes: Routes, quote: String? = nil, question: String = ""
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
    to actions: inout ConversationActions, store: ChatStore, routes: Routes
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
  static func indicators(_ store: ChatStore, screen: ConversationViewState)
    -> ComposerTaskIndicators
  {
    let background = store.sections.first { $0.id == "status" }?.detail("background").flatMap(
      Int.init)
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
  private struct PullRequestPreviewKey: Equatable {
    let offersPullRequests: Bool
    let pullRequests: CreationLoad<SessionPullRequests>
    let liveConditions: [String: PullRequestCondition]
    let minuteBucket: Int
  }
  private static var pullRequestPreviewCache:
    [ObjectIdentifier: (key: PullRequestPreviewKey, preview: [PullRequestSummary])] = [:]
  static func setPullRequests(_ panel: PanelStore?, label: String?, on tray: inout ComposerTray) {
    let preview: [PullRequestSummary]
    if let panel {
      let now = Date.now
      let key = PullRequestPreviewKey(
        offersPullRequests: panel.offersPullRequests,
        pullRequests: panel.pullRequests,
        liveConditions: panel.liveConditions,
        minuteBucket: Int(now.timeIntervalSince1970 / 60))
      let panelID = ObjectIdentifier(panel)
      if let cached = pullRequestPreviewCache[panelID], cached.key == key {
        preview = cached.preview
      } else {
        let computed = PullRequestAdapter.summaries(panel, now: now).enumerated().sorted {
          ($0.element.status.priority, $0.offset) < ($1.element.status.priority, $1.offset)
        }.map(\.element)
        if pullRequestPreviewCache.count >= 16 { pullRequestPreviewCache.removeAll(keepingCapacity: true) }
        pullRequestPreviewCache[panelID] = (key, computed)
        preview = computed
      }
    } else {
      preview = []
    }
    (tray.pullRequest, tray.pullRequestPreview, tray.pullRequestStatus) = (
      label, preview, preview.first?.status
    )
  }
  static func pullRequestLabel(_ panel: PanelStore?) -> String? {
    guard case .loaded(let list) = panel?.pullRequests, !list.pullRequests.isEmpty else {
      return nil
    }
    return list.pullRequests.count == 1
      ? list.pullRequests.first.map { "\($0.numberPrefix)\($0.number)" }
      : "\(list.pullRequests.count) PRs"
  }
  static func goal(_ goal: SessionGoal) -> ComposerGoal {
    ComposerGoal(
      objective: goal.objective, status: goal.status,
      usage: ComposerGoal.usage(
        tokensUsed: goal.tokensUsed, tokenBudget: goal.tokenBudget, seconds: goal.timeUsedSeconds),
      tokenBudget: goal.tokenBudget, canPause: goal.canPause, canResume: goal.canResume)
  }
  static func goalSheet(_ store: ChatStore, summary: CoreSession?) -> GoalSheetState? {
    guard let control = goalControl(store, summary: summary) else { return nil }
    let shown = store.tools.goal.map(goal)
    let mode: GoalSheetState.Mode =
      if case .command(let backend) = control { .command(backend: backend, goal: shown) } else {
        .managed(goal: shown)
      }
    return GoalSheetState(
      mode: mode, isBusy: store.tools.isBusy, errorMessage: store.tools.lastError?.message,
      isReadOnly: ComposerAdapter.isReadOnly(store))
  }
  static func goalActions(
    _ store: ChatStore, summary: CoreSession?, dismiss: @escaping VoidAction,
    report: @escaping IDAction
  ) -> GoalSheetActions {
    let tools = store.tools
    if case .command = goalControl(store, summary: summary) {
      let send: IDAction = { condition in
        guard !ComposerAdapter.isReadOnly(store), let command = goalCommand(condition: condition)
        else { return }
        let composer = store.composer
        guard composer.text.isEmpty, composer.attachments.items.isEmpty, composer.quotes.isEmpty,
          composer.mentions.isEmpty
        else {
          return report("Send or clear the message you are writing before changing the goal.")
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
      submit: asyncAction {
        if await tools.saveGoal(objective: $0, tokenBudget: $1, activate: tools.goal == nil) {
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
  let conversation: ChatStore
  let summary: CoreSession?
  @NativeValue var isPresented: Bool
  var health: ConnectionHealth?
  let report: IDAction
  fileprivate struct FallbackRead: Equatable {
    var owner: ObjectIdentifier
    var active, running: Bool
    var reconnections: Int
  }
  fileprivate var currentSummary: CoreSession? {
    summary?.id == conversation.sessionID ? summary : nil
  }
  fileprivate var control: GoalControl? {
    SessionToolsAdapter.goalControl(conversation, summary: currentSummary)
  }
  fileprivate func fallback(in context: ViewContext) -> FallbackRead? {
    guard control == .managed,
      !conversation.tools.acceptsGoal(currentSummary?.currentGoalObservation),
      !conversation.tools.acceptsGoal(conversation.header?.goalObservation),
      !context.isTabContentHidden, health?.visibleDisruption == nil
    else { return nil }
    return FallbackRead(
      owner: ObjectIdentifier(conversation), active: context.appearsActive,
      running: conversation.isRunning, reconnections: health?.reconnections ?? 0)
  }
}
final class SessionGoalObservation {
  private let (changes, form, activity, presentation) = (
    Watch(), Watch(), VisibleActivity(), PageAdapterSheet()
  )
  private var read: SessionGoalPresenter.FallbackRead?
  private var (control, loading): (GoalControl?, Task<Void, Never>?) = (nil, nil)
  private weak var owner: ChatStore?
  deinit { loading?.cancel() }
  func update(_ input: SessionGoalPresenter, in context: ViewContext) {
    let chat = input.conversation
    if let owner, owner !== chat {
      stop()
      input.isPresented = false
    }
    owner = chat
    changes.start(key: ObjectIdentifier(chat)) {
      (input.currentSummary?.currentGoalObservation, input.control, input.fallback(in: context))
    } deliver: { [weak self] snapshot in
      guard let self else { return }
      chat.tools.observeGoal(snapshot.0)
      let offers = snapshot.1 != nil
      if chat.composer.offersGoal != offers { chat.composer.offersGoal = offers }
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
            let available = await chat.tools.refreshGoal(quietly: true)
            seconds = available ? 5 : min(seconds * 2, 60)
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
          }
        }, attached: true, in: context)
    }
    form.observe(key: ObjectIdentifier(chat)) { [weak self] in
      guard let self else { return }
      let (store, summary) = (input.conversation, input.currentSummary)
      guard input.isPresented, let state = SessionToolsAdapter.goalSheet(store, summary: summary)
      else {
        loading?.cancel()
        loading = nil
        presentation.dismiss()
        return
      }
      let dismiss: VoidAction = { input.isPresented = false }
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
  }
  func stop() {
    cancelAll(changes, form)
    presentation.dismiss()
    activity.update(nil, attached: false, in: .init())
    loading?.cancel()
    (loading, read, control, owner) = (nil, nil, nil, nil)
  }
}
final class SessionRewindPresenter {
  private let (changes, presentation) = (Watch(), PageAdapterSheet())
  private weak var current: RewindPicker?
  private var loading: Task<Void, Never>?
  deinit { loading?.cancel() }
  func update(
    composer: ComposerStore, open: @escaping IDAction, report: @escaping IDAction,
    in context: ViewContext
  ) {
    changes.observe(key: ObjectIdentifier(composer)) { [weak self] in
      guard let self else { return }
      guard let picker = composer.rewindPicker else { return close() }
      let phase: RewindPickerState.Phase =
        if case .failed(let message) = picker.phase { .failed(message) } else {
          picker.phase == .loading ? .loading : .loaded
        }
      let older: RewindPickerState.Older =
        if case .failed(let message) = picker.older { .failed(message) } else {
          picker.older == .loading ? .loading : (picker.olderCursor == nil ? .none : .available)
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
