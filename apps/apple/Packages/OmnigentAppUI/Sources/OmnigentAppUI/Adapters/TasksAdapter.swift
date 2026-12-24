import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

/// The Tasks tab over the core (web `useSessionTasks` and `TasksPanel`): the session's journal
/// when the server keeps one, else the agent's own task list from the `todos` section, with the
/// core's `tasksView` saying where each task stands. The tab shows while there are tasks of the
/// agent's own or the server keeps journals, as the web's rail does.
enum TasksAdapter {
  /// The phase of a workflow question, which marks only its own task waiting.
  static let workflowQuestionPhase = "workflow_request_input"
  /// The `todos` section's statuses, as its detail titles lead.
  private static let todoStatuses: [(String, NativeTaskStatus)] = [
    ("completed", .completed), ("in progress", .inProgress), ("pending", .pending),
  ]

  /// What the tab needs from the window.
  struct Routes {
    /// Scrolls the chat to a row and flashes it.
    var showRow: @MainActor (String) -> Void
    /// Shows a failure.
    var report: @MainActor (String) -> Void
  }

  /// The agent's own tasks, from the core's `todos` section: each detail keyed by the task, its
  /// title `<Status>: <content>`, its text what the agent says it is doing.
  static func nativeTasks(_ sections: [OmnigentCoreFFI.EventSection]) -> [NativeTask] {
    let details = sections.first { $0.id == "todos" }?.details ?? []
    return details.compactMap { detail in
      let parts = detail.title.split(separator: ":", maxSplits: 1)
      guard parts.count == 2,
        let status = todoStatuses.first(where: { $0.0 == parts[0].lowercased() })?.1
      else { return nil }
      let content = String(parts[1].dropFirst())
      return NativeTask(
        id: detail.id, content: content, status: status,
        activeForm: status == .inProgress ? detail.text : nil)
    }
  }

  /// The task markers in the transcript, by the id the Tasks tab links to, with their rows.
  static func markerRows(_ rows: [OmnigentCoreFFI.Row]) -> [String: String] {
    var found: [String: String] = [:]
    for row in rows {
      guard let activity = row.activity, activity.kind == .taskMarker,
        let marker = activity.details.first(where: { $0.id == "marker" })?.text
      else { continue }
      found[marker] = row.id
    }
    return found
  }

  /// Whether a question or permission prompt in the chat waits for the user, leaving out a
  /// workflow question, which marks only its own task (web `hasPendingOwnElicitation`).
  static func awaitsUser(_ conversation: ConversationStore) -> Bool {
    conversation.decisions.pending.contains { card in
      card.phase != workflowQuestionPhase
        && (card.targetSessionId.isEmpty || card.targetSessionId == conversation.sessionID)
    }
  }

  /// Whether the session's work is in flight: its turn, a background task, or the sandbox launch
  /// its run waits on, which hasn't failed (web `useSessionWorking`).
  static func isWorking(_ conversation: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?)
    -> Bool
  {
    let background =
      conversation.sections.first { $0.id == "status" }?.details
      .first { $0.id == "background" }.flatMap { Int($0.text) } ?? 0
    let launching =
      SandboxAdapter.launchNote(conversation.header?.sandboxLaunch).map { $0.standing != .failed }
      ?? false
    return conversation.isRunning || background > 0 || launching
      || summary.map { $0.status == .running || $0.backgroundWorkRunning } == true
  }

  /// The core's view of the tab, or `nil` when the tab does not show.
  static func view(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?
  ) -> TasksView? {
    let native = nativeTasks(conversation.sections)
    let supported = keepsJournal(tasks)
    guard supported || !native.isEmpty else { return nil }
    let markers = markerRows(conversation.rows).keys.filter { $0.hasPrefix("todo-") }
    let working = isWorking(conversation, summary: summary)
    let stopping =
      tasks?.isPlanStopping(working: working, latest: conversation.latestRequest) ?? false
    let context = TasksContext(
      sessionWorking: working, awaitingUser: awaitsUser(conversation),
      canSend: !ComposerAdapter.isReadOnly(conversation), journalRead: journalRead(tasks),
      stopping: stopping)
    return tasksView(
      entries: supported ? tasks?.entries ?? [] : [], nativeTasks: native,
      nativeMarkers: Array(markers), context: context)
  }

  /// The tab's content; empty once it no longer shows.
  static func content(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?, routes: Routes
  ) -> TasksPanelContent {
    guard let view = view(tasks: tasks, conversation: conversation, summary: summary) else {
      return TasksPanelContent(state: .empty)
    }
    var content = TasksPanelContent(
      state: state(view, tasks: tasks, supported: keepsJournal(tasks)),
      markerRows: markerRows(conversation.rows))
    content.taskToShow = tasks?.taskToShow
    content.shown = { tasks?.taskToShow = nil }
    content.retry = { Task { await tasks?.retry() } }
    content.showInChat = routes.showRow
    let send: @MainActor (String) -> Void = { message in
      if let reason = blockedReason(conversation) {
        routes.report(reason)
        return
      }
      Task { await conversation.composer.sendTaskMessage(message) }
    }
    // The plan's Stop shows "Stopping…" until the session stops; a refused one brings Stop back.
    let stop: @MainActor () -> Void = {
      if let reason = blockedReason(conversation) {
        routes.report(reason)
        return
      }
      let started = tasks?.beginPlanStop(latest: conversation.latestRequest)
      Task {
        let taken = await conversation.composer.sendTaskMessage(stopPlanMessage(planName: nil))
        if let started { tasks?.planStopDelivered(started, taken: taken) }
      }
    }
    content.perform = { action, row in
      switch action {
      case .stop: stop()
      case .run, .`continue`, .proceed, .retry:
        if let message = taskActionMessage(action: action, taskName: row.name) {
          send(message)
        }
      }
    }
    content.stop = stop
    content.continuePlan = { send(continuePlanMessage(planName: view.planName)) }
    return content
  }

  /// Why a task message cannot go out now (web `blockedReasonFor`).
  static func blockedReason(_ conversation: ConversationStore) -> String? {
    if awaitsUser(conversation) { return "Answer the agent's question first." }
    return ComposerAdapter.availability(conversation).reason
  }

  static func state(
    _ view: TasksView, tasks: SessionTasksStore?, supported: Bool
  ) -> TasksPanelState {
    if supported, let journal = tasks?.journal {
      switch journal {
      case .failed(let error):
        return .failed("Couldn't load the session's tasks. \(error.message)")
      case .idle, .loading:
        // Until the journal is known the tab shows neither list, as on the web.
        return .loading
      case .unsupported, .loaded:
        break
      }
    }
    guard !view.rows.isEmpty else { return .empty }
    return .loaded(view)
  }

  static func state(_ state: StepState) -> TaskState { state }
  static func menuAction(_ action: OmnigentCoreFFI.TaskAction) -> TaskMenuAction { action }
  static func coreAction(_ action: TaskMenuAction) -> OmnigentCoreFFI.TaskAction { action }
}

/// Whether the tab shows, and the links from the chat's task markers to it.
extension TasksAdapter {
  /// Whether the server keeps the session's journal, as far as its store has learned.
  static func keepsJournal(_ tasks: SessionTasksStore?) -> Bool {
    guard let journal = tasks?.journal else { return false }
    switch journal {
    case .loading, .loaded, .failed: return true
    case .idle, .unsupported: return false
    }
  }

  /// Whether the tab shows: the agent keeps its own tasks, or the server keeps journals.
  static func showsTab(tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    keepsJournal(tasks) || !nativeTasks(conversation.sections).isEmpty
  }

  /// What the tab lists. It reads no rows or turn state, which change only where the tasks
  /// stand, so a marker does not redraw as the chat streams.
  static func listedTasks(tasks: SessionTasksStore?, conversation: ConversationStore)
    -> ListedTasks
  {
    let native = nativeTasks(conversation.sections)
    let supported = keepsJournal(tasks)
    guard supported || !native.isEmpty else { return .hidden }
    let context = TasksContext(
      sessionWorking: false, awaitingUser: false, canSend: false,
      journalRead: journalRead(tasks))
    let view = tasksView(
      entries: supported ? tasks?.entries ?? [] : [], nativeTasks: native, nativeMarkers: [],
      context: context)
    return .shown(Set(view.rows.map(\.id)))
  }

  /// Points the chat's marker `links` at a session: they list its tasks while the tab shows and
  /// open the tab at one.
  @discardableResult
  static func point(
    _ links: TaskMarkerLinks, tasks: SessionTasksStore?, conversation: ConversationStore,
    showTasks: @escaping @MainActor () -> Void
  ) -> TaskMarkerLinks {
    links.listed = { listedTasks(tasks: tasks, conversation: conversation) }
    links.open = { task in
      tasks?.taskToShow = task
      showTasks()
    }
    return links
  }

  /// Whether the journal read did not fail.
  static func journalRead(_ tasks: SessionTasksStore?) -> Bool {
    if case .failed? = tasks?.journal { return false }
    return true
  }
}

// MARK: - Workflows

/// The Tasks tab's workflow actions (web `TasksPanel`): the plan on its graph, Save as workflow,
/// and Run a workflow from the empty tab.
extension TasksAdapter {
  /// The saved workflows a session reaches, and whether the server shares them.
  struct Workflows {
    var store: WorkflowsStore
    var sharing: Bool
    /// Opens a run's session.
    var openSession: (@MainActor (String) -> Void)?
  }

  /// Adds the plan's graph, Save as workflow and Run a workflow to `content`.
  static func addWorkflows(
    to content: inout TasksPanelContent, tasks: SessionTasksStore?,
    conversation: ConversationStore, summary: OmnigentCoreFFI.SessionSummary?,
    workflows: Workflows?
  ) {
    let composer = conversation.composer
    let blocked: @MainActor () -> String? = { blockedReason(conversation) }
    let readOnly = ComposerAdapter.isReadOnly(conversation)
    guard case .loaded(let list) = content.state else {
      if content.state == .empty, !readOnly, let workflows {
        content.runWorkflow = WorkflowComposerAdapter.runSource(
          composer: composer, store: workflows.store, sharing: workflows.sharing,
          blockedReason: blocked)
      }
      return
    }
    guard list.fromPlan, let entries = tasks?.entries else { return }
    let steps = journalPlanSteps(entries: entries)
    if !steps.isEmpty {
      let states = list.rows.map { row in
        RunStep(
          id: row.id, number: row.number, name: row.name, state: row.state,
          goal: row.goal, action: nil, actionTitle: nil)
      }
      content.graph = WorkflowsMapping.graph(steps, runSteps: states)
    }
    if !readOnly {
      content.saveAsWorkflow = WorkflowComposerAdapter.saveSource(
        composer: composer, offered: workflows != nil, planName: list.planName,
        workflowID: list.workflowId, blockedReason: blocked)
    }
    if let workflows, let workflowID = list.workflowId {
      addRun(
        to: &content, workflows: workflows, workflowID: workflowID,
        sessionID: conversation.sessionID)
    }
  }

  /// The session's current run of the plan's workflow, for "Ran N workflows" below the tasks
  /// (web `SessionDescendantRuns`), read as the tab shows.
  private static func addRun(
    to content: inout TasksPanelContent, workflows: Workflows, workflowID: String,
    sessionID: String
  ) {
    let store = workflows.store
    content.loadWorkflowRun = {
      await store.loadSessionRun(workflowID: workflowID, sessionID: sessionID)
    }
    let key = WorkflowsStore.sessionRunKey(workflowID: workflowID, sessionID: sessionID)
    guard let run = store.sessionRuns[key], !run.descendantRuns.isEmpty else { return }
    let context = WorkflowsMapping.RunContext(
      workflowID: workflowID, stopping: store.stoppingRuns, acting: store.runActions,
      descendants: { store.descendants(of: $0) },
      hasMoreDescendants: { store.hasMoreDescendants(of: $0) },
      loadingDescendants: store.loadingDescendants)
    // The server names a workflow only for its owner, who alone acts on its runs.
    content.workflowRun = WorkflowsMapping.run(
      run, owned: run.workflowName != nil, context: context)
    var actions = WorkflowDetailActions()
    actions.openSession = workflows.openSession
    let below = { (id: String) in store.descendants(of: run).first { $0.id == id } }
    actions.runControl = { runID, control in
      guard let target = below(runID) else { return }
      let name = target.workflowName
      Task {
        switch control {
        case .stop: await store.stop(target, planName: name, workflowID: workflowID)
        case .play: await store.continuePlan(target, planName: name, workflowID: workflowID)
        case .stopping: break
        }
      }
    }
    actions.loadMoreDescendants = { _ in
      Task { await store.loadMoreDescendants(of: run, workflowID: workflowID) }
    }
    content.workflowRunActions = actions
  }
}

// MARK: - Tab On Open

/// Opening a session that has a plan or tasks shows its Tasks tab once they are known (web
/// `TasksTabOnOpen`). Only the opening does: a tab picked afterwards stays. An iPhone keeps the
/// chat in front, as the web leaves a phone's drawer closed.
final class TasksTabOnOpen {
  private var opened: String?
  private let ready = NativeObservation()

  func update(_ input: ConversationContainer, in context: NativeViewContext) {
    let store = input.conversation
    guard opened != store.sessionID else { return }
    ready.bind {
      TasksAdapter.tasksKnown(input.tasks, conversation: store)
    } update: { [weak self] known in
      guard let self, known, opened != store.sessionID else { return }
      opened = store.sessionID
      ready.cancel()
      #if os(iOS)
        guard context.layoutWidth != .compact else { return }
      #endif
      if TasksAdapter.hasTasks(input.tasks, conversation: store) { input.showTasks() }
    }
  }

  func stop() { ready.cancel() }
}

extension TasksAdapter {
  /// Whether the session's tasks are known: its snapshot is read, and its journal too where the
  /// server keeps one.
  static func tasksKnown(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard conversation.header != nil else { return false }
    guard let journal = tasks?.journal else { return true }
    return journal != .idle && journal != .loading
  }

  /// The chat's one-line preview of the session's tasks, while it has some (web
  /// `hasTaskPreview`).
  static func preview(
    tasks: SessionTasksStore?, conversation: ConversationStore,
    summary: OmnigentCoreFFI.SessionSummary?
  ) -> ChatTasksPreviewState? {
    guard tasks?.journal != .loading,
      let view = view(tasks: tasks, conversation: conversation, summary: summary),
      !view.rows.isEmpty
    else { return nil }
    return ChatTasksPreviewState(
      finished: Int(view.finished), total: view.rows.count, text: view.preview,
      planName: view.planName)
  }

  /// Whether the Tasks tab lists anything: a plan, journal tasks or the agent's own list.
  static func hasTasks(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard case .shown(let ids) = listedTasks(tasks: tasks, conversation: conversation) else {
      return false
    }
    return !ids.isEmpty
  }
}
