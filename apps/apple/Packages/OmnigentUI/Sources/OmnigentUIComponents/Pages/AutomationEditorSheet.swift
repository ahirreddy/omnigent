public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Creates or edits an automation in the web dialog's order: the name as the title; for a new
/// one, the trigger type and its schedule; the instructions or a trigger's form; where it runs,
/// its agent and permissions; then the optional Advanced settings (model and effort, session
/// continuity, MCP services, the schedule's end, workspace, project and cost limit). Both
/// platforms draw it as a native form: a sheet with Cancel and Create at its bottom right on a
/// Mac, and with them in the bar on iOS.
public struct AutomationEditorSheet {
  @NativeValue var draft: AutomationDraftState
  let context: AutomationEditorContext
  let save: @MainActor () -> Void
  let cancel: @MainActor () -> Void

  /// Creates the sheet.
  /// - Parameters:
  ///   - draft: The fields.
  ///   - context: What the editor offers, server support and the save state.
  ///   - save: Save the fields.
  ///   - cancel: Close without saving.
  public init(
    draft: NativeValue<AutomationDraftState>, context: AutomationEditorContext,
    save: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void
  ) {
    _draft = draft
    self.context = context
    self.save = save
    self.cancel = cancel
  }

  /// Builds the form for creating or editing an automation.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    AutomationEditorForm(self, in: context)
  }

  /// Updates the available choices and validation feedback in the editor.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? AutomationEditorForm)?.show(self, in: context)
  }

  var title: String {
    if draft.sourceSessionID != nil, !context.isEditing {
      return "New automation from \u{201C}\(draft.sourceSessionTitle ?? "this session")\u{201D}"
    }
    return context.isEditing ? "Edit automation" : "New automation"
  }

  var saveTitle: String { context.isEditing ? "Save changes" : "Create" }

  /// Save follows ``saveBlockedReason``, so the button and what it says can't disagree.
  var canSave: Bool { !context.isSaving && saveBlockedReason == nil }

  /// Why Save is off: the first of ``saveBlockers``, which the disabled button explains.
  var saveBlockedReason: String? { saveBlockers.lazy.compactMap(\.self).first }

  /// What keeps Save off, in the form's order (web `submitBlockers`).
  var saveBlockers: [String?] {
    let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let prompt = draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let missingInstructions =
      draft.trigger != nil
      ? context.triggerPrompt.isEmpty : draft.sourceSessionID == nil && prompt.isEmpty
    return [
      name.isEmpty ? "Enter a name in the field at the top." : nil,
      showsTypeRow && !isTrigger ? context.scheduleProblem : nil,
      missingInstructions
        ? (draft.trigger == nil
          ? "Add instructions." : "Fill in the trigger\u{2019}s required fields and instructions.")
        : nil,
      isTrigger && context.triggerScheduleUnsupported ? "Use a supported schedule." : nil,
      context.blocker,
      draft.agentID.isEmpty ? "Pick an agent." : nil,
      context.mcpProblem,
      scheduleInAdvanced ? context.scheduleProblem : nil,
      context.costLimitProblem,
    ]
  }

  /// A trigger polls on the server's interval, so its schedule stays out of the form.
  var isTrigger: Bool { draft.trigger != nil || draft.isTrigger }

  /// A new automation chooses its trigger type and schedule first; an edit or a session copy
  /// keeps its type, and its schedule moves under Advanced settings, as the web's.
  var showsTypeRow: Bool { !context.isEditing && draft.sourceSessionID == nil }

  /// An edit's schedule sits under Advanced settings, as the web's.
  var scheduleInAdvanced: Bool { !isTrigger && !showsTypeRow }

  var workspaceWithoutHost: Bool {
    !draft.runsInSandbox && draft.hostID.isEmpty
      && !draft.workspace.trimmingCharacters(in: .whitespaces).isEmpty
  }

  /// A problem whose explanation or fix is under Advanced settings.
  var advancedNeedsAttention: Bool {
    context.costLimitProblem != nil || workspaceWithoutHost
      || (context.mcpProblem != nil && context.mcpProblem != Self.loadingMcp)
      || (scheduleInAdvanced && context.scheduleProblem != nil)
  }

  private static let loadingMcp = "Loading MCP services\u{2026}"

  /// The schedule button's text, or that it needs attention, as the web's.
  var scheduleSummary: String {
    if context.scheduleProblem != nil { return "Needs attention" }
    if draft.schedule == nil, let kept = draft.keptRule { return kept }
    return context.describe(scheduleBinding.wrappedValue)
  }

  var scheduleBinding: NativeValue<ScheduleChoice> {
    NativeValue(
      get: { draft.schedule ?? ScheduleChoice() },
      set: { draft.schedule = $0 })
  }

  var promptLabel: String {
    if draft.workflow != nil { return "Additional instructions (optional)" }
    if draft.sourceSessionID != nil { return "Additional instructions" }
    return "Instructions"
  }

  var promptPlaceholder: String {
    if draft.workflow != nil { return "Leave empty to run the workflow as saved." }
    return draft.sourceSessionID != nil
      ? "Optional. For example: Use this week\u{2019}s data."
      : "What should the agent do each run?"
  }
}

/// The trigger's form, the session a copy starts from, and what the type row says.
extension AutomationEditorSheet {
  var triggerBinding: NativeValue<AutomationTriggerDraft> {
    NativeValue(
      get: { draft.trigger ?? AutomationTriggerDraft(source: "", event: "") },
      set: { draft.trigger = $0 })
  }

  var usesTriggerMcp: NativeValue<Bool> {
    NativeValue(
      get: { context.triggerMcp.map { draft.mcpServices.contains($0.id) } ?? false },
      set: { uses in
        guard let id = context.triggerMcp?.id else { return }
        draft.mcpServices.removeAll { $0 == id }
        if uses { draft.mcpServices.append(id) }
      })
  }

  func editAsPrompt() {
    draft.prompt = context.triggerPrompt
    draft.trigger = nil
  }

  var showsTriggerForm: Bool { context.trigger != nil && draft.trigger != nil }

  func startsFrom(in environment: NativeViewContext) -> NativeView? {
    guard let title = draft.sourceSessionTitle, draft.sourceSessionID != nil else { return nil }
    let note =
      context.isEditing
      ? "Each run starts with a copy of this session’s history."
      : "Each run starts with a copy of this session’s history as of now."
    let name = contentLabel(title, font: environment.font(.body), color: environment.controlAccent)
    return environment.formSection(
      "Starts from",
      views: [
        name.named("automation-source-session"),
        environment.formDetail(note),
      ])
  }

  var triggersUnavailable: Bool {
    showsTypeRow && context.triggerTypes.isEmpty && draft.trigger == nil
  }
}
