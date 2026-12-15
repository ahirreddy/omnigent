import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
  private typealias TaskTable = MacInspectorTaskList
#else
  public import UIKit
  private typealias TaskTable = MobileInspectorTaskList
#endif

/// The Tasks tab, as the web's `TasksPanel` shows it: the plan's name and where its tasks stand
/// over a strip of one segment per task, then a row per task with its state, its line, its time
/// and the menu its state offers. A plan's task opens its history; a task with a chat marker
/// scrolls the chat to it.
public struct TasksPanel {
  private let content: TasksPanelContent

  /// The tab.
  /// - Parameter content: What it shows and does.
  public init(content: TasksPanelContent) {
    self.content = content
  }

  /// Creates the task list and progress header.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let panel = TaskPanelContent(frame: .zero)
    update(panel, in: context)
    return panel
  }

  /// Applies the latest task states and actions to the panel.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? TaskPanelContent)?.show(content, in: context)
  }
}

extension NativeViewContext {
  /// How task markers link to the Tasks tab; `nil` leaves them plain text.
  public var taskMarkerLinks: TaskMarkerLinks? {
    get { self[TaskMarkerLinksOption.self] }
    set { self[TaskMarkerLinksOption.self] = newValue }
  }

  private enum TaskMarkerLinksOption: NativeContextKey {
    static let defaultValue: TaskMarkerLinks? = nil
  }
}

private final class TaskPanelContent: NativeSlot {
  private var source: TasksPanelContent?
  private var context = NativeViewContext()
  private var expanded: Set<String> = []
  private var jump: TaskListJump?
  private var clearFlash: Task<Void, Never>?
  private var loading: Task<Void, Never>?
  private var loadedAt: Date?
  private var lastRequest: String?
  private var sheet: NativeSheet?

  override init(frame: CGRect) {
    super.init(frame: frame)
    identify("tasks-panel")
    attachmentDidChange = { [weak self] attached in
      if attached { self?.loadRun() } else { self?.cancelLoad() }
    }
  }

  isolated deinit {
    loading?.cancel()
    clearFlash?.cancel()
  }

  func show(_ next: TasksPanelContent, in context: NativeViewContext) {
    source = next
    self.context = context
    self.context.presentationAnchor = self
    if case .loaded(let list) = next.state {
      expanded.formIntersection(list.rows.map(\.id))
      let request = next.taskToShow
      let changed = lastRequest != request
      lastRequest = request
      if let request, changed {
        flash(request)
        next.shown()
      } else {
        display(list, source: next)
      }
      loadRun()
    } else {
      cancelLoad()
      clearFlash?.cancel()
      jump = nil
      expanded.removeAll()
      lastRequest = nil
      content = status(next)
    }
  }

  private func status(_ source: TasksPanelContent) -> NativeView? {
    switch source.state {
    case .loading:
      let spinner = inspectorSpinner()
      spinner.describeContent("Loading tasks")
      return inspectorCentered(spinner)
    case .failed(let message):
      let label = contentLabel(message, font: context.font(.callout), color: .secondaryText)
      let retry = ContentAction("Retry", in: context, action: source.retry)
      return inspectorCentered(label, retry.named("tasks-retry"))
    case .empty:
      let message =
        source.runWorkflow == nil
        ? "Tasks show up here when the agent makes a to-do list."
        : "Tasks show up here when the agent makes a to-do list or you run a workflow."
      let contents = NativeStack(
        spacing: Theme.Spacing.small, alignment: .center,
        views: [
          contentIcon("checklist", size: 36),
          contentLabel("No tasks yet", font: context.font(.headline)),
          contentLabel(message, font: context.font(.body), color: .secondaryText),
        ])
      if let workflow = source.runWorkflow {
        let button = ContentAction("Run a workflow", in: context) { [weak self] in
          self?.sheet = self?.context.presentSheet("Run a workflow", showsDone: false) { sheet in
            RunWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
          }
        }
        contents.append(button.named("tasks-run-workflow"))
      }
      return inspectorCentered(contents).named("tasks-empty")
    case .loaded: return nil
    }
  }

  private func display(_ list: TaskListState, source: TasksPanelContent) {
    let rows = InspectorTaskRows(
      list.rows, expanded: expanded, showsWorkflows: source.workflowRun?.descendants != nil)
    let tasks = InspectorTaskList(
      list: list, content: source, rows: rows, jump: jump, expanded: expanded,
      select: { [weak self] in self?.flash($0) },
      toggle: { [weak self] id in
        guard let self else { return }
        if !self.expanded.insert(id).inserted { self.expanded.remove(id) }
        self.reload()
      },
      openGraph: { [weak self] in self?.openGraph() },
      saveWorkflow: { [weak self] in self?.saveWorkflow() })
    let table = TaskTable(source: tasks)
    if let current = content as? BoundControl<TaskTable> {
      current.apply(table, in: context)
    } else {
      content = table.makeView(in: context)
    }
  }

  private func reload() {
    if let source, case .loaded(let list) = source.state { display(list, source: source) }
  }

  private func flash(_ id: String) {
    jump = TaskListJump(id: id)
    reload()
    clearFlash?.cancel()
    clearFlash = Task { [weak self] in
      do { try await Task.sleep(for: Theme.Timing.pause(.milliseconds(1_400))) } catch { return }
      self?.jump = nil
      self?.reload()
    }
  }

  private func loadRun() {
    guard contentIsAttached, let source, case .loaded(let list) = source.state,
      let read = source.loadWorkflowRun
    else {
      cancelLoad()
      return
    }
    guard loading == nil || loadedAt != list.updatedAt else { return }
    cancelLoad()
    loadedAt = list.updatedAt
    loading = Task { await read() }
  }

  private func cancelLoad() {
    loading?.cancel()
    loading = nil
  }

  private func saveWorkflow() {
    guard let workflow = source?.saveAsWorkflow else { return }
    sheet = context.presentSheet("Save as workflow", showsDone: false) { sheet in
      SaveWorkflowSheet(source: workflow, close: sheet.dismiss).makeView(in: sheet)
    }
  }

  private func openGraph() {
    guard let graph = source?.graph, case .loaded(let list) = source?.state else { return }
    let title = list.planName ?? "Plan"
    sheet = context.presentSheet(
      title, size: CGSize(width: 720, height: 580), showsDone: false
    ) { sheet in
      let header = NativeStack(.horizontal, spacing: Theme.Spacing.medium)
      header.append(contentLabel(title, font: sheet.font(.headline)), share: 1)
      let done = ContentAction("Done", in: sheet, action: sheet.dismiss)
      #if os(macOS)
        done.keyEquivalent = "\u{1b}"
      #endif
      header.append(done)
      let stack = NativeStack(spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
      stack.append(header)
      stack.append(WorkflowStepsGraph(graph: graph).makeView(in: sheet), share: 1)
      return stack.named("tasks-graph-sheet")
    }
  }
}
