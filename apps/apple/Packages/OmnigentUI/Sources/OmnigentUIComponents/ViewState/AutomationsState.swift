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
    var parts = sharedBy.map { ["Shared by \($0)"] } ?? []
    if automation.isTrigger {
      parts.append("Runs when new items match")
    } else {
      parts.append(scheduleText)
      if let next = nextRunText { parts.append("Next run \(next)") }
    }
    return parts.joined(separator: " \u{00B7} ")
  }
  /// Creates a row from a core automation record.
  public init(
    _ automation: Automation, now: Date, isBusy: Bool = false, canShare: Bool = false,
    shareDisabledReason: String? = nil
  ) {
    let seconds = now.unixSeconds
    self.automation = automation
    self.nextRunText = automation.nextRunAt.map { formatNextRun(nextRunAt: $0, now: seconds) }
    (self.isBusy, self.canShare) = (isBusy, canShare)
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
  public var rawValue: String { metadata.raw }
  /// Display label.
  public var title: String { metadata.title }
  private var metadata: (raw: String, title: String) {
    switch self {
    case .all: ("all", "All")
    case .active: ("active", "Active")
    case .paused: ("paused", "Paused")
    }
  }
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
  case yours
  case shared
  case templates
  /// The tab itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .yours: "Your automations"
    case .shared: "Shared with me"
    case .templates: "Templates"
    }
  }
}
nonisolated extension TriggerSource {
  private var metadata: (id: String, symbol: String) {
    switch self {
    case .jira: ("jira", "ticket")
    case .slack: ("slack", "number")
    case .github: ("github", "smallcircle.filled.circle")
    case .linear: ("linear", "line.3.horizontal.decrease.circle")
    case .pagerDuty: ("pagerduty", "bell.badge")
    }
  }
  /// Stable source identifier.
  public var id: String { metadata.id }
  /// SF Symbol for this source.
  public var systemImage: String { metadata.symbol }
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
  /// The preset itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .hourly: "Every hour"
    case .daily: "Every day"
    case .weekdays: "Every weekday"
    case .weekly: "Every week"
    case .custom: "Custom schedule"
    }
  }
}
nonisolated extension ScheduleFrequency {
  /// All frequency units in display order.
  public static let allCases: [Self] = [
    .minutely, .hourly, .daily, .weekly, .monthly, .yearly, .rule,
  ]
  /// The frequency itself.
  public var id: Self { self }
  /// Display title.
  public var title: String {
    switch self {
    case .minutely: "Minutes"
    case .hourly: "Hours"
    case .daily: "Days"
    case .weekly: "Weeks"
    case .monthly: "Months"
    case .yearly: "Years"
    case .rule: "RRULE"
    }
  }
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
  var untilDate: Date? {
    if case .until(let seconds) = self { return seconds.unixDate }
    return nil
  }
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

// MARK: - AutomationTriggerState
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
    self.source = source
    self.fields = resolved
    self.conditionIDs = resolved.conditions.map { _ in UUID() }
  }
  /// Creates trigger fields from a saved ``TriggerConfig``.
  public init(_ config: TriggerConfig) {
    self.init(source: config.source, fields: config.fields)
    taskSession = config.taskSession
    worker = config.worker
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
    next.taskSession = taskSession
    next.worker = worker
    next.workerFollowsTarget = workerFollowsTarget
    return next
  }
  private mutating func syncConditionIDs() {
    let count = fields.conditions.count
    if conditionIDs.count < count {
      conditionIDs += (conditionIDs.count..<count).map { _ in UUID() }
    } else if conditionIDs.count > count {
      conditionIDs.removeLast(conditionIDs.count - count)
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
