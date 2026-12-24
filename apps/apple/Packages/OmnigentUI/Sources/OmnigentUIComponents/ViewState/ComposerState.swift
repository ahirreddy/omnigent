public import Foundation
public import OmnigentCoreFFI
public import UniformTypeIdentifiers

// swiftlint:disable discouraged_optional_boolean
/// Hint indicating a draft runs as a shell command, or why it is refused.
public typealias ComposerShellHint = OmnigentCoreFFI.ShellInput
nonisolated extension ShellInput {
  /// Displayed hint text.
  public var text: String { refusal ?? "Shell command" }
}
extension ComposerViewState {
  func withShellHint(_ hint: ComposerShellHint?) -> Self {
    var state = self
    state.shellHint = hint
    return state
  }
}
/// Whether the composer can send, or the core reason it cannot.
nonisolated public enum ComposerAvailability: Hashable, Sendable {
  case available
  case unavailable(reason: String)
  /// Unavailability reason, if unavailable.
  public var reason: String? {
    if case .unavailable(let reason) = self { return reason }
    return nil
  }
}
/// Delivery state of the last send attempt.
nonisolated public enum DeliveryState: Hashable, Sendable {
  case idle
  case sending
  case uncertain(message: String)
  case failed(message: String)
}
/// Upload state of one draft attachment.
nonisolated public enum DraftAttachmentState: Hashable, Sendable {
  case ready
  case uploading(progress: Double?)
  case uploaded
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
  /// File name.
  public var title: String
  /// Attachment media kind.
  public var kind: AttachmentKind
  /// Size in bytes, when known.
  public var byteCount: Int64?
  /// Upload state.
  public var state: DraftAttachmentState
  /// Creates a draft attachment.
  public init(
    id: String, title: String, kind: AttachmentKind, byteCount: Int64? = nil,
    state: DraftAttachmentState = .ready
  ) {
    (self.id, self.title, self.kind, self.byteCount) = (id, title, kind, byteCount)
    self.state = state
  }
}
/// One harness the session could switch to.
nonisolated public struct HarnessChoice: Hashable, Sendable, Identifiable {
  /// Agent id.
  public var id: String
  /// Display name.
  public var name: String
  /// Harness wire identifier.
  public var harness: String?
  /// Whether this is a built-in agent.
  public var builtin: Bool?
  /// Reason this harness cannot be chosen now, if any.
  public var unavailableReason: String?
  /// Creates a harness choice.
  public init(
    id: String, name: String, harness: String? = nil, builtin: Bool? = nil,
    unavailableReason: String? = nil
  ) {
    (self.id, self.name, self.harness, self.builtin) = (id, name, harness, builtin)
    self.unavailableReason = unavailableReason
  }
}
/// Composer view state (draft text itself is owned by the host binding).
nonisolated public struct ComposerViewState: Hashable, Sendable {
  /// Whether sending is currently allowed.
  public var availability: ComposerAvailability
  /// Last send delivery state.
  public var delivery: DeliveryState
  /// Whether a turn is currently running.
  public var isRunning: Bool
  /// Whether an interrupt request is in flight.
  public var isStopping: Bool
  /// Staged draft attachments.
  public var attachments: [DraftAttachment]
  /// Whether the host accepts attachments.
  public var acceptsAttachments: Bool
  /// Harness, model, and effort picker state.
  public var configuration: ComposerConfiguration?
  /// Input placeholder text.
  public var placeholder: String
  /// Host chip state.
  public var hosts: ComposerHosts?
  /// Approval-mode chip state.
  public var approvalModes: ApprovalModes?
  /// Context tray above the composer card.
  public var tray: ComposerTray?
  /// Commands and skills for the `/` menu.
  public var slashCommands: [SlashCommand]
  /// Workspace paths for the `@` menu.
  public var mentionCandidates: [String]
  /// Queued and steering messages.
  public var queue: [QueuedMessage]
  /// User prompt associated with the running turn.
  public var activePrompt: String?
  /// Inputs tracked by the native harness queue.
  public var harnessQueue: [HarnessQueuedPrompt] = []
  /// Scope describing which inputs a native start action can advance.
  public var harnessQueueScope: String?
  /// Whether starting a harness queue item awaits confirmation.
  public var startingHarnessQueue = false
  /// Composer purpose (existing session vs new session).
  public var purpose: ComposerPurpose
  /// Whether the draft field and pickers accept input.
  public var isEditable: Bool { purpose == .start || availability.reason == nil }
  /// Whether Return inserts a newline and Command-Return sends.
  public var submitWithCommandReturn: Bool
  /// Whether sending is permitted with an empty draft.
  public var sendsWithoutText = false
  /// Execution context summary under the composer.
  public var context: ExecutionContext?
  /// Whether mid-turn sends steer the running turn.
  public var canSteer: Bool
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
  /// Shell command hint when the draft starts with `!`.
  public var shellHint: ComposerShellHint?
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
  /// Counter bumped by Control-Shift-M to open the model picker.
  public var modelPickerRequest = 0
  /// Tagged workspace path chips sent with the next message.
  public var mentions: [String] = []
  /// Attached local review comment chips.
  public var reviewComments: [ComposerReviewComment] = []
  /// Quoted transcript blocks attached to the draft.
  public var quotes: [ComposerQuote] = []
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
    availability: ComposerAvailability = .available, delivery: DeliveryState = .idle,
    isRunning: Bool = false, isStopping: Bool = false, attachments: [DraftAttachment] = [],
    acceptsAttachments: Bool = true, configuration: ComposerConfiguration? = nil,
    placeholder: String = "Send a message\u{2026}", hosts: ComposerHosts? = nil,
    approvalModes: ApprovalModes? = nil, tray: ComposerTray? = nil,
    slashCommands: [SlashCommand] = [], mentionCandidates: [String] = [],
    queue: [QueuedMessage] = [], purpose: ComposerPurpose = .session,
    submitWithCommandReturn: Bool = false, context: ExecutionContext? = nil,
    canSteer: Bool = false
  ) {
    (self.availability, self.delivery, self.isRunning) = (availability, delivery, isRunning)
    (self.isStopping, self.attachments) = (isStopping, attachments)
    (self.acceptsAttachments, self.configuration) = (acceptsAttachments, configuration)
    (self.placeholder, self.hosts, self.approvalModes) = (placeholder, hosts, approvalModes)
    (self.tray, self.slashCommands) = (tray, slashCommands)
    (self.mentionCandidates, self.queue, self.purpose) = (mentionCandidates, queue, purpose)
    (self.submitWithCommandReturn, self.context) = (submitWithCommandReturn, context)
    self.canSteer = canSteer
  }
}
/// Primary composer actions.
public struct ComposerActions {
  /// Send the current draft and attachments.
  public var send: @MainActor () -> Void
  /// Interrupt the running turn.
  public var interrupt: (@MainActor () -> Void)?
  /// Stage new attachment inputs.
  public var addAttachments: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  /// Remove a staged attachment.
  public var removeAttachment: (@MainActor (DraftAttachment) -> Void)?
  /// Retry uploading a failed attachment.
  public var retryAttachment: (@MainActor (DraftAttachment) -> Void)?
  /// Select a model id (`nil` for harness default).
  public var selectModel: (@MainActor (String?) -> Void)?
  /// Select a reasoning effort (`nil` for model default).
  public var selectEffort: (@MainActor (String?) -> Void)?
  /// Switch harness by agent id.
  public var selectAgent: (@MainActor (String) -> Void)?
  /// Acknowledge an uncertain delivery so sending resumes.
  public var acknowledgeUncertainDelivery: (@MainActor () -> Void)?
  /// Dismiss a failed delivery banner.
  public var dismissDeliveryError: (@MainActor () -> Void)?
  /// Secondary composer actions (host, approvals, queue, mentions, tools).
  public var extras: ComposerExtraActions
  /// Creates composer actions.
  public init(
    send: @escaping @MainActor () -> Void, interrupt: (@MainActor () -> Void)? = nil,
    addAttachments: (@MainActor ([ComposerAttachmentInput]) -> Void)? = nil,
    removeAttachment: (@MainActor (DraftAttachment) -> Void)? = nil,
    retryAttachment: (@MainActor (DraftAttachment) -> Void)? = nil,
    selectModel: (@MainActor (String?) -> Void)? = nil,
    selectEffort: (@MainActor (String?) -> Void)? = nil,
    selectAgent: (@MainActor (String) -> Void)? = nil,
    acknowledgeUncertainDelivery: (@MainActor () -> Void)? = nil,
    dismissDeliveryError: (@MainActor () -> Void)? = nil,
    extras: ComposerExtraActions = ComposerExtraActions()
  ) {
    (self.send, self.interrupt, self.addAttachments) = (send, interrupt, addAttachments)
    (self.removeAttachment, self.retryAttachment) = (removeAttachment, retryAttachment)
    (self.selectModel, self.selectEffort) = (selectModel, selectEffort)
    self.selectAgent = selectAgent
    self.acknowledgeUncertainDelivery = acknowledgeUncertainDelivery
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

// MARK: - ComposerConfiguration
/// Section grouping for the new-session agent picker.
nonisolated public enum AgentPickerGroup: Hashable, Sendable {
  case harness
  case otherHarness
  case agent
  case custom
}
/// Smart Routing toggle state in the model picker.
nonisolated public enum SmartRoutingState: Hashable, Sendable {
  case unavailable
  case disabled
  case enabled
}
/// Agent, model, and reasoning effort picker state for the composer.
nonisolated public struct ComposerConfiguration: Hashable, Sendable {
  /// Current harness identifier.
  public var harness: String?
  /// Agent display name.
  public var agentName: String?
  /// Switchable harness choices.
  public var harnessChoices: [HarnessChoice]
  /// Selected agent id among ``harnessChoices``.
  public var selectedAgentId: String?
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
  /// Whether Smart Routing is enabled.
  public var isSmartRoutingOn: Bool { smartRouting == .enabled }
  var pickedModelId: String? {
    (isSmartRoutingOn || (usesModelReport && selectedModelId == nil))
      ? Self.noSelection : selectedModelId
  }
  var pickedEffort: String? { isSmartRoutingOn ? Self.noSelection : observedSelection }
  private var observedSelection: String? {
    switch reportedEffort {
    case .value(let effort): effort
    case .harnessDefault: nil
    case .notReported: Self.noSelection
    case nil: selectedEffort
    }
  }
  private static let noSelection = "\u{0}smart-routing"
  /// Creates composer configuration state.
  public init(
    harness: String? = nil, agentName: String? = nil, harnessChoices: [HarnessChoice] = [],
    selectedAgentId: String? = nil, modelOptions: [ModelOption] = [],
    selectedModelId: String? = nil, baseModel: String? = nil, selectedEffort: String? = nil,
    isApplying: Bool = false, errorMessage: String? = nil
  ) {
    (self.harness, self.agentName, self.harnessChoices) = (harness, agentName, harnessChoices)
    (self.selectedAgentId, self.modelOptions) = (selectedAgentId, modelOptions)
    (self.selectedModelId, self.baseModel) = (selectedModelId, baseModel)
    (self.selectedEffort, self.isApplying) = (selectedEffort, isApplying)
    self.errorMessage = errorMessage
  }
  /// Selected agent row.
  public var selectedAgent: HarnessChoice? {
    selectedAgentId.flatMap { id in harnessChoices.first { $0.id == id } }
  }
  var agentTitle: String {
    (agentName ?? selectedAgent?.name).map { HarnessAppearance.agentName($0, harness: harness) }
      ?? HarnessAppearance(harness: harness).label
  }
  var visibleModels: [ModelOption] { modelOptions.filter { !$0.hidden } }
  /// Selected model row.
  public var selectedModel: ModelOption? {
    selectedModelId.flatMap { id in modelOptions.first { $0.id == id } }
  }
  var defaultModel: ModelOption? { modelOptions.first(where: \.isDefault) }
  var resolvedDefaultModelName: String? {
    if let defaultModel { return defaultModel.label }
    guard !usesModelReport, let baseModel, !baseModel.isEmpty else { return nil }
    return modelOptions.first { $0.id == baseModel || $0.model == baseModel }?.label ?? baseModel
  }
  var defaultModelTitle: String {
    resolvedDefaultModelName.map { "Default (\($0))" } ?? "Agent default"
  }
  var modelTitle: String {
    if usesModelReport, let reported = baseModel {
      let label = selectedModel?.label ?? reported
      return isSmartRoutingOn ? "\(label) · \(Self.smartRoutingTitle)" : label
    }
    if isSmartRoutingOn { return Self.smartRoutingTitle }
    if usesModelReport { return "Model not reported" }
    return selectedModel?.label ?? selectedModelId ?? resolvedDefaultModelName ?? "Agent default"
  }
  var nextModelID: String? {
    let models = visibleModels
    guard models.count > 1 else { return nil }
    let current = effectiveModel.flatMap { model in models.firstIndex { $0.id == model.id } }
    return models[current.map { ($0 + 1) % models.count } ?? 0].id
  }
  var nextEffort: String? {
    guard efforts.count > 1 else { return nil }
    let current = (observedSelection ?? defaultEffort).flatMap { efforts.firstIndex(of: $0) }
    return efforts[current.map { ($0 + 1) % efforts.count } ?? 0]
  }
  var isModelInherited: Bool { selectedModelId == nil && !isSmartRoutingOn }
  var effectiveModel: ModelOption? {
    usesModelReport ? selectedModel : (selectedModel ?? defaultModel)
  }
  /// Reasoning efforts supported by ``effectiveModel``.
  public var efforts: [String] { effectiveModel?.supportedReasoningEfforts ?? [] }
  var defaultEffort: String? { effectiveModel?.defaultReasoningEffort }
  var defaultEffortTitle: String {
    defaultEffort.map { "Default (\(Self.effortLabel($0)))" } ?? "Agent default"
  }
  /// Chip label for the active effort, or `nil` when none applies.
  public var effortTitle: String? {
    switch reportedEffort {
    case .value(let effort): return Self.effortLabel(effort)
    case .harnessDefault: return defaultEffortTitle
    case .notReported: return "Effort not reported"
    case nil: break
    }
    guard !isSmartRoutingOn, let effort = selectedEffort ?? (efforts.isEmpty ? nil : defaultEffort)
    else { return nil }
    let label = Self.effortLabel(effort)
    return usesModelReport ? "\(label) (configured)" : label
  }
  /// Combined `Agent · Model · Effort` tooltip and accessibility title.
  public var title: String {
    [agentTitle, modelTitle, effortTitle].compactMap(\.self).joined(separator: " \u{00B7} ")
  }
  /// Whether `model` (`nil` for default) is selectable.
  public func canSelect(model: String?) -> Bool {
    model.map { id in visibleModels.contains { $0.id == id } } ?? true
  }
  /// Current effort kept after switching to `model`, or `nil` to reset to default.
  public func effortKept(selecting model: String?) -> String? {
    guard let selectedEffort else { return nil }
    let row = model.flatMap { id in modelOptions.first { $0.id == id } } ?? defaultModel
    guard let supported = row?.supportedReasoningEfforts, !supported.isEmpty else {
      return selectedEffort
    }
    return supported.contains(selectedEffort) ? selectedEffort : nil
  }
  /// Copy with unsupported model or effort choices reset to defaults.
  public var validated: Self {
    var copy = self
    if !canSelect(model: selectedModelId) { copy.selectedModelId = nil }
    if let effort = copy.selectedEffort, !copy.efforts.isEmpty, !copy.efforts.contains(effort) {
      copy.selectedEffort = nil
    }
    return copy
  }
  /// Formatted effort label (e.g. `"Low"`, `"xHigh"`).
  public static func effortLabel(_ effort: String) -> String {
    switch effort.lowercased() {
    case "xhigh", "x-high", "extra_high": "xHigh"
    default: effort.prefix(1).uppercased() + effort.dropFirst()
    }
  }
}
/// Immediate action performed when the user submits the composer.
nonisolated public enum ComposerSendIntent: Hashable, Sendable {
  case send
  case steer
  case queue
  /// Helper label next to Send, or `nil` for a normal send.
  public var label: String? {
    switch self {
    case .send: nil
    case .steer: "Send now \u{00B7} steer"
    case .queue: "Queued \u{00B7} after this turn"
    }
  }
  /// Resolves the send intent from running, steering, and queue capabilities.
  public static func resolve(
    isRunning: Bool, canSteer: Bool, hasQueue: Bool, canQueue: Bool, prefersSteer: Bool = true
  ) -> Self {
    guard canQueue else { return isRunning && canSteer ? .steer : .send }
    if hasQueue { return .queue }
    guard isRunning else { return .send }
    return canSteer && prefersSteer ? .steer : .queue
  }
  /// Alternate mid-turn intent offered by Option-Return and the Send menu.
  public func alternative(canSteer: Bool, canQueue: Bool) -> Self? {
    switch self {
    case .send: nil
    case .steer: canQueue ? .queue : nil
    case .queue: canSteer ? .steer : nil
    }
  }
}

// MARK: - ComposerAttachmentInput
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
      return Contents(
        name: url.lastPathComponent,
        mediaType: UTType(filenameExtension: url.pathExtension)?.preferredMIMEType,
        data: try Data(contentsOf: url))
    case .data(let data, let name, let type):
      return Contents(name: name, mediaType: type.preferredMIMEType, data: data)
    }
  }
}

// MARK: - ComposerHosts
/// One host entry in the Host chip menu.
nonisolated public struct ComposerHost: Hashable, Sendable, Identifiable {
  /// Whether the host is a cloud sandbox or user machine.
  public enum Kind: Hashable, Sendable {
    case cloud
    case machine
  }
  /// Host id.
  public var id: String
  /// Display name.
  public var name: String
  /// Cloud or machine kind.
  public var kind: Kind
  /// Online reachability flag.
  public var isOnline: Bool
  /// Creates a composer host entry.
  public init(id: String, name: String, kind: Kind, isOnline: Bool) {
    (self.id, self.name, self.kind, self.isOnline) = (id, name, kind, isOnline)
  }
}
/// State for the Host chip and menu.
nonisolated public struct ComposerHosts: Hashable, Sendable {
  /// Offered hosts.
  public var hosts: [ComposerHost]
  /// Selected host id.
  public var selectedID: String?
  /// Whether host selection is locked after session creation.
  public var isLocked: Bool
  /// Creates host chip state.
  public init(hosts: [ComposerHost], selectedID: String?, isLocked: Bool = false) {
    (self.hosts, self.selectedID, self.isLocked) = (hosts, selectedID, isLocked)
  }
  /// Currently selected host.
  public var selected: ComposerHost? { hosts.first { $0.id == selectedID } }
}

// MARK: - ComposerHistory
/// Callbacks for Up/Down prompt recall and queued-message shortcuts.
public struct ComposerHistoryActions {
  /// Earlier user prompts in this session, oldest first.
  public var prompts: (@MainActor () -> [String])?
  /// Pop the newest queued message for editing.
  public var takeLastQueued: (@MainActor () -> String?)?
  /// Send all queued messages now, steering the running turn.
  public var sendAllQueued: (@MainActor () -> Void)?
  /// Creates composer history actions.
  public init(
    prompts: (@MainActor () -> [String])? = nil,
    takeLastQueued: (@MainActor () -> String?)? = nil,
    sendAllQueued: (@MainActor () -> Void)? = nil
  ) {
    (self.prompts, self.takeLastQueued) = (prompts, takeLastQueued)
    self.sendAllQueued = sendAllQueued
  }
}
struct PromptRecall: Equatable {
  private(set) var offset: Int?
  private var stash = ""
  private var shown: String?
  func isBrowsing(_ draft: String) -> Bool { offset != nil && draft == shown }
  mutating func older(draft: String, prompts: [String]) -> String? {
    if !isBrowsing(draft) { self = Self() }
    guard offset != nil || draft.isEmpty else { return nil }
    let next = offset.map { $0 + 1 } ?? 0
    guard next < prompts.count else { return nil }
    if offset == nil { stash = draft }
    offset = next
    shown = prompts[prompts.count - 1 - next]
    return shown
  }
  mutating func newer(draft: String, prompts: [String]) -> String? {
    guard isBrowsing(draft), let offset else {
      self = Self()
      return nil
    }
    guard offset > 0, offset - 1 < prompts.count else {
      let original = stash
      self = Self()
      return original
    }
    self.offset = offset - 1
    shown = prompts[prompts.count - offset]
    return shown
  }
}
