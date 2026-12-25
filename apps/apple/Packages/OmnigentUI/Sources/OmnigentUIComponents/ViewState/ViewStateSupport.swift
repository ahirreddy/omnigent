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
nonisolated extension CaseIterable where Self: Equatable {
  func pick<Out>(_ values: Out...) -> Out { values[Array(Self.allCases).firstIndex(of: self) ?? 0] }
}
nonisolated extension Equatable {
  func pick<Out>(in order: [Self], _ values: Out...) -> Out {
    values[order.firstIndex(of: self) ?? values.count - 1]
  }
}
nonisolated protocol ProviderLinkDated {
  var createdAt: String? { get }
  var url: String? { get }
}
nonisolated extension ProviderLinkDated {
  var date: Date? { parseISO8601Date(createdAt) }
  var pageURL: URL? { url.flatMap(URL.init(string:)) }
}
nonisolated extension Sequence {
  func keyed<Key: Hashable>(by key: (Element) -> Key, keepFirst: Bool = true) -> [Key: Element] {
    Dictionary(map { (key($0), $0) }, uniquingKeysWith: { first, last in keepFirst ? first : last })
  }
}
nonisolated extension Sequence where Element == String? {
  func joinedNonNil(_ separator: String = " \u{00B7} ") -> String {
    compactMap(\.self).joined(separator: separator)
  }
}
nonisolated func parseISO8601Date(_ raw: String?) -> Date? {
  let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  return raw.flatMap {
    (try? Date($0, strategy: .iso8601)) ?? (try? Date($0, strategy: fractional))
  }
}
/// User response to a decision card.
public typealias DecisionResponse = OmnigentCoreFFI.DecisionResponse
/// A form validation problem and its target field.
public typealias DecisionFormProblem = OmnigentCoreFFI.FormProblem
typealias DecisionFileChange = OmnigentCoreFFI.EditedFile
nonisolated extension PermissionMode: @retroactive CaseIterable {
  /// All permission modes.
  public static let allCases: [Self] = [
    .default, .acceptEdits, .plan, .bypassPermissions, .dontAsk, .auto,
  ]
}
nonisolated extension PersistMode: @retroactive CaseIterable {
  /// All persistence scopes.
  public static let allCases: [Self] = [.session, .always]
}
nonisolated extension NativeDelivery {
  typealias State = NativeDeliveryState
  typealias Verdict = DeliveredVerdict
}
nonisolated extension PermissionOptions {
  var files: [EditedFile] { fileChanges }
  func offersPersist(_ mode: PersistMode) -> Bool {
    persistModes.contains(mode) || antigravity?.alwaysAllowPattern != nil
  }
}
/// Decision card wrapping the core payload with an optional resolved requester name.
@dynamicMemberLookup
nonisolated public struct DecisionCard: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  var core: OmnigentCoreFFI.DecisionCard
  /// Requester display name for mirrored child requests.
  public var requesterName: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, OmnigentCoreFFI.DecisionCard> { \.core }
  /// The elicitation id.
  public var id: String { core.id }
  var needsBrowser: Bool { core.browserHandoff != nil }
  /// Creates a card directly from the core payload.
  public init(_ core: OmnigentCoreFFI.DecisionCard) { self.core = core }
}
nonisolated extension DecisionResponse {
  var summary: String {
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
    case .approvePersist(let mode): mode == .always ? "Always allowed" : "Approved for this session"
    case .approveSuggestions: "Approved with the suggested permissions"
    case .approvePlanMode(let mode):
      mode.pick(nil, "edits accepted", nil, "permissions bypassed", nil, "auto mode")
        .map { "Plan approved \u{00B7} \($0)" } ?? "Plan approved"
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
  init(value: String, detail: String = "", preview: String = "") {
    self.init(value: value, label: value, detail: detail, preview: preview)
  }
}
nonisolated extension FieldKind: @retroactive CaseIterable {
  /// All field kinds.
  public static let allCases: [Self] = [
    .text, .number, .integer, .boolean, .singleChoice, .multipleChoice,
  ]
}
nonisolated extension TextFormat: @retroactive CaseIterable {
  /// All text formats.
  public static let allCases: [Self] = [.email, .uri, .date, .dateTime]
}
nonisolated extension FormField: @retroactive Identifiable {
  /// Field identity (its key).
  public var id: String { key }
}
nonisolated extension FormProblem {
  func field(in fields: [FormField]) -> FormField? {
    fieldKey.map { key in fields.first { $0.key == key } }
      ?? FormDraft.field(for: message, in: fields)
  }
}
nonisolated extension EditedFile: @retroactive Identifiable {
  typealias Kind = EditKind
  /// File identity (its path).
  public var id: String { path }
  var added: Int? { linesAdded.map(Int.init) }
  var removed: Int? { linesRemoved.map(Int.init) }
}
/// The Usage page's date range.
nonisolated public enum UsageRange: String, Hashable, Sendable, CaseIterable, Identifiable {
  case week, month, quarter, all, custom
  /// The range itself.
  public var id: Self { self }
  var title: String { pick("7 days", "30 days", "90 days", "All time", "Custom") }
  /// Preset length in days; `nil` for all time and custom.
  public var days: Int? { pick(7, 30, 90, nil, nil) }
}
nonisolated extension DailyCost {
  var id: String { day }
  func day(in calendar: Calendar = .current) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.map(\.utf8.count) == [4, 2, 2],
      parts.allSatisfy({ $0.utf8.allSatisfy((48...57).contains) })
    else { return nil }
    let date = DateComponents(
      calendar: Calendar(identifier: .gregorian), timeZone: calendar.timeZone,
      year: Int(parts[0]), month: Int(parts[1]), day: Int(parts[2]))
    return date.isValidDate ? date.date : nil
  }
}
nonisolated extension CostShare { var id: String { name } }
/// One session row in the Usage table, backed by ``SessionUsage``.
nonisolated public struct UsageSessionRow: Hashable, Sendable, Identifiable {
  var usage: SessionUsage
  /// Session id.
  public var id: String { usage.id }
  var title: String { usage.title ?? "Untitled" }
  var model: String {
    (usage.models.first?.model ?? "\u{2014}")
      + (usage.models.count > 1 ? " +\(usage.models.count - 1)" : "")
  }
  var harness: String { usage.harness ?? "\u{2014}" }
  var updatedAt: Date { usage.updatedAt.unixDate }
  var costUSD: Double { usage.costUsd }
  var costText: String { formatCostUsd(costUsd: usage.costUsd) }
  init(_ usage: SessionUsage) { self.usage = usage }
}
/// The Usage page state.
nonisolated public struct UsageViewState: Hashable, Sendable {
  var totalText: String
  var daily: [DailyCost]
  var byHarness: [CostShare]
  var byModel: [CostShare]
  var sessions: [UsageSessionRow]
  var isLoading: Bool
  var loadError: String?
  /// Creates state by narrowing `report` over inclusive `YYYY-MM-DD` bounds.
  public init(report: UsageReport, since: String?, until: String?) {
    let window = usageWindow(report: report, since: since, until: until)
    self.init(
      totalText: formatCostUsd(costUsd: window.totalCostUsd), daily: window.dailyCosts,
      byHarness: window.byHarness, byModel: window.byModel,
      sessions: window.sessions.map(UsageSessionRow.init))
  }
  /// Creates Usage view state.
  public init(
    totalText: String = "$0.00", daily: [DailyCost] = [], byHarness: [CostShare] = [],
    byModel: [CostShare] = [], sessions: [UsageSessionRow] = [], isLoading: Bool = false,
    loadError: String? = nil
  ) {
    (self.totalText, self.byHarness, self.isLoading) = (totalText, byHarness, isLoading)
    (self.loadError, self.sessions, self.byModel) = (loadError, sessions, byModel)
    self.daily = daily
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
  var formatCost: @MainActor (Double) -> String
  /// Creates Usage actions.
  public init(formatCost: @escaping @MainActor (Double) -> String = { formatCostUsd(costUsd: $0) })
  { self.formatCost = formatCost }
}
/// The `/mcp` panel state over a started session's composer.
nonisolated public struct McpServersPanelState: Hashable, Sendable {
  /// Leading symbol for a server row.
  public enum Symbol: Hashable, Sendable {
    case failed, connecting, needsSignIn, unavailable, connected, idle
  }
  /// Visual tone for a status line.
  public enum Tone: Hashable, Sendable { case secondary, warning, failure }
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
    /// Display name of the MCP server.
    public var name: String
    var detail: String?
    var symbol: Symbol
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
  /// Scope identifier matching the active session.
  public var scopeID: UUID?
  /// Server rows shown in the panel.
  public var rows: [Row]
  var status: String?
  var failure: String?
  var isLoading: Bool
  /// Creates MCP panel state.
  public init(
    rows: [Row] = [], status: String? = nil, failure: String? = nil, isLoading: Bool = false,
    scopeID: UUID? = nil
  ) {
    (self.scopeID, self.rows, self.status, self.failure) = (scopeID, rows, status, failure)
    self.isLoading = isLoading
  }
  static func isRequested(by draft: String) -> Bool { draft.trimmedNonEmpty == "/mcp" }
}
/// Actions for the `/mcp` panel.
public struct McpServersPanelActions {
  /// Observe MCP server status while the panel is open.
  public var watch: (@MainActor () async -> Void)?
  /// Perform a row sign-in or reconnect action.
  public var perform: (@MainActor (McpServersPanelState.Action) -> Void)?
  var openSettings: (@MainActor () -> Void)?
  /// Creates MCP panel actions.
  public init(
    watch: (@MainActor () async -> Void)? = nil,
    perform: (@MainActor (McpServersPanelState.Action) -> Void)? = nil,
    openSettings: (@MainActor () -> Void)? = nil
  ) { (self.watch, self.perform, self.openSettings) = (watch, perform, openSettings) }
}
nonisolated extension OmnigentCoreFFI.RowRole: @retroactive CaseIterable {
  /// All row roles.
  public static let allCases: [Self] = [.user, .assistant, .tool]
  var rawValue: String { pick("user", "assistant", "tool") }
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
  var rawValue: String { pick("image", "file", "audio", "video") }
}
nonisolated extension OmnigentCoreFFI.Attachment: @retroactive Identifiable {}
nonisolated extension OmnigentCoreFFI.Activity {
  init(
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
@dynamicMemberLookup nonisolated public struct Row: Hashable, Sendable, Identifiable {
  var core: OmnigentCoreFFI.Row { record.fields.core }
  /// Stable row identifier.
  public var id: String {
    get { record.fields.core.id }
    set { modify { $0.core.id = newValue } }
  }
  var createdAt: Date? {
    get { record.fields.createdAt }
    set { modify { ($0.createdAt, $0.core.createdAt) = (newValue, newValue?.unixSeconds) } }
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
  public init(_ core: OmnigentCoreFFI.Row) {
    record = Record(Fields(core: core, createdAt: core.createdAt?.unixDate))
  }
  /// Creates a transcript row.
  public init(
    id: String, role: RowRole, text: String = "", isStreaming: Bool = false,
    activity: Activity? = nil, attachments: [Attachment] = [], callId: String? = nil,
    responseId: String? = nil, interrupted: Bool = false, author: String? = nil,
    agent: String? = nil, isEphemeral: Bool = false, isActivityOnly: Bool = false,
    createdAt: Date? = nil, originSessionId: String? = nil, questionReplies: [QuestionReply] = [],
    startupDelivery: StartupDelivery? = nil
  ) {
    record = Record(
      Fields(
        core: OmnigentCoreFFI.Row(
          id: id, role: role, text: text, isStreaming: isStreaming, activity: activity,
          attachments: attachments, callId: callId, responseId: responseId,
          interrupted: interrupted, author: author, agent: agent, createdAt: createdAt?.unixSeconds,
          isEphemeral: isEphemeral, isActivityOnly: isActivityOnly,
          originSessionId: originSessionId, questionReplies: questionReplies,
          startupDelivery: startupDelivery), createdAt: createdAt))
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
nonisolated enum PromptRunState: Hashable, Sendable, CaseIterable {
  case submitted, queued, running
  func title(locale: Locale = .current) -> String {
    String(localized: pick("Submitted", "Queued", "Running"), locale: locale)
  }
  var symbol: String { pick("paperplane.fill", "clock", "play.fill") }
  var color: ThemeColor { pick(.info, .warning, .success) }
}
/// Transcript facts needed by the session status line without observing streamed deltas.
nonisolated public struct TranscriptStatus: Hashable, Sendable {
  var isEmpty: Bool
  var lastInterrupted: Bool
  var activityTitle: String?
  /// Creates transcript status.
  public init(isEmpty: Bool, lastInterrupted: Bool, activityTitle: String?) {
    (self.isEmpty, self.lastInterrupted) = (isEmpty, lastInterrupted)
    self.activityTitle = activityTitle
  }
  init(rows: [Row]) {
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
    public let hasMore: Bool
    public let isLoading: Bool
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
  @MainActor public func applyingHistory(to state: ConversationViewState) -> ConversationViewState {
    guard let history = history?() else { return state }
    var state = state
    (state.hasMoreHistory, state.isLoadingHistory) = (history.hasMore, history.isLoading)
    state.historyReads = history.completedReads
    return state
  }
}
