public import Foundation

/// One transcript or activity row, keyed by a stable id.
nonisolated public struct Row: Hashable, Sendable, Identifiable {
  /// Stable id: the server item id, or `live:...` / `event:...` for previews.
  public var id: String {
    get { record.fields.id }
    set { update(\.id, to: newValue) }
  }
  /// Who the row belongs to.
  public var role: RowRole {
    get { record.fields.role }
    set { update(\.role, to: newValue) }
  }
  /// The plain text.
  public var text: String {
    get { record.fields.text }
    set { update(\.text, to: newValue) }
  }
  /// Still receiving deltas.
  public var isStreaming: Bool {
    get { record.fields.isStreaming }
    set { update(\.isStreaming, to: newValue) }
  }
  /// The typed presentation of a non-text row.
  public var activity: Activity? {
    get { record.fields.activity }
    set { update(\.activity, to: newValue) }
  }
  /// Attachment descriptors.
  public var attachments: [Attachment] {
    get { record.fields.attachments }
    set { update(\.attachments, to: newValue) }
  }
  /// The tool call the row belongs to.
  public var callId: String? {
    get { record.fields.callId }
    set { update(\.callId, to: newValue) }
  }
  /// The response (turn) the row belongs to.
  public var responseId: String? {
    get { record.fields.responseId }
    set { update(\.responseId, to: newValue) }
  }
  /// Cut off by a stop or interrupt.
  public var interrupted: Bool {
    get { record.fields.interrupted }
    set { update(\.interrupted, to: newValue) }
  }
  /// The human author.
  public var author: String? {
    get { record.fields.author }
    set { update(\.author, to: newValue) }
  }
  /// The agent that wrote it.
  public var agent: String? {
    get { record.fields.agent }
    set { update(\.agent, to: newValue) }
  }
  /// A live preview or event row that a persisted item may replace.
  public var isEphemeral: Bool {
    get { record.fields.isEphemeral }
    set { update(\.isEphemeral, to: newValue) }
  }
  /// Routine bookkeeping that belongs in an activity drawer, not the transcript.
  public var isActivityOnly: Bool {
    get { record.fields.isActivityOnly }
    set { update(\.isActivityOnly, to: newValue) }
  }
  /// When the server wrote it; live previews have none.
  public var createdAt: Date? {
    get { record.fields.createdAt }
    set { update(\.createdAt, to: newValue) }
  }
  /// The session that sent this user message; its sender line is not in ``text``.
  public var originSessionId: String? {
    get { record.fields.originSessionId }
    set { update(\.originSessionId, to: newValue) }
  }
  /// A user message that is only a reply to Codex async questions: each answered question, in
  /// order, which ``text`` shows as the web does. Empty for any other row.
  public var questionReplies: [QuestionReply] {
    get { record.fields.questionReplies }
    set { update(\.questionReplies, to: newValue) }
  }
  /// The disposition of a startup input which has no transcript item.
  public var startupDelivery: StartupDelivery? {
    get { record.fields.startupDelivery }
    set { update(\.startupDelivery, to: newValue) }
  }
  /// The local send time while a mid-turn native prompt is waiting for its transcript echo.
  public var awaitingAgentSince: Date? {
    get { record.fields.awaitingAgentSince }
    set { update(\.awaitingAgentSince, to: newValue) }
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
        id: id, role: role, text: text, isStreaming: isStreaming, activity: activity,
        attachments: attachments, callId: callId, responseId: responseId, interrupted: interrupted,
        author: author, agent: agent, isEphemeral: isEphemeral, isActivityOnly: isActivityOnly,
        createdAt: createdAt, originSessionId: originSessionId, questionReplies: questionReplies,
        startupDelivery: startupDelivery, awaitingAgentSince: nil))
  }

  // Historical snapshots share each row's contents. Editing one copy creates another record.
  private var record: Record

  private struct Fields: Hashable, Sendable {
    var id: String
    var role: RowRole
    var text: String
    var isStreaming: Bool
    var activity: Activity?
    var attachments: [Attachment]
    var callId: String?
    var responseId: String?
    var interrupted: Bool
    var author: String?
    var agent: String?
    var isEphemeral: Bool
    var isActivityOnly: Bool
    var createdAt: Date?
    var originSessionId: String?
    var questionReplies: [QuestionReply]
    var startupDelivery: StartupDelivery?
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
