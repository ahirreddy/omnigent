import Foundation
import Observation
import OmnigentCoreFFI
import OmnigentPlatform
import OmnigentStores
import OmnigentUIComponents

struct AutomationDetailAdapter: PageAdapter {
  let pages: PagesStore
  let automation: Automation
  let open: (String) -> Void
  let back: @MainActor () -> Void
  let edit: @MainActor () -> Void
  var share: (@MainActor () -> Void)?
  var notify: @MainActor (String) -> Void = { _ in }
  var connection: ConnectionStore?
  var openWorkflow: (@MainActor (String) -> Void)?
  var readsRunsEvery: Duration = .seconds(30)
  var local = Fields()
  var identity: AnyHashable { automation.id }
  @Observable final class Fields {
    var highlighted: String?
    let time = NativeValue<Date>.local(.now)
    @ObservationIgnored var openURL = NativeViewContext().openURL
  }
  func render(in page: PageAdapterContent<Self>) {
    local.openURL = page.context.openURL
    let state = AutomationDetailMapping.state(
      automation, pages: pages, now: local.time.value, calendar: .current,
      tasks: connection.map(runTasksContext))
    page.show(
      AutomationDetailView(
        state: AutomationDetailMapping.highlighting(local.highlighted, in: state),
        actions: actions))
    page.minuteClock(local.time)
    if let pending = pages.startedRuns[automation.id] ?? local.highlighted {
      page.load("started", key: pending) { await awaitStartedRun() }
    }
    page.poll("runs", key: automation.id, every: readsRunsEvery) { await reloadRuns() }
  }
  func stop() { local.highlighted = nil }
  private func awaitStartedRun() async {
    guard let runID = pages.startedRuns[automation.id] else { return }
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: AutomationDetailMapping.startedRunWait)
    do {
      while clock.now < deadline {
        await reloadRuns()
        guard !Task.isCancelled, pages.startedRuns[automation.id] == runID else { return }
        if (pages.automationRuns[automation.id]?.value ?? []).contains(where: { $0.id == runID }) {
          pages.startedRuns[automation.id] = nil
          local.highlighted = runID
          try await Task.sleep(for: AutomationDetailMapping.highlightTime)
          if local.highlighted == runID { local.highlighted = nil }
          return
        }
        try await Task.sleep(for: AutomationDetailMapping.startedRunPoll)
      }
    } catch { return }
    pages.startedRuns[automation.id] = nil
  }
  var actions: AutomationDetailActions {
    var actions = AutomationDetailActions()
    let id = automation.id
    (actions.back, actions.edit) = (back, edit)
    actions.delete = asyncAction {
      if await pages.deleteAutomation(id) { back() }
    }
    let notify = notify
    actions.runNow = asyncAction {
      let started = await AutomationsAdapter.runNow(
        pages, id: id, started: "Run triggered, it will start shortly", notify: notify)
      if started { await pages.loadAutomationRuns(id) }
    }
    actions.setPaused = asyncAction { await pages.setAutomationPaused(id, $0) }
    actions.share = share
    actions.openSession = { open($0) }
    actions.openPullRequest = { local.openURL($0) }
    actions.runTasks = runTaskActions()
    actions.retry = asyncAction { await pages.loadAutomationRuns(id) }
    actions.dismissError = pages.dismissAutomationError
    return actions
  }
  func runTaskActions() -> WorkflowDetailActions {
    var actions = WorkflowDetailActions()
    actions.openSession = { open($0) }
    guard let connection else { return actions }
    actions.openTask = { sessionID, stepID in
      connection.tasks(sessionID)?.taskToShow = stepID
      open(sessionID)
    }
    actions.openWorkflow = openWorkflow
    guard let workflows = connection.workflows else { return actions }
    actions.runControl = { planID, control in
      guard let (steps, run) = plan(planID) else { return }
      Task {
        await connection.applyWorkflowControl(
          control, run: run, planName: steps.planName, workflowID: nil)
        await reloadRuns()
      }
    }
    actions.taskAction = { planID, stepID, action in
      guard let (_, run) = plan(planID), let step = run.steps.first(where: { $0.id == stepID })
      else { return }
      Task {
        await workflows.perform(action, task: step.name, in: run, workflowID: nil)
        await reloadRuns()
      }
    }
    return actions
  }
  private func plan(_ planID: String) -> (AutomationRunSteps, WorkflowRun)? {
    guard let connection else { return nil }
    let runs = pages.automationRuns[automation.id]?.value ?? []
    let context = runTasksContext(connection)
    for (runID, steps) in pages.automationRunSteps[automation.id] ?? [:] {
      guard let run = runs.first(where: { $0.id == runID }),
        let workflowRun = AutomationDetailMapping.workflowRun(steps, of: run, context: context),
        workflowRun.id == planID
      else { continue }
      return (steps, workflowRun)
    }
    return nil
  }
  func runTasksContext(_ connection: ConnectionStore) -> AutomationDetailMapping.RunTasksContext {
    var context = AutomationDetailMapping.RunTasksContext()
    context.sessionWorking = { AutomationDetailMapping.sessionWorking($0, connection: connection) }
    context.stopping = { connection.stoppingRuns($0) }
    context.acting = connection.workflows?.runActions ?? []
    return context
  }
  func reloadRuns() async {
    await pages.loadAutomationRuns(automation.id)
    if AutomationDetailMapping.showsPullRequests(automation, pages: pages) {
      await pages.loadAutomationRunPullRequests(automation.id)
    }
    if AutomationDetailMapping.showsRunSteps(automation, pages: pages) {
      await pages.loadAutomationRunSteps(automation.id)
    }
  }
}
enum AutomationDetailMapping {
  static let startedRunPoll: Duration = .seconds(4)
  static let startedRunWait: Duration = .seconds(120)
  static let highlightTime: Duration = .seconds(3)
  struct RunTasksContext {
    var sessionWorking: (AutomationRun) -> Bool = { _ in false }
    var stopping: ([WorkflowRun]) -> Set<String> = { _ in [] }
    var acting: Set<String> = []
  }
  static func state(
    _ automation: Automation, pages: PagesStore, now: Date, calendar: Calendar,
    tasks: RunTasksContext? = nil
  ) -> AutomationDetailState {
    let catalog = pages.automationCatalog.value
    var schedule = automation.scheduleText
    if automation.isTrigger {
      schedule = "Runs when new items match"
    } else if let next = automation.nextRunAt {
      schedule +=
        " \u{00B7} Next run "
        + formatNextRun(nextRunAt: next, now: Int64(now.timeIntervalSince1970))
    }
    let shown = triggerPromptDisplay(prompt: automation.prompt, isTrigger: automation.isTrigger)
    var state = AutomationDetailState(
      id: automation.id, name: automation.name, isPaused: automation.state == .paused,
      scheduleText: schedule, prompt: shown.text,
      agent: catalog?.agents.first { $0.id == automation.agentId }?.name ?? automation.agentId,
      host: host(automation, catalog: catalog))
    state.isTrigger = automation.isTrigger
    state.promptTitle =
      automation.sourceSessionId != nil
      ? "Additional instructions" : (shown.instructionsOnly ? "Instructions" : "Prompt")
    if automation.sharedWithMe {
      state.sharedBy = automation.ownerName
    } else if pages.offered?.automationSharing == true {
      state.canShare = true
      state.shareDisabledReason = ShareAdapter.unavailableReason(
        pages.offered, automation: automation)
    }
    if let source = automation.sourceSessionId {
      if automation.sharedWithMe {
        state.startsFrom = "Each run starts with a copy of a session the owner chose."
      } else {
        (state.startsFrom, state.startsFromSessionID) = ("Source session", source)
      }
    }
    state.configuration = configuration(automation, pages: pages, host: state.host)
    if automation.continuesSession, automation.sessionId != nil {
      state.configurationNote =
        "Model, effort, and permission mode are the saved launch settings. The continued session may have changed settings since it started."
    }
    state.isBusy = pages.busyAutomationIDs.contains(automation.id)
    state.actionError = pages.automationError?.message
    let runs = pages.automationRuns[automation.id]
    (state.isLoadingRuns, state.runsError) = (runs?.isLoading == true, runs?.errorMessage)
    state.runs = rows(automation, pages: pages, now: now, calendar: calendar, tasks: tasks)
    return state
  }
  static func showsPullRequests(_ automation: Automation, pages: PagesStore) -> Bool {
    pages.offered?.automationRunPullRequests == true && !automation.sharedWithMe
  }
  static func configuration(_ automation: Automation, pages: PagesStore, host: String)
    -> [AutomationConfigField]
  {
    let agent = pages.automationCatalog.value?.agents.first { $0.id == automation.agentId }
    var fields = [
      AutomationConfigField(label: "Agent", value: agent?.name ?? automation.agentId),
      AutomationConfigField(label: "Host", value: host),
      AutomationConfigField(label: "Model", value: modelLabel(automation.modelOverride)),
      AutomationConfigField(label: "Effort", value: effortLabel(automation.reasoningEffort)),
      AutomationConfigField(
        label: "Permission mode", value: permissionLabel(automation.permissionMode, agent: agent)),
      AutomationConfigField(
        label: "Session",
        value: automation.continuesSession
          ? "Continue in the same session" : "New session each run"),
      AutomationConfigField(
        label: "Workspace",
        value: automation.workspace
          ?? (automation.runsInSandbox ? "Sandbox default" : "Host home directory")),
    ]
    if !automation.sharedWithMe,
      automation.projectId != nil || pages.offered?.automationProjects == true
    {
      let name = (pages.automationProjects.value ?? []).first { $0.id == automation.projectId }?
        .name
      fields.append(
        AutomationConfigField(
          label: "Project", value: name ?? automation.projectId ?? "No project"))
    }
    fields.append(AutomationConfigField(label: "Timezone", value: automation.timezone))
    fields.append(
      AutomationConfigField(
        label: "Cost limit per run", value: describeCostLimit(maxCostUsd: automation.maxCostUsd)))
    return fields
  }
  private static func modelLabel(_ model: String?) -> String {
    guard let model, !model.isEmpty else { return "Agent default" }
    return AutomationEditorMapping.claudeModels.first { $0.id == model }?.name ?? model
  }
  private static func effortLabel(_ effort: String?) -> String {
    guard let effort, !effort.isEmpty else { return "Agent default" }
    return AutomationEditorMapping.claudeEfforts.first { $0.id == effort }?.name
      ?? effort.capitalized
  }
  private static func permissionLabel(_ mode: String?, agent: OmnigentCoreFFI.CreationAgent?)
    -> String
  {
    guard let mode, !mode.isEmpty else { return "Agent default" }
    if mode == "default", agent?.harnessId != "claude-native" { return "Agent default" }
    let options = agent.flatMap { creationApprovalModeMenu(agent: $0)?.options } ?? []
    return options.first { $0.value == mode }?.title ?? mode
  }
  static func host(_ automation: Automation, catalog: OmnigentCoreFFI.CreationCatalog?) -> String {
    if automation.runsInSandbox { return "New Sandbox" }
    guard let id = automation.hostId else { return "Most recently active host" }
    if let name = catalog?.hosts.first(where: { $0.hostId == id })?.name { return name }
    return automation.sharedWithMe ? "The owner\u{2019}s host" : id
  }
  static func row(
    _ run: AutomationRun, now: Date, calendar: Calendar, pullRequests: RunPullRequests? = nil,
    steps: AutomationRunSteps? = nil
  ) -> AutomationRunRow {
    let showsActivity = steps?.isCurrent ?? true
    var row = AutomationRunRow(
      id: run.id, indicator: indicator(run, showsActivity: showsActivity),
      timestamp: timestamp(run.startedAt.unixDate, now: now, calendar: calendar))
    row.duration = run.duration
    row.statusLabel =
      run.inFlightLabel ?? (showsActivity && run.sessionRunning ? "Session running" : nil)
    (row.failureStage, row.failureReason) = (run.failureStage, run.failureReason)
    (row.errorDetail, row.sessionCost) = (run.errorDetail, run.sessionCost)
    (row.needsApproval, row.sessionID) = (showsActivity && run.needsApproval, run.sessionId)
    if let pullRequests, !pullRequests.pullRequests.isEmpty {
      row.pullRequestSummary = pullRequests.summary
      row.pullRequests = pullRequests.pullRequests.compactMap { pullRequest in
        URL(string: pullRequest.url).map {
          AutomationRunPullRequest(
            url: $0, number: pullRequest.number,
            title: pullRequest.title ?? pullRequest.repository,
            status: pullRequest.statusLabel, repository: pullRequest.repository,
            origin: pullRequest.createdByRun ? "Opened by this run" : "Worked on by this run")
        }
      }
    }
    return row
  }
  private static func indicator(_ run: AutomationRun, showsActivity: Bool)
    -> AutomationRunRow.Indicator
  {
    switch run.status {
    case .failed, .incomplete: .failed
    case .skipped: .skipped
    case .starting, .running: .inFlight
    case .succeeded where showsActivity && run.sessionRunning: .sessionRunning
    case .succeeded: run.unread ? .unread : .completed
    case .scheduled, .unknown: .queued
    }
  }
  static func timestamp(_ date: Date, now: Date, calendar: Calendar) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "Yesterday, \(time)"
    }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    let day =
      sameYear
      ? date.formatted(.dateTime.month(.abbreviated).day())
      : date.formatted(.dateTime.month(.abbreviated).day().year())
    return "\(day), \(time)"
  }

  // MARK: Tasks & Highlighting
  static func rows(
    _ automation: Automation, pages: PagesStore, now: Date, calendar: Calendar,
    tasks: RunTasksContext?
  ) -> [AutomationRunRow] {
    let runs = pages.automationRuns[automation.id]?.value ?? []
    let pullRequests = pages.automationRunPullRequests[automation.id] ?? [:]
    let plans =
      showsRunSteps(automation, pages: pages) ? pages.automationRunSteps[automation.id] : nil
    let stopping =
      tasks.map { context in
        context.stopping(
          runs.compactMap { run in
            plans?[run.id].flatMap { workflowRun($0, of: run, context: context) }
          })
      } ?? []
    return runs.map { run in
      let steps = plans?[run.id]
      var shown = row(
        run, now: now, calendar: calendar, pullRequests: pullRequests[run.id], steps: steps)
      if let steps, let tasks {
        addTasks(steps, of: run, to: &shown, context: tasks, stopping: stopping)
      }
      return shown
    }
  }
  static func showsRunSteps(_ automation: Automation, pages: PagesStore) -> Bool {
    pages.offered?.workflows == true && !automation.sharedWithMe
  }
  static func workflowRun(
    _ steps: AutomationRunSteps, of run: AutomationRun, context: RunTasksContext
  ) -> WorkflowRun? {
    guard let sessionID = run.sessionId else { return nil }
    return automationRunWorkflowRun(
      steps: steps, sessionId: sessionID, startedAt: run.startedAt,
      sessionWorking: steps.isCurrent && context.sessionWorking(run))
  }
  static func addTasks(
    _ steps: AutomationRunSteps, of run: AutomationRun, to row: inout AutomationRunRow,
    context: RunTasksContext, stopping: Set<String>
  ) {
    row.statusText = automationRunStatusText(steps: steps)
    guard let workflowRun = workflowRun(steps, of: run, context: context) else { return }
    let working = workflowRun.sessionStatus == .running
    let acts = automationRunTakesActions(steps: steps)
    let isStopping = stopping.contains(workflowRun.id)
    var tasks = WorkflowRunRowState(
      id: workflowRun.id, sessionID: workflowRun.sessionId, title: steps.planName ?? "Workflow",
      startedAt: run.startedAt.unixDate, glyph: .waiting, stateLabel: "")
    if acts {
      tasks.control = workflowRunControl(
        run: workflowRun, sessionWorking: working, stopping: isStopping, owned: true)
    }
    tasks.isActing = context.acting.contains(workflowRun.id)
    let runSteps = workflowRunSteps(
      run: workflowRun, sessionWorking: working, stopping: isStopping, owned: acts)
    let graph = WorkflowGraphState(steps: steps.steps, runSteps: runSteps)
    (tasks.steps, tasks.graph, tasks.workflowLinkID) = (graph.steps, graph, steps.workflowId)
    row.tasks = tasks
  }
  @MainActor
  static func sessionWorking(_ run: AutomationRun, connection: ConnectionStore) -> Bool {
    guard let sessionID = run.sessionId else { return false }
    let live = connection.conversations[sessionID].map {
      TasksAdapter.isWorking($0, summary: nil)
    }
    let listed = connection.sessionList.session(sessionID).map {
      $0.status == .running || $0.backgroundWorkRunning
    }
    return live == true || (listed ?? (run.status == .running || run.sessionRunning))
  }
  static func highlighting(_ id: String?, in state: AutomationDetailState) -> AutomationDetailState
  {
    guard let id else { return state }
    var lit = state
    lit.runs = state.runs.map { row in
      var row = row
      row.isHighlighted = row.id == id
      return row
    }
    return lit
  }
}
