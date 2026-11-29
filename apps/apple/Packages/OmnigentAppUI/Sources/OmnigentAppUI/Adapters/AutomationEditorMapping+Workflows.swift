import Foundation
import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// A run of a saved workflow: the message it sends, and whether it needs a session of its own.
extension AutomationsMapping {
  /// A new automation that runs `workflow` as saved (web `lockedWorkflow`): named for it, with a
  /// new session each run, as a workflow's runs need.
  static func workflowDraft(
    _ workflow: SavedWorkflow, catalog: OmnigentCoreFFI.CreationCatalog?
  ) -> AutomationDraftState {
    var draft = newDraft(catalog: catalog)
    draft.name = workflow.name
    draft.continuesSession = false
    draft.workflow = AutomationOption(id: workflow.id, name: workflow.name)
    draft.workflowLocked = true
    return draft
  }

  /// A saved workflow's run reopens as its Workflow, with any additional instructions: the
  /// workflow goes in `draft`, and the instructions left are returned (`text` when it runs none).
  static func openWorkflow(
    _ text: String, stored: Automation? = nil, in draft: inout AutomationDraftState
  ) -> String {
    let parsed = parseSavedWorkflowMessage(text: text)
    guard let id = stored?.workflowId ?? parsed?.id else { return text }
    let name = parsed?.id == id ? parsed?.name : nil
    let details = stored?.workflowId == nil ? parsed?.details ?? "" : stored?.workflowDetails ?? ""
    draft.workflow = AutomationOption(id: id, name: name ?? "Saved workflow")
    draft.workflowDetailsID = details.isEmpty ? nil : id
    return details
  }

  /// `text` as the message that runs the draft's workflow, which keeps it as additional
  /// instructions only while the form shows them (the web's `withWorkflow`).
  static func withWorkflow(_ text: String, draft: AutomationDraftState, skillPrefix: String)
    -> String
  {
    guard let workflow = draft.workflow else { return text }
    return savedWorkflowMessage(
      skillPrefix: skillPrefix, workflowId: workflow.id, workflowName: workflow.name,
      details: draft.showsInstructions ? text : "", reviewPlanFirst: false)
  }

  /// A polling trigger keeps its own prompt. Its workers can still run the workflow for each match.
  static func workflowChange(
    _ draft: AutomationDraftState, prompt: String, saved: Automation?, supported: Bool
  ) -> AutomationWorkflowChange? {
    guard supported else { return nil }
    let stop: AutomationWorkflowChange? = saved?.workflowId == nil ? nil : .clear
    if draft.trigger != nil || isTriggerPrompt(prompt: prompt) { return stop }
    let hasHeader = saved.map { stripTriggerHeader(prompt: $0.prompt) != $0.prompt } == true
    guard let workflow = draft.workflow, draft.systemPrompt == nil, !hasHeader else {
      return parseSavedWorkflowMessage(text: prompt) == nil ? stop : nil
    }
    let details =
      draft.showsInstructions ? draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    return .run(id: workflow.id, details: details)
  }

  /// Whether each run follows a saved workflow, chosen or typed as its message, which needs a
  /// session of its own.
  static func runsSavedWorkflow(_ draft: AutomationDraftState) -> Bool {
    let instructions = draft.trigger?.instructions ?? draft.prompt
    return draft.workflow != nil || promptMayRunSavedWorkflow(prompt: instructions)
  }
}

/// The editor's Workflow field and what a workflow's runs need (the web's `WorkflowField`,
/// `withWorkflow` and `workflowNeedsNewSessions`).
extension AutomationEditorMapping {
  /// The saved workflows to choose from, and whether runs of one need new sessions.
  static func workflow(
    _ context: inout AutomationEditorContext, pages: PagesStore, inputs: Inputs
  ) {
    guard pages.offered?.workflows == true else { return }
    context.offersWorkflows = true
    context.workflows = inputs.workflows.map { AutomationOption(id: $0.id, name: $0.name) }
    let draft = inputs.draft
    guard AutomationsMapping.runsSavedWorkflow(draft) else { return }
    context.workflowNeedsNewWorkers = true
    context.workflowNeedsNewSessions = workflowStartsScheduleSession(draft)
    if draft.trigger == nil, isTaskSessionTriggerPrompt(prompt: freeTextPrompt(draft)) {
      context.blocker =
        "Remove the workflow to save. This trigger sends every match to one task session."
    }
  }

  private static func freeTextPrompt(_ draft: AutomationDraftState) -> String {
    AutomationsMapping.prompt(draft, triggerPrompt: "", skillPrefix: "/")
  }

  private static func workflowStartsScheduleSession(_ draft: AutomationDraftState) -> Bool {
    draft.trigger == nil && !isTriggerPrompt(prompt: freeTextPrompt(draft))
  }

  /// A schedule starts a new workflow run. A trigger keeps polling in its chosen session
  /// and starts a separate workflow run for each match.
  static func withWorkflowSessions(_ draft: AutomationDraftState) -> AutomationDraftState {
    guard AutomationsMapping.runsSavedWorkflow(draft) else { return draft }
    var saving = draft
    if workflowStartsScheduleSession(draft) { saving.continuesSession = false }
    saving.trigger?.taskSession = false
    return saving
  }

  /// How `agentID`'s harness invokes a skill, which a workflow's message starts with.
  static func skillPrefix(_ pages: PagesStore, agentID: String) -> String {
    let agent = pages.automationCatalog.value?.agents.first { $0.id == agentID }
    return skillInvocationPrefix(harness: agent?.harness)
  }
}
