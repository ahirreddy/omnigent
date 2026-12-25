public import Foundation
public import OmnigentCoreFFI

/// A view-state wrapper forwarding dynamic member lookups to an underlying core record.
nonisolated public protocol CoreRecordWrapping {
  /// The wrapped core record type.
  associatedtype CoreRecord
  /// Key path to the wrapped core record.
  static var coreKeyPath: WritableKeyPath<Self, CoreRecord> { get }
}
nonisolated extension CoreRecordWrapping {
  /// Forwards mutable core record properties.
  public subscript<Value>(dynamicMember keyPath: WritableKeyPath<CoreRecord, Value>) -> Value {
    get { self[keyPath: Self.coreKeyPath][keyPath: keyPath] }
    set { self[keyPath: Self.coreKeyPath][keyPath: keyPath] = newValue }
  }
  /// Forwards read-only core record properties.
  public subscript<Value>(dynamicMember keyPath: KeyPath<CoreRecord, Value>) -> Value {
    self[keyPath: Self.coreKeyPath][keyPath: keyPath]
  }
}
/// A paginated list section's rows, loading state, error, and paging flags.
nonisolated public struct PagedListViewState<Row: Hashable & Sendable>: Hashable, Sendable {
  /// The rows matching the current filter or search.
  public var rows: [Row] = []
  /// Whether the list has any items regardless of filter.
  public var hasAny = false
  /// The first page is loading.
  public var isLoading = false
  /// Why the list could not be read.
  public var loadError: String?
  /// More pages remain.
  public var hasMore = false
  /// A further page is loading.
  public var isLoadingMore = false
  /// Creates an empty paginated list.
  public init() {}
}
nonisolated extension Int64 { var unixDate: Date { Date(timeIntervalSince1970: Double(self)) } }
nonisolated extension Date { var unixSeconds: Int64 { Int64(timeIntervalSince1970) } }
nonisolated extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
  var trimmedNonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
  var sentenceCased: String { prefix(1).uppercased() + dropFirst() }
}
/// A provider comment or timeline record carrying ISO-8601 `createdAt` and page `url` strings.
nonisolated public protocol ProviderLinkDated {
  /// Raw ISO-8601 creation timestamp.
  var createdAt: String? { get }
  /// Raw provider page URL string.
  var url: String? { get }
}
nonisolated extension ProviderLinkDated {
  /// Parsed creation date.
  public var date: Date? { parseISO8601Date(createdAt) }
  /// Parsed provider page URL.
  public var pageURL: URL? { url.flatMap(URL.init(string:)) }
}
nonisolated extension Sequence {
  func keyed<Key: Hashable>(by key: (Element) -> Key) -> [Key: Element] {
    Dictionary(map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
  }
  func partitioned(by predicate: (Element) -> Bool) -> [Element] {
    filter(predicate) + filter { !predicate($0) }
  }
}
nonisolated extension Sequence where Element == String? {
  func joinedNonNil(_ separator: String = " \u{00B7} ") -> String {
    compactMap(\.self).joined(separator: separator)
  }
}
nonisolated func parseISO8601Date(_ raw: String?) -> Date? {
  guard let raw else { return nil }
  return (try? Date(raw, strategy: .iso8601))
    ?? (try? Date(raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}
/// What a decision card asks for.
public typealias DecisionKind = OmnigentCoreFFI.DecisionKind
/// Permission mode an approval can switch to.
public typealias PermissionMode = OmnigentCoreFFI.PermissionMode
/// Permission update offered with an approval.
public typealias PermissionSuggestion = OmnigentCoreFFI.PermissionSuggestion
/// Persistence scope for command approvals.
public typealias PersistMode = OmnigentCoreFFI.PersistMode
/// Command approval details.
public typealias CommandApproval = OmnigentCoreFFI.CommandApproval
/// Antigravity permission details.
public typealias AntigravityPermission = OmnigentCoreFFI.AntigravityPermission
/// Native terminal delivery state.
public typealias NativeDelivery = OmnigentCoreFFI.NativeDelivery
/// Permission options advertised by a decision request.
public typealias PermissionOptions = OmnigentCoreFFI.PermissionOptions
/// One form answer value.
public typealias ElicitationValue = OmnigentCoreFFI.ElicitationValue
/// User response to a decision card.
public typealias DecisionResponse = OmnigentCoreFFI.DecisionResponse
/// One choice a form field offers.
public typealias FormOption = OmnigentCoreFFI.FormOption
/// Native control kind for a form field.
public typealias FieldKind = OmnigentCoreFFI.FieldKind
/// Expected text format for a form field.
public typealias TextFormat = OmnigentCoreFFI.TextFormat
/// One form field.
public typealias FormField = OmnigentCoreFFI.FormField
/// A form validation problem and its target field.
public typealias DecisionFormProblem = OmnigentCoreFFI.FormProblem
/// One file an edit approval would change.
public typealias DecisionFileChange = OmnigentCoreFFI.EditedFile
nonisolated extension PermissionMode: @retroactive CaseIterable {
  /// All permission modes.
  public static let allCases: [PermissionMode] = [
    .default, .acceptEdits, .plan, .bypassPermissions, .dontAsk, .auto,
  ]
}
nonisolated extension PersistMode: @retroactive CaseIterable {
  /// All persistence scopes.
  public static let allCases: [PersistMode] = [.session, .always]
}
nonisolated extension NativeDelivery {
  /// Where delivery stands.
  public typealias State = NativeDeliveryState
  /// The verdict being delivered.
  public typealias Verdict = DeliveredVerdict
}
nonisolated extension PermissionOptions {
  /// Files an edit would change, when provided.
  public var files: [DecisionFileChange] { fileChanges }
  func offersPersist(_ mode: PersistMode) -> Bool {
    persistModes.contains(mode) || antigravity?.alwaysAllowPattern != nil
  }
}
/// Decision card wrapping the core payload with an optional resolved requester name.
@dynamicMemberLookup
nonisolated public struct DecisionCard: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// The core decision card payload.
  public var core: OmnigentCoreFFI.DecisionCard
  /// Requester display name for mirrored child requests.
  public var requesterName: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, OmnigentCoreFFI.DecisionCard> { \.core }
  /// The elicitation id.
  public var id: String {
    get { core.id }
    set { core.id = newValue }
  }
  var needsBrowser: Bool { core.browserHandoff != nil }
  /// Creates a card directly from the core payload.
  public init(_ core: OmnigentCoreFFI.DecisionCard) { self.core = core }
}
nonisolated extension DecisionResponse {
  /// Short past-tense description for the answered state and accessibility.
  public var summary: String {
    switch self {
    case .approve: "Approved"
    case .decline: "Rejected"
    case .cancel: "Dismissed"
    case .answer(let value): "Answered: \(value)"
    case .form, .formWithNotes: "Answers submitted"
    case .approveAllEdits: "Approved · all edits allowed"
    case .approveAutoMode: "Approved · auto mode"
    case .approveDirectories: "Approved for these directories"
    case .approveRemembering: "Approved and remembered"
    case .approveCommandPolicy: "Approved with the command policy"
    case .approvePersist(let mode):
      mode == .always ? "Always allowed" : "Approved for this session"
    case .approveSuggestions: "Approved with the suggested permissions"
    case .approvePlanMode(.auto): "Plan approved \u{00B7} auto mode"
    case .approvePlanMode(.acceptEdits): "Plan approved \u{00B7} edits accepted"
    case .approvePlanMode(.bypassPermissions): "Plan approved \u{00B7} permissions bypassed"
    case .approvePlanMode: "Plan approved"
    case .declineWithFeedback: "Rejected · reply sent to the agent"
    }
  }
  var changesStandingPermissions: Bool {
    switch self {
    case .approve, .decline, .cancel, .answer, .form, .formWithNotes, .declineWithFeedback: false
    case .approvePlanMode(let mode): mode != .default && mode != .plan
    default: true
    }
  }
}
/// Where one decision card stands in the UI.
nonisolated public enum DecisionPhase: Hashable, Sendable {
  case pending, resolving
  case answered(summary: String, values: [String: ElicitationValue] = [:])
  case failed(message: String)
  var isAnswered: Bool { if case .answered = self { true } else { false } }
}
nonisolated extension FormOption: @retroactive Identifiable {
  /// Option identity (its value).
  public var id: String { value }
  /// Creates an option whose display label defaults to its value.
  public init(value: String, detail: String = "", preview: String = "") {
    self.init(value: value, label: value, detail: detail, preview: preview)
  }
}
nonisolated extension FieldKind: @retroactive CaseIterable {
  /// All field kinds.
  public static let allCases: [FieldKind] = [
    .text, .number, .integer, .boolean, .singleChoice, .multipleChoice,
  ]
}
nonisolated extension TextFormat: @retroactive CaseIterable {
  /// All text formats.
  public static let allCases: [TextFormat] = [.email, .uri, .date, .dateTime]
}
nonisolated extension FormField: @retroactive Identifiable {
  /// Field identity (its key).
  public var id: String { key }
}
nonisolated extension FormProblem {
  func field(in fields: [FormField]) -> FormField? {
    guard let fieldKey else { return FormDraft.field(for: message, in: fields) }
    return fields.first { $0.key == fieldKey }
  }
}
nonisolated extension EditedFile: @retroactive Identifiable {
  /// What happens to a file.
  public typealias Kind = EditKind
  /// File identity (its path).
  public var id: String { path }
  /// Lines added, when known.
  public var added: Int? { linesAdded.map(Int.init) }
  /// Lines removed, when known.
  public var removed: Int? { linesRemoved.map(Int.init) }
}
/// The Usage page's date range.
nonisolated public enum UsageRange: String, Hashable, Sendable, CaseIterable, Identifiable {
  case week, month, quarter, all, custom
  private static let info: [Self: (title: String, days: Int?)] = [
    .week: ("7 days", 7), .month: ("30 days", 30), .quarter: ("90 days", 90),
    .all: ("All time", nil), .custom: ("Custom", nil),
  ]
  /// The range itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { Self.info[self]?.title ?? "Custom" }
  /// Preset length in days; `nil` for all time and custom.
  public var days: Int? { Self.info[self].flatMap(\.days) }
}
nonisolated extension DailyCost {
  /// The day (`YYYY-MM-DD`).
  public var id: String { day }
  func day(in calendar: Calendar = .current) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.utf8.count) == [4, 2, 2],
      parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } })
    else { return nil }
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    let components = DateComponents(
      calendar: gregorian, year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
    return components.isValidDate ? components.date : nil
  }
}
nonisolated extension CostShare {
  /// The harness or model name.
  public var id: String { name }
}
/// One session row in the Usage table, backed by ``SessionUsage``.
nonisolated public struct UsageSessionRow: Hashable, Sendable, Identifiable {
  /// The core session usage record.
  public var usage: SessionUsage
  /// Session id.
  public var id: String {
    get { usage.id }
    set { usage.id = newValue }
  }
  /// Display title.
  public var title: String {
    get { usage.title ?? "Untitled" }
    set { usage.title = newValue }
  }
  /// Costliest model and overflow count.
  public var model: String {
    let base = usage.models.first?.model ?? "\u{2014}"
    return usage.models.count > 1 ? "\(base) +\(usage.models.count - 1)" : base
  }
  /// Harness name or em dash.
  public var harness: String { usage.harness ?? "\u{2014}" }
  /// Last activity timestamp.
  public var updatedAt: Date { usage.updatedAt.unixDate }
  var costUSD: Double { usage.costUsd }
  var costText: String { formatCostUsd(costUsd: usage.costUsd) }
  /// Creates a row from a core record.
  public init(_ usage: SessionUsage) { self.usage = usage }
}
/// The Usage page state.
nonisolated public struct UsageViewState: Hashable, Sendable {
  /// Formatted total spend.
  public var totalText: String
  /// Spend per day.
  public var daily: [DailyCost]
  /// Cost by harness.
  public var byHarness: [CostShare]
  /// Cost by model.
  public var byModel: [CostShare]
  /// Sessions in the window.
  public var sessions: [UsageSessionRow]
  /// Whether the first read is in flight.
  public var isLoading: Bool
  /// Why the report could not be read.
  public var loadError: String?
  /// Creates state from a narrowed core window.
  public init(window: UsageWindow) {
    self.init(
      totalText: formatCostUsd(costUsd: window.totalCostUsd), daily: window.dailyCosts,
      byHarness: window.byHarness, byModel: window.byModel,
      sessions: window.sessions.map(UsageSessionRow.init))
  }
  /// Creates state by narrowing `report` over inclusive `YYYY-MM-DD` bounds.
  public init(report: UsageReport, since: String?, until: String?) {
    self.init(window: usageWindow(report: report, since: since, until: until))
  }
  /// Creates Usage view state.
  public init(
    totalText: String = "$0.00", daily: [DailyCost] = [], byHarness: [CostShare] = [],
    byModel: [CostShare] = [], sessions: [UsageSessionRow] = [], isLoading: Bool = false,
    loadError: String? = nil
  ) {
    (self.totalText, self.daily, self.byHarness) = (totalText, daily, byHarness)
    (self.byModel, self.sessions, self.isLoading) = (byModel, sessions, isLoading)
    self.loadError = loadError
  }
}
/// Actions for the Usage page.
public struct UsageActions {
  /// Change the date range window.
  public var setRange: (@MainActor (UsageRange, Date, Date) -> Void)?
  /// Open a session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Retry loading the report.
  public var retry: (@MainActor () -> Void)?
  /// Format a USD cost value.
  public var formatCost: @MainActor (Double) -> String
  /// Creates Usage actions.
  public init(
    formatCost: @escaping @MainActor (Double) -> String = { formatCostUsd(costUsd: $0) }
  ) { self.formatCost = formatCost }
}
/// The `/mcp` panel state over a started session's composer.
nonisolated public struct McpServersPanelState: Hashable, Sendable {
  /// Leading symbol for a server row.
  public enum Symbol: Hashable, Sendable {
    case failed, connecting, needsSignIn, unavailable, connected, idle
  }
  /// Visual tone for a status line.
  public enum Tone: Hashable, Sendable {
    case secondary, warning, failure
  }
  /// Button action offered on a server row.
  public enum Action: Hashable, Sendable {
    case signIn(URL)
    case signInFromSettings
    case reconnect(name: String, isReconnecting: Bool, isEnabled: Bool)
  }
  /// One MCP server row.
  public struct Row: Hashable, Sendable, Identifiable {
    /// Unique row identifier.
    public var id: String
    /// Server name.
    public var name: String
    /// Secondary detail line.
    public var detail: String?
    /// Leading status symbol.
    public var symbol: Symbol
    /// Account status text.
    public var account: String?
    /// Account status tone.
    public var accountTone: Tone = .secondary
    /// Live session connection text.
    public var live: String?
    /// Live session connection tone.
    public var liveTone: Tone = .secondary
    /// Row button action.
    public var action: Action?
    /// Sign-in or reconnect failure message.
    public var error: String?
    /// Creates a server row.
    public init(id: String, name: String, detail: String? = nil, symbol: Symbol = .idle) {
      (self.id, self.name, self.detail, self.symbol) = (id, name, detail, symbol)
    }
  }
  /// Session binding identifier; absent while offline.
  public var scopeID: UUID?
  /// Listed MCP servers.
  public var rows: [Row]
  /// Panel status note.
  public var status: String?
  /// Unattributed reconnect failure message.
  public var failure: String?
  /// Whether the panel is loading.
  public var isLoading: Bool
  /// Creates MCP panel state.
  public init(
    rows: [Row] = [], status: String? = nil, failure: String? = nil, isLoading: Bool = false,
    scopeID: UUID? = nil
  ) {
    (self.scopeID, self.rows, self.status, self.failure) = (scopeID, rows, status, failure)
    self.isLoading = isLoading
  }
  /// Whether `draft` requests the `/mcp` panel.
  public static func isRequested(by draft: String) -> Bool {
    draft.trimmingCharacters(in: .whitespacesAndNewlines) == "/mcp"
  }
}
/// Actions for the `/mcp` panel.
public struct McpServersPanelActions {
  /// Watch panel updates while shown.
  public var watch: (@MainActor () async -> Void)?
  /// Perform a row button action.
  public var perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  /// Open harness MCP settings.
  public var openSettings: (@MainActor () -> Void)?
  /// Creates MCP panel actions.
  public init(
    watch: (@MainActor () async -> Void)? = nil,
    perform: (@MainActor (McpServersPanelState.Action) -> Void)? = nil,
    openSettings: (@MainActor () -> Void)? = nil
  ) { (self.watch, self.perform, self.openSettings) = (watch, perform, openSettings) }
}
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
  public var rawValue: String { self == .user ? "user" : self == .assistant ? "assistant" : "tool" }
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
    self == .image ? "image" : self == .file ? "file" : self == .audio ? "audio" : "video"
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
  /// Whether this pending local prompt was explicitly queued for a future turn.
  public var isQueuedPending: Bool {
    get { record.fields.isQueuedPending }
    set { modify { $0.isQueuedPending = newValue } }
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
    var isQueuedPending = false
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
/// Live execution state of a user message highlighted in the transcript.
nonisolated public enum PromptRunState: Hashable, Sendable {
  case submitted
  case queued
  case running

  /// Localized short status label.
  public func title(locale: Locale = .current) -> String {
    switch self {
    case .submitted: String(localized: "Submitted", locale: locale)
    case .queued: String(localized: "Queued", locale: locale)
    case .running: String(localized: "Running", locale: locale)
    }
  }

  /// SF Symbol for this prompt state.
  public var symbol: String {
    switch self {
    case .submitted: "paperplane.fill"
    case .queued: "clock"
    case .running: "play.fill"
    }
  }

  /// Theme accent color for this prompt state.
  public var color: ThemeColor {
    switch self {
    case .submitted: .info
    case .queued: .warning
    case .running: .success
    }
  }
}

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
    (state.hasMoreHistory, state.isLoadingHistory) = (history.hasMore, history.isLoading)
    state.historyReads = history.completedReads
    return state
  }
}
