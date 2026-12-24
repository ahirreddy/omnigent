public import Foundation
public import OmnigentCoreFFI

/// One automation in the Automations list, backed directly by ``Automation``.
nonisolated public struct AutomationRow: Hashable, Sendable, Identifiable {
  /// The core automation record.
  public var automation: Automation
  /// "in 8 mins", or `nil` when paused or unknown.
  public var nextRunText: String?
  /// A write for it is in flight.
  public var isBusy: Bool
  /// Share is offered.
  public var canShare: Bool
  /// Why Share shows disabled, e.g. while the server turns sharing off.
  public var shareDisabledReason: String?

  /// Id.
  public var id: String {
    get { automation.id }
    set { automation.id = newValue }
  }
  /// Name.
  public var name: String {
    get { automation.name }
    set { automation.name = newValue }
  }
  /// The schedule as text ("Weekdays at 8:00 AM"), with any unknown state appended.
  public var scheduleText: String {
    get {
      if case .unknown(let value) = automation.state {
        return "\(automation.scheduleText) \u{00B7} \(value.capitalized)"
      }
      return automation.scheduleText
    }
    set { automation.scheduleText = newValue }
  }
  /// Paused automations do not fire.
  public var isPaused: Bool {
    get { automation.state == .paused }
    set { automation.state = newValue ? .paused : .active }
  }
  /// The latest run's session, to open it.
  public var lastRunSessionID: String? {
    get { automation.lastRunSessionId }
    set { automation.lastRunSessionId = newValue }
  }
  /// Its latest run failed, so the card shows a warning.
  public var lastRunFailed: Bool {
    get { automation.lastRunStatus == "failed" }
    set { automation.lastRunStatus = newValue ? "failed" : nil }
  }
  /// It runs when new items match a trigger: no schedule, next run or Run now.
  public var isTrigger: Bool {
    get { automation.isTrigger }
    set { automation.isTrigger = newValue }
  }
  /// Whose it is, when someone shared it with the caller; every action is then theirs.
  public var sharedBy: String? {
    get { automation.sharedWithMe ? automation.ownerName : nil }
    set {
      automation.sharedWithMe = newValue != nil
      automation.ownerName = newValue ?? ""
    }
  }

  /// The caller only reads it.
  public var isReadOnly: Bool { automation.sharedWithMe }

  /// The line under the name: whose it is, then the schedule and next run, or that a trigger
  /// runs when new items match.
  public var subtitle: String {
    var parts: [String] = []
    if let owner = sharedBy { parts.append("Shared by \(owner)") }
    if isTrigger {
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
    let seconds = Int64(now.timeIntervalSince1970)
    self.automation = automation
    self.nextRunText = automation.nextRunAt.map { formatNextRun(nextRunAt: $0, now: seconds) }
    self.isBusy = isBusy
    self.canShare = canShare
    self.shareDisabledReason = shareDisabledReason
  }

  /// Creates a row from individual fields.
  public init(
    id: String, name: String, scheduleText: String, nextRunText: String? = nil,
    isPaused: Bool = false
  ) {
    self.automation = Automation(
      id: id, name: name, prompt: "", workflowId: nil, workflowDetails: nil, rrule: "",
      scheduleText: scheduleText, agentId: "", timezone: "", continuesSession: false,
      state: isPaused ? .paused : .active, nextRunAt: nil, lastRunAt: nil, lastRunStatus: nil,
      lastRunSessionId: nil, updatedAt: 0, modelOverride: nil, reasoningEffort: nil,
      permissionMode: nil, sessionId: nil, hostId: nil, workspace: nil, baseBranch: nil,
      runsInSandbox: false, projectId: nil, isTrigger: false, mcpServices: [], maxCostUsd: nil,
      sourceSessionId: nil, sharedWithMe: false, ownerName: "", shareable: false)
    self.nextRunText = nextRunText
    self.isBusy = false
    self.canShare = false
    self.shareDisabledReason = nil
  }
}

/// The Automations page filter.
public typealias AutomationsFilter = AutomationFilter

nonisolated extension AutomationFilter {
  /// Every filter choice, in display order.
  public static let allCases: [Self] = [.all, .active, .paused]

  /// The filter itself.
  public var id: Self { self }

  /// Stable string value.
  public var rawValue: String {
    switch self {
    case .all: "all"
    case .active: "active"
    case .paused: "paused"
    }
  }

  /// The label.
  public var title: String {
    switch self {
    case .all: "All"
    case .active: "Active"
    case .paused: "Paused"
    }
  }
}

/// The Automations page order.
public typealias AutomationsSort = AutomationSort

nonisolated extension AutomationSort {
  /// Every sort choice, in display order.
  public static let allCases: [Self] = [.nextRun, .name]

  /// The order itself.
  public var id: Self { self }

  /// Stable string value.
  public var rawValue: String {
    switch self {
    case .nextRun: "nextRun"
    case .name: "name"
    }
  }

  /// The label.
  public var title: String {
    switch self {
    case .nextRun: "Next run"
    case .name: "Name"
    }
  }
}

/// The Automations page.
nonisolated public struct AutomationsViewState: Hashable, Sendable {
  /// The rows for the current filter and search, in the page's order.
  public var rows: [AutomationRow]
  /// Whether the caller has any automation at all.
  public var hasAny: Bool
  /// The first read is in flight.
  public var isLoading: Bool
  /// Why the list could not be read.
  public var loadError: String?
  /// Why the last change failed.
  public var actionError: String?
  /// The integration templates offered; empty when the server can't keep a trigger's session.
  public var templates: [AutomationTemplateCard] = []
  /// What the Templates tab says while the server offers none.
  public var templatesUnavailable =
    "Automation templates are not available on this server. You can still create an automation from scratch."
  /// The Shared with me tab; `nil` where the server doesn't list shared automations.
  public var shared: SharedAutomationsState?

  /// Creates the state.
  public init(
    rows: [AutomationRow], hasAny: Bool, isLoading: Bool = false,
    loadError: String? = nil, actionError: String? = nil
  ) {
    self.rows = rows
    self.hasAny = hasAny
    self.isLoading = isLoading
    self.loadError = loadError
    self.actionError = actionError
  }
}

/// The Shared with me tab: other users' automations, read-only, a page at a time.
nonisolated public struct SharedAutomationsState: Hashable, Sendable {
  /// The rows for the current filter and search.
  public var rows: [AutomationRow] = []
  /// Anything is shared with the caller at all.
  public var hasAny = false
  /// The first page is being read.
  public var isLoading = false
  /// Why the list could not be read.
  public var loadError: String?
  /// More pages remain.
  public var hasMore = false
  /// A further page is being read.
  public var isLoadingMore = false

  /// Creates the state.
  public init() {}
}

/// The Automations page's tabs (the web's `?view=`).
nonisolated public enum AutomationsTab: String, Hashable, Sendable, CaseIterable, Identifiable {
  /// The caller's own automations.
  case yours
  /// Other users' automations shared with the caller.
  case shared
  /// The integration templates.
  case templates

  /// The tab itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .yours: "Your automations"
    case .shared: "Shared with me"
    case .templates: "Templates"
    }
  }
}

/// An integration template card, directly backed by ``TriggerTemplate``.
public typealias AutomationTemplateCard = TriggerTemplate

nonisolated extension TriggerSource {
  /// Stable source identifier (`jira`, `slack`, `github`, `linear`, `pagerduty`).
  public var id: String {
    switch self {
    case .jira: "jira"
    case .slack: "slack"
    case .github: "github"
    case .linear: "linear"
    case .pagerDuty: "pagerduty"
    }
  }

  /// Resolves a source from its stable identifier.
  public init?(id: String) {
    guard let match = triggerSources().first(where: { $0.id == id }) else { return nil }
    self = match
  }

  /// SF Symbol for this source.
  public var systemImage: String {
    switch self {
    case .jira: "ticket"
    case .slack: "number"
    case .github: "smallcircle.filled.circle"
    case .linear: "line.3.horizontal.decrease.circle"
    case .pagerDuty: "bell.badge"
    }
  }
}

nonisolated extension TriggerTemplate {
  /// The source's id (`jira`, `slack`, `github`, `linear`, `pagerduty`).
  public var id: String { source.id }
  /// "Requires a Jira MCP server."
  public var requirement: String { "Requires \(toolsExample)." }
  /// SF Symbol.
  public var systemImage: String { source.systemImage }

  /// Every integration template offered by the core, in display order.
  public static var allCards: [TriggerTemplate] {
    triggerSources().map { triggerTemplate(source: $0) }
  }

  /// The SF Symbol standing in for a source's mark (`jira`, `slack`, `github`, `linear`,
  /// `pagerduty`).
  public static func symbol(forSource source: String) -> String {
    TriggerSource(id: source)?.systemImage ?? "bolt"
  }
}

/// What the Automations page can do. Missing actions hide their controls.
public struct AutomationsActions {
  /// Narrow the list.
  public var filter: (@MainActor (AutomationsFilter, String) -> Void)?
  /// Order the list.
  public var sort: (@MainActor (AutomationsSort) -> Void)?
  /// Open the editor for a new automation.
  public var create: (@MainActor () -> Void)?
  /// Open the editor on an integration template, by its card id.
  public var createTrigger: (@MainActor (String) -> Void)?
  /// Share an automation the caller owns.
  public var share: (@MainActor (String) -> Void)?
  /// Read the Shared with me tab, as it opens.
  public var loadShared: (@MainActor () -> Void)?
  /// Read the next page of shared automations.
  public var loadMoreShared: (@MainActor () -> Void)?
  /// Open an automation's page with its run history.
  public var openDetail: (@MainActor (String) -> Void)?
  /// Open the editor for an automation.
  public var edit: (@MainActor (String) -> Void)?
  /// Pause or resume.
  public var setPaused: (@MainActor (String, Bool) -> Void)?
  /// Copy an automation under a new id ("Clone"); shown where the server clones.
  public var clone: (@MainActor (String) -> Void)?
  /// Run now.
  public var runNow: (@MainActor (String) -> Void)?
  /// Delete.
  public var delete: (@MainActor (String) -> Void)?
  /// Open the latest run's session.
  public var openSession: (@MainActor (String) -> Void)?
  /// Read the list again.
  public var retry: (@MainActor () -> Void)?
  /// Dismiss the last action error.
  public var dismissError: (@MainActor () -> Void)?
  /// Open the guide to automations again.
  public var showIntro: (@MainActor () -> Void)?

  /// Creates actions.
  public init() {}
}

/// The schedule editor's model, directly backed by ``ScheduleModel``.
public typealias ScheduleChoice = ScheduleModel

nonisolated extension SchedulePreset {
  /// Every preset in display order.
  public static let allCases: [Self] = [.hourly, .daily, .weekdays, .weekly, .custom]

  /// The preset itself.
  public var id: Self { self }

  /// The label.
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
  /// Every frequency unit in display order.
  public static let allCases: [Self] = [
    .minutely, .hourly, .daily, .weekly, .monthly, .yearly, .rule,
  ]

  /// The unit itself.
  public var id: Self { self }

  /// The label.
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

  /// Monday = 0, as the schedule editor counts.
  public init?(index: Int) {
    guard Self.ordered.indices.contains(index) else { return nil }
    self = Self.ordered[index]
  }

  /// Monday = 0.
  public var index: Int { Self.ordered.firstIndex(of: self) ?? 0 }
}

nonisolated extension ScheduleEnd {
  /// Ends after `value` runs.
  public static func count(_ value: Int) -> Self { .count(count: UInt32(clamping: value)) }

  /// Ends at `date`.
  public static func until(_ date: Date) -> Self {
    .until(at: Int64(min(max(date.timeIntervalSince1970, -0x1p62), 0x1p62)))
  }

  /// The end date, when ``ScheduleEnd/until(at:)``.
  public var untilDate: Date? {
    if case .until(let seconds) = self { return Date(timeIntervalSince1970: TimeInterval(seconds)) }
    return nil
  }
}

nonisolated extension ScheduleModel {
  /// The picker's preset.
  public typealias Preset = SchedulePreset
  /// A custom schedule's unit.
  public typealias Frequency = ScheduleFrequency
  /// When the schedule ends.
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

  /// The schedule is RRULE text rather than the visual controls' choices.
  public var isRule: Bool { preset == .custom && frequency == .rule }

  /// The schedule repeats every N minutes.
  public var isInterval: Bool { preset == .custom && frequency == .minutely }

  /// The built RFC 5545 rule.
  public var rrule: String { buildScheduleRrule(model: self) }

  /// The rule's plain-language description.
  public var summary: String { describeSchedule(rrule: buildScheduleRrule(model: self)) }

  /// The recurring portion of the rule without `COUNT` or `UNTIL`.
  public var recurringRrule: String { recurringScheduleRrule(model: self) }

  /// Why this schedule cannot be saved under `limits`, or `nil` when valid.
  public func validationProblem(now: Date, allowPastEnd: Bool, limits: ScheduleLimits) -> String? {
    validateSchedule(
      model: self, now: Int64(now.timeIntervalSince1970), allowPastEnd: allowPastEnd, limits: limits
    )
  }

  /// Parses an RFC 5545 RRULE string into a visual or custom model.
  public static func parsed(from rrule: String) -> ScheduleModel? {
    parseScheduleRrule(rrule: rrule)
  }

  /// Moves between visual schedule controls and RRULE text using the core.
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

/// Moves a schedule between the visual controls and RRULE text, from the core.
public struct ScheduleRuleConversion {
  /// A visual schedule's rule without its ending, which the RRULE editor starts from.
  public var text: @MainActor (ScheduleModel) -> String
  /// The visual schedule RRULE text reads as, or `nil` when the controls can't show it.
  public var visual: @MainActor (String) -> ScheduleModel?
  /// The text's plain-language summary, or `nil` when no phrase states it exactly.
  public var summary: @MainActor (String) -> String?

  /// Creates a conversion.
  public init(
    text: @escaping @MainActor (ScheduleModel) -> String,
    visual: @escaping @MainActor (String) -> ScheduleModel?,
    summary: @escaping @MainActor (String) -> String?
  ) {
    self.text = text
    self.visual = visual
    self.summary = summary
  }
}

// MARK: - AutomationTriggerState

/// A trigger's worker settings, directly backed by ``TriggerWorker``.
public typealias AutomationTriggerWorker = TriggerWorker

nonisolated extension TriggerWorker {
  /// Workers start in their own sandboxes.
  public var inSandboxes: Bool {
    get { placement == .managed }
    set { placement = newValue ? .managed : .sameHost }
  }

  /// Their agent; `nil` is the polling session's.
  public var agentID: String? {
    get { agentId }
    set { agentId = newValue }
  }
}

/// A trigger's editable fields, directly backed by ``TriggerSource``, ``TriggerFields`` and
/// ``TriggerWorker``.
nonisolated public struct AutomationTriggerDraft: Hashable, Sendable {
  /// The integration watched.
  public var source: TriggerSource
  /// The core trigger fields (event, scope, conditions, target, instructions, link-back).
  public var fields: TriggerFields {
    didSet { syncConditionIDs() }
  }
  /// Stable editing identities parallel to `fields.conditions`.
  public var conditionIDs: [UUID]
  /// Every match goes to one task session (kept from a saved trigger).
  public var taskSession = false
  /// A saved trigger's workers, or a new trigger's customized worker settings; `nil` follows the
  /// automation.
  public var worker: TriggerWorker?
  /// A new trigger's workers run where the automation does, whatever `worker?.placement` says.
  public var workerFollowsTarget = false

  /// One of the template's event ids.
  public var event: String {
    get { fields.event }
    set { fields.event = newValue }
  }
  /// Project keys, channels or `owner/repo`s, comma-separated.
  public var scope: String {
    get { fields.scope }
    set { fields.scope = newValue }
  }
  /// How the scope matches; `nil` infers it from the values.
  public var scopeOperator: TriggerScopeOperator? {
    get { fields.scopeOperator }
    set { fields.scopeOperator = newValue }
  }
  /// The condition rows.
  public var conditions: [TriggerCondition] {
    get { fields.conditions }
    set { fields.conditions = newValue }
  }
  /// The event's inline value, e.g. a review request's reviewer.
  public var target: String? {
    get { fields.target }
    set { fields.target = newValue }
  }
  /// What each started session does with its item.
  public var instructions: String {
    get { fields.instructions }
    set { fields.instructions = newValue }
  }
  /// Post the session link on the item.
  public var linkBack: Bool {
    get { fields.linkBack }
    set { fields.linkBack = newValue }
  }
  /// The owner set link-back, so switching events keeps it.
  public var linkBackTouched: Bool {
    get { fields.linkBackTouched == true }
    set { fields.linkBackTouched = newValue ? true : nil }
  }

  /// Creates the fields for `source`, starting from ``emptyTriggerFields(source:)`` when `fields`
  /// is omitted.
  public init(source: TriggerSource, fields: TriggerFields? = nil) {
    let resolved = fields ?? emptyTriggerFields(source: source)
    self.source = source
    self.fields = resolved
    self.conditionIDs = resolved.conditions.map { _ in UUID() }
  }

  /// Creates the fields from a saved ``TriggerConfig``.
  public init(_ config: TriggerConfig) {
    self.init(source: config.source, fields: config.fields)
    self.taskSession = config.taskSession
    self.worker = config.worker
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

  /// Switches to `eventID`, letting the core clear fields the new event reads differently.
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
      conditionIDs.append(contentsOf: (conditionIDs.count..<count).map { _ in UUID() })
    } else if conditionIDs.count > count {
      conditionIDs.removeLast(conditionIDs.count - count)
    }
  }
}

/// A source's trigger template paired with its server/host message budget.
nonisolated public struct AutomationTriggerTemplate: Hashable, Sendable {
  /// The core trigger template.
  public var template: TriggerTemplate
  /// The active message and instruction character budget.
  public var budget: TriggerMessageBudget

  /// Events, the default first.
  public var events: [TriggerEvent] { template.events }
  /// The scope's operators, e.g. equals and in.
  public var scopeOperators: [TriggerScopeOperatorChoice] { template.scopeOperators }
  /// Condition fields.
  public var fields: [TriggerConditionField] { template.fields }
  /// Words between the event and the scope, e.g. "in project".
  public var scopeLabel: String { template.scopeLabel }
  /// The scope's placeholder.
  public var scopePlaceholder: String { template.scopePlaceholder }
  /// The instructions' placeholder.
  public var instructionsPlaceholder: String { template.instructionsPlaceholder }
  /// The link-back toggle's label.
  public var linkBackLabel: String { template.linkBackLabel }
  /// The service's name, e.g. "Jira".
  public var serviceName: String { template.serviceName }
  /// What the agent needs where it runs to reach the service, e.g. "a Jira MCP server".
  public var toolsExample: String { template.toolsExample }
  /// The service's SF Symbol.
  public var systemImage: String { template.systemImage }
  /// The longest instructions, in characters.
  public var maxInstructions: Int { Int(budget.instructionsMaxChars) }
  /// What to update for the full instruction budget; `nil` when it applies.
  public var budgetHint: String? { budget.upgradeHint }

  /// Looks up an event by id.
  public func event(_ id: String) -> TriggerEvent? {
    template.events.first { $0.id == id }
  }

  /// Creates a template view from a core template and message budget.
  public init(template: TriggerTemplate, budget: TriggerMessageBudget) {
    self.template = template
    self.budget = budget
  }

  /// Creates a template view for `source` with `budget`.
  public init(source: TriggerSource, budget: TriggerMessageBudget) {
    self.init(template: triggerTemplate(source: source), budget: budget)
  }
}
