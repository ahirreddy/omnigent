import Foundation
public import SwiftUI

/// The Tasks tab, as the web's `TasksPanel` shows it: the plan's name and where its tasks stand
/// over a strip of one segment per task, then a row per task with its state, its line, its time
/// and the menu its state offers. A plan's task opens its history; a task with a chat marker
/// scrolls the chat to it.
public struct TasksPanel: View {
  private let content: TasksPanelContent
  @State private var runsWorkflow = false

  /// The tab.
  /// - Parameter content: What it shows and does.
  public init(content: TasksPanelContent) {
    self.content = content
  }

  /// The view.
  public var body: some View {
    Group {
      switch content.state {
      case .loading:
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel("Loading tasks")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        VStack(spacing: Theme.Spacing.small) {
          Text(message)
            .font(.callout)
            .foregroundStyle(Theme.secondary)
            .multilineTextAlignment(.center)
          Button("Retry", action: content.retry)
            .accessibilityIdentifier("tasks-retry")
        }
        .padding(Theme.Spacing.large)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .empty:
        ContentUnavailableView {
          Label("No tasks yet", systemImage: "checklist")
        } description: {
          if content.runWorkflow != nil {
            Text("Tasks show up here when the agent makes a to-do list or you run a workflow.")
          } else {
            Text("Tasks show up here when the agent makes a to-do list.")
          }
        } actions: {
          if let source = content.runWorkflow {
            Button("Run a workflow") { runsWorkflow = true }
              .accessibilityIdentifier("tasks-run-workflow")
              .sheet(isPresented: $runsWorkflow) {
                RunWorkflowSheet(source: source) { runsWorkflow = false }
              }
          }
        }
        .accessibilityIdentifier("tasks-empty")
      case .loaded(let list):
        LoadedTaskList(list: list, content: content)
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tasks-panel")
  }

}

extension EnvironmentValues {
  /// How task markers link to the Tasks tab; `nil` leaves them plain text.
  @Entry public var taskMarkerLinks: TaskMarkerLinks?
}

/// The tasks' summary: the plan's name, when it changed, its controls, the counts and the strip.
struct TasksHeader: View {
  let list: TaskListState
  let content: TasksPanelContent
  let select: (String) -> Void
  @State private var savesWorkflow = false

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      if list.planName != nil || list.updatedAt != nil {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
          if let name = list.planName {
            Text(name)
              .font(.headline)
              .lineLimit(2)
              .accessibilityAddTraits(.isHeader)
              .accessibilityIdentifier("tasks-plan-name")
          }
          Spacer(minLength: Theme.Spacing.small)
          if let updated = list.updatedAt {
            TimelineView(.periodic(from: .now, by: 30)) { context in
              Text("Updated \(TaskTimes.ago(updated, now: context.date))")
                .font(.caption)
                .foregroundStyle(Theme.secondary)
            }
          }
          controls
        }
      }
      summaryLine
      ProgressStrip(rows: list.rows, select: select)
    }
  }

  @ViewBuilder private var controls: some View {
    runControl
    if let graph = content.graph { TasksGraphButton(graph: graph, title: list.planName) }
    if let save = content.saveAsWorkflow {
      Menu {
        Button("Save as workflow\u{2026}", systemImage: "flowchart") { savesWorkflow = true }
          .disabled(save.disabledReason != nil)
          .help(save.disabledReason ?? "")
          .accessibilityIdentifier("tasks-save-workflow")
      } label: {
        Image(systemName: "ellipsis").accessibilityLabel("Plan actions")
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .menuIndicator(.hidden)
      .fixedSize()
      .accessibilityIdentifier("tasks-plan-menu")
      .sheet(isPresented: $savesWorkflow) {
        SaveWorkflowSheet(source: save) { savesWorkflow = false }
      }
    }
  }

  @ViewBuilder private var runControl: some View {
    if list.isStopping {
      // Stop was taken; the run winds down before Continue shows.
      Label {
        Text("Stopping\u{2026}")
      } icon: {
        ProgressView().controlSize(.mini)
      }
      .labelStyle(.titleAndIcon)
      .font(.caption)
      .foregroundStyle(Theme.secondary)
      .help("Stopping the plan")
      .accessibilityIdentifier("tasks-plan-stopping")
    } else if list.canStop {
      Button("Stop", systemImage: "stop.fill", action: content.stop)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Stop the plan")
        .accessibilityIdentifier("tasks-plan-stop")
    } else if list.canContinue {
      Button("Continue", systemImage: "play.fill", action: content.continuePlan)
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Continue the plan")
        .accessibilityIdentifier("tasks-plan-continue")
    }
  }

  private var summaryLine: some View {
    var pieces = [Text(list.summary).fontWeight(.medium)]
    for count in list.counts {
      pieces.append(Text(" \u{00B7} ").foregroundStyle(Theme.secondary))
      pieces.append(
        Text(count.text).fontWeight(.medium).foregroundStyle(TaskStyle.tint(count.state)))
    }
    if let paused = list.paused {
      pieces.append(Text(" \u{00B7} \(paused)").foregroundStyle(Theme.secondary))
    }
    return pieces.reduce(Text(verbatim: "")) { Text("\($0)\($1)") }
      .font(.callout)
      .accessibilityIdentifier("tasks-summary")
  }
}

/// View the plan on the graph: the plan's steps by dependency, in a sheet.
private struct TasksGraphButton: View {
  let graph: WorkflowGraphState
  let title: String?
  @State private var showsGraph = false

  var body: some View {
    Button("View the plan on the graph", systemImage: "arrow.up.left.and.arrow.down.right") {
      showsGraph = true
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .help("View the plan on the graph")
    .accessibilityIdentifier("tasks-plan-graph")
    .sheet(isPresented: $showsGraph) {
      VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
        HStack {
          Text(title ?? "Plan").font(.headline)
          Spacer()
          Button("Done") { showsGraph = false }.keyboardShortcut(.cancelAction)
        }
        WorkflowStepsGraph(graph: graph)
      }
      .padding(Theme.Spacing.large)
      #if os(macOS)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 420)
      #endif
      .accessibilityIdentifier("tasks-graph-sheet")
    }
  }
}

/// One segment per task, colored by where it stands; a click goes to its row.
private struct ProgressStrip: View {
  let rows: [TaskRowState]
  let select: (String) -> Void

  var body: some View {
    HStack(spacing: rows.count > 16 ? 1 : 3) {
      ForEach(rows) { row in
        Button {
          select(row.id)
        } label: {
          Capsule()
            .fill(TaskStyle.segment(row.state))
            .frame(height: 6)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Task \(row.number) of \(rows.count): \(row.name) \u{00B7} \(row.stateLabel)")
        .accessibilityLabel("Task \(row.number), \(row.name): \(row.stateLabel)")
        .accessibilityIdentifier("tasks-segment-\(row.id)")
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tasks-progress")
  }
}
