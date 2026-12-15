import Foundation
public import Observation
public import OmnigentPlatform

/// Messages to scroll to and highlight, by session: the web's `?message=<id>` links. A transcript
/// that shows the session's message clears it, so it is shown once.
@MainActor
@Observable
public final class TranscriptFocus {
  private var messageIDs: [String: String] = [:]
  /// The row a link just scrolled to, flashed for a moment as the web does.
  public private(set) var flashedRowID: String?
  @ObservationIgnored private var flashTimer: Task<Void, Never>?
  /// How long a row stays flashed.
  @ObservationIgnored var flashDuration: Duration = .seconds(2)

  /// Creates an empty focus.
  public init() {}

  /// Shows `messageID` (a user message's item id, or an answer's response id) when `sessionID`'s
  /// transcript is on screen.
  /// - Parameters:
  ///   - messageID: The message.
  ///   - sessionID: Its session.
  public func focus(_ messageID: String, in sessionID: String) {
    messageIDs[sessionID] = messageID
  }

  /// The message waiting in `sessionID`, if any.
  /// - Parameter sessionID: The session.
  /// - Returns: The message id.
  public func messageID(in sessionID: String) -> String? { messageIDs[sessionID] }

  /// Drops `sessionID`'s waiting message.
  /// - Parameter sessionID: The session.
  public func clear(_ sessionID: String) {
    if messageIDs[sessionID] != nil { messageIDs[sessionID] = nil }
  }

  /// Flashes `rowID` once; the flash ends on its own.
  func flash(_ rowID: String) {
    flashedRowID = rowID
    flashTimer?.cancel()
    flashTimer = Task { [weak self, flashDuration] in
      do {
        try await Task.sleep(for: Theme.Timing.pause(flashDuration))
      } catch {
        return  // A newer flash took over, with a timer of its own.
      }
      self?.flashedRowID = nil
    }
  }

  /// The transcript row (segment) that shows `messageID`: the user message with that item id,
  /// else the last answer of that response, else its Worked fold.
  nonisolated static func entryID(forMessage messageID: String, in entries: [SegmentEntry])
    -> String?
  {
    if entries.contains(where: { $0.id == messageID }) { return messageID }
    var workID: String?
    for entry in entries.reversed() {
      switch entry.segment {
      case .item(.message(let row)) where row.role == .assistant && row.responseId == messageID:
        return entry.id
      case .worked(_, let responseID, _, _) where workID == nil && responseID == messageID:
        workID = entry.id
      default: continue
      }
    }
    if let workID { return workID }
    return entries.first { entry in
      switch entry.segment {
      case .item(.message), .item(.activity): return false
      default: return entry.segment.items.contains { $0.rowIDs.contains(messageID) }
      }
    }?.id
  }
}

extension NativeViewContext {
  /// The window's message focus; `nil` where links can't point at messages.
  public var transcriptFocus: TranscriptFocus? {
    get { self[TranscriptFocusOption.self] }
    set { self[TranscriptFocusOption.self] = newValue }
  }

  private enum TranscriptFocusOption: NativeContextKey {
    static let defaultValue: TranscriptFocus? = nil
  }
}

/// Links wait until the list has displayed the current page, then request older pages as needed.
@MainActor final class TranscriptMessageFocus {
  private var state: ConversationViewState
  private var pages: Bool
  private var locate: (String) -> String?
  private var readRows: () -> (rows: [Row], revision: UInt64)
  private var loadOlder: () -> Void
  private var show: (String) -> Void
  private weak var focus: TranscriptFocus?
  private var linked: String?
  private var pending: Task<Void, Never>?
  private var settled: String?
  private var pageRequest: PageRequest?
  private let settle: Duration

  init(
    state: ConversationViewState, pages: Bool,
    locate: @escaping (String) -> String?,
    readRows: @escaping () -> (rows: [Row], revision: UInt64),
    loadOlder: @escaping () -> Void, show: @escaping (String) -> Void,
    settle: Duration = .milliseconds(150)
  ) {
    self.state = state
    self.pages = pages
    self.locate = locate
    self.readRows = readRows
    self.loadOlder = loadOlder
    self.show = show
    self.settle = settle
  }

  isolated deinit { pending?.cancel() }

  func update(_ latest: TranscriptMessageFocus, focus: TranscriptFocus?) {
    let old = state
    state = latest.state
    pages = latest.pages
    locate = latest.locate
    readRows = latest.readRows
    loadOlder = latest.loadOlder
    show = latest.show
    let request = focus?.messageID(in: sessionID)
    if old.header.id != sessionID || linked != request || self.focus !== focus {
      self.focus = focus
      linked = request
      pending?.cancel()
      settled = nil
      pageRequest = nil
      guard let request else { return }
      pending = Task { [weak self, settle] in
        do { try await Task.sleep(for: Theme.Timing.pause(settle)) } catch { return }
        guard let self, !Task.isCancelled, messageID == request else { return }
        settled = request
        attempt()
      }
    } else if !state.isLoadingHistory
      && (old.isLoadingHistory || old.historyReads != state.historyReads)
    {
      readEnded()
    } else if old.revision != state.revision {
      attempt()
    }
  }

  private struct PageRequest: Equatable {
    var topRowID: String?
  }

  private var sessionID: String { state.header.id }
  private var messageID: String? { focus?.messageID(in: sessionID) }

  private func attempt() {
    guard let focus, let messageID, settled == messageID else { return }
    if let target = locate(messageID) {
      finish(focus)
      show(target)
      focus.flash(target)
      return
    }
    let read = readRows()
    let isRead = read.rows.contains { $0.id == messageID || $0.responseId == messageID }
    if isRead, read.revision != state.revision {
      return  // The list shows it with its next rows, which try again.
    }
    if pages, state.hasMoreHistory {
      // A page asked for or loading is waited for: its end tries again.
      guard pageRequest == nil, !state.isLoadingHistory else { return }
      pageRequest = PageRequest(topRowID: read.rows.first?.id)
      loadOlder()
    } else if !state.rows.isEmpty {
      // The whole history is loaded and the message isn't in it: stay at the latest.
      finish(focus)
    }
  }

  /// A read of older history ended. One this link asked for that added no rows failed, and the
  /// link stops there rather than ask again without end.
  private func readEnded() {
    guard let request = pageRequest else {
      attempt()
      return
    }
    pageRequest = nil
    if let focus, readRows().rows.first?.id == request.topRowID {
      finish(focus)
    } else {
      attempt()
    }
  }

  /// The link landed or was given up.
  private func finish(_ focus: TranscriptFocus) {
    pageRequest = nil
    focus.clear(sessionID)
  }
}
