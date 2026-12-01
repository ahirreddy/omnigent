import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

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
    var state = ConversationViewState(
      revision: store.displayRevision, header: header,
      rows: store.rows.map(OmnigentUIComponents.Row.init)
        + ConversationRowsProjection.pendingRows(store.pendingMessages),
      decisions: store.decisions.cards.map(OmnigentUIComponents.DecisionCard.init),
      decisionPhases: decisionPhases(store.decisions),
      sections: store.sections.map(OmnigentUIComponents.EventSection.init),
      hasMoreHistory: store.hasOlderHistory && !store.isOffline,
      isLoadingHistory: isLoadingHistory(store),
      errorMessage: errorMessage(store),
      connectionStatus: connectionStatus(store),
      turnDurations: store.turnTimer.durations,
      summary: summary.map(OmnigentUIComponents.SessionSummary.init),
      turnStartedAt: store.turnTimer.startedAt)
    state.isHydrating = isHydrating(store)
    state.historyReads = store.olderHistoryReads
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

  /// The conversation's state without its rows, for the screen around the transcript. It reads
  /// no rows or revision, so streamed deltas don't re-render the header, composer or panels;
  /// the transcript reads them through ``liveRows(_:)``.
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
      sections: store.sections.map(OmnigentUIComponents.EventSection.init),
      hasMoreHistory: store.hasOlderHistory && !store.isOffline,
      isLoadingHistory: isLoadingHistory(store),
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
    state.historyReads = store.olderHistoryReads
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
      sections: store.sections.map(OmnigentUIComponents.EventSection.init),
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
      sections: store.sections.map(OmnigentUIComponents.EventSection.init))
    let digest = store.transcriptDigest
    state.transcriptStatus = TranscriptStatus(
      isEmpty: digest.isEmpty, lastInterrupted: digest.lastInterrupted,
      activityTitle: digest.activityTitle)
    return SessionStatusLine(state)
  }

  /// The store's header, or a placeholder titled from the session-list row until it arrives.
  private static func header(
    _ store: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?
  ) -> OmnigentUIComponents.SessionHeader {
    guard var header = store.header else {
      return OmnigentUIComponents.SessionHeader(
        id: store.sessionID, title: summary?.title ?? "Loading\u{2026}")
    }
    if let settings = header.settings, !store.composer.acceptsTerminalSettings(settings) {
      header.settings = nil
    }
    return OmnigentUIComponents.SessionHeader(header)
  }

  /// A page of older history is in flight.
  static func isLoadingHistory(_ store: ConversationStore) -> Bool {
    store.isLoadingOlderHistory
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
    LiveTranscriptRows { projection.read(store) }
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
      phases[id] = OmnigentUIComponents.DecisionResponse(answer).answeredPhase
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
