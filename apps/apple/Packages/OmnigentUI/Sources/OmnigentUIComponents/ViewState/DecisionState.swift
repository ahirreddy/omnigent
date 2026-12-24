public import OmnigentCoreFFI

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

nonisolated extension NativeDelivery {
  /// Where delivery stands.
  public typealias State = NativeDeliveryState
  /// The verdict being delivered.
  public typealias Verdict = DeliveredVerdict
}

nonisolated extension PermissionOptions {
  /// The files an edit would change, when the core provides them.
  public var files: [DecisionFileChange] {
    get { fileChanges }
    set { fileChanges = newValue }
  }

  /// Whether accepting with `mode` persistence was offered (Codex modes, or Antigravity's
  /// always-allow pattern). Mirrors `PermissionOptions::offers_persist`.
  public func offersPersist(_ mode: PersistMode) -> Bool {
    persistModes.contains(mode) || antigravity?.alwaysAllowPattern != nil
  }
}

/// A decision card, wrapping the core's ``OmnigentCoreFFI/DecisionCard`` with the resolved
/// requester display name for mirrored child requests. A pending card is never hidden.
@dynamicMemberLookup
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
  /// The request needs someone to complete a step in a browser tab.
  public var needsBrowser: Bool {
    get { core.browserHandoff != nil }
    set {
      core.browserHandoff =
        newValue ? (core.browserHandoff ?? BrowserHandoffPage(remote: false, tabId: "")) : nil
    }
  }

  /// Forwards mutable core decision card properties.
  public subscript<Value>(
    dynamicMember keyPath: WritableKeyPath<OmnigentCoreFFI.DecisionCard, Value>
  ) -> Value {
    get { core[keyPath: keyPath] }
    set { core[keyPath: keyPath] = newValue }
  }

  /// Forwards read-only core decision card properties.
  public subscript<Value>(dynamicMember keyPath: KeyPath<OmnigentCoreFFI.DecisionCard, Value>)
    -> Value
  {
    core[keyPath: keyPath]
  }

  /// Creates a card directly from the core payload.
  public init(_ core: OmnigentCoreFFI.DecisionCard) {
    self.core = core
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
}

// MARK: - DecisionFormProblem

/// A problem the core's form validator found, and the field it is about (the core's `FormProblem`).
public typealias DecisionFormProblem = OmnigentCoreFFI.FormProblem

nonisolated extension FormProblem {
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
}
