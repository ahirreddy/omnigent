import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct WorkflowRunStrip {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions

  private var strip: TaskProgressStrip {
    TaskProgressStrip(
      segments: run.steps.map(TaskProgressSegment.init), prefix: "workflow-run-segment-\(run.id)",
      open: { actions.openTask?(run.sessionID, $0) },
      perform: actions.taskAction.map { perform in { id, kind in perform(run.id, id, kind) } })
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    strip.makeView(in: context)
  }

  func update(_ view: NativeView, in context: NativeViewContext) {
    strip.update(view, in: context)
  }
}

struct WorkflowRunControls {
  let run: WorkflowRunRowState
  let actions: WorkflowDetailActions

  func makeView(in context: NativeViewContext) -> NativeView {
    let line = NativeStack(.horizontal, spacing: Theme.Spacing.extraSmall)
    if let control = run.control { line.append(runControl(control, in: context)) }
    if let workflowID = run.workflowLinkID, let open = actions.openWorkflow {
      let link = ContentAction(
        "Open the workflow", symbol: "flowchart", iconOnly: true,
        in: context
      ) { open(workflowID) }
      line.append(link.named("workflow-run-workflow-\(run.id)"))
    }
    if let graph = run.graph, !graph.steps.isEmpty {
      let zoom = ContentAction(
        "View this run on the graph", symbol: "arrow.up.left.and.arrow.down.right",
        iconOnly: true, in: context
      ) { [weak line] in
        var anchor = context
        anchor.presentationAnchor = line
        anchor.presentSheet(
          run.title, size: CGSize(width: 720, height: 580), showsDone: false
        ) { sheet in
          graphSheet(graph, in: sheet)
        }
      }
      line.append(zoom.named("workflow-run-graph-\(run.id)"))
    }
    return line
  }

  private func runControl(_ control: WorkflowRunControl, in context: NativeViewContext)
    -> NativeView
  {
    if control == .stopping {
      return NativeStack(
        .horizontal, spacing: Theme.Spacing.tiny,
        views: [
          inspectorSpinner(compact: true),
          contentLabel("Stopping…", font: context.font(.caption1), color: .secondaryText),
        ]
      )
      .named("workflow-run-stopping-\(run.id)")
    }
    let stop = control == .stop
    let button = ContentAction(
      stop ? "Stop" : "Continue the plan", symbol: stop ? "stop.fill" : "play.fill",
      iconOnly: true, in: context
    ) { actions.runControl?(run.id, control) }
    button.isEnabled = !run.isActing && context.isEnabled
    return button.named("workflow-run-\(stop ? "stop" : "continue")-\(run.id)")
  }

  private func graphSheet(_ graph: WorkflowGraphState, in context: NativeViewContext) -> NativeView
  {
    let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    let title = NativeStack(spacing: Theme.Spacing.tiny)
    title.append(contentLabel(run.title, font: context.font(.headline)))
    let summary =
      ([TaskTimes.stamp(run.startedAt, now: .now)] + [run.stateLabel].filter { !$0.isEmpty })
      .joined(separator: " · ")
    title.append(contentLabel(summary, font: context.font(.caption1), color: .secondaryText))
    header.append(title, share: 1)
    if let open = actions.openSession {
      let link = ContentAction("Open Session", in: context) {
        context.dismiss()
        open(run.sessionID)
      }
      header.append(link.named("workflow-run-graph-open-session"))
    }
    let done = ContentAction("Done", in: context, action: context.dismiss)
    #if os(macOS)
      done.keyEquivalent = "\u{1b}"
    #endif
    header.append(done)
    stack.append(header)
    let steps = WorkflowStepsGraph(graph: graph) { step, action in
      actions.taskAction?(run.id, step.id, action)
    }
    stack.append(steps.makeView(in: context), share: 1)
    return stack.named("workflow-run-graph-sheet")
  }
}
