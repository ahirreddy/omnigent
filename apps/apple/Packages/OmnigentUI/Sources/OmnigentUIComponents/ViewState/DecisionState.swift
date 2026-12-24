public import OmnigentCoreFFI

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
  public init(_ core: OmnigentCoreFFI.DecisionCard) {
    self.core = core
    self.requesterName = nil
  }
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
    case .approveAllEdits, .approveAutoMode, .approveDirectories, .approveRemembering,
      .approveCommandPolicy, .approvePersist, .approveSuggestions:
      true
    case .approvePlanMode(let mode): mode != .default && mode != .plan
    case .approve, .decline, .cancel, .answer, .form, .formWithNotes, .declineWithFeedback: false
    }
  }
}
/// Where one decision card stands in the UI.
nonisolated public enum DecisionPhase: Hashable, Sendable {
  case pending
  case resolving
  case answered(summary: String, values: [String: ElicitationValue] = [:])
  case failed(message: String)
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
