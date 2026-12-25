import Foundation
public import Observation
public import OmnigentCoreFFI

/// Saved workflows (the web's `useSavedWorkflows` and `useWorkflow`).
@Observable public final class WorkflowsStore: CoreBackedStore {
  /// The caller's workflows, drafts included, as far as paged.
  public private(set) var owned: CreationLoad<[SavedWorkflow]> = .idle
  /// The next page of ``owned``; `nil` on the last.
  public private(set) var ownedCursor: String?
  /// A further page of ``owned`` is being read.
  public private(set) var isLoadingMoreOwned = false
  /// The workflows shared with the caller, as far as paged.
  public private(set) var shared: CreationLoad<[SavedWorkflow]> = .idle
  /// The next page of ``shared``; `nil` on the last.
  public private(set) var sharedCursor: String?
  /// A further page of ``shared`` is being read.
  public private(set) var isLoadingMoreShared = false
  /// Each workflow with its steps, by id.
  public internal(set) var details: [String: CreationLoad<WorkflowDetail>] = [:]
  /// Workflows with a write in flight.
  public internal(set) var busyIDs: Set<String> = []
  /// A clone is in flight.
  public private(set) var isCloning = false
  /// The last failed list action (clone, delete, a run's message), until dismissed.
  public var actionError: CoreError?
  /// Why the last Save plan failed, by workflow, until the next try.
  public internal(set) var planErrors: [String: CoreError] = [:]
  /// Where each placed description source sits in its planning chat's journal, by entry id.
  public internal(set) var sourcePositions: [String: SourcePosition] = [:]
  /// A workflow the Workflows page should open: a new draft, a clone or a link.
  public var requestedWorkflowID: String?
  /// A workflow the Automations page should make an automation of, once.
  public var pendingAutomation: SavedWorkflow?
  /// Each workflow's runs, newest first, as far as paged.
  public internal(set) var runs: [String: CreationLoad<[WorkflowRun]>] = [:]
  /// The next page of each workflow's runs.
  public internal(set) var runCursors: [String: String] = [:]
  /// Workflows reading a further page of runs.
  public internal(set) var loadingMoreRuns: Set<String> = []
  /// The pages of runs below each run read after its first, by run id.
  public internal(set) var moreDescendants: [String: [WorkflowRun]] = [:]
  /// Where the next page of runs below each run starts, once one was read; `nil` after the last.
  public internal(set) var descendantCursors: [String: String?] = [:]
  /// Runs reading a further page of the runs below them.
  public internal(set) var loadingDescendants: Set<String> = []
  /// Runs whose Stop was taken, until their session is seen idle.
  public internal(set) var stoppingRuns: Set<String> = []
  /// Runs with a Stop or Continue in flight.
  public internal(set) var runActions: Set<String> = []
  /// Each session's current run of a workflow, by ``sessionRunKey(workflowID:sessionID:)``.
  public internal(set) var sessionRuns: [String: WorkflowRun] = [:]
  /// Who each workflow is shared with.
  public internal(set) var grants: [String: CreationLoad<[AutomationGrant]>] = [:]
  /// A share change is in flight.
  public internal(set) var isSavingGrant = false
  /// The last failed share change, until the sheet closes.
  public internal(set) var grantError: CoreError?
  let core: ClientCore
  @ObservationIgnored private var owner: String?
  init(core: ClientCore) { self.core = core }
  func belong(to owner: String) {
    guard owner != self.owner else { return }
    self.owner = owner
    reset()
  }
  func reset() {
    (owned, ownedCursor, shared, sharedCursor) = (.idle, nil, .idle, nil)
    (details, busyIDs, actionError, planErrors) = ([:], [], nil, [:])
    (sourcePositions, requestedWorkflowID, runs, runCursors) = ([:], nil, [:], [:])
    (moreDescendants, descendantCursors, stoppingRuns, sessionRuns, grants) = (
      [:], [:], [], [:], [:]
    )
  }
  /// The caller's workflow or one shared with them, from the lists.
  public func listed(_ id: String) -> SavedWorkflow? {
    owned.value?.first { $0.id == id } ?? shared.value?.first { $0.id == id }
  }
  private var ownedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    PagedSlot(
      items: \.owned, cursor: \.ownedCursor, loading: \.isLoadingMoreOwned, error: \.actionError)
  }
  private var sharedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    PagedSlot(
      items: \.shared, cursor: \.sharedCursor, loading: \.isLoadingMoreShared, error: \.actionError)
  }
  /// Reads the first page of the caller's workflows and.
  public func loadLists(sharing: Bool) async {
    await loadOwned()
    if sharing { await loadShared() }
  }
  /// Reads the first page of the caller's workflows.
  public func loadOwned() async {
    await loadFirstPage(ownedSlot, items: \.workflows, cursor: \.nextCursor) {
      try await $0.workflows(after: nil)
    }
  }
  /// Reads the next page of the caller's workflows; a failure keeps the rows read.
  public func loadMoreOwned() async {
    await loadNextPage(ownedSlot, id: \.id, items: \.workflows, cursor: \.nextCursor) {
      try await $0.workflows(after: $1)
    }
  }
  /// Reads the first page of the workflows shared with the caller.
  public func loadShared() async {
    await loadFirstPage(sharedSlot, items: \.workflows, cursor: \.nextCursor) {
      try await $0.sharedWorkflows(after: nil)
    }
  }
  /// Reads the next page of shared workflows; a failure keeps the rows read.
  public func loadMoreShared() async {
    await loadNextPage(sharedSlot, id: \.id, items: \.workflows, cursor: \.nextCursor) {
      try await $0.sharedWorkflows(after: $1)
    }
  }
  /// Reads a workflow with its steps; a reload keeps it on screen until it lands.
  public func loadDetail(_ id: String) async {
    await loadEntry(\.details, for: id, options: .keepExisting) { try await $0.workflow(id: id) }
  }
  /// Saves a draft and asks the page to open it.
  public func createDraft(
    name: String, description: String
  ) async -> Result<WorkflowDetail, CoreError> {
    await coreTry {
      let draft = try await $0.createWorkflowDraft(name: name, description: description)
      saved(draft)
      requestedWorkflowID = draft.workflow.id
      return draft
    }
  }
  /// Copies a workflow's saved plan into a new one and asks the page to open it.
  @discardableResult public func clone(_ id: String) async -> WorkflowDetail? {
    await performSaving(busy: \.isCloning, error: \.actionError, rejectIfBusy: true) {
      let copy = try await $0.cloneWorkflow(id: id)
      saved(copy)
      requestedWorkflowID = copy.workflow.id
      return copy
    }
  }
  /// Deletes one of the caller's workflows; a failure is in ``actionError``.
  @discardableResult public func delete(_ id: String) async -> Bool {
    await write(id) { core in
      try await core.deleteWorkflow(id: id)
      details[id] = nil
      runs[id] = nil
      if case .loaded(let rows) = owned { owned = .loaded(rows.filter { $0.id != id }) }
    }
  }
  /// Applies a reviewed proposal; a failure is in ``planErrors``.
  @discardableResult public func savePlan(
    _ id: String, steps: [PlanStep], description: DescriptionWrite?
  ) async -> Bool {
    await withBusy(\.busyIDs, key: id) { core in
      planErrors[id] = nil
      do {
        saved(try await core.saveWorkflowPlan(id: id, steps: steps, description: description))
        return true
      } catch {
        planErrors[id] = coreError(error)
        return false
      }
    } ?? false
  }
  /// Replaces the description with the user's wording.
  public func saveDescription(_ id: String, _ description: String) async -> CoreError? {
    busyIDs.insert(id)
    defer { busyIDs.remove(id) }
    do {
      saved(try await core.saveWorkflowDescription(id: id, description: description))
      return nil
    } catch { return coreError(error) }
  }
  /// Keeps `sessionID` as the workflow's planning chat, so it reopens on any device.
  @discardableResult public func setPlanningSession(_ id: String, sessionID: String) async -> Bool {
    await write(id) { saved(try await $0.setWorkflowPlanningSession(id: id, sessionId: sessionID)) }
  }
  /// Places a description's source proposal in its planning chat's journal, once.
  public func placeSource(sessionID: String, entryID: String) async {
    guard sourcePositions[entryID] == nil else { return }
    do {
      let position = try await core.journalEntryPosition(sessionId: sessionID, entryId: entryID)
      sourcePositions[entryID] = position.map { .at(position: $0) } ?? .elsewhere
    } catch {}
  }
  func saved(_ detail: WorkflowDetail) {
    details[detail.workflow.id] = .loaded(detail)
    let summary = detail.workflow
    guard case .loaded(var rows) = owned else { return }
    if let index = rows.firstIndex(where: { $0.id == summary.id }) {
      rows[index] = summary
    } else {
      rows.append(summary)
      rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    owned = .loaded(rows)
  }
  func write(_ id: String, _ body: (ClientCore) async throws -> Void) async -> Bool {
    await withBusy(\.busyIDs, key: id, error: \.actionError, body) != nil
  }
  /// How often an open workflow page reads its runs again.
  public static let runsRefresh: Duration = .seconds(10)
  /// Reads the newest page of a workflow's runs, keeping the older pages read.
  public func loadRuns(_ workflowID: String) async {
    await loadEntry(\.runs, for: workflowID, options: .keepExisting) { core in
      let page = try await core.workflowRuns(id: workflowID, before: nil, sessionId: nil)
      let kept =
        runCursors[workflowID] == nil
        ? []
        : (runs[workflowID]?.value ?? []).filter { known in
          !page.runs.contains { $0.id == known.id }
        }
      if kept.isEmpty { runCursors[workflowID] = page.nextCursor }
      settleStops(page.runs)
      return page.runs + kept
    }
  }
  /// Reads the next page of a workflow's runs; a failure keeps the runs read.
  public func loadMoreRuns(_ workflowID: String) async {
    guard let cursor = runCursors[workflowID] else { return }
    await withBusy(\.loadingMoreRuns, key: workflowID, error: \.actionError) { core in
      let page = try await core.workflowRuns(id: workflowID, before: cursor, sessionId: nil)
      runs[workflowID] = .loaded(
        (runs[workflowID]?.value ?? []).appendingUnseen(page.runs, by: \.id))
      runCursors[workflowID] = page.nextCursor == cursor ? nil : page.nextCursor
    }
  }
  /// The ``sessionRuns`` key of `sessionID`'s run of `workflowID`.
  public static func sessionRunKey(workflowID: String, sessionID: String) -> String {
    "\(workflowID)\n\(sessionID)"
  }
  /// Reads `sessionID`'s current run of `workflowID`.
  public func loadSessionRun(workflowID: String, sessionID: String) async {
    guard let page = try? await core.workflowRuns(id: workflowID, before: nil, sessionId: sessionID)
    else { return }
    sessionRuns[Self.sessionRunKey(workflowID: workflowID, sessionID: sessionID)] = page.runs.first(
      where: \.isCurrent)
    settleStops(page.runs)
  }
  /// The runs below `run`: its first page and those read since, each once.
  public func descendants(of run: WorkflowRun) -> [WorkflowRun] {
    mergeDescendantRuns(run: run, more: moreDescendants[run.id] ?? [])
  }
  /// Whether more runs below `run` can be read.
  public func hasMoreDescendants(of run: WorkflowRun) -> Bool {
    if let cursor = descendantCursors[run.id] { return cursor != nil }
    return run.descendantRunsCursor != nil
  }
  /// Reads the next page of the runs below `run` of `workflowID`; a failure keeps those read.
  public func loadMoreDescendants(of run: WorkflowRun, workflowID: String) async {
    guard let cursor = descendantCursors[run.id] ?? run.descendantRunsCursor else { return }
    await withBusy(\.loadingDescendants, key: run.id, error: \.actionError) { core in
      let page = try await core.workflowRunDescendants(
        workflowId: run.workflowId.isEmpty ? workflowID : run.workflowId, runId: run.id,
        sessionId: run.sessionId, after: cursor)
      moreDescendants[run.id, default: []].append(contentsOf: page.runs)
      descendantCursors[run.id] = page.nextCursor == cursor ? .some(nil) : .some(page.nextCursor)
    }
  }
  /// Asks a run's main agent to stop the plan and its workers.
  @discardableResult public func stop(
    _ run: WorkflowRun, planName: String?, workflowID: String?
  ) async -> Bool {
    let sent = await message(run, stopPlanMessage(planName: planName), workflowID: workflowID)
    if sent { stoppingRuns.insert(run.id) }
    return sent
  }
  /// Asks a run's main agent to pick its plan back up; a failure is in ``actionError``.
  @discardableResult public func continuePlan(
    _ run: WorkflowRun, planName: String?, workflowID: String?
  ) async -> Bool {
    stoppingRuns.remove(run.id)
    return await message(run, continuePlanMessage(planName: planName), workflowID: workflowID)
  }
  /// Sends a task's action to a run's session; a failure is in ``actionError``.
  @discardableResult public func perform(
    _ action: TaskAction, task: String, in run: WorkflowRun, workflowID: String?
  ) async -> Bool {
    if action == .stop { return await stop(run, planName: nil, workflowID: workflowID) }
    guard let text = taskActionMessage(action: action, taskName: task) else { return false }
    return await message(run, text, workflowID: workflowID)
  }
  private func message(_ run: WorkflowRun, _ text: String, workflowID: String?) async -> Bool {
    await withBusy(\.runActions, key: run.id) { core in
      let result = await coreResult {
        try await core.sendWorkflowRunMessage(
          sessionId: run.sessionId, workflowRunId: run.id, text: text)
      }
      if case .failure(let error) = result { actionError = error }
      if let workflowID { await loadRuns(workflowID) }
      return (try? result.get()) != nil
    } ?? false
  }
  private func settleStops(_ listed: [WorkflowRun]) {
    for run in listed where stoppingRuns.contains(run.id) && !isWorkflowRunWorking(run: run) {
      stoppingRuns.remove(run.id)
    }
  }
  /// Reads who a workflow is shared with.
  public func loadGrants(_ id: String) async {
    await loadEntry(\.grants, for: id, options: .keepExisting) {
      try await $0.workflowGrants(id: id)
    }
  }
  /// Shares a workflow with `userID` at read access; a failure is in ``grantError``.
  @discardableResult public func grant(_ id: String, to userID: String) async -> Bool {
    await changeGrant(id) { try await $0.grantWorkflowAccess(id: id, userId: userID) }
  }
  /// Stops sharing a workflow with `userID`; a failure is in ``grantError``.
  @discardableResult public func revoke(_ id: String, from userID: String) async -> Bool {
    await changeGrant(id) { try await $0.revokeWorkflowAccess(id: id, userId: userID) }
  }
  /// Forgets the last share failure, as the sheet closes.
  public func dismissGrantError() { grantError = nil }
  private func changeGrant(_ id: String, _ body: (ClientCore) async throws -> Void) async -> Bool {
    await performSaving(busy: \.isSavingGrant, error: \.grantError, rejectIfBusy: true) {
      try await body($0)
      await loadGrants(id)
      return true
    } == true
  }
}

/// The saved workflow a new session is for.
public struct WorkflowLaunchTarget: Hashable, Sendable {
  /// The workflow's id.
  public var id: String
  /// Its name.
  public var name: String
  /// What it does.
  public var description: String
  /// Creates a target.
  public init(id: String, name: String, description: String) {
    (self.id, self.name, self.description) = (id, name, description)
  }
}

/// What the new-session page starts for a saved workflow (web `WorkflowSessionRequest`).
public enum WorkflowLaunch: Hashable, Sendable {
  case run(WorkflowLaunchTarget)
  case plan(WorkflowLaunchTarget, prompt: String)
  /// The workflow.
  public var target: WorkflowLaunchTarget {
    switch self {
    case .run(let target), .plan(let target, _): target
    }
  }
}
