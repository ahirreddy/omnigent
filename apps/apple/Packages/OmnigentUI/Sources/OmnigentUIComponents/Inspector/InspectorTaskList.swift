import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct InspectorTaskList {
  let list: TaskListState
  let content: TasksPanelContent
  let rows: InspectorTaskRows
  let jump: TaskListJump?
  let expanded: Set<String>
  let select: (String) -> Void
  let toggle: (String) -> Void
  var openGraph: () -> Void = {}
  var saveWorkflow: () -> Void = {}

  func showInChat(_ id: String) {
    if let marker = rows.tasks[id]?.markerRowID { content.showInChat(marker) }
  }

  func perform(_ id: String, action: TaskMenuAction) {
    guard let row = rows.task(id, offering: action) else { return }
    content.perform(action, row)
  }
}

/// Both task tables embed the same expandable list of workflow runs.
final class WorkflowTaskSlot: NativeSlot {
  private let body = NativeStack(spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium))
  private let rows = NativeSlot(frame: .zero)
  private var runID: String?

  override init(frame: CGRect) {
    super.init(frame: frame)
    body.append(contentDivider())
    body.append(rows)
    rows.identify("tasks-descendant-runs")
    rows.describeContent("Workflow runs")
    content = body
  }

  func show(_ source: InspectorTaskList, in context: NativeViewContext) {
    guard let run = source.content.workflowRun, let descendants = run.descendants else {
      rows.content = nil
      return
    }
    let list = WorkflowDescendantsList(
      run: run, descendants: descendants, actions: source.content.workflowRunActions)
    if let view = rows.content, run.id == runID {
      list.update(view, in: context)
    } else {
      runID = run.id
      rows.content = list.makeView(in: context)
    }
  }
}
