import SwiftUI

/// The transcript's latest rows, kept for the scroll actions of ``TranscriptView`` (paging,
/// previous and next message), which run outside a body. Not observed: storing it redraws nothing.
@MainActor
final class TranscriptCurrentState {
  var state: ConversationViewState

  init(_ state: ConversationViewState) {
    self.state = state
  }
}

/// What the row list reports to ``TranscriptView`` when its rows change, and what it asks of it.
struct TranscriptRowEvents {
  /// The rows' revision changed.
  var revisionChanged: () -> Void
  /// The first row changed (older history landed above).
  var firstRowChanged: (String?) -> Void
  /// Whether there are user messages to move between, for the previous and next message keys.
  var hasUserMessagesChanged: (Bool) -> Void
  /// The user turns changed, for the turn rail.
  var turnsChanged: ([TranscriptTurn]) -> Void
  /// Asks for the page of history above the loaded rows.
  var loadOlder: () -> Void
  /// Scrolls to the row a `?message=` link points at.
  var showMessage: (String) -> Void
}

/// Tells the pacer when the transcript's tab hides and shows. The row list does not read the
/// tab's state itself, so switching tabs does not run its body.
struct PacedWhileShown: ViewModifier {
  let pacer: TranscriptRowsPacer
  @Environment(\.isTabContentHidden) private var isHidden

  func body(content: Content) -> some View {
    content.onChange(of: isHidden, initial: true) { _, isHidden in pacer.setShown(!isHidden) }
  }
}

/// Says once in the performance log that an assistive client reads a transcript, which builds
/// every row of it: a long session then opens more slowly.
@MainActor
enum AssistiveClientNotice {
  private(set) static var isWritten = false

  static func write(usesTable: Bool = false) {
    guard !isWritten else { return }
    isWritten = true
    HangLog.write(
      usesTable
        ? "transcript table: assistive access uses text for offscreen rows"
        : "transcript: an assistive client reads the window, every row is built")
  }
}

/// The transcript's scrolling content. It reads the rows in its own body (paced, see
/// ``TranscriptRowsPacer``), so a row change re-renders this list and not the scroll view's
/// modifiers and overlays in ``TranscriptView``.
struct TranscriptRowsContent<Header: View>: View {
  let state: ConversationViewState
  let liveRows: LiveTranscriptRows?
  let pacer: TranscriptRowsPacer
  let actions: ConversationActions
  let layout: TranscriptLayoutMemo
  let current: TranscriptCurrentState
  let events: TranscriptRowEvents
  let header: Header

  @Environment(\.transcriptAppearance) private var appearance
  @Environment(\.transcriptFocus) private var focus
  @Environment(\.accessibilityEnabled) private var isReadByAssistiveClient

  var body: some View {
    let state = rowsState
    current.state = state
    pacer.warmup.warm(state.rows)
    if isReadByAssistiveClient { AssistiveClientNotice.write() }
    return list(state).countsRenders("rows")
  }

  /// The rows' stack: lazy, except for an assistive client. For one, a lazy stack places rows
  /// out to an edge set by its own estimated height, and re-places without end when its last
  /// rows are shorter than that estimate.
  @ViewBuilder
  private func stack(@ViewBuilder rows: () -> some View) -> some View {
    let spacing = appearance.isCLI ? CLIMetrics.blockGap : Theme.Spacing.row
    if isReadByAssistiveClient {
      VStack(alignment: .leading, spacing: spacing, content: rows).scrollTargetLayout()
    } else {
      LazyVStack(alignment: .leading, spacing: spacing, content: rows).scrollTargetLayout()
    }
  }

  private func list(_ state: ConversationViewState) -> some View {
    stack {
      Color.clear.frame(height: 1).id(TranscriptView.topID)
      if appearance.isCLI {
        CLITranscriptRows(
          state: state, actions: actions, blocks: layout.blocks(for: state), header: header)
      } else {
        rows(state)
      }
      Color.clear.frame(height: 1).id(TranscriptView.bottomID)
    }
    .padding(.vertical, Theme.Spacing.extraLarge)
    .modifier(HeldRowWidth())
    // CLI rows set their own column, so user bands reach the edges.
    .transcriptStackColumn()
    .onChange(of: state.revision) { _, _ in events.revisionChanged() }
    .onChange(of: state.rows.first?.id) { previous, _ in events.firstRowChanged(previous) }
    // Previous and next need a second message to move between.
    .onChange(of: state.rows.count { $0.role == .user } > 1, initial: true) { _, hasSeveral in
      events.hasUserMessagesChanged(hasSeveral)
    }
    // The memo returns the same array while a delta changes only the open answer, so this
    // comparison is an identity check while streaming.
    .onChange(of: layout.turns(for: state), initial: true) { _, turns in
      events.turnsChanged(turns)
    }
    .modifier(PacedWhileShown(pacer: pacer))
    .modifier(messageFocus(state))
  }

  /// Lands a `?message=` link on its row, found among the rows this list shows.
  private func messageFocus(_ state: ConversationViewState) -> TranscriptMessageFocus {
    TranscriptMessageFocus(
      state: state, pages: actions.loadOlder != nil,
      locate: { [layout] in
        TranscriptFocus.entryID(forMessage: $0, in: layout.entries(for: state).map(\.segment))
      },
      readRows: { [liveRows] in
        liveRows?.read() ?? (rows: state.rows, revision: state.revision)
      },
      loadOlder: events.loadOlder, show: events.showMessage)
  }

  /// The state with the live rows, when the transcript reads them itself.
  private var rowsState: ConversationViewState {
    guard let liveRows else { return state }
    var state = state
    let live = pacer.rows(from: liveRows)
    state.rows = live.rows
    state.revision = live.revision
    if pacer.isPreparing { state.isHydrating = true }
    return state
  }

  @ViewBuilder private func rows(_ state: ConversationViewState) -> some View {
    header
    if let superseded = state.section("superseded"), let target = superseded.sessionId,
      target != state.header.id
    {
      SupersededBanner(section: superseded, target: target)
    }
    let entries = layout.entries(for: state)
    if entries.isEmpty {
      EmptyTranscriptView(state: state)
    }
    ForEach(entries) { entry in
      TurnSegmentView(entry: entry)
        .equatable()
        .id(entry.id)
        .reportsReadingAnchor(entry.id)
        .probesRowHeight(entry.id)
        .background { if focus?.flashedRowID == entry.id { MessageFlash() } }
    }
    InlineDecisions(state: state, actions: actions)
    if let startup = state.section("startup") {
      StartupLine(section: startup)
    }
    if state.header.status == .running, !(state.rows.last?.isStreaming ?? false) {
      WorkingIndicator(
        isBlocked: !state.blockingDecisions.isEmpty, startedAt: TurnElapsed.start(in: state))
    }
    let failures = TranscriptFailures(state)
    if let failure = failures.turnFailure {
      FailureBanner(message: failure, resume: actions.resume)
    }
    if let error = failures.sessionError {
      ErrorBanner(message: error, dismiss: actions.dismissError, retry: actions.retry)
    }
  }
}

/// One folded segment: a plain item, or a Worked fold.
struct TurnSegmentView: View, Equatable {
  let entry: SegmentEntry

  var body: some View {
    segment.countsRenders("row")
  }

  @ViewBuilder private var segment: some View {
    switch entry.segment {
    case .item(let item):
      TranscriptItemView(item: item, decorations: entry.decorations)
    case .worked(_, _, let items, let isLive):
      WorkedFold(
        items: items, isLive: isLive, duration: entry.duration, decorations: entry.decorations)
    }
  }
}
