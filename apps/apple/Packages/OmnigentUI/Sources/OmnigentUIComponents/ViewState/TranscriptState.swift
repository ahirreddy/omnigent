public import Foundation
public import OmnigentCoreFFI

/// Who a row belongs to.
public typealias RowRole = OmnigentCoreFFI.RowRole

nonisolated extension OmnigentCoreFFI.RowRole: @retroactive CaseIterable {
  /// All row roles.
  public static let allCases: [Self] = [.user, .assistant, .tool]

  /// Stable string key matching the wire role name.
  public var rawValue: String {
    switch self {
    case .user: "user"
    case .assistant: "assistant"
    case .tool: "tool"
    }
  }
}

/// What an activity row shows.
public typealias ActivityKind = OmnigentCoreFFI.ActivityKind

nonisolated extension OmnigentCoreFFI.ActivityKind: @retroactive CaseIterable {
  /// All activity kinds.
  public static let allCases: [Self] = [
    .toolCall, .toolResult, .nativeTool, .reasoning, .compaction, .command, .terminal, .routing,
    .resource, .error, .unknown, .retry, .file, .policy, .clientTask, .browser, .sidechat,
    .systemNotice, .subagentMarker, .taskMarker, .answeredDecision,
  ]

  /// A centered marker in the chat: a notice, or a sub-agent's or a task's start or end.
  public var isMarker: Bool { [.systemNotice, .subagentMarker, .taskMarker].contains(self) }
}

/// One titled block of detail text inside an activity or a session section.
public typealias DetailSection = OmnigentCoreFFI.DetailSection

nonisolated extension OmnigentCoreFFI.DetailSection: @retroactive Identifiable {}

/// What an attachment holds.
public typealias AttachmentKind = OmnigentCoreFFI.AttachmentKind

nonisolated extension OmnigentCoreFFI.AttachmentKind: @retroactive CaseIterable {
  /// All attachment kinds.
  public static let allCases: [Self] = [.image, .file, .audio, .video]

  /// Stable string key matching the wire attachment kind name.
  public var rawValue: String {
    switch self {
    case .image: "image"
    case .file: "file"
    case .audio: "audio"
    case .video: "video"
    }
  }
}

/// A display-only attachment descriptor. Views never fetch `reference` automatically.
public typealias Attachment = OmnigentCoreFFI.Attachment

nonisolated extension OmnigentCoreFFI.Attachment: @retroactive Identifiable {
  /// Identity initializer for callers converting from the core record.
  public init(_ attachment: Self) {
    self = attachment
  }
}

/// What Retry does for a failed turn (the core's `FailureRecovery`).
public typealias FailureRecovery = OmnigentCoreFFI.FailureRecovery

/// The typed presentation of a non-text row.
public typealias Activity = OmnigentCoreFFI.Activity

nonisolated extension OmnigentCoreFFI.Activity {
  /// Creates an activity without a failure recovery action.
  public init(
    kind: ActivityKind, title: String, summary: String = "", status: String? = nil,
    details: [DetailSection] = [], isFailure: Bool = false
  ) {
    self.init(
      kind: kind, title: title, summary: summary, status: status, details: details,
      isFailure: isFailure, recovery: nil)
  }

  /// The text of the detail section with `id`.
  public func detail(_ id: String) -> String? {
    details.first { $0.id == id }?.text
  }
}

/// One answered question of a user's reply to Codex async questions.
public typealias QuestionReply = OmnigentCoreFFI.QuestionReply

/// The server's disposition for a startup prompt without a transcript item.
public typealias StartupDelivery = OmnigentCoreFFI.StartupDelivery

// MARK: - TranscriptRow

/// One transcript or activity row, keyed by a stable id, backed by the core's
/// ``OmnigentCoreFFI/Row`` inside a copy-on-write box for O(1) snapshot equality.
@dynamicMemberLookup
nonisolated public struct Row: Hashable, Sendable, Identifiable {
  /// The core transcript row record.
  public var core: OmnigentCoreFFI.Row {
    get { record.fields.core }
    set {
      var fields = record.fields
      fields.core = newValue
      fields.createdAt = newValue.createdAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
      record = Record(fields)
    }
  }
  /// Stable id: the server item id, or `live:...` / `event:...` for previews.
  public var id: String {
    get { record.fields.core.id }
    set { update(\.core.id, to: newValue) }
  }
  /// When the server wrote it; live previews have none.
  public var createdAt: Date? {
    get { record.fields.createdAt }
    set {
      var fields = record.fields
      fields.createdAt = newValue
      fields.core.createdAt = newValue.map { Int64($0.timeIntervalSince1970) }
      record = Record(fields)
    }
  }
  /// The local send time while a mid-turn native prompt is waiting for its transcript echo.
  public var awaitingAgentSince: Date? {
    get { record.fields.awaitingAgentSince }
    set { update(\.awaitingAgentSince, to: newValue) }
  }

  /// Forwards mutable core row properties through the copy-on-write box.
  public subscript<Value>(dynamicMember keyPath: WritableKeyPath<OmnigentCoreFFI.Row, Value>)
    -> Value
  {
    get { record.fields.core[keyPath: keyPath] }
    set {
      var fields = record.fields
      fields.core[keyPath: keyPath] = newValue
      record = Record(fields)
    }
  }

  /// Forwards read-only core row properties.
  public subscript<Value>(dynamicMember keyPath: KeyPath<OmnigentCoreFFI.Row, Value>) -> Value {
    record.fields.core[keyPath: keyPath]
  }

  /// Wraps a core transcript row directly without copying nested records.
  public init(_ core: OmnigentCoreFFI.Row) {
    record = Record(
      Fields(
        core: core,
        createdAt: core.createdAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
        awaitingAgentSince: nil))
  }

  /// Wraps a core transcript row with a local send timestamp while awaiting its echo.
  public init(_ core: OmnigentCoreFFI.Row, awaitingAgentSince: Date?) {
    record = Record(
      Fields(
        core: core,
        createdAt: core.createdAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
        awaitingAgentSince: awaitingAgentSince))
  }

  /// Creates a row.
  public init(
    id: String, role: RowRole, text: String = "", isStreaming: Bool = false,
    activity: Activity? = nil, attachments: [Attachment] = [], callId: String? = nil,
    responseId: String? = nil, interrupted: Bool = false, author: String? = nil,
    agent: String? = nil, isEphemeral: Bool = false, isActivityOnly: Bool = false,
    createdAt: Date? = nil, originSessionId: String? = nil,
    questionReplies: [QuestionReply] = [], startupDelivery: StartupDelivery? = nil
  ) {
    record = Record(
      Fields(
        core: OmnigentCoreFFI.Row(
          id: id, role: role, text: text, isStreaming: isStreaming, activity: activity,
          attachments: attachments, callId: callId, responseId: responseId,
          interrupted: interrupted, author: author, agent: agent,
          createdAt: createdAt.map { Int64($0.timeIntervalSince1970) }, isEphemeral: isEphemeral,
          isActivityOnly: isActivityOnly, originSessionId: originSessionId,
          questionReplies: questionReplies, startupDelivery: startupDelivery),
        createdAt: createdAt, awaitingAgentSince: nil))
  }

  // Historical snapshots share each row's contents. Editing one copy creates another record.
  private var record: Record

  private struct Fields: Hashable, Sendable {
    var core: OmnigentCoreFFI.Row
    var createdAt: Date?
    var awaitingAgentSince: Date?
  }

  private final class Record: Sendable {
    let fields: Fields

    init(_ fields: Fields) {
      self.fields = fields
    }
  }

  private mutating func update<Value>(_ path: WritableKeyPath<Fields, Value>, to value: Value) {
    var fields = record.fields
    fields[keyPath: path] = value
    record = Record(fields)
  }

  /// Compares every field, including for rows decoded independently.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.record === rhs.record || lhs.record.fields == rhs.record.fields
  }

  /// Hashes the same fields used to compare rows.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(record.fields)
  }
}

// MARK: - TranscriptStatus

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
  public init(isEmpty: Bool, lastInterrupted: Bool, activityTitle: String?) {
    self.isEmpty = isEmpty
    self.lastInterrupted = lastInterrupted
    self.activityTitle = activityTitle
  }

  /// The status of `rows`.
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
