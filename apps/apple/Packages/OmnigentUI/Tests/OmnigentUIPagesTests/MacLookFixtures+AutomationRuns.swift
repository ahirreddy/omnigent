import Foundation
import OmnigentPlatform

@testable import OmnigentUIComponents

/// An automation's runs following a plan, a trigger's Instructions tab with a workflow, and
/// Control-Tab's switcher.
extension LookFixtures {
  /// The recent-sessions switcher with its second session selected.
  static func recentSwitcher(in values: NativeViewContext) -> NativeView {
    let rows = [
      RecentSessionRow(id: "a", title: "Fix the flaky login test", agent: "Claude Code"),
      RecentSessionRow(id: "b", title: "Draft the release notes", agent: "Codex"),
      RecentSessionRow(id: "c", title: "Profile the sync service", agent: "Claude Code"),
      RecentSessionRow(id: "d", title: "Answer product questions", agent: "Pi"),
    ]
    let state = RecentSessionsSwitcherState(rows: rows, active: "a", offset: 1)
    let stack = NativeStack(insets: .init(Theme.Spacing.large), alignment: .center)
    if let state {
      let switcher = RecentSessionsSwitcherView(state: state, select: { _ in }, commit: {})
      stack.append(switcher.makeView(in: values))
    }
    return stack
  }

  /// The run history: a working run with its tasks and Stop, a finished one that says what its
  /// agent last wrote, and one whose task failed. `highlighted` is the run Run now just started.
  static func automationRunTasks(highlighted: String? = nil, in values: NativeViewContext)
    -> NativeView
  {
    var state = AutomationUXFixtures.detail
    let started = now.addingTimeInterval(-900)
    var working = AutomationRunRow(id: "r1", indicator: .inFlight, timestamp: "Today, 9:00 AM")
    working.statusLabel = "Running"
    working.sessionID = "s1"
    working.statusText = AutomationRunStatusText(
      label: "Started", text: "Reading the failing checks", isFailure: false)
    working.tasks = runTasks(
      id: "p1", states: [.done, .running, .waiting], control: .stop, started: started)
    var finished = AutomationRunRow(
      id: "r2", indicator: .unread, timestamp: "Yesterday, 9:00 AM")
    finished.duration = "6m 40s"
    finished.sessionCost = "Session cost $1.12"
    finished.sessionID = "s2"
    finished.statusText = AutomationRunStatusText(
      label: "Done", text: "Opened 2 PRs", isFailure: false)
    finished.tasks = runTasks(
      id: "p2", states: [.done, .done, .done], control: nil, started: started)
    var failed = AutomationRunRow(id: "r3", indicator: .completed, timestamp: "Nov 17, 9:00 AM")
    failed.duration = "2m 05s"
    failed.sessionID = "s3"
    failed.statusText = AutomationRunStatusText(
      label: "Failed", text: "CI is down, so the checks never ran", isFailure: true)
    failed.tasks = runTasks(
      id: "p3", states: [.done, .failed, .waiting], control: .play, started: started)
    state.runs = [working, finished, failed].map { row in
      var row = row
      row.isHighlighted = row.id == highlighted
      return row
    }
    var actions = AutomationUXFixtures.detailActions
    actions.runTasks.openSession = { _ in }
    actions.runTasks.openTask = { _, _ in }
    actions.runTasks.openWorkflow = { _ in }
    actions.runTasks.runControl = { _, _ in }
    return AutomationDetailView(state: state, actions: actions).makeView(in: values)
  }

  private static func runTasks(
    id: String, states: [TaskState], control: WorkflowRunControl?, started: Date
  ) -> WorkflowRunRowState {
    let names = ["Read the checks", "Fix the failures", "Open the pull request"]
    var tasks = WorkflowRunRowState(
      id: id, sessionID: "s-\(id)", title: "Fix flaky checks", startedAt: started,
      glyph: .waiting, stateLabel: "")
    tasks.steps = zip(names.indices, zip(names, states)).map { index, pair in
      var step = WorkflowStepState(
        id: "step\(index)", number: index + 1, name: pair.0, goal: nil, row: index,
        halfColumn: 0)
      step.state = pair.1
      return step
    }
    tasks.graph = WorkflowGraphState(
      steps: tasks.steps,
      edges: [.init(from: "step0", to: "step1"), .init(from: "step1", to: "step2")],
      rows: 3, columns: 1)
    tasks.control = control
    tasks.workflowLinkID = "wf_checks"
    return tasks
  }

  /// A trigger's Instructions tab with a saved workflow chosen and room for its details.
  static func triggerWorkflow(in values: NativeViewContext) -> NativeView {
    var draft = AutomationUXFixtures.triggerDraft
    draft.workflow = AutomationOption(id: "wf_triage", name: "Triage new tickets")
    draft.workflowDetailsID = "wf_triage"
    draft.trigger?.instructions = "Only tickets labeled needs-triage."
    var context = AutomationUXFixtures.triggerContext
    context.triggerPrompt = "Every check, list the new tickets in ENG labeled needs-triage."
    context.offersWorkflows = true
    context.workflows = [
      AutomationOption(id: "wf_triage", name: "Triage new tickets"),
      AutomationOption(id: "wf_release", name: "Draft release notes"),
    ]
    let editor = AutomationEditorSheet(draft: .local(draft), context: context, save: {}, cancel: {})
    let form = AutomationTriggerFields(
      editor: .local(editor),
      trigger: .local(draft.trigger ?? AutomationTriggerDraft(source: "", event: "")),
      template: AutomationUXFixtures.triggerTemplate)
    return settings(form.instructions(in: values))
  }
}
