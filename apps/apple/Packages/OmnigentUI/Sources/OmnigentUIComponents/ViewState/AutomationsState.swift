public import Foundation
public import OmnigentCoreFFI

/// One automation row in the Automations list, backed by ``Automation``.
@dynamicMemberLookup
nonisolated public struct AutomationRow: Hashable, Sendable, Identifiable, CoreRecordWrapping {
  /// Core automation record.
  public var automation: Automation
  /// Formatted next run text (e.g. `"in 8 mins"`), or `nil`.
  public var nextRunText: String?
  /// Whether a write is in flight.
  public var isBusy: Bool
  /// Whether Share is offered.
  public var canShare: Bool
  /// Reason Share shows disabled, if any.
  public var shareDisabledReason: String?
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, Automation> { \.automation }
  /// Automation id.
  public var id: String {
    get { automation.id }
    set { automation.id = newValue }
  }
  /// Schedule description with any unknown state appended.
  public var scheduleText: String {
    if case .unknown(let value) = automation.state {
      return "\(automation.scheduleText) \u{00B7} \(value.capitalized)"
    }
    return automation.scheduleText
  }
  /// Whether the automation is paused.
  public var isPaused: Bool { automation.state == .paused }
  var lastRunSessionID: String? {
    get { automation.lastRunSessionId }
    set { automation.lastRunSessionId = newValue }
  }
  /// Whether the latest run failed.
  public var lastRunFailed: Bool { automation.lastRunStatus == "failed" }
  /// Owner name when shared with the caller.
  public var sharedBy: String? {
    get { automation.sharedWithMe ? automation.ownerName : nil }
    set {
      automation.sharedWithMe = newValue != nil
      automation.ownerName = newValue ?? ""
    }
  }
  /// Whether the caller has read-only access.
  public var isReadOnly: Bool { automation.sharedWithMe }
  /// Secondary line showing owner, schedule, and next run or trigger description.
  public var subtitle: String {
    let owner = sharedBy.map { "Shared by \($0)" }
    let parts: [String?] =
      automation.isTrigger
      ? [owner, "Runs when new items match"]
      : [owner, scheduleText, nextRunText.map { "Next run \($0)" }]
    return parts.joinedNonNil()
  }
  /// Creates a row from a core automation record.
  public init(
    _ automation: Automation, now: Date, isBusy: Bool = false, canShare: Bool = false,
    shareDisabledReason: String? = nil
  ) {
    (self.automation, self.isBusy, self.canShare) = (automation, isBusy, canShare)
    self.nextRunText = automation.nextRunAt.map {
      formatNextRun(nextRunAt: $0, now: now.unixSeconds)
    }
    self.shareDisabledReason = shareDisabledReason
  }
}
/// Automations list filter.
public typealias AutomationsFilter = AutomationFilter
/// Automations list sort order.
public typealias AutomationsSort = AutomationSort
/// Shared automations paginated tab state.
public typealias SharedAutomationsState = PagedListViewState<AutomationRow>
/// Integration template card backed by ``TriggerTemplate``.
public typealias AutomationTemplateCard = TriggerTemplate
/// Schedule editor model backed by ``ScheduleModel``.
public typealias ScheduleChoice = ScheduleModel
/// Trigger worker settings backed by ``TriggerWorker``.
public typealias AutomationTriggerWorker = TriggerWorker
nonisolated extension AutomationFilter {
  /// All filter choices in display order.
  public static let allCases: [Self] = [.all, .active, .paused]
  /// The filter itself.
  public var id: Self { self }
  /// Stable wire string.
  public var rawValue: String { self == .all ? "all" : self == .active ? "active" : "paused" }
  /// Display label.
  public var title: String { self == .all ? "All" : self == .active ? "Active" : "Paused" }
}
nonisolated extension AutomationSort {
  /// All sort choices in display order.
  public static let allCases: [Self] = [.nextRun, .name]
  /// The sort itself.
  public var id: Self { self }
  /// Stable wire string.
  public var rawValue: String { self == .nextRun ? "nextRun" : "name" }
  /// Display label.
  public var title: String { self == .nextRun ? "Next run" : "Name" }
}
/// Automations page view state.
nonisolated public struct AutomationsViewState: Hashable, Sendable {
  /// Filtered and sorted automation rows.
  public var rows: [AutomationRow]
  /// Whether the caller has any automation at all.
  public var hasAny: Bool
  /// Whether the first load is in flight.
  public var isLoading: Bool
  /// Load failure message.
  public var loadError: String?
  /// Last action failure message.
  public var actionError: String?
  /// Available integration template cards.
  public var templates: [AutomationTemplateCard] = []
  /// Empty-state message when templates are unavailable.
  public var templatesUnavailable =
    "Automation templates are not available on this server. You can still create an automation from scratch."
  /// Shared-with-me tab state; `nil` when unsupported.
  public var shared: SharedAutomationsState?
  /// Creates Automations page state.
  public init(
    rows: [AutomationRow], hasAny: Bool, isLoading: Bool = false,
    loadError: String? = nil, actionError: String? = nil
  ) {
    (self.rows, self.hasAny, self.isLoading) = (rows, hasAny, isLoading)
    (self.loadError, self.actionError) = (loadError, actionError)
  }
}
/// Tabs on the Automations page.
nonisolated public enum AutomationsTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  case yours, shared, templates
  /// The tab itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    self == .yours ? "Your automations" : self == .shared ? "Shared with me" : "Templates"
  }
}
nonisolated extension TriggerSource {
  private static let info: [Self: (id: String, symbol: String)] = [
    .jira: ("jira", "ticket"), .slack: ("slack", "number"),
    .github: ("github", "smallcircle.filled.circle"),
    .linear: ("linear", "line.3.horizontal.decrease.circle"),
    .pagerDuty: ("pagerduty", "bell.badge"),
  ]
  /// Stable source identifier.
  public var id: String { Self.info[self]?.id ?? "jira" }
  /// SF Symbol for this source.
  public var systemImage: String { Self.info[self]?.symbol ?? "bolt" }
  /// Resolves a source from its stable identifier.
  public init?(id: String) {
    guard let match = triggerSources().first(where: { $0.id == id }) else { return nil }
    self = match
  }
}
nonisolated extension TriggerTemplate {
  /// Source identifier.
  public var id: String { source.id }
  /// Requirement line (e.g. `"Requires a Jira MCP server."`).
  public var requirement: String { "Requires \(toolsExample)." }
  /// SF Symbol for this source.
  public var systemImage: String { source.systemImage }
  /// All integration templates offered by the core, in display order.
  public static var allCards: [TriggerTemplate] {
    triggerSources().map { triggerTemplate(source: $0) }
  }
  /// SF Symbol for a source identifier string.
  public static func symbol(forSource source: String) -> String {
    TriggerSource(id: source)?.systemImage ?? "bolt"
  }
}
/// Actions for the Automations page; `nil` hides the corresponding control.
public struct AutomationsActions {
  /// Update filter and search query.
  public var filter: (@MainActor (AutomationsFilter, String) -> Void)?
  /// Update sort order.
  public var sort: (@MainActor (AutomationsSort) -> Void)?
  /// Open the editor for a new automation.
  public var create: (@MainActor () -> Void)?
  /// Open the editor for an integration template by id.
  public var createTrigger: (@MainActor (String) -> Void)?
  /// Share an owned automation by id.
  public var share: (@MainActor (String) -> Void)?
  /// Load the Shared with me tab.
  public var loadShared: (@MainActor () -> Void)?
  /// Load next page of shared automations.
  public var loadMoreShared: (@MainActor () -> Void)?
  /// Open an automation's detail page.
  public var openDetail: (@MainActor (String) -> Void)?
  /// Open the editor for an automation by id.
  public var edit: (@MainActor (String) -> Void)?
  /// Pause or resume an automation.
  public var setPaused: (@MainActor (String, Bool) -> Void)?
  /// Clone an automation by id.
  public var clone: (@MainActor (String) -> Void)?
  /// Trigger an immediate run by id.
  public var runNow: (@MainActor (String) -> Void)?
  /// Delete an automation by id.
  public var delete: (@MainActor (String) -> Void)?
  /// Open the latest run's session.
  public var openSession: (@MainActor (String) -> Void)?
  /// Retry loading automations.
  public var retry: (@MainActor () -> Void)?
  /// Dismiss the last action error.
  public var dismissError: (@MainActor () -> Void)?
  /// Reopen the Automations intro guide.
  public var showIntro: (@MainActor () -> Void)?
  /// Creates empty actions.
  public init() {}
}
nonisolated extension SchedulePreset {
  /// All presets in display order.
  public static let allCases: [Self] = [.hourly, .daily, .weekdays, .weekly, .custom]
  private static let titles: [Self: String] = [
    .hourly: "Every hour", .daily: "Every day", .weekdays: "Every weekday", .weekly: "Every week",
    .custom: "Custom schedule",
  ]
  /// The preset itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { Self.titles[self] ?? "Custom schedule" }
}
nonisolated extension ScheduleFrequency {
  /// All frequency units in display order.
  public static let allCases: [Self] = [
    .minutely, .hourly, .daily, .weekly, .monthly, .yearly, .rule,
  ]
  private static let titles: [Self: String] = [
    .minutely: "Minutes", .hourly: "Hours", .daily: "Days", .weekly: "Weeks", .monthly: "Months",
    .yearly: "Years", .rule: "RRULE",
  ]
  /// The frequency itself.
  public var id: Self { self }
  /// Display title.
  public var title: String { Self.titles[self] ?? "RRULE" }
}
nonisolated extension Weekday {
  /// Monday through Sunday.
  public static let ordered: [Weekday] = [
    .monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday,
  ]
  /// Creates a weekday from a 0-based Monday index.
  public init?(index: Int) {
    guard Self.ordered.indices.contains(index) else { return nil }
    self = Self.ordered[index]
  }
  /// 0-based Monday index.
  public var index: Int { Self.ordered.firstIndex(of: self) ?? 0 }
}
nonisolated extension ScheduleEnd {
  /// Ends after `value` runs.
  public static func count(_ value: Int) -> Self { .count(count: UInt32(clamping: value)) }
  /// Ends at `date`.
  public static func until(_ date: Date) -> Self {
    .until(at: Int64(min(max(date.timeIntervalSince1970, -0x1p62), 0x1p62)))
  }
  var untilDate: Date? { if case .until(let seconds) = self { seconds.unixDate } else { nil } }
}
nonisolated extension ScheduleModel {
  /// Schedule preset alias.
  public typealias Preset = SchedulePreset
  /// Custom frequency unit alias.
  public typealias Frequency = ScheduleFrequency
  /// Schedule ending alias.
  public typealias End = ScheduleEnd
  /// Creates a schedule model; defaults to every day at 9:00 AM.
  public init(
    preset: SchedulePreset = .daily, hour: Int = 9, minute: Int = 0,
    weekdays: [Weekday] = [.monday], frequency: ScheduleFrequency = .daily, interval: Int = 1,
    monthDays: [Int] = [1], month: Int = 1, rule: String = "", end: ScheduleEnd = .never
  ) {
    self.init(
      preset: preset, hour: UInt8(clamping: hour), minute: UInt8(clamping: minute),
      weekdays: weekdays, frequency: frequency, interval: UInt16(clamping: interval),
      monthDays: monthDays.map { UInt16(clamping: $0) }, month: UInt8(clamping: month),
      rule: rule, end: end)
  }
  var isRule: Bool { preset == .custom && frequency == .rule }
  /// Whether the schedule repeats every N minutes.
  public var isInterval: Bool { preset == .custom && frequency == .minutely }
  /// Built RFC 5545 rule.
  public var rrule: String { buildScheduleRrule(model: self) }
  /// Plain-language schedule summary.
  public var summary: String { describeSchedule(rrule: buildScheduleRrule(model: self)) }
  var recurringRrule: String { recurringScheduleRrule(model: self) }
  /// Validation error under `limits`, or `nil` when valid.
  public func validationProblem(now: Date, allowPastEnd: Bool, limits: ScheduleLimits) -> String? {
    validateSchedule(
      model: self, now: now.unixSeconds, allowPastEnd: allowPastEnd, limits: limits)
  }
  /// Parses an RFC 5545 RRULE string into a model.
  public static func parsed(from rrule: String) -> ScheduleModel? {
    parseScheduleRrule(rrule: rrule)
  }
  /// Default conversion between visual controls and RRULE text.
  @MainActor
  public static let defaultRuleConversion = ScheduleRuleConversion(
    text: { $0.recurringRrule },
    visual: { text in
      parseScheduleRrule(rrule: normalizeScheduleRule(rule: text))
        .flatMap { $0.frequency == .rule ? nil : $0 }
    },
    summary: { text in
      let rule = normalizeScheduleRule(rule: text)
      let summary = describeSchedule(rrule: rule)
      return summary == rule ? nil : summary
    })
}
/// Conversions between visual schedule controls and RRULE text.
public struct ScheduleRuleConversion {
  /// Convert a visual schedule into its recurring RRULE text.
  public var text: @MainActor (ScheduleModel) -> String
  /// Parse RRULE text back into a visual schedule, if representable.
  public var visual: @MainActor (String) -> ScheduleModel?
  /// Plain-language summary of RRULE text, if available.
  public var summary: @MainActor (String) -> String?
  /// Creates a schedule rule conversion.
  public init(
    text: @escaping @MainActor (ScheduleModel) -> String,
    visual: @escaping @MainActor (String) -> ScheduleModel?,
    summary: @escaping @MainActor (String) -> String?
  ) { (self.text, self.visual, self.summary) = (text, visual, summary) }
}
nonisolated extension TriggerWorker {
  /// Whether workers run in their own managed sandboxes.
  public var inSandboxes: Bool { placement == .managed }
  /// Worker agent id; `nil` follows the polling session.
  public var agentID: String? {
    get { agentId }
    set { agentId = newValue }
  }
}
/// Editable trigger fields backed by ``TriggerSource``, ``TriggerFields``, and ``TriggerWorker``.
@dynamicMemberLookup
nonisolated public struct AutomationTriggerDraft: Hashable, Sendable, CoreRecordWrapping {
  /// Integration watched.
  public var source: TriggerSource
  /// Core trigger fields.
  public var fields: TriggerFields { didSet { syncConditionIDs() } }
  /// Stable editing identities parallel to `fields.conditions`.
  public var conditionIDs: [UUID]
  /// Whether every match routes into one shared task session.
  public var taskSession = false
  /// Custom worker settings; `nil` follows the automation.
  public var worker: TriggerWorker?
  /// Whether a new trigger's workers track the automation's host/sandbox target.
  public var workerFollowsTarget = false
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, TriggerFields> { \.fields }
  var linkBackTouched: Bool {
    get { fields.linkBackTouched == true }
    set { fields.linkBackTouched = newValue ? true : nil }
  }
  /// Creates trigger fields for `source`.
  public init(source: TriggerSource, fields: TriggerFields? = nil) {
    let resolved = fields ?? emptyTriggerFields(source: source)
    (self.source, self.fields) = (source, resolved)
    conditionIDs = resolved.conditions.map { _ in UUID() }
  }
  /// Creates trigger fields from a saved ``TriggerConfig``.
  public init(_ config: TriggerConfig) {
    self.init(source: config.source, fields: config.fields)
    (taskSession, worker) = (config.taskSession, config.worker)
  }
  /// Appends a condition and returns its stable editing id.
  @discardableResult
  public mutating func appendCondition(_ condition: TriggerCondition) -> UUID {
    let id = UUID()
    conditionIDs.append(id)
    fields.conditions.append(condition)
    return id
  }
  /// Removes the condition identified by `id`.
  public mutating func removeCondition(id: UUID) {
    guard let index = conditionIDs.firstIndex(of: id), fields.conditions.indices.contains(index)
    else { return }
    conditionIDs.remove(at: index)
    fields.conditions.remove(at: index)
  }
  /// Switches to `eventID`, letting the core clear incompatible fields.
  public func switched(toEvent eventID: String) -> Self {
    var next = Self(
      source: source,
      fields: triggerFieldsForEvent(source: source, fields: fields, eventId: eventID))
    (next.taskSession, next.worker) = (taskSession, worker)
    next.workerFollowsTarget = workerFollowsTarget
    return next
  }
  private mutating func syncConditionIDs() {
    let delta = fields.conditions.count - conditionIDs.count
    if delta > 0 {
      conditionIDs += (0..<delta).map { _ in UUID() }
    } else if delta < 0 {
      conditionIDs.removeLast(-delta)
    }
  }
}
/// Trigger template paired with its active message budget.
@dynamicMemberLookup
nonisolated public struct AutomationTriggerTemplate: Hashable, Sendable, CoreRecordWrapping {
  /// Core trigger template.
  public var template: TriggerTemplate
  /// Active message and instruction character budget.
  public var budget: TriggerMessageBudget
  /// Core key path for dynamic member lookup.
  public static var coreKeyPath: WritableKeyPath<Self, TriggerTemplate> { \.template }
  var maxInstructions: Int { Int(budget.instructionsMaxChars) }
  var budgetHint: String? { budget.upgradeHint }
  /// Looks up a trigger event by id.
  public func event(_ id: String) -> TriggerEvent? { template.events.first { $0.id == id } }
  /// Creates a template view from a core template and budget.
  public init(template: TriggerTemplate, budget: TriggerMessageBudget) {
    (self.template, self.budget) = (template, budget)
  }
  /// Creates a template view for `source` with `budget`.
  public init(source: TriggerSource, budget: TriggerMessageBudget) {
    self.init(template: triggerTemplate(source: source), budget: budget)
  }
}
/// Automation detail page view state (settings and run history).
nonisolated public struct AutomationDetailState: Hashable, Sendable {
  /// Automation id.
  public var id: String
  /// Automation name.
  public var name: String
  /// Whether the automation is paused.
  public var isPaused: Bool
  /// Schedule/next-run or trigger description.
  public var scheduleText: String
  /// Prompt or trigger instructions text.
  public var prompt: String
  /// Agent display name.
  public var agent: String
  /// Execution host or sandbox label.
  public var host: String
  /// Section heading for the prompt field.
  public var promptTitle = "Prompt"
  /// Whether this is an integration trigger.
  public var isTrigger = false
  /// Owner name when shared with the caller.
  public var sharedBy: String?
  /// Label for the copied source session, if any.
  public var startsFrom: String?
  /// Source session id to open, if accessible.
  public var startsFromSessionID: String?
  /// Saved launch settings in display order.
  public var configuration: [AutomationConfigField] = []
  /// Note displayed under launch settings.
  public var configurationNote: String?
  /// Whether Share is offered.
  public var canShare = false
  /// Reason Share shows disabled, if any.
  public var shareDisabledReason: String?
  /// Whether a write is in flight.
  public var isBusy = false
  /// Run history rows, newest first.
  public var runs: [AutomationRunRow] = []
  /// Whether runs are initially loading.
  public var isLoadingRuns = false
  /// Runs load failure message.
  public var runsError: String?
  /// Last action failure message.
  public var actionError: String?
  /// Whether the caller has read-only access.
  public var isReadOnly: Bool { sharedBy != nil }
  var showsSessionCostNote: Bool { runs.contains { $0.sessionCost != nil } }
  /// Creates automation detail state.
  public init(
    id: String, name: String, isPaused: Bool, scheduleText: String, prompt: String,
    agent: String, host: String
  ) {
    (self.id, self.name, self.isPaused, self.scheduleText) = (id, name, isPaused, scheduleText)
    (self.prompt, self.agent, self.host) = (prompt, agent, host)
    configuration = [
      AutomationConfigField(label: "Agent", value: agent),
      AutomationConfigField(label: "Host", value: host),
    ]
  }
}
/// One saved launch setting label/value pair.
nonisolated public struct AutomationConfigField: Hashable, Sendable, Identifiable {
  /// Setting label.
  public var label: String
  /// Setting value.
  public var value: String
  /// Stable identifier.
  public var id: String { label }
  /// Creates a configuration field.
  public init(label: String, value: String) { (self.label, self.value) = (label, value) }
}
/// One PR created or worked on by an automation run.
nonisolated public struct AutomationRunPullRequest: Hashable, Sendable, Identifiable {
  /// PR page URL.
  public var url: URL
  /// Formatted PR number (e.g. `"#212"`).
  public var number: String
  /// PR title or repository fallback.
  public var title: String
  /// Status label.
  public var status: String
  /// Repository (`owner/repo`).
  public var repository: String
  /// Origin description.
  public var origin: String
  /// Stable identifier.
  public var id: URL { url }
  /// Creates a run pull request item.
  public init(
    url: URL, number: String, title: String, status: String, repository: String, origin: String
  ) {
    (self.url, self.number, self.title, self.status) = (url, number, title, status)
    (self.repository, self.origin) = (repository, origin)
  }
}
/// One run row in an automation's history.
nonisolated public struct AutomationRunRow: Hashable, Sendable, Identifiable {
  /// Status icon variant for a run.
  public enum Indicator: Hashable, Sendable {
    case failed, skipped, inFlight, sessionRunning, unread, completed, queued
  }
  /// Run id.
  public var id: String
  /// Status icon variant.
  public var indicator: Indicator
  /// Formatted fire timestamp.
  public var timestamp: String
  /// Formatted run duration.
  public var duration: String?
  /// In-flight status label.
  public var statusLabel: String?
  /// Stage where the run stopped.
  public var failureStage: String?
  /// Human-readable failure reason.
  public var failureReason: String?
  /// Server error detail.
  public var errorDetail: String?
  /// Formatted session cost string.
  public var sessionCost: String?
  /// Whether the run's session awaits user approval.
  public var needsApproval = false
  /// Summary line for run PRs.
  public var pullRequestSummary: String?
  /// PRs created or worked on by this run.
  public var pullRequests: [AutomationRunPullRequest] = []
  /// Session id for opening the run.
  public var sessionID: String?
  /// Latest plan status text written by the agent.
  public var statusText: AutomationRunStatusText?
  /// Plan tasks, control, and graph for this run.
  public var tasks: WorkflowRunRowState?
  /// Whether this newly started run is highlighted.
  public var isHighlighted = false
  /// Creates an automation run row.
  public init(id: String, indicator: Indicator, timestamp: String) {
    (self.id, self.indicator, self.timestamp) = (id, indicator, timestamp)
  }
}
/// Latest status text written by a run's agent.
public typealias AutomationRunStatusText = OmnigentCoreFFI.RunStatusText
nonisolated extension RunStatusText {
  /// Whether a failed task wrote this status line.
  public var isFailure: Bool { status == .failed }
  /// Creates a status text line.
  public init(label: String, text: String, isFailure: Bool) {
    self.init(status: isFailure ? .failed : .done, label: label, text: text)
  }
}
/// Actions for an automation detail page; `nil` hides the corresponding control.
public struct AutomationDetailActions {
  /// Return to the Automations list.
  public var back: (@MainActor () -> Void)?
  /// Open the automation editor.
  public var edit: (@MainActor () -> Void)?
  /// Delete this automation.
  public var delete: (@MainActor () -> Void)?
  /// Trigger an immediate run.
  public var runNow: (@MainActor () -> Void)?
  /// Pause or resume this automation.
  public var setPaused: (@MainActor (Bool) -> Void)?
  /// Open the share sheet.
  public var share: (@MainActor () -> Void)?
  /// Open a run's session by id.
  public var openSession: (@MainActor (String) -> Void)?
  /// Open a run's PR URL.
  public var openPullRequest: (@MainActor (URL) -> Void)?
  /// Actions for run tasks, plan controls, and graphs.
  public var runTasks = WorkflowDetailActions()
  /// Retry loading runs.
  public var retry: (@MainActor () -> Void)?
  /// Dismiss the last action error.
  public var dismissError: (@MainActor () -> Void)?
  /// Creates empty actions.
  public init() {}
}
/// Editable fields for the automation editor; empty ids represent none.
nonisolated public struct AutomationDraftState: Hashable, Sendable {
  /// Automation name.
  public var name: String
  /// Prompt or additional instructions.
  public var prompt: String
  /// Selected agent id.
  public var agentID: String
  /// Editable schedule; `nil` preserves ``keptRule``.
  public var schedule: ScheduleChoice?
  /// Description of an uneditable schedule rule kept as-is.
  public var keptRule: String?
  /// Whether runs continue in one session.
  public var continuesSession: Bool
  /// Pinned host id.
  public var hostID = ""
  /// Pinned working directory on the host.
  public var workspace = ""
  /// Base branch for random worktrees; `nil` runs directly in the folder.
  public var baseBranch: String?
  /// Whether each run starts in a fresh sandbox.
  public var runsInSandbox = false
  /// Project id to file sessions into.
  public var projectID = ""
  /// Project name resolved or created on save.
  public var projectName: String?
  /// Model override id.
  public var model = ""
  /// Reasoning effort override.
  public var effort = ""
  /// Permission mode override.
  public var permissionMode = ""
  /// Reset a continuing automation to a new session on next run.
  public var startNewSession = false
  /// Integration trigger form fields, when editing a trigger.
  public var trigger: AutomationTriggerDraft?
  /// Preserved template wrapper around an older trigger's instructions.
  public var systemPrompt: String?
  /// Whether this draft represents an integration trigger.
  public var isTrigger = false
  /// Per-run USD cost limit text.
  public var maxCost = ""
  /// IANA timezone identifier.
  public var timezone = TimeZone.current.identifier
  /// Selected MCP service ids.
  public var mcpServices: [String] = []
  /// Source session id when creating from an existing session.
  public var sourceSessionID: String?
  /// Source session title for display.
  public var sourceSessionTitle: String?
  /// Selected saved workflow option.
  public var workflow: AutomationOption?
  /// Whether the workflow choice is locked.
  public var workflowLocked = false
  /// Workflow id whose saved additional instructions are retained.
  public var workflowDetailsID: String?
  /// Creates automation editor draft fields.
  public init(
    name: String = "", prompt: String = "", agentID: String = "",
    schedule: ScheduleChoice? = ScheduleChoice(), keptRule: String? = nil,
    continuesSession: Bool = false
  ) {
    (self.name, self.prompt, self.agentID, self.schedule) = (name, prompt, agentID, schedule)
    (self.keptRule, self.continuesSession) = (keptRule, continuesSession)
  }
  var canSave: Bool {
    name.trimmedNonEmpty != nil
      && (trigger != nil || sourceSessionID != nil || workflow != nil
        || prompt.trimmedNonEmpty != nil)
      && !agentID.isEmpty
  }
  /// Whether the instructions editor is shown.
  public var showsInstructions: Bool { workflow == nil || workflow?.id == workflowDetailsID }
}
/// Picker option (agent, host, project, model, or mode) in the automation editor.
nonisolated public struct AutomationOption: Hashable, Sendable, Identifiable {
  /// Saved option identifier.
  public var id: String
  /// Display name.
  public var name: String
  /// Creates a picker option.
  public init(id: String, name: String) { (self.id, self.name) = (id, name) }
}
/// MCP service option in the automation editor.
nonisolated public struct AutomationMcpOption: Hashable, Sendable, Identifiable {
  /// Service id.
  public var id: String
  /// Display title.
  public var title: String
  /// Whether the caller's account is connected.
  public var isConnected: Bool
  /// Creates an MCP service option.
  public init(id: String, title: String, isConnected: Bool) {
    (self.id, self.title, self.isConnected) = (id, title, isConnected)
  }
}
/// Harness-specific model, effort, and permission choices for the automation editor.
nonisolated public struct AutomationOverrideOptions: Hashable, Sendable {
  /// Available models.
  public var models: [AutomationOption]
  /// Available reasoning efforts.
  public var efforts: [AutomationOption]
  /// Available permission modes.
  public var permissionModes: [AutomationOption]
  /// Whether the harness accepts a model override.
  public var takesModel = true
  /// Explanation shown when no models are listed.
  public var catalogMessage: String?
  /// Creates harness override options.
  public init(
    models: [AutomationOption], efforts: [AutomationOption], permissionModes: [AutomationOption]
  ) { (self.models, self.efforts, self.permissionModes) = (models, efforts, permissionModes) }
}
/// Context and live validation state for the automation editor.
public struct AutomationEditorContext {
  /// Available agents.
  public var agents: [AutomationOption]
  /// Whether the server supports continuing sessions.
  public var supportsSessionModes: Bool
  /// Formats a schedule choice as human-readable text.
  public var describe: @MainActor (ScheduleChoice) -> String
  /// Whether editing an existing automation.
  public var isEditing: Bool
  /// Whether a save is in flight.
  public var isSaving: Bool
  /// Save or catalog load error message.
  public var error: String?
  /// Available hosts to pin.
  public var hosts: [AutomationOption] = []
  /// New-sandbox picker label, or `nil` when unsupported.
  public var sandboxLabel: String?
  /// Provider-supplied sandbox notice text.
  public var sandboxNotice: String?
  /// Git repository check result for Random worktree.
  public var worktreeCheck = AutomationWorktreeCheck.unavailable
  /// Worker harness options for trigger matches.
  public var workerOptions: AutomationOverrideOptions?
  /// Default worker settings for new triggers.
  public var workerDefaults: AutomationTriggerWorker?
  /// Whether unset worker permission mode inherits the polling session's mode.
  public var workerInheritsPolling = false
  /// Whether the server applies requested worker permission modes.
  public var workerModesApply = false
  /// Host directory browser callback; `nil` hides Browse.
  public var browseWorkspace:
    (@MainActor (String?) async -> Result<FolderListing, FolderBrowseError>)?
  /// Whether the server supports project filing.
  public var supportsProjects = false
  /// Available projects for filing sessions.
  public var projects: [AutomationOption] = []
  /// Harness override options for the selected agent.
  public var overrides: AutomationOverrideOptions?
  /// Whether the server supports custom schedules and run-count endings.
  public var anchoredScheduling = false
  /// Visual/RRULE schedule conversion callbacks.
  public var ruleConversion: ScheduleRuleConversion?
  /// Allowed interval minute range.
  public var minuteRange: ClosedRange<Int> = 60...21_960
  /// Whether custom schedules offer sub-hour minute intervals.
  public var offersMinutes = false
  /// Schedule validation error message.
  public var scheduleProblem: String?
  /// Blocking validation message preventing Save.
  public var blocker: String?
  /// Whether the edited automation has a continuing session to reset.
  public var hasContinuingSession = false
  /// Notice shown when changing the agent on an existing automation.
  public var agentNote: String?
  /// Active trigger template and budget.
  public var trigger: AutomationTriggerTemplate?
  /// Rendered trigger prompt; empty until complete.
  public var triggerPrompt = ""
  /// Cost limit validation error message.
  public var costLimitProblem: String?
  /// Available MCP services.
  public var mcpServices: [AutomationMcpOption] = []
  /// MCP selection validation error message.
  public var mcpProblem: String?
  /// Trigger's matching MCP catalog service.
  public var triggerMcp: AutomationMcpOption?
  /// Switch the active trigger event by id.
  public var switchTriggerEvent: (@MainActor (String) -> Void)?
  /// Whether a saved trigger's schedule is unsupported for its target.
  public var triggerScheduleUnsupported = false
  /// Replace an unsupported trigger schedule with a supported one.
  public var useSupportedTriggerSchedule: (@MainActor () -> Void)?
  /// Available integration trigger types for a new automation.
  public var triggerTypes: [AutomationOption] = []
  /// Switch between an integration trigger id and schedule (`nil`).
  public var switchTriggerType: (@MainActor (String?) -> Void)?
  /// Saved workflows available to pick.
  public var workflows: [AutomationOption] = []
  /// Whether the server offers saved workflows.
  public var offersWorkflows = false
  /// Whether scheduled runs must start new sessions for the workflow.
  public var workflowNeedsNewSessions = false
  /// Whether trigger matches must start new workers for the workflow.
  public var workflowNeedsNewWorkers = false
  /// Creates automation editor context.
  public init(
    agents: [AutomationOption], supportsSessionModes: Bool,
    describe: @escaping @MainActor (ScheduleChoice) -> String = { $0.summary },
    isEditing: Bool = false, isSaving: Bool = false, error: String? = nil
  ) {
    (self.agents, self.supportsSessionModes, self.error) = (agents, supportsSessionModes, error)
    (self.describe, self.isEditing, self.isSaving) = (describe, isEditing, isSaving)
  }
}
/// Git repository verification state for the pinned workspace directory.
nonisolated public enum AutomationWorktreeCheck: Hashable, Sendable {
  case repository, notRepository, hostOffline, checking, unavailable
  /// Explanation shown when Random worktree cannot be enabled.
  public var status: String {
    switch self {
    case .repository, .notRepository: "The selected directory is not a Git repository."
    case .hostOffline: "Connect your host to verify this directory."
    case .checking: "Checking whether this directory is a Git repository."
    case .unavailable: "Repository verification is unavailable."
    }
  }
}
