public import Foundation
public import OmnigentCoreFFI

/// Who a transcript row belongs to.
public typealias RowRole = OmnigentCoreFFI.RowRole
/// What an activity row shows.
public typealias ActivityKind = OmnigentCoreFFI.ActivityKind
/// One titled block of detail text inside an activity or section.
public typealias DetailSection = OmnigentCoreFFI.DetailSection
/// What an attachment holds.
public typealias AttachmentKind = OmnigentCoreFFI.AttachmentKind
/// Display-only attachment descriptor.
public typealias Attachment = OmnigentCoreFFI.Attachment
/// Retry action for a failed turn.
public typealias FailureRecovery = OmnigentCoreFFI.FailureRecovery
/// Typed presentation of a non-text row.
public typealias Activity = OmnigentCoreFFI.Activity
/// One answered question in a user's reply.
public typealias QuestionReply = OmnigentCoreFFI.QuestionReply
/// Server disposition for a startup prompt without a transcript item.
public typealias StartupDelivery = OmnigentCoreFFI.StartupDelivery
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
nonisolated extension OmnigentCoreFFI.ActivityKind: @retroactive CaseIterable {
  /// All activity kinds.
  public static let allCases: [Self] = [
    .toolCall, .toolResult, .nativeTool, .reasoning, .compaction, .command, .terminal, .routing,
    .resource, .error, .unknown, .retry, .file, .policy, .clientTask, .browser, .sidechat,
    .systemNotice, .subagentMarker, .taskMarker, .answeredDecision,
  ]
}
nonisolated extension OmnigentCoreFFI.DetailSection: @retroactive Identifiable {}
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
nonisolated extension OmnigentCoreFFI.Attachment: @retroactive Identifiable {
  /// Identity initializer for callers converting from the core record.
  public init(_ attachment: Self) { self = attachment }
}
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
  /// Text of the detail section with `id`.
  public func detail(_ id: String) -> String? { details.first { $0.id == id }?.text }
}

// MARK: - TranscriptRow
/// Copy-on-write transcript or activity row backed by ``OmnigentCoreFFI/Row``.
@dynamicMemberLookup
nonisolated public struct Row: Hashable, Sendable, Identifiable {
  /// The core transcript row record.
  public var core: OmnigentCoreFFI.Row {
    get { record.fields.core }
    set {
      modify {
        $0.core = newValue
        $0.createdAt = newValue.createdAt?.unixDate
      }
    }
  }
  /// Stable row identifier.
  public var id: String {
    get { record.fields.core.id }
    set { modify { $0.core.id = newValue } }
  }
  /// Server creation timestamp; `nil` for live previews.
  public var createdAt: Date? {
    get { record.fields.createdAt }
    set {
      modify {
        $0.createdAt = newValue
        $0.core.createdAt = newValue?.unixSeconds
      }
    }
  }
  /// Local send time while awaiting a mid-turn native prompt echo.
  public var awaitingAgentSince: Date? {
    get { record.fields.awaitingAgentSince }
    set { modify { $0.awaitingAgentSince = newValue } }
  }
  /// Forwards mutable core row properties through the copy-on-write box.
  public subscript<Value>(dynamicMember keyPath: WritableKeyPath<OmnigentCoreFFI.Row, Value>)
    -> Value
  {
    get { record.fields.core[keyPath: keyPath] }
    set { modify { $0.core[keyPath: keyPath] = newValue } }
  }
  /// Forwards read-only core row properties.
  public subscript<Value>(dynamicMember keyPath: KeyPath<OmnigentCoreFFI.Row, Value>) -> Value {
    record.fields.core[keyPath: keyPath]
  }
  /// Wraps a core transcript row directly.
  public init(_ core: OmnigentCoreFFI.Row) { self.init(core, awaitingAgentSince: nil) }
  /// Wraps a core transcript row with an optional local send timestamp.
  public init(_ core: OmnigentCoreFFI.Row, awaitingAgentSince: Date?) {
    let fields = Fields(
      core: core, createdAt: core.createdAt?.unixDate, awaitingAgentSince: awaitingAgentSince)
    record = Record(fields)
  }
  /// Creates a transcript row.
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
          createdAt: createdAt?.unixSeconds, isEphemeral: isEphemeral,
          isActivityOnly: isActivityOnly, originSessionId: originSessionId,
          questionReplies: questionReplies, startupDelivery: startupDelivery),
        createdAt: createdAt, awaitingAgentSince: nil))
  }
  private var record: Record
  private struct Fields: Hashable, Sendable {
    var core: OmnigentCoreFFI.Row
    var createdAt: Date?
    var awaitingAgentSince: Date?
  }
  private final class Record: Sendable {
    let fields: Fields
    init(_ fields: Fields) { self.fields = fields }
  }
  private mutating func modify(_ body: (inout Fields) -> Void) {
    var fields = record.fields
    body(&fields)
    record = Record(fields)
  }
  /// Compares rows using pointer identity fast-path and full field equality.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.record === rhs.record || lhs.record.fields == rhs.record.fields
  }
  /// Hashes all fields used for equality.
  public func hash(into hasher: inout Hasher) { hasher.combine(record.fields) }
}

// MARK: - TranscriptStatus
/// Transcript facts needed by the session status line without observing streamed deltas.
nonisolated public struct TranscriptStatus: Hashable, Sendable {
  /// Whether there are no transcript rows yet.
  public var isEmpty: Bool
  /// Whether the last transcript row was interrupted.
  public var lastInterrupted: Bool
  /// Latest in-progress tool title.
  public var activityTitle: String?
  /// Creates transcript status.
  public init(isEmpty: Bool, lastInterrupted: Bool, activityTitle: String?) {
    (self.isEmpty, self.lastInterrupted) = (isEmpty, lastInterrupted)
    self.activityTitle = activityTitle
  }
  /// Derives status from `rows`.
  public init(rows: [Row]) {
    let transcript = rows.filter { !$0.isActivityOnly }
    self.init(
      isEmpty: transcript.isEmpty, lastInterrupted: transcript.last?.interrupted == true,
      activityTitle: transcript.last { $0.activity?.status == "in_progress" }?.activity?.title)
  }
}
/// Live transcript row reader evaluated inside the transcript view body.
public struct LiveTranscriptRows {
  /// Returns current rows and their change revision.
  public let read: @MainActor () -> (rows: [Row], revision: UInt64)
  /// Older history paging state.
  public struct History: Sendable {
    /// Whether another older page is available.
    public let hasMore: Bool
    /// Whether a page load is in flight.
    public let isLoading: Bool
    /// Completed older-history reads counter.
    public let completedReads: Int
    /// Creates paging state.
    public init(hasMore: Bool, isLoading: Bool, completedReads: Int) {
      (self.hasMore, self.isLoading, self.completedReads) = (hasMore, isLoading, completedReads)
    }
  }
  private let history: (@MainActor () -> History)?
  /// Creates a live transcript reader.
  public init(
    history: (@MainActor () -> History)? = nil,
    read: @escaping @MainActor () -> (rows: [Row], revision: UInt64)
  ) { (self.history, self.read) = (history, read) }
  /// Applies live paging state to `state` when supplied.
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
