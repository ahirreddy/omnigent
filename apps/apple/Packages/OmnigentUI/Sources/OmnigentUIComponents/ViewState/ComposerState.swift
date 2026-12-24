public import Foundation
public import OmnigentCoreFFI
public import UniformTypeIdentifiers

// `HarnessChoice.builtin` mirrors the core's `Option<bool>` (not reported is not false).
// swiftlint:disable discouraged_optional_boolean

/// A draft that runs as a shell command: "Shell command", or why such a send is refused (the
/// core's `ShellInput`).
public typealias ComposerShellHint = OmnigentCoreFFI.ShellInput

nonisolated extension ShellInput {
  /// What the hint reads.
  public var text: String { refusal ?? "Shell command" }

  /// Creates a hint for a shell command that can be sent.
  public init() {
    self.init(refusal: nil)
  }
}

extension ComposerViewState {
  /// The state with `hint` as its shell hint.
  func withShellHint(_ hint: ComposerShellHint?) -> Self {
    var state = self
    state.shellHint = hint
    return state
  }
}

/// Whether the composer can send, and why not. The reason comes from the core
/// (read-only, archived, host offline, runner unbound, ...) and is shown verbatim.
nonisolated public enum ComposerAvailability: Hashable, Sendable {
  /// Sending is possible.
  case available
  /// Sending is not possible right now.
  case unavailable(reason: String)

  /// The reason, when unavailable.
  public var reason: String? {
    if case .unavailable(let reason) = self { return reason }
    return nil
  }
}

/// Where the last send stands.
nonisolated public enum DeliveryState: Hashable, Sendable {
  /// Nothing in flight.
  case idle
  /// A message is being sent.
  case sending
  /// The send may or may not have reached the server. Another send is blocked until the user
  /// confirms they checked the conversation; the core never retries on its own.
  case uncertain(message: String)
  /// The send failed and nothing was delivered. The message returns to the field, or is
  /// offered back when the field holds newer text.
  case failed(message: String)
}

/// The upload state of one draft attachment.
nonisolated public enum DraftAttachmentState: Hashable, Sendable {
  /// Read and checked locally; uploads on send.
  case ready
  /// Uploading.
  case uploading(progress: Double?)
  /// Uploaded; the server file id is known.
  case uploaded
  /// Rejected or failed; the message says why.
  case failed(message: String)
  /// The server may have received the file. Removing and reattaching starts a new upload.
  case uncertain(message: String)

  var failureMessage: String? {
    switch self {
    case .failed(let message), .uncertain(let message): message
    default: nil
    }
  }
}

/// One attachment in the composer draft.
nonisolated public struct DraftAttachment: Hashable, Sendable, Identifiable {
  /// Stable draft id.
  public var id: String
  /// File name.
  public var title: String
  /// What it holds.
  public var kind: AttachmentKind
  /// Size in bytes, when known.
  public var byteCount: Int64?
  /// Upload state.
  public var state: DraftAttachmentState

  /// Creates a draft attachment.
  /// - Parameters:
  ///   - id: Draft id.
  ///   - title: File name.
  ///   - kind: What it holds.
  ///   - byteCount: Size in bytes.
  ///   - state: Upload state.
  public init(
    id: String, title: String, kind: AttachmentKind, byteCount: Int64? = nil,
    state: DraftAttachmentState = .ready
  ) {
    self.id = id
    self.title = title
    self.kind = kind
    self.byteCount = byteCount
    self.state = state
  }
}

/// One harness the session could switch to (the core's `HarnessChoice`).
nonisolated public struct HarnessChoice: Hashable, Sendable, Identifiable {
  /// Agent id.
  public var id: String
  /// Display name.
  public var name: String
  /// Harness as sent.
  public var harness: String?
  /// Built in.
  public var builtin: Bool?
  /// Why it cannot be chosen now (the core's rule); shown, never hidden.
  public var unavailableReason: String?

  /// Creates a harness choice.
  /// - Parameters:
  ///   - id: Agent id.
  ///   - name: Display name.
  ///   - harness: Harness id.
  ///   - builtin: Built in.
  ///   - unavailableReason: Why it cannot be chosen.
  public init(
    id: String, name: String, harness: String? = nil, builtin: Bool? = nil,
    unavailableReason: String? = nil
  ) {
    self.id = id
    self.name = name
    self.harness = harness
    self.builtin = builtin
    self.unavailableReason = unavailableReason
  }
}

/// What the composer renders. The draft text itself is a binding owned by the host.
nonisolated public struct ComposerViewState: Hashable, Sendable {
  /// Whether sending is possible.
  public var availability: ComposerAvailability
  /// The last send's state.
  public var delivery: DeliveryState
  /// A turn is running; the send button becomes Stop.
  public var isRunning: Bool
  /// An interrupt is in flight.
  public var isStopping: Bool
  /// Draft attachments.
  public var attachments: [DraftAttachment]
  /// The host accepts attachments on this server.
  public var acceptsAttachments: Bool
  /// The harness, model and effort picker, when the harness reports one.
  public var configuration: ComposerConfiguration?
  /// Placeholder text, in the web's words ("Send a message…").
  public var placeholder: String
  /// The Host chip and its menu.
  public var hosts: ComposerHosts?
  /// The approval-mode (Permission) chip; ⇧Tab cycles it.
  public var approvalModes: ApprovalModes?
  /// The context tray above the card (directory, branch, PR, context use).
  public var tray: ComposerTray?
  /// Commands and skills for the `/` menu.
  public var slashCommands: [SlashCommand]
  /// Workspace paths for the `@` menu.
  public var mentionCandidates: [String]
  /// Queued and steering messages while the agent works.
  public var queue: [QueuedMessage]
  /// The user prompt associated with the running turn.
  public var activePrompt: String?
  /// Inputs the host has received and is tracking.
  public var harnessQueue: [HarnessQueuedPrompt] = []
  /// Which inputs a native start action can advance.
  public var harnessQueueScope: String?
  /// Whether a new start action must wait for confirmation.
  public var startingHarnessQueue = false
  /// In a session, or starting a new one (Start session).
  public var purpose: ComposerPurpose
  /// Whether the draft and its menus take input. A new session keeps them while it can't start,
  /// as choosing another agent or host is how it becomes able to; sending stays blocked.
  public var isEditable: Bool {
    purpose == .start || availability.reason == nil
  }
  /// The "Submit with ⌘ + Enter" setting: Return inserts a newline instead of sending.
  public var submitWithCommandReturn: Bool
  /// Send goes with an empty draft, as a workflow's run without additional instructions does.
  public var sendsWithoutText = false
  /// Agent, host, workspace and server, for the context row.
  public var context: ExecutionContext?
  /// A message sent mid-turn steers the running turn; otherwise it waits for the turn to end.
  public var canSteer: Bool
  /// The busy harness accepts follow-ups for its next turn.
  public var canQueueWhileRunning = true
  /// The "Always steer" setting: a mid-turn send steers where it can rather than queueing.
  public var prefersSteer = true
  /// Sending will not become possible here (read-only, archived or closed); the touch composer
  /// shows the reason in place of the field.
  public var isReadOnly = false
  /// A message that was not sent waits to be restored, as the field held newer text when it
  /// failed: the failure banner offers Restore and Discard.
  public var offersUnsentMessage = false
  /// The output of a local command (`/help`, a usage line), shown above the card.
  public var commandNotice: String?
  /// The draft runs as a shell command (a leading `!` in Claude Code and Codex native
  /// sessions): the card takes an accent ring and this hint, "Shell command", or why such a
  /// send is refused. `nil` for any other draft.
  public var shellHint: ComposerShellHint?
  /// The `/mcp` panel, shown in place of the completions while the draft is `/mcp`; `nil` where
  /// the session has none (a side chat).
  public var mcpPanel: McpServersPanelState?
  /// A `/btw` answer over the composer, which holds sending until it is closed.
  public var quickAnswer: ComposerQuickAnswer?
  /// Why the `/` menu may be incomplete (skill discovery failed or is partial).
  public var slashCommandsNote: String?
  /// Why the `@` menu has no results (the workspace search failed); shown while a mention is
  /// typed, even with no rows.
  public var mentionsNote: String?
  /// Bumped by `/permissions`: open the approval-mode picker.
  public var approvalPickerRequest = 0
  /// Bumped by Control-Shift-M: open the model picker.
  public var modelPickerRequest = 0
  /// Workspace paths tagged with `@`, shown as chips; they go with the next message.
  public var mentions: [String] = []
  /// Local review comments attached to the draft, shown as chips; they go with the next message.
  public var reviewComments: [ComposerReviewComment] = []
  /// Transcript text the draft quotes (Reply), shown as removable blocks.
  public var quotes: [ComposerQuote] = []
  /// The Browser design tools' requests to this session not yet sent, above the field.
  public var designRequests: [DesignRequestRow] = []
  /// The stream is not live: shown under the composer with Reconnect.
  public var connection: ComposerConnectionNotice?
  /// Replaces the placeholder while something else needs the user first (a pending request,
  /// an offline session), in the web's words.
  public var statusPlaceholder: String?
  /// The agent is asleep, waking, or unreachable: shown under the composer.
  public var liveness: SessionLivenessNotice?
  /// Edit and resend is waiting for the user to replace the draft ("Replace your draft?").
  public var asksToReplaceDraft = false
  /// Bumped each time a sent message loads to edit, so the editor takes focus.
  public var editLoads = 0

  /// Creates composer state.
  /// - Parameters:
  ///   - availability: Can send.
  ///   - delivery: Last send state.
  ///   - isRunning: A turn is running.
  ///   - isStopping: Interrupt in flight.
  ///   - attachments: Draft attachments.
  ///   - acceptsAttachments: Attachments are supported.
  ///   - configuration: Model picker.
  ///   - placeholder: Placeholder.
  ///   - hosts: Host chip.
  ///   - approvalModes: Permission chip.
  ///   - tray: Context tray.
  ///   - slashCommands: Slash commands.
  ///   - mentionCandidates: Mention paths.
  ///   - queue: Queued messages.
  ///   - purpose: Session or start.
  ///   - submitWithCommandReturn: Command-Return submits.
  ///   - context: Execution context.
  ///   - canSteer: Mid-turn messages steer.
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
    self.availability = availability
    self.delivery = delivery
    self.isRunning = isRunning
    self.isStopping = isStopping
    self.attachments = attachments
    self.acceptsAttachments = acceptsAttachments
    self.configuration = configuration
    self.placeholder = placeholder
    self.hosts = hosts
    self.approvalModes = approvalModes
    self.tray = tray
    self.slashCommands = slashCommands
    self.mentionCandidates = mentionCandidates
    self.queue = queue
    self.purpose = purpose
    self.submitWithCommandReturn = submitWithCommandReturn
    self.context = context
    self.canSteer = canSteer
  }
}

/// Composer actions.
public struct ComposerActions {
  /// Send the draft (and attachments).
  public var send: @MainActor () -> Void
  /// Interrupt the running turn.
  public var interrupt: (@MainActor () -> Void)?
  /// Stage new attachments.
  public var addAttachments: (@MainActor ([ComposerAttachmentInput]) -> Void)?
  /// Remove a draft attachment.
  public var removeAttachment: (@MainActor (DraftAttachment) -> Void)?
  /// Retry a failed attachment.
  public var retryAttachment: (@MainActor (DraftAttachment) -> Void)?
  /// Choose a model id (`nil` for the harness default).
  public var selectModel: (@MainActor (String?) -> Void)?
  /// Choose a reasoning effort (`nil` for the model default).
  public var selectEffort: (@MainActor (String?) -> Void)?
  /// Switch harness (agent id).
  public var selectAgent: (@MainActor (String) -> Void)?
  /// The user checked the conversation after an uncertain send; allow another send.
  public var acknowledgeUncertainDelivery: (@MainActor () -> Void)?
  /// Dismiss a failed delivery message.
  public var dismissDeliveryError: (@MainActor () -> Void)?
  /// Composer extras: host, approval mode, dictation, queue, Add menu.
  public var extras: ComposerExtraActions

  /// Creates actions.
  /// - Parameters:
  ///   - send: Send.
  ///   - interrupt: Stop the turn.
  ///   - addAttachments: Stage attachments.
  ///   - removeAttachment: Remove one or cancel its upload.
  ///   - retryAttachment: Retry one rejected upload.
  ///   - selectModel: Choose a model.
  ///   - selectEffort: Choose an effort.
  ///   - selectAgent: Switch harness.
  ///   - acknowledgeUncertainDelivery: Allow another send.
  ///   - dismissDeliveryError: Dismiss a failure.
  ///   - extras: Host, mode, dictation, queue and Add menu actions.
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
    self.send = send
    self.interrupt = interrupt
    self.addAttachments = addAttachments
    self.removeAttachment = removeAttachment
    self.retryAttachment = retryAttachment
    self.selectModel = selectModel
    self.selectEffort = selectEffort
    self.selectAgent = selectAgent
    self.acknowledgeUncertainDelivery = acknowledgeUncertainDelivery
    self.dismissDeliveryError = dismissDeliveryError
    self.extras = extras
  }
}

// swiftlint:enable discouraged_optional_boolean

/// The composer's per-user preferences, stored in `UserDefaults` (the Settings window writes them).
public enum ComposerPreferences {
  /// "Submit with ⌘ + Enter": Return inserts a newline and Command-Return sends.
  public static let submitWithCommandReturnKey = "composer.submitWithCommandReturn"
  /// "Always steer" (on by default): a message sent mid-turn goes into the running turn instead
  /// of waiting in the queue. The web's key.
  public static let alwaysSteerKey = "omnigent:always-steer"
}

// MARK: - ComposerConfiguration

/// Where the agent picker lists an agent, as the web's new-session picker groups them.
nonisolated public enum AgentPickerGroup: Hashable, Sendable {
  /// "Harnesses", inline (Claude Code, Cursor, Codex).
  case harness
  /// "Harnesses", under "Other…".
  case otherHarness
  /// "Agents", inline (built-in composed agents).
  case agent
  /// "Agents", under "Other…" (custom and the user's own agents).
  case custom
}

/// Smart Routing (cost routing) in the model picker: the router picks the model and effort each
/// turn while it is on.
nonisolated public enum SmartRoutingState: Hashable, Sendable {
  /// The server or the session does not offer it; the picker hides the toggle.
  case unavailable
  /// Offered and off.
  case disabled
  /// Offered and on.
  case enabled
}

/// The agent, model and reasoning picker the composer shows, in that order. Defaults are always
/// shown as what they resolve to ("Default (GPT-5.2 Codex)"), or "Agent default" when unknown.
nonisolated public struct ComposerConfiguration: Hashable, Sendable {
  /// The current harness, for its glyph.
  public var harness: String?
  /// The agent's display name, for example "Codex".
  public var agentName: String?
  /// Harnesses the session may switch to; empty hides the agent section.
  public var harnessChoices: [HarnessChoice]
  /// The selected agent id among ``harnessChoices``.
  public var selectedAgentId: String?
  /// Picker rows for the selected agent. Hidden rows are not shown.
  public var modelOptions: [ModelOption]
  /// The selected model id; `nil` is the agent's default.
  public var selectedModelId: String?
  /// The model the agent runs when none is chosen, when the server reports it.
  public var baseModel: String?
  /// The current session names its running model from terminal reports.
  public var usesModelReport = false
  /// The selected reasoning effort; `nil` is the model's default.
  public var selectedEffort: String?
  /// Terminal observation. An older server supplies only the configured effort.
  public var reportedEffort: ReportedValue?
  /// The configuration is being applied.
  public var isApplying: Bool
  /// Why the model catalog could not load, if it failed.
  public var errorMessage: String?
  /// Picker groups by agent id; empty lists the agents flat under "Agent".
  public var agentGroups: [String: AgentPickerGroup] = [:]
  /// Smart Routing's toggle in the picker.
  public var smartRouting = SmartRoutingState.unavailable
  /// Why the session takes no agent, model, routing or effort change now (a turn is running or
  /// a request is waiting); `nil` when it takes them.
  public var busyReason: String?

  /// Whether a choice made now would be sent: no change is in flight and the session is free.
  public var acceptsChanges: Bool { !isApplying && busyReason == nil }

  /// The web's name for Smart Routing, which the chip shows while it is on.
  public static let smartRoutingTitle = "Smart Routing"

  /// Smart Routing is on: the router picks the model and effort.
  public var isSmartRoutingOn: Bool { smartRouting == .enabled }

  /// The model the picker checks: none while Smart Routing picks it.
  public var pickedModelId: String? {
    if isSmartRoutingOn || (usesModelReport && selectedModelId == nil) { return Self.noSelection }
    return selectedModelId
  }

  /// The effort the picker checks: none while Smart Routing picks it.
  public var pickedEffort: String? {
    if isSmartRoutingOn { return Self.noSelection }
    return observedSelection
  }

  private var observedSelection: String? {
    switch reportedEffort {
    case .value(let effort): effort
    case .harnessDefault: nil
    case .notReported: Self.noSelection
    case nil: selectedEffort
    }
  }

  /// A picker selection no row has, so no row is checked while the selection is unknown.
  private static let noSelection = "\u{0}smart-routing"

  /// Creates a configuration.
  /// - Parameters:
  ///   - harness: Harness id.
  ///   - agentName: Agent display name.
  ///   - harnessChoices: Switchable harnesses.
  ///   - selectedAgentId: Selected agent.
  ///   - modelOptions: Model rows.
  ///   - selectedModelId: Selected model.
  ///   - baseModel: The default model, when reported.
  ///   - selectedEffort: Selected effort.
  ///   - isApplying: Being applied.
  ///   - errorMessage: Catalog error.
  public init(
    harness: String? = nil, agentName: String? = nil, harnessChoices: [HarnessChoice] = [],
    selectedAgentId: String? = nil, modelOptions: [ModelOption] = [],
    selectedModelId: String? = nil, baseModel: String? = nil, selectedEffort: String? = nil,
    isApplying: Bool = false, errorMessage: String? = nil
  ) {
    self.harness = harness
    self.agentName = agentName
    self.harnessChoices = harnessChoices
    self.selectedAgentId = selectedAgentId
    self.modelOptions = modelOptions
    self.selectedModelId = selectedModelId
    self.baseModel = baseModel
    self.selectedEffort = selectedEffort
    self.isApplying = isApplying
    self.errorMessage = errorMessage
  }

  /// The selected agent row.
  public var selectedAgent: HarnessChoice? {
    guard let selectedAgentId else { return nil }
    return harnessChoices.first { $0.id == selectedAgentId }
  }

  /// The agent's name: the reported name, else the selected row's, else the harness's label.
  public var agentTitle: String {
    (agentName ?? selectedAgent?.name).map { HarnessAppearance.agentName($0, harness: harness) }
      ?? HarnessAppearance(harness: harness).label
  }

  /// Models the picker offers.
  public var visibleModels: [ModelOption] { modelOptions.filter { !$0.hidden } }

  /// The selected model row.
  public var selectedModel: ModelOption? {
    guard let selectedModelId else { return nil }
    return modelOptions.first { $0.id == selectedModelId }
  }

  /// The row the agent marks as its default.
  public var defaultModel: ModelOption? { modelOptions.first(where: \.isDefault) }

  /// What "Default" resolves to: the default row's name, else the reported base model (by its
  /// row's name when there is one). `nil` when unknown.
  public var resolvedDefaultModelName: String? {
    if let defaultModel { return defaultModel.label }
    guard !usesModelReport, let baseModel, !baseModel.isEmpty else { return nil }
    return modelOptions.first { $0.id == baseModel || $0.model == baseModel }?.label ?? baseModel
  }

  /// The default model's menu title: "Default (GPT-5.2 Codex)", or "Agent default".
  public var defaultModelTitle: String {
    resolvedDefaultModelName.map { "Default (\($0))" } ?? "Agent default"
  }

  /// The model the chip names: the choice, else what the default resolves to.
  public var modelTitle: String {
    if usesModelReport, let reported = baseModel {
      let label = selectedModel?.label ?? reported
      return isSmartRoutingOn ? "\(label) · \(Self.smartRoutingTitle)" : label
    }
    if isSmartRoutingOn { return Self.smartRoutingTitle }
    if usesModelReport { return "Model not reported" }
    return selectedModel?.label ?? selectedModelId ?? resolvedDefaultModelName ?? "Agent default"
  }

  /// The model after the current one in the picker, wrapping (Control-Option-M); `nil` with
  /// fewer than two models.
  public var nextModelID: String? {
    let models = visibleModels
    guard models.count > 1 else { return nil }
    let current = effectiveModel.flatMap { model in
      models.firstIndex { $0.id == model.id }
    }
    return models[current.map { ($0 + 1) % models.count } ?? 0].id
  }

  /// The effort after the current one, wrapping (Control-Option-E); `nil` with fewer than two.
  public var nextEffort: String? {
    guard efforts.count > 1 else { return nil }
    let current = (observedSelection ?? defaultEffort).flatMap { efforts.firstIndex(of: $0) }
    return efforts[current.map { ($0 + 1) % efforts.count } ?? 0]
  }

  /// The model is the agent's default rather than a choice (the chip dims it).
  public var isModelInherited: Bool { selectedModelId == nil && !isSmartRoutingOn }

  /// The selected model, else the default one: the row whose efforts apply.
  public var effectiveModel: ModelOption? {
    usesModelReport ? selectedModel : (selectedModel ?? defaultModel)
  }

  /// Efforts the selected (or default) model supports.
  public var efforts: [String] { effectiveModel?.supportedReasoningEfforts ?? [] }

  /// The effective model's default effort, when reported.
  public var defaultEffort: String? { effectiveModel?.defaultReasoningEffort }

  /// The default effort's menu title: "Default (Medium)", or "Agent default".
  public var defaultEffortTitle: String {
    defaultEffort.map { "Default (\(Self.effortLabel($0)))" } ?? "Agent default"
  }

  /// The effort the chip names, or `nil` when the model has no effort choice.
  public var effortTitle: String? {
    switch reportedEffort {
    case .value(let effort): return Self.effortLabel(effort)
    case .harnessDefault: return defaultEffortTitle
    case .notReported: return "Effort not reported"
    case nil: break
    }
    if isSmartRoutingOn { return nil }
    let effort = selectedEffort ?? (efforts.isEmpty ? nil : defaultEffort)
    guard let effort else { return nil }
    let label = Self.effortLabel(effort)
    return usesModelReport ? "\(label) (configured)" : label
  }

  /// `Agent · Model · Effort`, for the chip's help and accessibility.
  public var title: String {
    [agentTitle, modelTitle, effortTitle].compactMap(\.self).joined(separator: " \u{00B7} ")
  }

  /// Whether `model` (`nil`: the default) can be chosen for the selected agent.
  /// - Parameter model: A model id.
  /// - Returns: Whether it is offered.
  public func canSelect(model: String?) -> Bool {
    guard let model else { return true }
    return visibleModels.contains { $0.id == model }
  }

  /// The effort to keep after choosing `model`: the current one when the new model supports it
  /// (or reports no efforts), else the default.
  /// - Parameter model: The new model id, `nil` for the default.
  /// - Returns: The effort to keep.
  public func effortKept(selecting model: String?) -> String? {
    guard let selectedEffort else { return nil }
    let row = model.flatMap { id in modelOptions.first { $0.id == id } } ?? defaultModel
    guard let supported = row?.supportedReasoningEfforts, !supported.isEmpty else {
      return selectedEffort
    }
    return supported.contains(selectedEffort) ? selectedEffort : nil
  }

  /// This configuration with choices the selected agent does not offer reset to the defaults.
  public var validated: Self {
    var copy = self
    if !canSelect(model: selectedModelId) { copy.selectedModelId = nil }
    if let effort = copy.selectedEffort, !copy.efforts.isEmpty, !copy.efforts.contains(effort) {
      copy.selectedEffort = nil
    }
    return copy
  }

  /// The web's effort labels: "Low", "Medium", "High", "xHigh", "Max".
  /// - Parameter effort: The wire value.
  /// - Returns: The label.
  public static func effortLabel(_ effort: String) -> String {
    switch effort.lowercased() {
    case "xhigh", "x-high", "extra_high": "xHigh"
    default: effort.prefix(1).uppercased() + effort.dropFirst()
    }
  }
}

/// What a send does now: the composer says it before the user presses Send.
nonisolated public enum ComposerSendIntent: Hashable, Sendable {
  /// Sends (nothing is running).
  case send
  /// Sends now into the running turn.
  case steer
  /// Waits in the queue and sends after the running turn.
  case queue

  /// What happens, for the label next to Send; `nil` when it simply sends.
  public var label: String? {
    switch self {
    case .send: nil
    case .steer: "Send now \u{00B7} steer"
    case .queue: "Queued \u{00B7} after this turn"
    }
  }

  /// What a send does in this state. Queued messages keep their order, so a send joins the
  /// queue while it has items. While a turn runs, a harness that takes mid-turn input steers
  /// (Omnigent's default); otherwise the message is queued.
  /// - Parameters:
  ///   - isRunning: A turn is running.
  ///   - canSteer: The harness takes mid-turn input.
  ///   - hasQueue: Messages are already queued.
  ///   - canQueue: The host keeps a queue.
  ///   - prefersSteer: Steer rather than queue while a turn runs.
  /// - Returns: The intent.
  public static func resolve(
    isRunning: Bool, canSteer: Bool, hasQueue: Bool, canQueue: Bool, prefersSteer: Bool = true
  ) -> Self {
    guard canQueue else { return isRunning && canSteer ? .steer : .send }
    if hasQueue { return .queue }
    guard isRunning else { return .send }
    return canSteer && prefersSteer ? .steer : .queue
  }

  /// The other choice while a turn runs (the Send button's menu and Option-Return), if any.
  /// - Parameters:
  ///   - canSteer: The harness takes mid-turn input.
  ///   - canQueue: The host keeps a queue.
  /// - Returns: The alternative.
  public func alternative(canSteer: Bool, canQueue: Bool) -> Self? {
    switch self {
    case .send: nil
    case .steer: canQueue ? .queue : nil
    case .queue: canSteer ? .steer : nil
    }
  }
}

// MARK: - ComposerAttachmentInput

/// Something the user added to the composer. The host reads, checks and stages it with the core's
/// attachment policy; the composer only collects it.
nonisolated public enum ComposerAttachmentInput: Hashable, Sendable {
  /// A file URL from the importer, a drop or a paste. Importer URLs are security scoped: the host
  /// must call `startAccessingSecurityScopedResource()` while it reads the file.
  case file(url: URL)
  /// Raw bytes from the photo picker or a pasted image.
  case data(Data, suggestedName: String, contentType: UTType)

  /// The name shown if reading the file fails.
  public var suggestedName: String {
    switch self {
    case .file(let url): url.lastPathComponent
    case .data(_, let name, _): name
    }
  }

  /// The bytes and name passed to the host's attachment policy.
  public struct Contents {
    /// Original filename.
    public let name: String
    /// MIME type reported by the system, when known.
    public let mediaType: String?
    /// The bytes to attach.
    public let data: Data
  }

  /// Reads a picked or pasted file under its security scope, or returns the supplied bytes.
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

/// One host in the Host chip's menu.
nonisolated public struct ComposerHost: Hashable, Sendable, Identifiable {
  /// Where it runs.
  public enum Kind: Hashable, Sendable {
    /// A managed cloud sandbox.
    case cloud
    /// One of the user's machines.
    case machine
  }

  /// Host id.
  public var id: String
  /// Display name.
  public var name: String
  /// Cloud or machine.
  public var kind: Kind
  /// Online.
  public var isOnline: Bool

  /// Creates a host.
  /// - Parameters:
  ///   - id: Id.
  ///   - name: Name.
  ///   - kind: Kind.
  ///   - isOnline: Online.
  public init(id: String, name: String, kind: Kind, isOnline: Bool) {
    self.id = id
    self.name = name
    self.kind = kind
    self.isOnline = isOnline
  }
}

/// The Host chip: the hosts offered and the selected one.
nonisolated public struct ComposerHosts: Hashable, Sendable {
  /// Hosts, in any order; the menu groups them into Cloud, My machines and Offline hosts.
  public var hosts: [ComposerHost]
  /// The selected host id.
  public var selectedID: String?
  /// The host can only change on a new session.
  public var isLocked: Bool

  /// Creates the chip state.
  /// - Parameters:
  ///   - hosts: Hosts.
  ///   - selectedID: Selected host.
  ///   - isLocked: Fixed for this session.
  public init(hosts: [ComposerHost], selectedID: String?, isLocked: Bool = false) {
    self.hosts = hosts
    self.selectedID = selectedID
    self.isLocked = isLocked
  }

  /// The selected host.
  public var selected: ComposerHost? { hosts.first { $0.id == selectedID } }
}

// MARK: - ComposerHistory

/// What the composer's Up and Down arrows and ⌘Return reach beyond the draft. Read on the key
/// press, never while rendering.
public struct ComposerHistoryActions {
  /// The user's earlier prompts in this session, oldest first.
  public var prompts: (@MainActor () -> [String])?
  /// Takes the newest queued message out of the queue to edit it; `nil` when none is queued.
  public var takeLastQueued: (@MainActor () -> String?)?
  /// Sends every queued message now, oldest first, steering the running turn.
  public var sendAllQueued: (@MainActor () -> Void)?

  /// Creates the actions.
  /// - Parameters:
  ///   - prompts: Earlier prompts, oldest first.
  ///   - takeLastQueued: Pulls the newest queued message back into the field.
  ///   - sendAllQueued: Sends the whole queue now.
  public init(
    prompts: (@MainActor () -> [String])? = nil,
    takeLastQueued: (@MainActor () -> String?)? = nil,
    sendAllQueued: (@MainActor () -> Void)? = nil
  ) {
    self.prompts = prompts
    self.takeLastQueued = takeLastQueued
    self.sendAllQueued = sendAllQueued
  }
}

/// Up and Down through earlier prompts, as a shell does: Up from an empty field shows the
/// newest, each Up an older one, Down a newer one and finally the text the field had. Typing
/// ends browsing.
struct PromptRecall: Equatable {
  /// How far back the shown prompt is (0 is the newest); `nil` while not browsing.
  private(set) var offset: Int?
  /// The field's text before browsing.
  private var stash = ""
  /// The prompt last put in the field.
  private var shown: String?

  /// Whether the field shows a recalled prompt the user has not edited.
  func isBrowsing(_ draft: String) -> Bool { offset != nil && draft == shown }

  /// The next older prompt, or `nil` when there is none or the field holds other text.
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

  /// The next newer prompt, then the text the field had; `nil` while not browsing.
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
