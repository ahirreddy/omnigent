import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// New automation's Workflow field (the web's `WorkflowField`): one of the caller's saved
/// workflows for each run to follow, or none. An automation made from a workflow shows it fixed.
struct AutomationWorkflowField {
  @NativeValue var draft: AutomationDraftState
  /// The saved workflows to choose from.
  let workflows: [AutomationOption]

  func makeView(in context: NativeViewContext) -> NativeView {
    let group = context.formSection()
    if draft.workflowLocked, let workflow = draft.workflow {
      group.append(
        ContentPair(
          contentLabel("Workflow", font: context.font(.body)),
          contentCaption(workflow.name, symbol: "flowchart", in: context)
        ).named("automation-workflow"))
    } else {
      let items: [(String?, String)] = [(nil, "No workflow")] + options.map { ($0.id, $0.name) }
      group.append(
        context.formChoice(
          "Workflow", selection: choice, options: items, identifier: "automation-workflow"))
    }
    if draft.workflow != nil, !draft.showsInstructions {
      group.append(
        context.formDetail("Each run follows this workflow as saved.").named(
          "automation-workflow-note"))
    }
    return group
  }

  /// The list, with the chosen workflow kept when it isn't in the page read.
  private var options: [AutomationOption] {
    guard let chosen = draft.workflow, !workflows.contains(where: { $0.id == chosen.id }) else {
      return workflows
    }
    return [chosen] + workflows
  }

  private var choice: NativeValue<String?> {
    NativeValue(
      get: { draft.workflow?.id },
      set: { id in draft.workflow = id.flatMap { id in options.first { $0.id == id } } })
  }
}

extension AutomationEditorSheet {
  /// The Workflow field shows where the server runs workflows and the caller has saved some,
  /// or one is already chosen.
  var showsWorkflowField: Bool {
    context.offersWorkflows && (!context.workflows.isEmpty || draft.workflow != nil)
  }

  var workflowField: AutomationWorkflowField {
    AutomationWorkflowField(draft: $draft, workflows: context.workflows)
  }
}
