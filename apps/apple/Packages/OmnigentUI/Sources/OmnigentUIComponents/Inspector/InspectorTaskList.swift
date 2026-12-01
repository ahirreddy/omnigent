import SwiftUI

struct LoadedTaskList: View {
  let list: TaskListState
  let content: TasksPanelContent
  @State private var jump: TaskListJump?
  @State private var expanded: Set<String> = []

  var body: some View {
    let source = InspectorTaskList(
      list: list, content: content,
      rows: InspectorTaskRows(
        list.rows, expanded: expanded, showsWorkflows: content.workflowRun?.descendants != nil),
      jump: jump, expanded: expanded, select: { jump = TaskListJump(id: $0) },
      toggle: { id in if !expanded.insert(id).inserted { expanded.remove(id) } })
    Group {
      #if os(macOS)
        MacInspectorTaskList(source: source)
      #else
        MobileInspectorTaskList(source: source)
      #endif
    }
    .onChange(of: list.rows.map(\.id)) { _, ids in expanded.formIntersection(ids) }
    .task(id: content.taskToShow) {
      if let step = content.taskToShow {
        content.shown()
        jump = TaskListJump(id: step)
      }
    }
    .task(id: jump) {
      guard jump != nil else { return }
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(1_400))) } catch { return }
      jump = nil
    }
    .task(id: list.updatedAt) { await content.loadWorkflowRun?() }
  }
}

struct InspectorTaskList {
  let list: TaskListState
  let content: TasksPanelContent
  let rows: InspectorTaskRows
  let jump: TaskListJump?
  let expanded: Set<String>
  let select: (String) -> Void
  let toggle: (String) -> Void

  func showInChat(_ id: String) {
    if let marker = rows.tasks[id]?.markerRowID { content.showInChat(marker) }
  }

  func perform(_ id: String, action: TaskMenuAction) {
    guard let row = rows.task(id, offering: action) else { return }
    content.perform(action, row)
  }

  @ViewBuilder func slot(_ id: InspectorTaskRows.ID) -> some View {
    switch id {
    case .header:
      TasksHeader(list: list, content: content, select: select)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Spacing.medium)
        .padding(.top, Theme.Spacing.medium)
        .padding(.bottom, Theme.Spacing.large)
    case .history(let id):
      if let row = rows.tasks[id] {
        TaskHistoryView(row: row)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 30)
          .padding(.horizontal, Theme.Spacing.medium)
          .padding(.bottom, Theme.Spacing.small)
      }
    case .workflows:
      if let run = content.workflowRun, let descendants = run.descendants {
        VStack(alignment: .leading, spacing: Theme.Spacing.large) {
          Divider()
          WorkflowDescendantsList(
            run: run, descendants: descendants, actions: content.workflowRunActions
          )
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Workflow runs")
          .accessibilityIdentifier("tasks-descendant-runs")
        }.padding(Theme.Spacing.medium)
      }
    case .task: EmptyView()
    }
  }
}
