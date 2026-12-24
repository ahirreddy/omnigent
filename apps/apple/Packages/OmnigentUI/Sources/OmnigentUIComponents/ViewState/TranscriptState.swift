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

nonisolated extension OmnigentCoreFFI.DetailSection: @retroactive Identifiable {
  /// Creates a prose detail section.
  /// - Parameters:
  ///   - id: Stable id within the parent.
  ///   - title: Heading.
  ///   - text: Body text.
  public init(id: String, title: String, text: String) {
    self.init(id: id, title: title, text: text, isCode: false)
  }
}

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

  /// Creates a non-embedded attachment descriptor.
  /// - Parameters:
  ///   - id: Stable id within the row.
  ///   - kind: What it holds.
  ///   - title: File name or label.
  ///   - reference: File id or URL.
  ///   - mimeType: Media type.
  public init(
    id: String, kind: AttachmentKind, title: String, reference: String? = nil,
    mimeType: String? = nil
  ) {
    self.init(
      id: id, kind: kind, title: title, reference: reference, mimeType: mimeType, isEmbedded: false)
  }

  /// Creates an attachment descriptor without a MIME type.
  /// - Parameters:
  ///   - id: Stable id within the row.
  ///   - kind: What it holds.
  ///   - title: File name or label.
  ///   - reference: File id or URL.
  ///   - isEmbedded: The bytes were inline.
  public init(
    id: String, kind: AttachmentKind, title: String, reference: String? = nil, isEmbedded: Bool
  ) {
    self.init(
      id: id, kind: kind, title: title, reference: reference, mimeType: nil, isEmbedded: isEmbedded)
  }
}

/// What Retry does for a failed turn (the core's `FailureRecovery`).
public typealias FailureRecovery = OmnigentCoreFFI.FailureRecovery

/// The typed presentation of a non-text row.
public typealias Activity = OmnigentCoreFFI.Activity

nonisolated extension OmnigentCoreFFI.Activity {
  /// Creates an activity without a failure recovery action.
  /// - Parameters:
  ///   - kind: What the row shows.
  ///   - title: Headline.
  ///   - summary: One bounded line.
  ///   - status: Reported status.
  ///   - details: Detail blocks.
  ///   - isFailure: Whether the core classified it as a failure.
  public init(
    kind: ActivityKind, title: String, summary: String = "", status: String? = nil,
    details: [DetailSection] = [], isFailure: Bool = false
  ) {
    self.init(
      kind: kind, title: title, summary: summary, status: status, details: details,
      isFailure: isFailure, recovery: nil)
  }

  /// The text of the detail section with `id`.
  /// - Parameter id: The detail id.
  /// - Returns: Its text, if present.
  public func detail(_ id: String) -> String? {
    details.first { $0.id == id }?.text
  }
}

/// One answered question of a user's reply to Codex async questions.
public typealias QuestionReply = OmnigentCoreFFI.QuestionReply

nonisolated extension OmnigentCoreFFI.QuestionReply {
  /// Creates an answered question without a named prompt.
  /// - Parameter answer: The answer.
  public init(answer: String) {
    self.init(question: nil, answer: answer)
  }
}

/// The server's disposition for a startup prompt without a transcript item.
public typealias StartupDelivery = OmnigentCoreFFI.StartupDelivery

// MARK: - TranscriptRow

/// One transcript or activity row, keyed by a stable id, backed by the core's
/// ``OmnigentCoreFFI/Row`` inside a copy-on-write box for O(1) snapshot equality.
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
  /// Who the row belongs to.
  public var role: RowRole {
    get { record.fields.core.role }
    set { update(\.core.role, to: newValue) }
  }
  /// The plain text.
  public var text: String {
    get { record.fields.core.text }
    set { update(\.core.text, to: newValue) }
  }
  /// Still receiving deltas.
  public var isStreaming: Bool {
    get { record.fields.core.isStreaming }
    set { update(\.core.isStreaming, to: newValue) }
  }
  /// The typed presentation of a non-text row.
  public var activity: Activity? {
    get { record.fields.core.activity }
    set { update(\.core.activity, to: newValue) }
  }
  /// Attachment descriptors.
  public var attachments: [Attachment] {
    get { record.fields.core.attachments }
    set { update(\.core.attachments, to: newValue) }
  }
  /// The tool call the row belongs to.
  public var callId: String? {
    get { record.fields.core.callId }
    set { update(\.core.callId, to: newValue) }
  }
  /// The response (turn) the row belongs to.
  public var responseId: String? {
    get { record.fields.core.responseId }
    set { update(\.core.responseId, to: newValue) }
  }
  /// Cut off by a stop or interrupt.
  public var interrupted: Bool {
    get { record.fields.core.interrupted }
    set { update(\.core.interrupted, to: newValue) }
  }
  /// The human author.
  public var author: String? {
    get { record.fields.core.author }
    set { update(\.core.author, to: newValue) }
  }
  /// The agent that wrote it.
  public var agent: String? {
    get { record.fields.core.agent }
    set { update(\.core.agent, to: newValue) }
  }
  /// A live preview or event row that a persisted item may replace.
  public var isEphemeral: Bool {
    get { record.fields.core.isEphemeral }
    set { update(\.core.isEphemeral, to: newValue) }
  }
  /// Routine bookkeeping that belongs in an activity drawer, not the transcript.
  public var isActivityOnly: Bool {
    get { record.fields.core.isActivityOnly }
    set { update(\.core.isActivityOnly, to: newValue) }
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
  /// The session that sent this user message; its sender line is not in ``text``.
  public var originSessionId: String? {
    get { record.fields.core.originSessionId }
    set { update(\.core.originSessionId, to: newValue) }
  }
  /// A user message that is only a reply to Codex async questions: each answered question, in
  /// order, which ``text`` shows as the web does. Empty for any other row.
  public var questionReplies: [QuestionReply] {
    get { record.fields.core.questionReplies }
    set { update(\.core.questionReplies, to: newValue) }
  }
  /// The disposition of a startup input which has no transcript item.
  public var startupDelivery: StartupDelivery? {
    get { record.fields.core.startupDelivery }
    set { update(\.core.startupDelivery, to: newValue) }
  }
  /// The local send time while a mid-turn native prompt is waiting for its transcript echo.
  public var awaitingAgentSince: Date? {
    get { record.fields.awaitingAgentSince }
    set { update(\.awaitingAgentSince, to: newValue) }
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
  /// - Parameters:
  ///   - id: Stable id.
  ///   - role: Owner.
  ///   - text: Plain text.
  ///   - isStreaming: Still receiving deltas.
  ///   - activity: Typed activity.
  ///   - attachments: Attachments.
  ///   - callId: Tool call id.
  ///   - responseId: Turn id.
  ///   - interrupted: Cut off.
  ///   - author: Human author.
  ///   - agent: Agent name.
  ///   - isEphemeral: Live preview or event row.
  ///   - isActivityOnly: Belongs in the activity drawer.
  ///   - createdAt: When the server wrote it.
  ///   - originSessionId: The session that sent it.
  ///   - questionReplies: The questions it answers.
  ///   - startupDelivery: The disposition of a startup input without a committed item.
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
