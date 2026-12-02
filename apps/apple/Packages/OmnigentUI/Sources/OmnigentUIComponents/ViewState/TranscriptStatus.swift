/// What the session status line needs from the transcript. Streamed text never changes it, so a
/// host can keep it apart from the rows and only the transcript re-renders per delta.
nonisolated public struct TranscriptStatus: Hashable, Sendable {
  /// No transcript rows yet.
  public var isEmpty: Bool
  /// The last transcript row was interrupted (the turn was stopped).
  public var lastInterrupted: Bool
  /// The latest in-progress tool's title.
  public var activityTitle: String?

  /// Creates a status.
  /// - Parameters:
  ///   - isEmpty: No transcript rows yet.
  ///   - lastInterrupted: The last transcript row was interrupted.
  ///   - activityTitle: The latest in-progress tool's title.
  public init(isEmpty: Bool, lastInterrupted: Bool, activityTitle: String?) {
    self.isEmpty = isEmpty
    self.lastInterrupted = lastInterrupted
    self.activityTitle = activityTitle
  }

  /// The status of `rows`.
  /// - Parameter rows: Rows in order; activity-only rows are skipped.
  public init(rows: [Row]) {
    let transcript = rows.filter { !$0.isActivityOnly }
    self.init(
      isEmpty: transcript.isEmpty, lastInterrupted: transcript.last?.interrupted == true,
      activityTitle: transcript.last { $0.activity?.status == "in_progress" }?.activity?.title)
  }
}

/// The transcript's rows, read when the transcript renders. Reading them in the transcript's
/// own body means observable state behind them invalidates only the transcript, not the screen.
public struct LiveTranscriptRows {
  /// Returns the current rows and the revision that counts their changes.
  public let read: @MainActor () -> (rows: [Row], revision: UInt64)

  /// Whether another older page is available, in flight, or has finished.
  public struct History: Sendable {
    /// Another older page is available.
    public let hasMore: Bool
    /// The reader is waiting for a page.
    public let isLoading: Bool
    /// Reads that finished, including a start and finish between renders.
    public let completedReads: Int

    /// Creates the current paging state.
    public init(hasMore: Bool, isLoading: Bool, completedReads: Int) {
      self.hasMore = hasMore
      self.isLoading = isLoading
      self.completedReads = completedReads
    }
  }

  private let history: (@MainActor () -> History)?

  /// Creates a reader. When paging is supplied, the transcript observes it alongside its rows.
  /// - Parameters:
  ///   - history: Returns the current paging state. Without it the supplied view state applies.
  ///   - read: Returns the current rows and revision.
  public init(
    history: (@MainActor () -> History)? = nil,
    read: @escaping @MainActor () -> (rows: [Row], revision: UInt64)
  ) {
    self.history = history
    self.read = read
  }

  /// Fills in paging at the transcript boundary, preserving snapshots supplied by other callers.
  @MainActor
  public func applyingHistory(to state: ConversationViewState) -> ConversationViewState {
    guard let history = history?() else { return state }
    var state = state
    state.hasMoreHistory = history.hasMore
    state.isLoadingHistory = history.isLoading
    state.historyReads = history.completedReads
    return state
  }
}
