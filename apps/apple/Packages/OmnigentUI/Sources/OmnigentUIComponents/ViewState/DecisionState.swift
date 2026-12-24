public import OmnigentCoreFFI

// `execPolicyAmendment` mirrors the core's `Option<Vec<String>>`: `nil` means no policy was
// offered; a response must echo an offered policy exactly.
// swiftlint:disable discouraged_optional_collection

/// What a card asks for (the core's `DecisionKind`).
public typealias DecisionKind = OmnigentCoreFFI.DecisionKind

/// A permission mode an approval can switch the agent to (the core's `PermissionMode`).
public typealias PermissionMode = OmnigentCoreFFI.PermissionMode

/// One update a request offers to apply with an approval (the core's `PermissionSuggestion`).
public typealias PermissionSuggestion = OmnigentCoreFFI.PermissionSuggestion

/// Codex and Antigravity persistence scopes (the core's `PersistMode`).
public typealias PersistMode = OmnigentCoreFFI.PersistMode

/// A Codex command approval (the core's `CommandApproval`).
public typealias CommandApproval = OmnigentCoreFFI.CommandApproval

/// Antigravity permission details (the core's `AntigravityPermission`).
public typealias AntigravityPermission = OmnigentCoreFFI.AntigravityPermission

/// A verdict a native terminal applies and confirms (the core's `NativeDelivery`).
public typealias NativeDelivery = OmnigentCoreFFI.NativeDelivery

/// Permission choices the request advertises beyond approve and decline (the core's `PermissionOptions`).
public typealias PermissionOptions = OmnigentCoreFFI.PermissionOptions

/// One form answer (the core's `ElicitationValue`).
public typealias ElicitationValue = OmnigentCoreFFI.ElicitationValue

/// What the user chose (the core's `DecisionResponse`).
public typealias DecisionResponse = OmnigentCoreFFI.DecisionResponse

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

nonisolated extension PermissionSuggestion {
  /// Creates a non-persistent suggestion.
  public init(label: String) {
    self.init(label: label, persists: false)
  }
}

nonisolated extension CommandApproval {
  /// Creates a command approval without directory or reason.
  public init(command: String) {
    self.init(command: command, cwd: nil, reason: nil)
  }

  /// Creates a command approval with a working directory.
  public init(command: String, cwd: String?) {
    self.init(command: command, cwd: cwd, reason: nil)
  }

  /// Creates a command approval with a reason.
  public init(command: String, reason: String?) {
    self.init(command: command, cwd: nil, reason: reason)
  }
}

nonisolated extension AntigravityPermission {
  /// Creates empty Antigravity details.
  public init() {
    self.init(actionDescription: nil, alwaysAllowPattern: nil)
  }

  /// Creates Antigravity details with an action description.
  public init(actionDescription: String?) {
    self.init(actionDescription: actionDescription, alwaysAllowPattern: nil)
  }

  /// Creates Antigravity details with an always-allow pattern.
  public init(alwaysAllowPattern: String?) {
    self.init(actionDescription: nil, alwaysAllowPattern: alwaysAllowPattern)
  }
}

nonisolated extension NativeDelivery {
  /// Where delivery stands.
  public typealias State = NativeDeliveryState
  /// The verdict being delivered.
  public typealias Verdict = DeliveredVerdict

  /// Creates a delivery without a sent verdict.
  public init(state: NativeDeliveryState, attempt: String) {
    self.init(state: state, attempt: attempt, verdict: nil)
  }
}

nonisolated extension PermissionOptions {
  /// The files an edit would change, when the core provides them.
  public var files: [DecisionFileChange] {
    get { fileChanges }
    set { fileChanges = newValue }
  }

  /// Creates permission options with UI defaults.
  public init(
    allowAllEdits: Bool = false, allowAutoMode: Bool = false,
    permissionDirectories: [String] = [], rememberLabel: String? = nil, plan: String? = nil,
    command: CommandApproval? = nil, execPolicyAmendment: [String]? = nil,
    persistModes: [PersistMode] = [], antigravity: AntigravityPermission? = nil,
    files: [DecisionFileChange] = [], suggestions: [PermissionSuggestion] = [],
    planModes: [PermissionMode] = [], nativeDelivery: NativeDelivery? = nil
  ) {
    self.init(
      allowAllEdits: allowAllEdits, allowAutoMode: allowAutoMode,
      permissionDirectories: permissionDirectories, rememberLabel: rememberLabel, plan: plan,
      command: command, execPolicyAmendment: execPolicyAmendment, persistModes: persistModes,
      antigravity: antigravity, fileChanges: files, suggestions: suggestions,
      planModes: planModes, nativeDelivery: nativeDelivery)
  }

  /// Whether accepting with `mode` persistence was offered (Codex modes, or Antigravity's
  /// always-allow pattern). Mirrors `PermissionOptions::offers_persist`.
  public func offersPersist(_ mode: PersistMode) -> Bool {
    persistModes.contains(mode) || antigravity?.alwaysAllowPattern != nil
  }
}

/// A decision card, wrapping the core's ``OmnigentCoreFFI/DecisionCard`` with the resolved
/// requester display name for mirrored child requests. A pending card is never hidden.
nonisolated public struct DecisionCard: Hashable, Sendable, Identifiable {
  /// The core decision card payload.
  public var core: OmnigentCoreFFI.DecisionCard
  /// The requester's display name when this account can establish its ancestry.
  public var requesterName: String?

  /// The elicitation id.
  public var id: String {
    get { core.id }
    set { core.id = newValue }
  }
  /// The session whose stream or snapshot carried the card.
  public var carryingSessionId: String {
    get { core.carryingSessionId }
    set { core.carryingSessionId = newValue }
  }
  /// The session to resolve on (a child's id for a mirrored card).
  public var targetSessionId: String {
    get { core.targetSessionId }
    set { core.targetSessionId = newValue }
  }
  /// Headline.
  public var title: String {
    get { core.title }
    set { core.title = newValue }
  }
  /// Body text.
  public var detail: String {
    get { core.detail }
    set { core.detail = newValue }
  }
  /// The agent's or policy's message on its own, when the core separates it from ``detail``.
  public var message: String? {
    get { core.message }
    set { core.message = newValue }
  }
  /// The gated tool call's input, formatted, when the core separates it from ``detail``.
  public var toolInput: String? {
    get { core.toolInput }
    set { core.toolInput = newValue }
  }
  /// What it asks for.
  public var kind: DecisionKind {
    get { core.kind }
    set { core.kind = newValue }
  }
  /// Extra approval choices.
  public var permissions: PermissionOptions {
    get { core.permissions }
    set { core.permissions = newValue }
  }
  /// The policy phase, when sent.
  public var phase: String? {
    get { core.phase }
    set { core.phase = newValue }
  }
  /// The policy name, when sent.
  public var policyName: String? {
    get { core.policyName }
    set { core.policyName = newValue }
  }
  /// A decline can carry feedback the agent receives.
  public var acceptsFeedback: Bool {
    get { core.acceptsFeedback }
    set { core.acceptsFeedback = newValue }
  }
  /// The user answered locally and the server has not confirmed yet.
  public var answered: Bool {
    get { core.answered }
    set { core.answered = newValue }
  }
  /// The request needs someone to complete a step in a browser tab.
  public var needsBrowser: Bool {
    get { core.browserHandoff != nil }
    set {
      core.browserHandoff =
        newValue ? (core.browserHandoff ?? BrowserHandoffPage(remote: false, tabId: "")) : nil
    }
  }
  /// The agent keeps working while the card waits (a non-blocking question).
  public var agentKeepsWorking: Bool {
    get { core.agentKeepsWorking }
    set { core.agentKeepsWorking = newValue }
  }

  /// Creates a card directly from the core payload.
  public init(_ core: OmnigentCoreFFI.DecisionCard) {
    self.core = core
    self.requesterName = nil
  }

  /// Creates a card from UI values.
  public init(
    id: String, carryingSessionId: String, targetSessionId: String? = nil, title: String,
    detail: String, kind: DecisionKind, permissions: PermissionOptions = PermissionOptions(),
    phase: String? = nil, policyName: String? = nil, acceptsFeedback: Bool = false,
    answered: Bool = false, message: String? = nil, toolInput: String? = nil,
    agentKeepsWorking: Bool = false
  ) {
    self.core = OmnigentCoreFFI.DecisionCard(
      id: id, carryingSessionId: carryingSessionId,
      targetSessionId: targetSessionId ?? carryingSessionId, title: title, detail: detail,
      message: message, toolInput: toolInput, kind: kind, permissions: permissions, phase: phase,
      policyName: policyName, acceptsFeedback: acceptsFeedback, answered: answered,
      agentKeepsWorking: agentKeepsWorking)
    self.requesterName = nil
  }
}

nonisolated extension DecisionResponse {
  /// A short past-tense description, for the answered state and VoiceOver.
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
    case .approvePlanMode(let mode):
      switch mode {
      case .auto: "Plan approved \u{00B7} auto mode"
      case .acceptEdits: "Plan approved \u{00B7} edits accepted"
      case .bypassPermissions: "Plan approved \u{00B7} permissions bypassed"
      case .default, .plan, .dontAsk: "Plan approved"
      }
    case .declineWithFeedback: "Rejected · reply sent to the agent"
    }
  }

  /// Whether the response changes approval behavior beyond this one request.
  public var changesStandingPermissions: Bool {
    switch self {
    case .approveAllEdits, .approveAutoMode, .approveDirectories, .approveRemembering,
      .approveCommandPolicy, .approvePersist, .approveSuggestions:
      true
    // Leaving plan mode for a mode that still asks before edits changes nothing standing.
    case .approvePlanMode(let mode):
      mode != .default && mode != .plan
    case .approve, .decline, .cancel, .answer, .form, .formWithNotes, .declineWithFeedback:
      false
    }
  }
}

/// Where one card stands in the UI.
nonisolated public enum DecisionPhase: Hashable, Sendable {
  /// Waiting for the user.
  case pending
  /// A response is being sent.
  case resolving
  /// The response was sent; the server has not confirmed yet.
  case answered(summary: String, values: [String: ElicitationValue] = [:])
  /// Sending failed. Nothing was resolved; the card stays answerable.
  case failed(message: String)
}

// swiftlint:enable discouraged_optional_collection

// MARK: - DecisionFormState

/// One choice a form field offers (the core's `FormOption`).
public typealias FormOption = OmnigentCoreFFI.FormOption

/// The native control a field needs (the core's `FieldKind`).
public typealias FieldKind = OmnigentCoreFFI.FieldKind

/// A format a text field's answer must match (the core's `TextFormat`).
public typealias TextFormat = OmnigentCoreFFI.TextFormat

/// One form field (the core's `FormField`).
public typealias FormField = OmnigentCoreFFI.FormField

nonisolated extension FormOption: @retroactive Identifiable {
  /// The option's identity is its value; values are unique within a field.
  public var id: String { value }

  /// Creates an option whose display label defaults to its value.
  public init(value: String, detail: String = "", preview: String = "") {
    self.init(value: value, label: value, detail: detail, preview: preview)
  }

  /// Creates an option with a custom display label and optional preview.
  public init(value: String, label: String, preview: String = "") {
    self.init(value: value, label: label, detail: "", preview: preview)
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
  /// The field's identity is its key.
  public var id: String { key }

  /// Whether any option shows a preview.
  public var hasPreviews: Bool { options.contains { !$0.preview.isEmpty } }

  /// Creates a field with UI defaults for omitted constraints.
  public init(
    key: String, title: String, detail: String = "", kind: FieldKind, required: Bool = true,
    options: [FormOption] = [], allowsCustom: Bool = false, isSecret: Bool = false,
    exactText: Bool = false, minimum: Double? = nil, maximum: Double? = nil,
    maxLength: UInt64? = nil, minItems: UInt64? = nil, maxItems: UInt64? = nil,
    format: TextFormat? = nil, defaultValue: ElicitationValue? = nil,
    acceptsNotes: Bool = false
  ) {
    self.init(
      key: key, title: title, detail: detail, kind: kind, required: required, options: options,
      allowsCustom: allowsCustom, isSecret: isSecret, exactText: exactText, minimum: minimum,
      maximum: maximum, minLength: nil, maxLength: maxLength, minItems: minItems,
      maxItems: maxItems, format: format, defaultValue: defaultValue, acceptsNotes: acceptsNotes)
  }
}

// MARK: - DecisionFormProblem

/// A problem the core's form validator found, and the field it is about (the core's `FormProblem`).
public typealias DecisionFormProblem = OmnigentCoreFFI.FormProblem

nonisolated extension FormProblem {
  /// Creates a problem.
  public init(message: String, fieldKey: String? = nil) {
    self.init(fieldKey: fieldKey, message: message)
  }

  /// The field to show the problem under: the one with ``fieldKey``. Without a key (an older
  /// validator), the field whose title the message names.
  func field(in fields: [FormField]) -> FormField? {
    guard let fieldKey else { return FormDraft.field(for: message, in: fields) }
    return fields.first { $0.key == fieldKey }
  }
}

// MARK: - DecisionFileChange

/// One file an edit approval would change, with line counts when known (the core's `EditedFile`).
public typealias DecisionFileChange = OmnigentCoreFFI.EditedFile

nonisolated extension EditedFile: @retroactive Identifiable {
  /// What happens to a file.
  public typealias Kind = EditKind

  /// The path identifies the file.
  public var id: String { path }

  /// Lines added, when known.
  public var added: Int? {
    get { linesAdded.map(Int.init) }
    set { linesAdded = newValue.map { UInt32(max(0, $0)) } }
  }

  /// Lines removed, when known.
  public var removed: Int? {
    get { linesRemoved.map(Int.init) }
    set { linesRemoved = newValue.map { UInt32(max(0, $0)) } }
  }

  /// Creates a file change from UI counts.
  public init(path: String, added: Int? = nil, removed: Int? = nil, kind: EditKind? = nil) {
    self.init(
      path: path, kind: kind,
      linesAdded: added.map { UInt32(max(0, $0)) },
      linesRemoved: removed.map { UInt32(max(0, $0)) })
  }
}
