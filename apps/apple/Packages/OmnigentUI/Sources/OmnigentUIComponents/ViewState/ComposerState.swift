public import Foundation
public import OmnigentCoreFFI
public import UniformTypeIdentifiers

// swiftlint:disable discouraged_optional_boolean
typealias ComposerShellHint = OmnigentCoreFFI.ShellInput
nonisolated extension ShellInput { var text: String { refusal ?? "Shell command" } }
/// Whether the composer can send, or the core reason it cannot.
nonisolated public enum ComposerAvailability: Hashable, Sendable {
  case available
  case unavailable(reason: String)
  /// Unavailability reason, if unavailable.
  public var reason: String? { if case .unavailable(let reason) = self { reason } else { nil } }
}
/// Delivery state of the last send attempt.
nonisolated public enum DeliveryState: Hashable, Sendable {
  case idle, sending
  case uncertain(message: String)
  case failed(message: String)
}
/// Upload state of one draft attachment.
nonisolated public enum DraftAttachmentState: Hashable, Sendable {
  case ready, uploaded
  case uploading(progress: Double?)
  case failed(message: String)
  case uncertain(message: String)
  var failureMessage: String? {
    switch self {
    case .failed(let message), .uncertain(let message): message
    default: nil
    }
  }
}
/// One attachment staged in the composer draft.
nonisolated public struct DraftAttachment: Hashable, Sendable, Identifiable {
  /// Stable draft id.
  public var id: String
  var (title, kind, byteCount, state): (String, AttachmentKind, Int64?, DraftAttachmentState)
  /// Creates a draft attachment.
  public init(id: String, title: String, kind: AttachmentKind, byteCount: Int64? = nil, state: DraftAttachmentState = .ready) {
    (self.id, self.title, self.kind, self.byteCount, self.state) = (id, title, kind, byteCount, state)
  }
}
/// One harness the session could switch to.
nonisolated public struct HarnessChoice: Hashable, Sendable, Identifiable {
  /// Agent id.
  public var id: String
  /// Display name of the harness or agent.
  public var name: String
  var (harness, builtin): (String?, Bool?)
  /// Reason this choice cannot currently be started, if any.
  public var unavailableReason: String?
  /// Creates a harness choice.
  public init(id: String, name: String, harness: String? = nil, builtin: Bool? = nil, unavailableReason: String? = nil) {
    (self.id, self.name, self.harness, self.builtin, self.unavailableReason) = (id, name, harness, builtin, unavailableReason)
  }
}
/// Composer view state (draft text itself is owned by the host binding).
nonisolated public struct ComposerViewState: Hashable, Sendable {
  var (availability, delivery, isRunning, isStopping, attachments, acceptsAttachments): (ComposerAvailability, DeliveryState, Bool, Bool, [DraftAttachment], Bool)
  /// Harness, model, and effort picker state.
  public var configuration: ComposerConfiguration?
  /// Input placeholder text.
  public var placeholder: String
  var (hosts, approvalModes): (ComposerHosts?, ApprovalModes?)
  /// Context tray above the composer card.
  public var tray: ComposerTray?
  /// Commands and skills for the `/` menu.
  public var slashCommands: [SlashCommand]
  /// Workspace paths for the `@` menu.
  public var mentionCandidates: [String]
  var queue: [QueuedMessage]
  /// User prompt associated with the running turn.
  public var activePrompt: String?
  /// Inputs tracked by the native harness queue.
  public var harnessQueue: [HarnessQueuedPrompt] = []
  /// Scope describing which inputs a native start action can advance.
  public var harnessQueueScope: String?
  /// Whether starting a harness queue item awaits confirmation.
  public var startingHarnessQueue = false
  var purpose: ComposerPurpose
  var isEditable: Bool { purpose == .start || availability.reason == nil }
  /// Whether Return inserts a newline and Command-Return sends.
  public var submitWithCommandReturn: Bool
  /// Whether sending is permitted with an empty draft.
  public var sendsWithoutText = false
  var (context, canSteer): (ExecutionContext?, Bool)
  /// Whether the busy harness accepts queued follow-ups.
  public var canQueueWhileRunning = true
  /// Whether mid-turn sends prefer steering over queueing.
  public var prefersSteer = true
  /// Whether the session is permanently read-only, archived, or closed.
  public var isReadOnly = false
  /// Whether failed unsent messages wait to be restored.
  public var offersUnsentMessage = false
  /// Output banner from a local slash command.
  public var commandNotice: String?
  var shellHint: ShellInput?
  /// `/mcp` panel state when active.
  public var mcpPanel: McpServersPanelState?
  /// Active `/btw` quick answer overlay.
  public var quickAnswer: ComposerQuickAnswer?
  /// Warning shown when `/` skill discovery is incomplete.
  public var slashCommandsNote: String?
  /// Warning shown when `@` workspace search failed.
  public var mentionsNote: String?
  /// Counter bumped by `/permissions` to open the approval picker.
  public var approvalPickerRequest = 0
  var modelPickerRequest = 0
  /// Tagged workspace path chips sent with the next message.
  public var mentions: [String] = []
  /// Attached local review comment chips.
  public var reviewComments: [ComposerReviewComment] = []
  /// Quoted transcript blocks attached to the draft.
  public var quotes: [ReplyQuote] = []
  /// Pending Browser design tool requests.
  public var designRequests: [DesignRequestRow] = []
  /// Live connection notice when the stream is not live.
  public var connection: ComposerConnectionNotice?
  /// Temporary placeholder while the user must act elsewhere first.
  public var statusPlaceholder: String?
  /// Liveness notice shown under the composer.
  public var liveness: SessionLivenessNotice?
  /// Whether edit-and-resend asks to confirm replacing the current draft.
  public var asksToReplaceDraft = false
  /// Counter bumped whenever a sent message loads for editing.
  public var editLoads = 0
  /// Creates composer view state.
  public init(
    availability: ComposerAvailability = .available, delivery: DeliveryState = .idle, isRunning: Bool = false, isStopping: Bool = false,
    attachments: [DraftAttachment] = [], acceptsAttachments: Bool = true, configuration: ComposerConfiguration? = nil,
    placeholder: String = "Send a message\u{2026}", hosts: ComposerHosts? = nil, approvalModes: ApprovalModes? = nil, tray: ComposerTray? = nil,
    slashCommands: [SlashCommand] = [], mentionCandidates: [String] = [], queue: [QueuedMessage] = [], purpose: ComposerPurpose = .session,
    submitWithCommandReturn: Bool = false, context: ExecutionContext? = nil, canSteer: Bool = false
  ) {
    (self.availability, self.delivery, self.isRunning, self.isStopping, self.attachments) = (availability, delivery, isRunning, isStopping, attachments)
    (self.acceptsAttachments, self.configuration, self.placeholder, self.hosts, self.approvalModes) = (acceptsAttachments, configuration, placeholder, hosts, approvalModes)
    (self.tray, self.slashCommands, self.mentionCandidates, self.queue, self.purpose) = (tray, slashCommands, mentionCandidates, queue, purpose)
    (self.submitWithCommandReturn, self.context, self.canSteer) = (submitWithCommandReturn, context, canSteer)
  }
  func withShellHint(_ hint: ShellInput?) -> Self {
    var copy = self
    copy.shellHint = hint
    return copy
  }
}
/// Primary composer actions.
public struct ComposerActions {
  /// Send the current draft and attachments.
  public var send: @MainActor () -> Void
  /// Stop the running turn.
  public var interrupt: (@MainActor () -> Void)?
  /// Stage new attachment inputs.
  public var addAttachments: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  var (removeAttachment, retryAttachment): ((@MainActor (DraftAttachment) -> Void)?, (@MainActor (DraftAttachment) -> Void)?)
  var (selectModel, selectEffort, selectAgent): ((@MainActor (String?) -> Void)?, (@MainActor (String?) -> Void)?, (@MainActor (String) -> Void)?)
  var acknowledgeUncertainDelivery: (@MainActor () -> Void)?
  /// Dismiss a failed delivery banner.
  public var dismissDeliveryError: (@MainActor () -> Void)?
  /// Secondary composer actions (host, approvals, queue, mentions, tools).
  public var extras: ComposerExtraActions
  /// Creates composer actions.
  public init(
    send: @escaping @MainActor () -> Void, interrupt: (@MainActor () -> Void)? = nil, addAttachments: (@MainActor ([ComposerAttachmentInput]) -> Void)? = nil,
    removeAttachment: (@MainActor (DraftAttachment) -> Void)? = nil, retryAttachment: (@MainActor (DraftAttachment) -> Void)? = nil,
    selectModel: (@MainActor (String?) -> Void)? = nil, selectEffort: (@MainActor (String?) -> Void)? = nil, selectAgent: (@MainActor (String) -> Void)? = nil,
    acknowledgeUncertainDelivery: (@MainActor () -> Void)? = nil, dismissDeliveryError: (@MainActor () -> Void)? = nil, extras: ComposerExtraActions = ComposerExtraActions()
  ) {
    (self.send, self.interrupt, self.addAttachments, self.removeAttachment, self.retryAttachment) = (send, interrupt, addAttachments, removeAttachment, retryAttachment)
    (self.selectModel, self.selectEffort, self.selectAgent, self.acknowledgeUncertainDelivery) = (selectModel, selectEffort, selectAgent, acknowledgeUncertainDelivery)
    (self.dismissDeliveryError, self.extras) = (dismissDeliveryError, extras)
  }
}
// swiftlint:enable discouraged_optional_boolean
/// UserDefaults keys for composer preferences.
public enum ComposerPreferences {
  /// Key for "Submit with ⌘ + Enter".
  public static let submitWithCommandReturnKey = "composer.submitWithCommandReturn"
  /// Key for "Always steer".
  public static let alwaysSteerKey = "omnigent:always-steer"
}
/// Section grouping for the new-session agent picker.
nonisolated public enum AgentPickerGroup: Hashable, Sendable { case harness, otherHarness, agent, custom }
/// Smart Routing toggle state in the model picker.
nonisolated public enum SmartRoutingState: Hashable, Sendable { case unavailable, disabled, enabled }
/// Agent, model, and reasoning effort picker state for the composer.
nonisolated public struct ComposerConfiguration: Hashable, Sendable {
  /// Current harness identifier.
  public var harness: String?
  var agentName: String?
  /// Switchable harness choices.
  public var harnessChoices: [HarnessChoice]
  var selectedAgentId: String?
  /// Picker rows for the selected agent.
  public var modelOptions: [ModelOption]
  /// Selected model id; `nil` is agent default.
  public var selectedModelId: String?
  /// Base or terminal-reported running model.
  public var baseModel: String?
  /// Whether the session names its running model from terminal reports.
  public var usesModelReport = false
  /// Selected reasoning effort; `nil` is model default.
  public var selectedEffort: String?
  /// Terminal-observed reasoning effort, if reported.
  public var reportedEffort: ReportedValue?
  /// Whether a configuration change is applying.
  public var isApplying: Bool
  /// Model catalog load error message.
  public var errorMessage: String?
  /// Picker groups keyed by agent id.
  public var agentGroups: [String: AgentPickerGroup] = [:]
  /// Smart Routing toggle state.
  public var smartRouting = SmartRoutingState.unavailable
  /// Reason configuration changes are temporarily blocked, if any.
  public var busyReason: String?
  var acceptsChanges: Bool { !isApplying && busyReason == nil }
  static let smartRoutingTitle = "Smart Routing"
  var isSmartRoutingOn: Bool { smartRouting == .enabled }
  var pickedModelId: String? { (isSmartRoutingOn || (usesModelReport && selectedModelId == nil)) ? Self.noSelection : selectedModelId }
  var pickedEffort: String? { isSmartRoutingOn ? Self.noSelection : observedSelection }
  private var observedSelection: String? {
    reportedEffort == .harnessDefault ? nil : reportedEffort == .notReported ? Self.noSelection : reportedEffort?.reportedValue ?? selectedEffort
  }
  private static let noSelection = "\u{0}smart-routing"
  /// Creates composer configuration state.
  public init(
    harness: String? = nil, agentName: String? = nil, harnessChoices: [HarnessChoice] = [], selectedAgentId: String? = nil,
    modelOptions: [ModelOption] = [], selectedModelId: String? = nil, baseModel: String? = nil, selectedEffort: String? = nil,
    isApplying: Bool = false, errorMessage: String? = nil
  ) {
    (self.harness, self.agentName, self.harnessChoices, self.selectedAgentId, self.modelOptions) = (harness, agentName, harnessChoices, selectedAgentId, modelOptions)
    (self.selectedModelId, self.baseModel, self.selectedEffort, self.isApplying, self.errorMessage) = (selectedModelId, baseModel, selectedEffort, isApplying, errorMessage)
  }
  var selectedAgent: HarnessChoice? { selectedAgentId.flatMap { id in harnessChoices.first { $0.id == id } } }
  var agentTitle: String {
    (agentName ?? selectedAgent?.name).map { HarnessAppearance.agentName($0, harness: harness) } ?? HarnessAppearance(harness: harness).label
  }
  var visibleModels: [ModelOption] { modelOptions.filter { !$0.hidden } }
  var selectedModel: ModelOption? { selectedModelId.flatMap { id in modelOptions.first { $0.id == id } } }
  var defaultModel: ModelOption? { modelOptions.first(where: \.isDefault) }
  var resolvedDefaultModelName: String? {
    defaultModel?.label ?? (!usesModelReport ? baseModel?.nilIfEmpty : nil).map { base in modelOptions.first { $0.id == base || $0.model == base }?.label ?? base }
  }
  var defaultModelTitle: String { resolvedDefaultModelName.map { "Default (\($0))" } ?? "Agent default" }
  var modelTitle: String {
    if usesModelReport, let reported = baseModel {
      let label = selectedModel?.label ?? reported
      return isSmartRoutingOn ? "\(label) · \(Self.smartRoutingTitle)" : label
    }
    if isSmartRoutingOn { return Self.smartRoutingTitle }
    if usesModelReport { return "Model not reported" }
    return selectedModel?.label ?? selectedModelId ?? resolvedDefaultModelName ?? "Agent default"
  }
  var nextModelID: String? { Self.nextCyclic(visibleModels.map(\.id), after: effectiveModel?.id) }
  var nextEffort: String? { Self.nextCyclic(efforts, after: observedSelection ?? defaultEffort) }
  private static func nextCyclic(_ items: [String], after current: String?) -> String? {
    items.count > 1 ? items[current.flatMap(items.firstIndex(of:)).map { ($0 + 1) % items.count } ?? 0] : nil
  }
  var isModelInherited: Bool { selectedModelId == nil && !isSmartRoutingOn }
  var effectiveModel: ModelOption? { selectedModel ?? (usesModelReport ? nil : defaultModel) }
  var efforts: [String] { effectiveModel?.supportedReasoningEfforts ?? [] }
  var defaultEffort: String? { effectiveModel?.defaultReasoningEffort }
  var defaultEffortTitle: String { defaultEffort.map { "Default (\(Self.effortLabel($0)))" } ?? "Agent default" }
  /// Chip label for the active effort, or `nil` when none applies.
  public var effortTitle: String? {
    if reportedEffort == .harnessDefault { return defaultEffortTitle }
    if reportedEffort == .notReported { return "Effort not reported" }
    if let effort = reportedEffort?.reportedValue { return Self.effortLabel(effort) }
    guard !isSmartRoutingOn, let effort = selectedEffort ?? (efforts.isEmpty ? nil : defaultEffort) else { return nil }
    return usesModelReport ? "\(Self.effortLabel(effort)) (configured)" : Self.effortLabel(effort)
  }
  var title: String { [agentTitle, modelTitle, effortTitle].joinedNonNil() }
  func canSelect(model: String?) -> Bool { model.map { id in visibleModels.contains { $0.id == id } } ?? true }
  /// Current effort kept after switching to `model`, or `nil` to reset to default.
  public func effortKept(selecting model: String?) -> String? {
    guard let effort = selectedEffort else { return nil }
    let list = (model.flatMap { id in modelOptions.first { $0.id == id } } ?? defaultModel)?.supportedReasoningEfforts ?? []
    return list.isEmpty || list.contains(effort) ? effort : nil
  }
  var validated: Self {
    var copy = self
    if !canSelect(model: selectedModelId) { copy.selectedModelId = nil }
    if let effort = copy.selectedEffort, !copy.efforts.isEmpty, !copy.efforts.contains(effort) { copy.selectedEffort = nil }
    return copy
  }
  static func effortLabel(_ effort: String) -> String {
    ["xhigh", "x-high", "extra_high"].contains(effort.lowercased()) ? "xHigh" : effort.sentenceCased
  }
}
/// Immediate action performed when the user submits the composer.
nonisolated public enum ComposerSendIntent: Hashable, Sendable {
  case send, steer, queue
  var label: String? { self == .send ? nil : self == .steer ? "Send now \u{00B7} steer" : "Queued \u{00B7} after this turn" }
  static func resolve(isRunning: Bool, canSteer: Bool, hasQueue: Bool, canQueue: Bool, prefersSteer: Bool = true) -> Self {
    guard canQueue else { return isRunning && canSteer ? .steer : .send }
    return hasQueue ? .queue : !isRunning ? .send : canSteer && prefersSteer ? .steer : .queue
  }
  func alternative(canSteer: Bool, canQueue: Bool) -> Self? {
    self == .steer ? (canQueue ? .queue : nil) : self == .queue && canSteer ? .steer : nil
  }
}
/// User-supplied attachment input staged by the host.
nonisolated public enum ComposerAttachmentInput: Hashable, Sendable {
  case file(url: URL)
  case data(Data, suggestedName: String, contentType: UTType)
  /// Display filename used if reading fails.
  public var suggestedName: String {
    switch self {
    case .file(let url): url.lastPathComponent
    case .data(_, let name, _): name
    }
  }
  /// Read file payload passed to the attachment policy.
  public struct Contents {
    /// Original filename.
    public let name: String
    /// MIME type, when known.
    public let mediaType: String?
    /// Raw bytes to attach.
    public let data: Data
  }
  /// Reads the file under security scope or returns the in-memory bytes.
  public func contents() throws -> Contents {
    switch self {
    case .file(let url):
      let accessing = url.startAccessingSecurityScopedResource()
      defer { if accessing { url.stopAccessingSecurityScopedResource() } }
      return Contents(name: url.lastPathComponent, mediaType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType, data: try Data(contentsOf: url))
    case .data(let data, let name, let type):
      return Contents(name: name, mediaType: type.preferredMIMEType, data: data)
    }
  }
}
/// One host entry in the Host chip menu.
nonisolated public struct ComposerHost: Hashable, Sendable, Identifiable {
  /// Whether the host is a cloud sandbox or user machine.
  public enum Kind: Hashable, Sendable { case cloud, machine }
  /// Host id.
  public var id: String
  var (name, kind, isOnline): (String, Kind, Bool)
  /// Creates a composer host entry.
  public init(id: String, name: String, kind: Kind, isOnline: Bool) { (self.id, self.name, self.kind, self.isOnline) = (id, name, kind, isOnline) }
}
/// State for the Host chip and menu.
nonisolated public struct ComposerHosts: Hashable, Sendable {
  var (hosts, selectedID, isLocked): ([ComposerHost], String?, Bool)
  /// Creates host chip state.
  public init(hosts: [ComposerHost], selectedID: String?, isLocked: Bool = false) { (self.hosts, self.selectedID, self.isLocked) = (hosts, selectedID, isLocked) }
  var selected: ComposerHost? { hosts.first { $0.id == selectedID } }
}
/// Callbacks for Up/Down prompt recall and queued-message shortcuts.
public struct ComposerHistoryActions {
  var prompts: (@MainActor () -> [String])?
  var takeLastQueued: (@MainActor () -> String?)?
  var sendAllQueued: (@MainActor () -> Void)?
  /// Creates composer history actions.
  public init(prompts: (@MainActor () -> [String])? = nil, takeLastQueued: (@MainActor () -> String?)? = nil, sendAllQueued: (@MainActor () -> Void)? = nil) {
    (self.prompts, self.takeLastQueued, self.sendAllQueued) = (prompts, takeLastQueued, sendAllQueued)
  }
}
struct PromptRecall: Equatable {
  private(set) var offset: Int?
  private var (stash, shown): (String, String?) = ("", nil)
  func isBrowsing(_ draft: String) -> Bool { offset != nil && draft == shown }
  mutating func older(draft: String, prompts: [String]) -> String? {
    if !isBrowsing(draft) { self = Self() }
    let next = offset.map { $0 + 1 } ?? 0
    guard offset != nil || draft.isEmpty, next < prompts.count else { return nil }
    if offset == nil { stash = draft }
    (offset, shown) = (next, prompts[prompts.count - 1 - next])
    return shown
  }
  mutating func newer(draft: String, prompts: [String]) -> String? {
    guard isBrowsing(draft), let offset else { return reset(nil) }
    guard offset > 0, offset - 1 < prompts.count else { return reset(stash) }
    (self.offset, shown) = (offset - 1, prompts[prompts.count - offset])
    return shown
  }
  private mutating func reset(_ result: String?) -> String? {
    self = Self()
    return result
  }
}
/// Whether the composer sends to an existing session or starts a new one.
nonisolated public enum ComposerPurpose: Hashable, Sendable { case session, start }
/// One approval mode offered by a harness.
public typealias ApprovalModeOption = OmnigentCoreFFI.ApprovalModeOption
typealias ComposerQuote = OmnigentCoreFFI.ReplyQuote
nonisolated extension ApprovalRisk: @retroactive Comparable, @retroactive CaseIterable {
  /// All risk levels from safest to most permissive.
  public static let allCases: [Self] = [.readOnly, .ask, .autoEdit, .autoApprove, .fullAccess]
  /// Orders lower risk levels first.
  public static func < (lhs: Self, rhs: Self) -> Bool { (allCases.firstIndex(of: lhs) ?? 0) < (allCases.firstIndex(of: rhs) ?? 0) }
  var systemImage: String { pick("lock.shield", "shield", "shield.lefthalf.filled", "checkmark.shield", "shield.slash") }
}
nonisolated extension ApprovalModeOption: @retroactive Identifiable {
  /// Wire value identifier.
  public var id: String { value }
  /// Clear display title.
  public var label: String { title }
  var detail: String? { description.nilIfEmpty }
  /// Harness-native mode label, when distinct.
  public var harnessLabel: String? { harnessTitle.nilIfEmpty }
  var isSwitchable: Bool { switchable }
  /// Creates an approval mode option using UI labels.
  public init(id: String, label: String, detail: String? = nil, harnessLabel: String? = nil, risk: ApprovalRisk = .ask, isSwitchable: Bool = true) {
    self.init(value: id, title: label, harnessTitle: harnessLabel ?? "", description: detail ?? "", risk: risk, switchable: isSwitchable)
  }
}
/// Approval-mode chip state for a harness.
nonisolated public struct ApprovalModes: Hashable, Sendable {
  var title: String
  /// Modes in harness order.
  public var options: [ApprovalModeOption]
  /// Selected mode id, or `nil` when unreported.
  public var selectedID: String?
  /// Creates approval modes state.
  public init(title: String = "Approvals", options: [ApprovalModeOption], selectedID: String?) { (self.title, self.options, self.selectedID) = (title, options, selectedID) }
  /// Currently selected mode.
  public var selected: ApprovalModeOption? { options.first { $0.id == selectedID } }
  var next: ApprovalModeOption? {
    guard let current = selected, current.isSwitchable else { return nil }
    let switchable = options.filter(\.isSwitchable)
    guard let index = switchable.firstIndex(where: { $0.id == current.id }) else { return nil }
    let next = switchable[(index + 1) % switchable.count]
    return next.id == current.id ? nil : next
  }
}
/// Context tray displayed above the composer card.
nonisolated public struct ComposerTray: Hashable, Sendable {
  var (directory, branch): (String?, String?)
  /// Linked pull request label.
  public var pullRequest: String?
  /// Highest-priority linked PR status.
  public var pullRequestStatus: PullRequestSummary.Status?
  /// Linked PRs ordered by urgency for hover preview.
  public var pullRequestPreview: [PullRequestSummary] = []
  var contextFraction: Double?
  /// Context token usage counts for tooltips.
  public var contextTokens: ContextTokens?
  /// Background tasks, sub-agents, and goal indicators.
  public var indicators = ComposerTaskIndicators()
  /// Creates composer tray state.
  public init(directory: String? = nil, branch: String? = nil, pullRequest: String? = nil, contextFraction: Double? = nil) {
    (self.directory, self.branch, self.pullRequest, self.contextFraction) = (directory, branch, pullRequest, contextFraction)
  }
}
nonisolated extension SlashCommand: @retroactive Identifiable {
  /// Typed command string (e.g. `/compact`).
  public var id: String { prefix + name }
}
/// Stream connection notice displayed under the composer when not live.
nonisolated public struct ComposerConnectionNotice: Hashable, Sendable {
  var message: String
  /// Whether recovery stopped and requires user reconnection.
  public var isFailure: Bool
  var isOffline: Bool
  /// Creates a connection notice.
  public init(message: String, isFailure: Bool = false, isOffline: Bool = false) { (self.message, self.isFailure, self.isOffline) = (message, isFailure, isOffline) }
}
/// Target draft receiving pasted files in a Mac editor.
public struct ComposerPasteTarget {
  let owner: ObjectIdentifier
  let stage: @MainActor (String, String?, Data, Bool) -> String?
  /// Creates a paste target bound to `owner`.
  public init(owner: AnyObject, stage: @escaping @MainActor (String, String?, Data, Bool) -> String?) { (self.owner, self.stage) = (ObjectIdentifier(owner), stage) }
}
/// Secondary composer actions; `nil` hides the corresponding control.
public struct ComposerExtraActions {
  /// Open the whole-session fork sheet for a read-only viewer.
  public var forkToContinue: (@MainActor () -> Void)?
  /// Target for file pastes inside the focused editor.
  public var pasteTarget: ComposerPasteTarget?
  /// Synchronously stage a large clipboard text paste.
  public var stagePastedText: (@MainActor (String, Data) -> Bool)?
  /// Evaluate live shell-command hint for the current draft text.
  public var shellHint: (@MainActor (String) -> ShellInput?)?
  var selectHost: (@MainActor (ComposerHost) -> Void)?
  /// Open the Connect a Host sheet.
  public var connectHost: (@MainActor () -> Void)?
  var selectApprovalMode: (@MainActor (ApprovalModeOption) -> Void)?
  /// Start a side chat.
  public var newSideChat: (@MainActor () -> Void)?
  /// Open the session goal sheet.
  public var setGoal: (@MainActor () -> Void)?
  /// Source for running a workflow from the Add menu.
  public var runWorkflow: WorkflowRunSource?
  /// Toggle plan mode.
  public var togglePlan: (@MainActor () -> Void)?
  /// Whether plan mode is active.
  public var isPlanOn: Bool
  /// Edit a queued message's text.
  public var editQueued: (@MainActor (QueuedMessage, String) -> Void)?
  var sendQueuedNow: (@MainActor (QueuedMessage) -> Void)?
  /// Start an input already held by the native harness queue.
  public var startHarnessQueue: (@MainActor (String) -> Void)?
  /// Remove a queued message.
  public var removeQueued: (@MainActor (QueuedMessage) -> Void)?
  var moveQueued: (@MainActor (IndexSet, Int) -> Void)?
  /// Recall the previous prompt into an empty field.
  public var recallPrevious: (@MainActor () -> String?)?
  /// Queue the draft instead of steering mid-turn.
  public var queueDraft: (@MainActor () -> Void)?
  /// Submit the draft directly to a native harness timing mode.
  public var submitToHarness: (@MainActor (ComposerSendIntent) -> Bool)?
  /// Restore failed unsent messages back into the field.
  public var restoreUnsent: (@MainActor () -> Void)?
  var (reconnect, dismissCommandNotice, createAgent, importAgentBundle): ((@MainActor () -> Void)?, (@MainActor () -> Void)?, (@MainActor () -> Void)?, (@MainActor () -> Void)?)
  /// Tray indicator callbacks.
  public var indicators = ComposerIndicatorActions()
  /// Prompt recall and queue shortcut callbacks.
  public var history = ComposerHistoryActions()
  /// Attach a workspace path from `@` completion as a chip.
  public var attachMention: (@MainActor (String) -> Void)?
  /// Remove an attached mention chip.
  public var removeMention: (@MainActor (String) -> Void)?
  private(set) var removeMentionWithUndo: (@MainActor (String, UndoManager?) -> Void)?
  /// Open an attached local review comment by id.
  public var openReviewComment: (@MainActor (String) -> Void)?
  /// Delete an attached local review comment by id.
  public var deleteReviewComment: (@MainActor (String) -> Void)?
  /// Actions for draft quote blocks.
  public var quotes = ComposerQuoteActions()
  /// Retry or remove pending design requests.
  public var designRequests: DesignRequestActions?
  /// Toggle Smart Routing on or off.
  public var setSmartRouting: (@MainActor (Bool) -> Void)?
  /// Reconnect sheet and liveness actions.
  public var liveness = SessionLivenessActions()
  /// `/mcp` panel actions.
  public var mcp = McpServersPanelActions()
  /// Close the `/btw` quick answer overlay.
  public var dismissQuickAnswer: (@MainActor () -> Void)?
  /// Confirm replacing the current draft with an edited sent message.
  public var replaceDraftWithEdit: (@MainActor () -> Void)?
  /// Keep the current draft and cancel editing the sent message.
  public var keepDraftOverEdit: (@MainActor () -> Void)?
  /// Installs chip removal for programmatic commands and undoable editor edits.
  public mutating func setMentionRemoval(_ remove: @escaping @MainActor (String, UndoManager?) -> Void) { (removeMention, removeMentionWithUndo) = ({ remove($0, nil) }, remove) }
  /// Creates secondary composer actions.
  public init(
    selectHost: (@MainActor (ComposerHost) -> Void)? = nil, connectHost: (@MainActor () -> Void)? = nil,
    selectApprovalMode: (@MainActor (ApprovalModeOption) -> Void)? = nil, newSideChat: (@MainActor () -> Void)? = nil,
    setGoal: (@MainActor () -> Void)? = nil, togglePlan: (@MainActor () -> Void)? = nil, isPlanOn: Bool = false,
    editQueued: (@MainActor (QueuedMessage, String) -> Void)? = nil, sendQueuedNow: (@MainActor (QueuedMessage) -> Void)? = nil,
    removeQueued: (@MainActor (QueuedMessage) -> Void)? = nil, moveQueued: (@MainActor (IndexSet, Int) -> Void)? = nil,
    recallPrevious: (@MainActor () -> String?)? = nil, queueDraft: (@MainActor () -> Void)? = nil,
    reconnect: (@MainActor () -> Void)? = nil, dismissCommandNotice: (@MainActor () -> Void)? = nil,
    createAgent: (@MainActor () -> Void)? = nil, importAgentBundle: (@MainActor () -> Void)? = nil
  ) {
    (self.selectHost, self.connectHost, self.selectApprovalMode, self.newSideChat, self.setGoal) = (selectHost, connectHost, selectApprovalMode, newSideChat, setGoal)
    (self.togglePlan, self.isPlanOn, self.editQueued, self.sendQueuedNow, self.removeQueued) = (togglePlan, isPlanOn, editQueued, sendQueuedNow, removeQueued)
    (self.moveQueued, self.recallPrevious, self.queueDraft, self.reconnect) = (moveQueued, recallPrevious, queueDraft, reconnect)
    (self.dismissCommandNotice, self.createAgent, self.importAgentBundle) = (dismissCommandNotice, createAgent, importAgentBundle)
  }
}
/// Tokens used in context and total context window size.
nonisolated public struct ContextTokens: Hashable, Sendable {
  /// Tokens currently in context.
  public var used: Int
  /// Context window size.
  public var window: Int
  /// Creates token counts.
  public init(used: Int, window: Int) { (self.used, self.window) = (used, window) }
}
/// Session goal displayed in the composer tray pill and goal sheet.
nonisolated public struct ComposerGoal: Hashable, Sendable {
  /// Goal objective text.
  public var objective: String
  var (status, usage, tokenBudget, canPause, canResume): (String, String, UInt64?, Bool, Bool)
  /// Creates a composer goal.
  public init(objective: String, status: String, usage: String = "", tokenBudget: UInt64? = nil, canPause: Bool = false, canResume: Bool = false) {
    (self.objective, self.status, self.usage, self.tokenBudget, self.canPause, self.canResume) = (objective, status, usage, tokenBudget, canPause, canResume)
  }
  var statusLabel: String { status == "budgetLimited" ? "Budget limited" : status == "usageLimited" ? "Usage limited" : status.sentenceCased }
  var symbol: String {
    ["complete": "checkmark.circle", "completed": "checkmark.circle", "paused": "pause.circle", "blocked": "exclamationmark.circle", "budgetLimited": "exclamationmark.circle", "usageLimited": "exclamationmark.circle"][status] ?? "target"
  }
  var detail: String { "Goal (\(statusLabel)): \(objective)" }
  /// Formats token and duration usage for display.
  public static func usage(tokensUsed: UInt64, tokenBudget: UInt64?, seconds: UInt64) -> String {
    let tokens = "\(tokensUsed.formatted())\(tokenBudget.map { " / \($0.formatted())" } ?? "") tokens"
    return seconds >= 60 ? "\(tokens) \u{00B7} \((seconds / 60).formatted()) min" : tokens
  }
}
/// One running background task listed in the composer tray.
nonisolated public struct ComposerBackgroundTask: Hashable, Sendable, Identifiable {
  /// Stable identifier.
  public var id: String
  var (title, command): (String, String?)
  /// Creates a background task row.
  public init(id: String, title: String, command: String? = nil) { (self.id, self.title, self.command) = (id, title, command) }
}
/// Background tasks, active sub-agents, and goal shown in the composer tray.
nonisolated public struct ComposerTaskIndicators: Hashable, Sendable {
  var (backgroundTasks, backgroundTaskList, backgroundTaskNote, subagents, goal): (Int, [ComposerBackgroundTask], String?, [SubagentChild], ComposerGoal?)
  /// Whether the agent's own turn is currently running.
  public var agentWorking = false
  /// Creates task indicators.
  public init(backgroundTasks: Int = 0, backgroundTaskList: [ComposerBackgroundTask] = [], backgroundTaskNote: String? = nil, subagents: [SubagentChild] = [], goal: ComposerGoal? = nil) {
    (self.backgroundTasks, self.backgroundTaskList, self.backgroundTaskNote, self.subagents, self.goal) = (backgroundTasks, backgroundTaskList, backgroundTaskNote, subagents, goal)
  }
  /// Whether there is nothing to show.
  public var isEmpty: Bool { backgroundTasks <= 0 && subagents.isEmpty && goal == nil }
  var subagentSummary: String {
    let count: (Set<AgentActivity>) -> Int = { set in subagents.count { set.contains($0.status) } }
    let errors = count([.failed])
    let parts = [
      (count([.launching, .working]), "active"), (count([.needsYou]), "awaiting input"),
      (count([.disconnected]), "disconnected"), (errors, errors == 1 ? "needs attention" : "need attention"),
    ].compactMap { $0.0 > 0 ? "\($0.0) \($0.1)" : nil }
    let total = "\(subagents.count) sub-agent\(subagents.count == 1 ? "" : "s")"
    return parts.isEmpty ? total : "\(total): \(parts.joined(separator: ", "))"
  }
  var subagentAlert: AgentActivity? {
    subagents.contains { $0.status == .failed } ? .failed : subagents.contains { $0.status == .needsYou } ? .needsYou : nil
  }
}
/// Actions for composer tray indicators.
public struct ComposerIndicatorActions {
  var (openPullRequests, openGoal): ((@MainActor () -> Void)?, (@MainActor () -> Void)?)
  var (openPullRequest, openSubagent): ((@MainActor (String) -> Void)?, (@MainActor (String) -> Void)?)
  /// Creates tray indicator actions.
  public init(
    openPullRequests: (@MainActor () -> Void)? = nil, openPullRequest: (@MainActor (String) -> Void)? = nil,
    openSubagent: (@MainActor (String) -> Void)? = nil, openGoal: (@MainActor () -> Void)? = nil
  ) { (self.openPullRequests, self.openPullRequest, self.openSubagent, self.openGoal) = (openPullRequests, openPullRequest, openSubagent, openGoal) }
}
/// Message queued while the agent works, along with attached files and mentions.
nonisolated public struct QueuedMessage: Hashable, Sendable, Identifiable {
  /// Queue delivery state.
  public enum State: Hashable, Sendable {
    case queued, sending, waitingForHost
    case failed(message: String)
  }
  /// File attached to a queued message.
  public struct File: Hashable, Sendable {
    var (name, isImage): (String, Bool)
    /// Creates a queued file entry.
    public init(name: String, isImage: Bool = false) { (self.name, self.isImage) = (name, isImage) }
  }
  /// Stable message identifier.
  public var id: String
  var (text, state): (String, State)
  var (files, mentions): ([File], [String]) = ([], [])
  /// Creates a queued message.
  public init(id: String, text: String, state: State = .queued, files: [File] = [], mentions: [String] = []) {
    (self.id, self.text, self.state, self.files, self.mentions) = (id, text, state, files, mentions)
  }
}
/// Actions for draft quote blocks.
public struct ComposerQuoteActions {
  /// Remove quote at `index`.
  public var remove: (@MainActor (Int) -> Void)?
  /// Edit lead text before quote at `index`.
  public var editLead: (@MainActor (Int, String) -> Void)?
  /// Creates quote actions.
  public init(remove: (@MainActor (Int) -> Void)? = nil, editLead: (@MainActor (Int, String) -> Void)? = nil) { (self.remove, self.editLead) = (remove, editLead) }
}
/// Prompt already held in the native harness queue.
nonisolated public struct HarnessQueuedPrompt: Hashable, Sendable, Identifiable {
  /// Host identifier for this input.
  public let id: String
  /// Prompt or attachment preview shown in the composer.
  public let text: String
  let action: String?
  /// Whether queue membership is confirmed.
  public let isQueued: Bool
  /// Creates a harness-queued prompt row.
  public init(id: String, text: String, action: String?, isQueued: Bool = true) { (self.id, self.text, self.action, self.isQueued) = (id, text, action, isQueued) }
}
/// Action starting a pending harness prompt without re-sending its text.
@MainActor public struct PendingSubmission {
  private let startsAll: Bool
  let (isEnabled, unavailableReason, submit): (Bool, String?, @MainActor () -> Void)
  /// Creates a pending submission action.
  public init(startsAll: Bool = false, isEnabled: Bool = true, unavailableReason: String? = nil, submit: @escaping @MainActor () -> Void) {
    (self.startsAll, self.isEnabled, self.unavailableReason, self.submit) = (startsAll, isEnabled && unavailableReason == nil, unavailableReason, submit)
  }
  func title(locale: Locale) -> String { Self.title(startsAll: startsAll, locale: locale) }
  static func title(startsAll: Bool, locale: Locale) -> String { locale.loc(startsAll ? "Submit all now" : "Submit now") }
}
/// Pending Browser design tool request displayed above the composer field.
nonisolated public struct DesignRequestRow: Hashable, Sendable, Identifiable {
  /// Design tool that created the request.
  public enum Tool: Hashable, Sendable {
    case annotate, draw
    var systemImage: String { self == .annotate ? "cursorarrow.click.2" : "pencil.and.scribble" }
  }
  /// Delivery status of the design request.
  public enum State: Hashable, Sendable {
    case waiting, sending, slow
    case failed(String, canRetry: Bool)
  }
  /// Unique identifier.
  public var id: UUID
  var (tool, label, state): (Tool, String, State)
  /// Creates a design request row.
  public init(id: UUID, tool: Tool, label: String, state: State) { (self.id, self.tool, self.label, self.state) = (id, tool, label, state) }
}
/// Actions for composer design request rows.
public struct DesignRequestActions {
  var (retry, remove): (@MainActor (UUID) -> Void, @MainActor (UUID) -> Void)
  /// Creates design request actions.
  public init(retry: @escaping @MainActor (UUID) -> Void, remove: @escaping @MainActor (UUID) -> Void) { (self.retry, self.remove) = (retry, remove) }
}
