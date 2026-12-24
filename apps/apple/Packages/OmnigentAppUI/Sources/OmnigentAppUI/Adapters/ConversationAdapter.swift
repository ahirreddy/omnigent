import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents
import OmnigentWorkspaceUI

/// Builds the conversation screen's view state from one ``ConversationStore``. Reading the
/// store's properties inside a view body registers them with Observation, so the screen updates
/// as the core patches rows.
enum ConversationAdapter {
  /// The conversation's view state.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - summary: Its session-list row, for the title before the header arrives.
  /// - Returns: The state.
  static func state(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    let header = Self.header(store, summary: summary)
    let paging = history(store)
    var state = ConversationViewState(
      revision: store.displayRevision, header: header,
      rows: store.rows.map(OmnigentUIComponents.Row.init)
        + ConversationRowsProjection.pendingRows(store.pendingMessages),
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions),
      sections: store.sections,
      hasMoreHistory: paging.hasMore, isLoadingHistory: paging.isLoading,
      errorMessage: errorMessage(store),
      connectionStatus: connectionStatus(store),
      turnDurations: store.turnTimer.durations,
      summary: summary.map(OmnigentUIComponents.SessionSummary.init),
      turnStartedAt: store.turnTimer.startedAt)
    state.isHydrating = isHydrating(store)
    state.historyReads = paging.completedReads
    state.sendCount = store.sendCount
    state.approvalModeTitle = approvalModeTitle(store)
    state.effortTitle =
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    return state
  }

  /// Who is reading, as the web's `getCurrentAuthorId`: the signed-in user, never the
  /// single-user `local` one.
  static func viewer(_ server: OmnigentCoreFFI.ConnectedServer?) -> String? {
    guard let user = server?.userId, !user.isEmpty, user != "local" else { return nil }
    return user
  }

  /// Whether the session is shared with other people, so their messages carry their avatar
  /// (the web's `isSessionSharedWithOthers`): another person owns it, or its owner granted
  /// someone else (anyone with the link included).
  static func isShared(
    owner: String?, viewer: String?, grants: [OmnigentCoreFFI.SessionGrant]
  ) -> Bool {
    guard let viewer else { return false }
    if let owner, owner != viewer { return true }
    return grants.contains { $0.userId != viewer }
  }

  /// Whether the signed-in user owns the session; an unreported owner is the caller.
  static func ownedByViewer(
    _ summary: OmnigentCoreFFI.SessionSummary?, server: OmnigentCoreFFI.ConnectedServer?
  ) -> Bool {
    guard let viewer = viewer(server) else { return false }
    return summary?.owner.map { $0 == viewer } ?? true
  }

  /// State for the screen around the transcript. Its rows and older-page reads are observed
  /// inside the transcript, so they leave the header, composer and panels in place.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - summary: Its session-list row, for the title before the header arrives.
  /// - Returns: The state, with ``ConversationViewState/transcriptStatus`` in place of rows.
  static func screenState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    let header = Self.header(store, summary: summary)
    var state = ConversationViewState(
      header: header,
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions),
      sections: store.sections,
      errorMessage: errorMessage(store),
      connectionStatus: connectionStatus(store),
      turnDurations: store.turnTimer.durations,
      summary: summary.map(OmnigentUIComponents.SessionSummary.init),
      turnStartedAt: store.turnTimer.startedAt)
    let digest = store.transcriptDigest
    state.transcriptStatus = TranscriptStatus(
      isEmpty: digest.isEmpty, lastInterrupted: digest.lastInterrupted,
      activityTitle: digest.activityTitle)
    state.isHydrating = isHydrating(store)
    state.sendCount = store.sendCount
    state.approvalModeTitle = approvalModeTitle(store)
    state.effortTitle =
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    return state
  }

  /// The session for its toolbar controls and right panel, where the window shows them beside
  /// every tab. It reads no rows, turn timer or history paging, so a turn that runs renders
  /// the toolbar only for what it shows.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - summary: Its session-list row, for the title before the header arrives.
  /// - Returns: The state, without a transcript.
  static func chromeState(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> ConversationViewState {
    var state = ConversationViewState(
      header: Self.header(store, summary: summary),
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions),
      sections: store.sections,
      errorMessage: errorMessage(store),
      summary: summary.map(OmnigentUIComponents.SessionSummary.init))
    state.approvalModeTitle = approvalModeTitle(store)
    state.effortTitle =
      ComposerAdapter.configuration(store.composer, settings: store.header?.settings)?.effortTitle
    return state
  }

  /// The session's status line (``SessionStatusLine``). It reads only the header, decisions,
  /// sections and transcript digest, so a view showing it (the tab strip's tooltip) does not
  /// redraw for the turn timer, the link or history paging.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - summary: Its session-list row, for the title before the header arrives.
  /// - Returns: The line.
  static func statusLine(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> SessionStatusLine {
    let header = Self.header(store, summary: summary)
    var state = ConversationViewState(
      header: header,
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions),
      sections: store.sections)
    let digest = store.transcriptDigest
    state.transcriptStatus = TranscriptStatus(
      isEmpty: digest.isEmpty, lastInterrupted: digest.lastInterrupted,
      activityTitle: digest.activityTitle)
    return SessionStatusLine(state)
  }

  /// The store's header, or a placeholder titled from the session-list row until it arrives.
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

  /// The first read is in flight and no row has arrived: the transcript says it is loading
  /// rather than offering an empty session.
  static func isHydrating(_ store: ConversationStore) -> Bool {
    !store.isHydrated && !store.isClosed && !store.isOffline && store.transcriptDigest.isEmpty
  }

  /// What the composer's chip calls the session's approval mode.
  static func approvalModeTitle(_ store: ConversationStore) -> String? {
    store.composer.approvalModeMenu.flatMap { ComposerAdapter.approvalModes($0).selected?.label }
  }

  /// Reads the store's rows inside the transcript's body.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - projection: The transcript's retained reader.
  /// - Returns: The reader.
  static func liveRows(
    _ store: ConversationStore, projection: ConversationRowsProjection = .init()
  ) -> LiveTranscriptRows {
    LiveTranscriptRows(history: { history(store) }, read: { projection.read(store) })
  }

  /// The newest failure to show. Stream and transport failures describe a connection problem,
  /// which the connection line under the composer shows while it lasts and which is history once
  /// the stream is live, so neither is a card. Every other failure stays until dismissed.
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

  /// An answer given here shows on its card from the tap until the server retires the card, and
  /// a failed answer keeps its message, so a card never reads as pending while its answer is out.
  static func decisionPhases(_ decisions: DecisionStore) -> [String: DecisionPhase] {
    var phases: [String: DecisionPhase] = [:]
    for (id, error) in decisions.errors {
      phases[id] = .failed(message: error.message)
    }
    for (id, answer) in decisions.answers {
      phases[id] = answer.answeredPhase
    }
    return phases
  }

  /// What an offline session shows: its saved messages, or that none were saved.
  static let offlineStatus = "Offline \u{2014} showing saved messages"
  static let offlineEmptyStatus = "Offline \u{2014} no messages saved for this session"

  /// A line for the stream's state when it is not live, `nil` while live.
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
      // A healthy stream recycling (no failed attempt yet) is back before anyone could read it.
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

/// A transcript's view rows. The reader applies every core patch since its last visible update.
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
      } catch {
        // The mirror missed a structural change. Replace it with the store's accepted rows.
        rebuild(source)
      }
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
  )
    -> [ViewRow]
  {
    pending.mapRows { row, sentAt in
      var result = project(row)
      result.awaitingAgentSince = sentAt
      return result
    }
  }
}

// MARK: - Decision Adapters

nonisolated extension FormProblem {
  /// The core validator's first problem with `values` for the form card `cardID` among `cards`;
  /// `nil` when the answers are valid, or when `cards` holds no such form.
  static func fromCore(
    cards: [OmnigentCoreFFI.DecisionCard], cardID: String,
    values: [String: ElicitationValue]
  ) -> Self? {
    guard case .form(let fields) = cards.first(where: { $0.id == cardID })?.kind else {
      return nil
    }
    return OmnigentCoreFFI.validateForm(fields: fields, values: values)
  }
}

// Identity shims for unowned callers still constructing collapsed decision types from core values.
nonisolated extension DecisionResponse {
  init(_ value: Self) { self = value }
}

nonisolated extension DecisionKind {
  init(_ value: Self) { self = value }
}

nonisolated extension PermissionOptions {
  init(_ value: Self) { self = value }
}

nonisolated extension FormField {
  init(_ value: Self) { self = value }
}

nonisolated extension FieldKind {
  init(_ value: Self) { self = value }
}

nonisolated extension TextFormat {
  init(_ value: Self) { self = value }
}

nonisolated extension PersistMode {
  init(_ value: Self) { self = value }
}

// MARK: - Markdown Links

/// Workspace file links for a session's messages, over its workspace browser: folder listings,
/// image reads and recordings through the core; a click opens a file in the workspace viewer, or
/// shows a folder in the Files tree.
enum MarkdownLinksAdapter {
  /// Pages read per folder when checking that a cited file exists.
  static let maxListingPages = 20

  /// Links over `workspace`; `report` shows a failed recording download.
  static func links(
    _ workspace: WorkspaceBrowserModel, report: @escaping @MainActor (String) -> Void = { _ in }
  ) -> WorkspaceFileLinks {
    let source = workspace.source
    let store = source as? WorkspaceStore
    let readFamilyImage: (@MainActor (String) async throws -> Data)?
    if let store {
      readFamilyImage = { path in try await store.readChatImage(path) }
    } else {
      readFamilyImage = nil
    }
    return WorkspaceFileLinks(
      root: { source.workingFolder },
      home: { store?.environment?.home },
      loadLocations: { await store?.loadEnvironment() },
      canBrowseHost: { source.canBrowseHost }, report: report,
      listFolder: { folder in try await listing(of: folder, source: source) },
      readImage: { path in
        if let store { return try await store.readChatImage(path) }
        guard case .image(_, let data) = try await source.readFile(path).preview else {
          throw WorkspaceImageError.notAnImage
        }
        return data
      },
      readFamilyImage: readFamilyImage,
      videoSource: source,
      downloadVideo: WorkspaceActionsAdapter.actions(workspace, mention: nil, report: report)
        .download,
      open: { [weak workspace] target in
        guard let workspace else { return }
        Task { await open(target, in: workspace) }
      })
  }

  /// Opens a file in the viewer, or shows a folder expanded and selected in the Files tree.
  static func open(_ target: WorkspaceFileTarget, in workspace: WorkspaceBrowserModel) async {
    guard target.isFolder else {
      await workspace.open(.file(path: target.path, line: target.line.map { UInt64($0) }))
      return
    }
    workspace.hideDocument()
    if workspace.tab != .files { workspace.tab = .files }
    await workspace.tree.reveal(target.path, expandingFolder: true)
  }

  /// The files and subfolders of `folder`, across its pages.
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

/// A conversation's message media: workspace file links and uploaded image previews.
final class MessageMediaEnvironment {
  private var sources: [ObjectIdentifier?] = []
  private var fileLinks: WorkspaceFileLinks?
  private var imageLinks: WorkspaceFileLinks?
  private var previews: (owner: ObjectIdentifier, reader: AttachmentPreviews)?

  func update(
    _ context: inout NativeViewContext, workspace: WorkspaceBrowserModel?,
    viewer: WorkspaceBrowserModel?,
    conversation: ConversationStore, report: @escaping @MainActor (String) -> Void
  ) {
    let identity = [workspace, viewer].map { $0.map(ObjectIdentifier.init) }
    if identity != sources {
      sources = identity
      imageLinks = workspace.map { MarkdownLinksAdapter.links($0, report: report) }
      if let viewer, viewer !== workspace {
        fileLinks = MarkdownLinksAdapter.links(viewer, report: report)
      } else {
        fileLinks = imageLinks
      }
    }
    if previews?.owner != ObjectIdentifier(conversation) {
      previews?.reader.invalidate()
      let reader = AttachmentPreviews { [conversation] reference in
        try await conversation.attachmentPreview(reference: reference)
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

/// Omni Advisor's Settings state and actions over the connection's ``AdvisorStore``.
enum AdvisorMapping {
  /// The state; `nil` where the server doesn't offer the advisor.
  static func state(_ store: AdvisorStore?, info: ServerSettingsInfo?) -> AdvisorViewState? {
    guard let store, let info, info.advisor else { return nil }
    let settings: AdvisorViewState.Settings =
      switch store.settings {
      case .loaded(let loaded): .ready(loaded)
      case .failed: .failed
      case .idle, .loading: .loading
      }
    var prompt: AdvisorViewState.Prompt?
    if info.isAdmin || info.singleUser {
      prompt =
        switch store.prompt {
        case .loaded(let loaded): .ready(loaded)
        case .failed(let error): .failed(error.message)
        case .idle, .loading: .loading
        }
    }
    return AdvisorViewState(
      settings: settings, isSavingSwitch: store.isSavingSwitch,
      switchError: store.switchError?.message, prompt: prompt,
      isSavingPrompt: store.isSavingPrompt, promptError: store.promptError?.message,
      isRunning: store.isRunning, runSummary: store.runs?.summary,
      runError: store.runError?.message)
  }

  /// The actions over `store`.
  static func actions(_ store: AdvisorStore?) -> AdvisorActions {
    var actions = AdvisorActions()
    guard let store else { return actions }
    actions.setEnabled = { scope, enabled in Task { await store.setEnabled(scope, enabled) } }
    actions.retry = { Task { await store.loadSettings() } }
    actions.retryPrompt = { Task { await store.loadPrompt() } }
    actions.savePrompt = { text in await store.savePrompt(text)?.prompt }
    actions.run = { users in Task { await store.run(users) } }
    return actions
  }

  /// Reads what the advisor's panes show: the settings, and the prompt for those who manage it.
  static func load(_ store: AdvisorStore?, info: ServerSettingsInfo?, admin: Bool) async {
    guard let store, let info, info.advisor else { return }
    await store.loadSettings()
    if admin, info.isAdmin || info.singleUser { await store.loadPrompt() }
  }
}

// MARK: - Liveness

/// The session's liveness line under the composer, from the header's sandbox launch, its runner
/// and host signals and the runner-offline answers of its terminal reads.
enum LivenessAdapter {
  /// The notice, `nil` while the agent is online, unknown, or the session is read-only.
  /// - Parameters:
  ///   - store: The conversation.
  ///   - serverURL: The connected server, for the reconnect command.
  /// - Returns: The notice.
  static func notice(_ store: ConversationStore, serverURL: String?) -> SessionLivenessNotice? {
    guard let header = store.header, !header.readOnly, !header.archived, !store.isClosed else {
      return nil
    }
    let liveness = liveness(header, runnerUnavailable: store.runnerUnavailable != nil)
    let launch = SandboxAdapter.launchNote(header.sandboxLaunch)
    let failedLaunch = launch?.standing == .failed ? launch : nil
    // A launch that failed is said even before the session reports where it runs.
    if liveness == .online || (liveness == .unknown && failedLaunch == nil) { return nil }
    var notice = SessionLivenessNotice(
      liveness: liveness, sessionID: store.sessionID, serverURL: serverURL ?? "",
      wrapper: header.settings?.wrapper, harness: header.settings?.harness)
    notice.failedLaunch = failedLaunch
    return notice
  }

  /// Whether the viewer can start the session on one of their machines from the app (the web's
  /// `unboundSessionResumableInApp`): they own it and it is bound to no host and no runner.
  static func resumesOnMachine(_ header: OmnigentCoreFFI.SessionHeader) -> Bool {
    guard let settings = header.settings, !header.readOnly, !header.archived else { return false }
    let isOwner = header.permissionLevel.map { $0 >= 4 } ?? true
    return isOwner && isUnbound(settings)
  }

  /// Bound to no host and no runner, as an imported session or an unstarted clone is.
  static func isUnbound(_ settings: OmnigentCoreFFI.SessionSettings) -> Bool {
    (settings.hostId ?? "").isEmpty && settings.runnerBound == false
  }

  static func isNative(_ harness: String?) -> Bool { isNativeTerminalHarness(harness) }

  /// The liveness of a session with `header`.
  /// - Parameters:
  ///   - header: The session header.
  ///   - runnerUnavailable: A terminal read found the runner offline.
  /// - Returns: The liveness.
  static func liveness(
    _ header: OmnigentCoreFFI.SessionHeader, runnerUnavailable: Bool
  ) -> SessionLiveness {
    let settings = header.settings
    // Owners hold level 4 or above; an unshared session reports no level.
    let isOwner = header.permissionLevel.map { $0 >= 4 } ?? true
    // Legacy liveness reports an unbound native session online; only a machine can run it.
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

// MARK: - Design Request

/// The composer's list of a session's Browser design tool requests, from the window's outbox.
enum DesignRequestAdapter {
  /// The session's requests not yet sent; none without an outbox.
  static func rows(_ outbox: DesignRequestOutbox?, in sessionID: String) -> [DesignRequestRow] {
    guard let outbox else { return [] }
    return outbox.requests(in: sessionID).map { request in
      DesignRequestRow(
        id: request.id, tool: request.tool == .annotate ? .annotate : .draw,
        label: request.label, state: state(request.status, isSlow: request.isSlow))
    }
  }

  /// Retry and Remove on the outbox; none without one.
  static func actions(_ outbox: DesignRequestOutbox?) -> DesignRequestActions? {
    guard let outbox else { return nil }
    return DesignRequestActions(retry: { outbox.retry($0) }, remove: { outbox.remove($0) })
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

// MARK: - Nested Agent Gate

/// Whether the server lets the viewer add nested agents (`/v1/info.sibling_sessions`): every
/// "Add nested agent" entry point and its shortcut need it. Existing families show either way.
enum NestedAgentGate {
  /// The capability, as the server's pages last reported it.
  static func offered(_ connection: ConnectionStore) -> Bool {
    connection.pages?.offered?.siblingSessions == true
  }
}
