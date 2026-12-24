import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

enum TasksAdapter {
  static let workflowQuestionPhase = "workflow_request_input"
  private static let todoStatuses: [(String, NativeTaskStatus)] = [
    ("completed", .completed), ("in progress", .inProgress), ("pending", .pending),
  ]
  struct Routes {
    var showRow: @MainActor (String) -> Void
    var report: @MainActor (String) -> Void
  }
  struct Workflows {
    var store: WorkflowsStore
    var sharing: Bool
    var openSession: (@MainActor (String) -> Void)?
  }
  static func nativeTasks(_ sections: [OmnigentCoreFFI.EventSection]) -> [NativeTask] {
    let details = sections.first { $0.id == "todos" }?.details ?? []
    return details.compactMap { detail in
      let parts = detail.title.split(separator: ":", maxSplits: 1)
      guard parts.count == 2,
        let status = todoStatuses.first(where: { $0.0 == parts[0].lowercased() })?.1
      else { return nil }
      return NativeTask(
        id: detail.id, content: String(parts[1].dropFirst()), status: status,
        activeForm: status == .inProgress ? detail.text : nil)
    }
  }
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
  static func awaitsUser(_ conversation: ConversationStore) -> Bool {
    conversation.decisions.pending.contains {
      $0.phase != workflowQuestionPhase
        && ($0.targetSessionId.isEmpty || $0.targetSessionId == conversation.sessionID)
    }
  }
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
    content.retry = asyncAction { await tasks?.retry() }
    content.showInChat = routes.showRow
    let send: @MainActor (String) -> Void = { message in
      if let reason = blockedReason(conversation) {
        routes.report(reason)
        return
      }
      Task { await conversation.composer.sendTaskMessage(message) }
    }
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
        if let message = taskActionMessage(action: action, taskName: row.name) { send(message) }
      }
    }
    content.stop = stop
    content.continuePlan = { send(continuePlanMessage(planName: view.planName)) }
    return content
  }
  static func blockedReason(_ conversation: ConversationStore) -> String? {
    awaitsUser(conversation)
      ? "Answer the agent's question first." : ComposerAdapter.availability(conversation).reason
  }
  static func state(
    _ view: TasksView, tasks: SessionTasksStore?, supported: Bool
  ) -> TasksPanelState {
    if supported, let journal = tasks?.journal {
      switch journal {
      case .failed(let error):
        return .failed("Couldn't load the session's tasks. \(error.message)")
      case .idle, .loading: return .loading
      case .unsupported, .loaded: break
      }
    }
    return view.rows.isEmpty ? .empty : .loaded(view)
  }
  static func keepsJournal(_ tasks: SessionTasksStore?) -> Bool {
    switch tasks?.journal {
    case .loading, .loaded, .failed: true
    case .idle, .unsupported, nil: false
    }
  }
  static func showsTab(tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    keepsJournal(tasks) || !nativeTasks(conversation.sections).isEmpty
  }
  static func listedTasks(tasks: SessionTasksStore?, conversation: ConversationStore) -> ListedTasks
  {
    let native = nativeTasks(conversation.sections)
    let supported = keepsJournal(tasks)
    guard supported || !native.isEmpty else { return .hidden }
    let context = TasksContext(
      sessionWorking: false, awaitingUser: false, canSend: false, journalRead: journalRead(tasks))
    let view = tasksView(
      entries: supported ? tasks?.entries ?? [] : [], nativeTasks: native, nativeMarkers: [],
      context: context)
    return .shown(Set(view.rows.map(\.id)))
  }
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
  static func journalRead(_ tasks: SessionTasksStore?) -> Bool {
    if case .failed? = tasks?.journal { return false }
    return true
  }
  static func tasksKnown(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard conversation.header != nil else { return false }
    guard let journal = tasks?.journal else { return true }
    return journal != .idle && journal != .loading
  }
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
  static func hasTasks(_ tasks: SessionTasksStore?, conversation: ConversationStore) -> Bool {
    guard case .shown(let ids) = listedTasks(tasks: tasks, conversation: conversation) else {
      return false
    }
    return !ids.isEmpty
  }

  // MARK: Workflows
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
      let states = list.rows.map {
        RunStep(
          id: $0.id, number: $0.number, name: $0.name, state: $0.state, goal: $0.goal, action: nil,
          actionTitle: nil)
      }
      content.graph = WorkflowGraphState(steps: steps, runSteps: states)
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
    content.workflowRun = WorkflowsMapping.run(
      run, owned: run.workflowName != nil, context: context)
    var actions = WorkflowDetailActions()
    actions.openSession = workflows.openSession
    actions.runControl = { runID, control in
      guard let target = store.descendants(of: run).first(where: { $0.id == runID }) else { return }
      let name = target.workflowName
      Task {
        switch control {
        case .stop: await store.stop(target, planName: name, workflowID: workflowID)
        case .play: await store.continuePlan(target, planName: name, workflowID: workflowID)
        case .stopping: break
        }
      }
    }
    actions.loadMoreDescendants = asyncAction { _ in
      await store.loadMoreDescendants(of: run, workflowID: workflowID)
    }
    content.workflowRunActions = actions
  }
}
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
