import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

enum ConversationAdapter {
  static let offlineStatus = "Offline \u{2014} showing saved messages"
  static let offlineEmptyStatus = "Offline \u{2014} no messages saved for this session"
  static func state(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    let paging = history(store)
    var state = liveState(store, summary: summary)
    state.revision = store.displayRevision
    state.rows =
      store.rows.map(OmnigentUIComponents.Row.init)
      + ConversationRowsProjection.pendingRows(store.pendingMessages)
    (state.hasMoreHistory, state.isLoadingHistory) = (paging.hasMore, paging.isLoading)
    state.historyReads = paging.completedReads
    return state
  }
  static func viewer(_ server: OmnigentCoreFFI.ConnectedServer?) -> String? {
    guard let user = server?.userId, !user.isEmpty, user != "local" else { return nil }
    return user
  }
  static func isShared(
    owner: String?, viewer: String?, grants: [OmnigentCoreFFI.SessionGrant]
  ) -> Bool {
    guard let viewer else { return false }
    return (owner != nil && owner != viewer) || grants.contains { $0.userId != viewer }
  }
  static func ownedByViewer(
    _ summary: OmnigentCoreFFI.SessionSummary?, server: OmnigentCoreFFI.ConnectedServer?
  ) -> Bool {
    guard let viewer = viewer(server) else { return false }
    return summary?.owner.map { $0 == viewer } ?? true
  }
  static func screenState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    var state = liveState(store, summary: summary)
    state.transcriptStatus = transcriptStatus(store)
    return state
  }
  static func chromeState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    var state = baseState(store, summary: summary)
    state.errorMessage = errorMessage(store)
    state.summary = summary.map(OmnigentUIComponents.SessionSummary.init)
    state.approvalModeTitle = approvalModeTitle(store)
    state.effortTitle =
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    return state
  }
  static func statusLine(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> SessionStatusLine {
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
    ConversationViewState(
      header: header(store, summary: summary),
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions), sections: store.sections)
  }
  private static func liveState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    var state = chromeState(store, summary: summary)
    state.connectionStatus = connectionStatus(store)
    state.turnDurations = store.turnTimer.durations
    (state.turnStartedAt, state.isHydrating) = (store.turnTimer.startedAt, isHydrating(store))
    state.sendCount = store.sendCount
    return state
  }
  private static func header(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> SessionHeader {
    guard var header = store.header else {
      return SessionHeader(id: store.sessionID, title: summary?.title ?? "Loading\u{2026}")
    }
    if let settings = header.settings, !store.composer.acceptsTerminalSettings(settings) {
      header.settings = nil
    }
    return header
  }
  private static func history(_ store: ConversationStore) -> LiveTranscriptRows.History {
    LiveTranscriptRows.History(
      hasMore: store.hasOlderHistory && !store.isOffline,
      isLoading: store.isLoadingOlderHistory, completedReads: store.olderHistoryReads)
  }
  static func isHydrating(_ store: ConversationStore) -> Bool {
    !store.isHydrated && !store.isClosed && !store.isOffline && store.transcriptDigest.isEmpty
  }
  static func approvalModeTitle(_ store: ConversationStore) -> String? {
    store.composer.approvalModeMenu.flatMap { ComposerAdapter.approvalModes($0).selected?.label }
  }
  static func liveRows(
    _ store: ConversationStore, projection: ConversationRowsProjection = .init()
  ) -> LiveTranscriptRows {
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
    switch store.link {
    case .live: return nil
    case .idle, .connecting: return store.hasLoaded ? nil : "Connecting\u{2026}"
    case .reconnecting(let reason, let failures, _):
      guard failures >= 2 else { return nil }
      let attempt = failures > 1 ? " attempt \(failures)" : ""
      return "Reconnecting\u{2026}\(attempt) \u{00B7} \(ConnectionReason.text(reason))"
    case .closed: return "The stream closed."
    case .stopped: return "Disconnected."
    case .failed(let error): return "The stream failed: \(error.message)"
    }
  }
}

// MARK: - Rows Projection
final class ConversationRowsProjection {
  typealias ViewRow = OmnigentUIComponents.Row
  private let project: (OmnigentCoreFFI.Row) -> ViewRow
  private weak var store: ConversationStore?
  private var changes: ConversationRowChanges?
  private var rowGeneration: UInt64?
  private var pendingGeneration: UInt64?
  private var pendingCount = 0
  private var rows: [ViewRow] = []
  private var revision: UInt64 = 0
  init(project: @escaping (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init) {
    self.project = project
  }
  func read(_ source: ConversationStore) -> (rows: [ViewRow], revision: UInt64) {
    let switched = source !== store
    if switched {
      store = source
      changes = source.observeRowChanges()
    }
    guard let changes else { return (rows, revision) }
    let generation = changes.generation
    let pending = source.pendingMessages.generation
    guard switched || generation != rowGeneration || pending != pendingGeneration else {
      return (rows, revision)
    }
    switch changes.takeChanges() {
    case .patch(let operations):
      do {
        try applyRowOps(operations, to: &rows, id: \.id, project: project)
        if pending != pendingGeneration {
          rows.removeLast(pendingCount)
          appendPending(source)
        }
      } catch { rebuild(source) }
    case .reset:
      rebuild(source)
    }
    revision =
      rowGeneration == nil ? source.displayRevision : max(revision &+ 1, source.displayRevision)
    rowGeneration = generation
    pendingGeneration = pending
    return (rows, revision)
  }
  private func rebuild(_ source: ConversationStore) {
    rows = source.rows.map(project)
    appendPending(source)
  }
  private func appendPending(_ source: ConversationStore) {
    let pending = Self.pendingRows(source.pendingMessages, project: project)
    pendingCount = pending.count
    rows.append(contentsOf: pending)
  }
  static func pendingRows(
    _ pending: PendingMessages, project: (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init
  ) -> [ViewRow] {
    pending.mapRows { row, sentAt in
      var result = project(row)
      result.awaitingAgentSince = sentAt
      return result
    }
  }
}

// MARK: - Decision Adapters
nonisolated extension FormProblem {
  static func fromCore(
    cards: [OmnigentCoreFFI.DecisionCard], cardID: String, values: [String: ElicitationValue]
  ) -> Self? {
    guard case .form(let fields) = cards.first(where: { $0.id == cardID })?.kind else {
      return nil
    }
    return OmnigentCoreFFI.validateForm(fields: fields, values: values)
  }
}

// MARK: - Markdown Links
enum MarkdownLinksAdapter {
  static let maxListingPages = 20
  static func links(
    _ workspace: WorkspaceBrowserModel, report: @escaping @MainActor (String) -> Void = { _ in }
  ) -> WorkspaceFileLinks {
    let source = workspace.source
    let store = source as? WorkspaceStore
    let readFamilyImage: (@MainActor (String) async throws -> Data)? =
      if let store { { try await store.readChatImage($0) } } else { nil }
    return WorkspaceFileLinks(
      root: { source.workingFolder }, home: { store?.environment?.home },
      loadLocations: { await store?.loadEnvironment() }, canBrowseHost: { source.canBrowseHost },
      report: report, listFolder: { try await listing(of: $0, source: source) },
      readImage: { path in
        if let store { return try await store.readChatImage(path) }
        guard case .image(_, let data) = try await source.readFile(path).preview else {
          throw WorkspaceImageError.notAnImage
        }
        return data
      },
      readFamilyImage: readFamilyImage, videoSource: source,
      downloadVideo: WorkspaceActionsAdapter.actions(workspace, mention: nil, report: report)
        .download,
      open: { [weak workspace] target in
        guard let workspace else { return }
        Task { await open(target, in: workspace) }
      })
  }
  static func open(_ target: WorkspaceFileTarget, in workspace: WorkspaceBrowserModel) async {
    guard target.isFolder else {
      await workspace.open(.file(path: target.path, line: target.line.map { UInt64($0) }))
      return
    }
    workspace.hideDocument()
    if workspace.tab != .files { workspace.tab = .files }
    await workspace.tree.reveal(target.path, expandingFolder: true)
  }
  static func listing(of folder: String, source: any WorkspaceDataSource) async throws
    -> WorkspaceFolderListing
  {
    var listing = WorkspaceFolderListing(files: [])
    var cursor: String?
    var pages = 0
    repeat {
      let page = try await source.listDirectory(folder, after: cursor)
      for entry in page.entries {
        if entry.kind == .directory {
          listing.folders.insert(entry.name)
        } else {
          listing.files.insert(entry.name)
        }
      }
      cursor = page.nextCursor
      pages += 1
    } while cursor != nil && pages < maxListingPages
    listing.isComplete = cursor == nil
    return listing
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
      imageLinks = workspace.map { MarkdownLinksAdapter.links($0, report: report) }
      fileLinks =
        viewer.flatMap { $0 === workspace ? nil : MarkdownLinksAdapter.links($0, report: report) }
        ?? imageLinks
    }
    if previews?.owner != ObjectIdentifier(conversation) {
      previews?.reader.invalidate()
      let reader = AttachmentPreviews { [conversation] in
        try await conversation.attachmentPreview(reference: $0)
      }
      previews = (ObjectIdentifier(conversation), reader)
    }
    context.attachmentPreviews = previews?.reader
    context.workspaceFileLinks = fileLinks
    context.workspaceImageLinks = imageLinks
  }
  func stop() {
    previews?.reader.invalidate()
    previews = nil
  }
}

// MARK: - Advisor Mapping
enum AdvisorMapping {
  static func state(_ store: AdvisorStore?, info: ServerSettingsInfo?) -> AdvisorViewState? {
    guard let store, let info, info.advisor else { return nil }
    let settings: AdvisorViewState.Settings = store.settings.project(
      loading: .loading, failed: { _ in .failed }, loaded: { .ready($0) })
    let prompt: AdvisorViewState.Prompt? =
      info.isAdmin || info.singleUser
      ? store.prompt.project(
        loading: .loading, failed: { .failed($0.message) }, loaded: { .ready($0) })
      : nil
    return AdvisorViewState(
      settings: settings, isSavingSwitch: store.isSavingSwitch,
      switchError: store.switchError?.message, prompt: prompt,
      isSavingPrompt: store.isSavingPrompt, promptError: store.promptError?.message,
      isRunning: store.isRunning, runSummary: store.runs?.summary,
      runError: store.runError?.message)
  }
  static func actions(_ store: AdvisorStore?) -> AdvisorActions {
    var actions = AdvisorActions()
    guard let store else { return actions }
    actions.setEnabled = asyncAction(store.setEnabled)
    actions.retry = asyncAction(store.loadSettings)
    actions.retryPrompt = asyncAction(store.loadPrompt)
    actions.savePrompt = { await store.savePrompt($0)?.prompt }
    actions.run = asyncAction(store.run)
    return actions
  }
  static func load(_ store: AdvisorStore?, info: ServerSettingsInfo?, admin: Bool) async {
    guard let store, let info, info.advisor else { return }
    await store.loadSettings()
    if admin, info.isAdmin || info.singleUser { await store.loadPrompt() }
  }
}

// MARK: - Liveness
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
  static func isNative(_ harness: String?) -> Bool { isNativeTerminalHarness(harness) }
  static func liveness(
    _ header: OmnigentCoreFFI.SessionHeader, runnerUnavailable: Bool
  ) -> SessionLiveness {
    let settings = header.settings
    let isOwner = header.permissionLevel.map { $0 >= 4 } ?? true
    let unboundNative = settings.map { isUnbound($0) && isNative($0.harness) } ?? false
    let signals = SessionLiveness.Signals(
      sandbox: SandboxSignals(
        launch: SandboxAdapter.launchNote(header.sandboxLaunch), profile: nil, hostSandbox: nil,
        hostId: settings?.hostId, hostOnline: settings?.hostOnline,
        runnerOnline: unboundNative
          ? false : settings?.runnerOnline ?? (runnerUnavailable ? false : nil),
        hostResumable: settings?.hostResumable ?? false, turnActive: header.status == .running,
        canEdit: !header.readOnly && !header.archived, isOwner: isOwner),
      isSubagent: settings?.parentId != nil)
    return SessionLiveness.derive(signals)
  }
}

// MARK: - Design Request & Nested Agent Gate
enum DesignRequestAdapter {
  static func rows(_ outbox: DesignRequestOutbox?, in sessionID: String) -> [DesignRequestRow] {
    guard let outbox else { return [] }
    return outbox.requests(in: sessionID).map {
      DesignRequestRow(
        id: $0.id, tool: $0.tool == .annotate ? .annotate : .draw, label: $0.label,
        state: state($0.status, isSlow: $0.isSlow))
    }
  }
  static func actions(_ outbox: DesignRequestOutbox?) -> DesignRequestActions? {
    outbox.map { DesignRequestActions(retry: $0.retry, remove: $0.remove) }
  }
  static func state(_ status: DesignOutboxRequest.Status, isSlow: Bool = false)
    -> DesignRequestRow.State
  {
    switch status {
    case .waiting: .waiting
    case .sending: isSlow ? .slow : .sending
    case .failed(let message, let canRetry): .failed(message, canRetry: canRetry)
    }
  }
}
enum NestedAgentGate {
  static func offered(_ connection: ConnectionStore) -> Bool {
    connection.pages?.offered?.siblingSessions == true
  }
}
