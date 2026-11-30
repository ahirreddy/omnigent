public import Observation
public import OmnigentCoreFFI

/// One conversation's Add (+) menu tools through the core: side chats, Codex plan mode and the
/// session goal. Failures are kept in ``lastError`` until dismissed. Also the Agents panel's
/// spawn tree.
@Observable
public final class SessionToolsStore {
  /// The session.
  public let sessionID: String
  /// The goal, once read; `nil` when there is none.
  public private(set) var goal: SessionGoal?
  /// The goal has been read at least once.
  public private(set) var isGoalLoaded = false
  /// A goal or plan request is in flight.
  public private(set) var isBusy = false
  /// The latest failure.
  public private(set) var lastError: CoreError?
  /// The spawn tree from its top-level session, once read.
  public private(set) var agentTree: AgentTree?
  /// Why the latest spawn tree read failed; the last good tree stays shown.
  public private(set) var agentTreeError: CoreError?

  private let core: ClientCore
  private var isReadingAgentTree = false
  /// Most recent timestamped terminal observation, including a confirmed clear.
  public private(set) var lastGoalObservation: SessionGoalObservation?
  @ObservationIgnored var goalChanged: ((SessionListStore.OpenGoal?) -> Void)?
  private var goalScope = SessionGoalScope.unknown
  private var goalRevision: UInt64 = 0
  private var goalReadSequence: UInt64 = 0

  func scopeGoal(to next: SessionGoalScope) {
    guard next != .unknown, next != goalScope else { return }
    let previous = goalScope
    goalScope = next
    goalRevision &+= 1
    if previous == .unknown, lastGoalObservation.map({ next.accepts($0.source) }) ?? !isGoalLoaded {
      return
    }
    lastGoalObservation = nil
    goal = nil
    isGoalLoaded = false
    goalChanged?(nil)
  }

  /// Whether a sidebar or transcript observation belongs to this conversation's current terminal.
  public func acceptsGoal(_ observation: SessionGoalObservation?) -> Bool {
    observation.map { goalScope.accepts($0.source) } ?? false
  }

  /// Applies only newer observations. A sparse snapshot leaves the last known goal intact.
  public func observeGoal(_ observation: SessionGoalObservation?) {
    guard let observation, acceptsGoal(observation),
      lastGoalObservation.map({ $0.reportedAt < observation.reportedAt }) ?? true
    else { return }
    lastGoalObservation = observation
    goalRevision &+= 1
    setGoal(observation.goal)
  }

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
  }

  /// Reads the goal.
  public func loadGoal() async {
    await refreshGoal(quietly: false)
  }

  /// Reads the live Codex goal without taking the mutation lock. A failed background read
  /// retains the most recent status and lets the presenter back off without showing an alert.
  @discardableResult
  public func refreshGoal(quietly: Bool) async -> Bool {
    guard !isBusy else { return false }
    goalReadSequence &+= 1
    let sequence = goalReadSequence
    let revision = goalRevision
    do {
      let result = try await core.refreshSessionGoal(sessionId: sessionID, strict: !quietly)
      guard sequence == goalReadSequence, revision == goalRevision, !Task.isCancelled
      else { return true }
      setGoal(result)
      if !quietly { dismissError() }
      return true
    } catch {
      if !quietly, sequence == goalReadSequence, revision == goalRevision, !Task.isCancelled {
        lastError = coreError(error)
      }
      return false
    }
  }

  /// Sets the goal's objective and token cap (`nil` clears it). `activate` starts it running;
  /// otherwise it keeps its status.
  /// - Returns: Whether the server accepted it.
  @discardableResult
  public func saveGoal(objective: String, tokenBudget: UInt64?, activate: Bool) async -> Bool {
    await changeGoal { core in
      try await core.setSessionGoal(
        sessionId: sessionID, objective: objective, tokenBudget: tokenBudget,
        active: activate ? true : nil)
    }
  }

  /// Pauses or resumes the goal.
  public func setGoalActive(_ active: Bool) async {
    await changeGoal { core in
      try await core.setSessionGoalActive(sessionId: sessionID, active: active)
    }
  }

  /// Clears the goal.
  public func clearGoal() async {
    await changeGoal { core in
      _ = try await core.clearSessionGoal(sessionId: sessionID)
      return nil
    }
  }

  /// Turns Codex plan mode on or off; the session's sections report the result.
  public func setPlanMode(_ enabled: Bool) async {
    await run { core in _ = try await core.setPlanMode(sessionId: sessionID, on: enabled) }
  }

  /// Sends a new side chat's first message the way this session's `harness` takes it: the
  /// server forks the side chat, or the session's own agent is asked to and reports it as a
  /// child. Each side chat being started keeps its own failure, so this neither marks the store
  /// busy nor sets ``lastError``.
  /// - Parameters:
  ///   - text: The first message.
  ///   - harness: The session's harness, as its header reports it.
  ///   - model: The model a forked side chat starts on; `nil` keeps the session's.
  ///   - effort: The effort it starts on; `nil` keeps the session's.
  /// - Returns: The side chat, or that the agent was asked to fork it.
  /// - Throws: The core's error when the side chat could not be started.
  public func startSideChat(
    text: String, harness: String?, model: String? = nil, effort: String? = nil
  ) async throws(CoreError) -> StartedSideChat {
    do {
      return try await core.startSideChat(
        sessionId: sessionID, harness: harness, text: text, modelOverride: model,
        reasoningEffort: effort)
    } catch {
      throw coreError(error)
    }
  }

  /// Reads the spawn tree. A read already in flight is not repeated.
  public func loadAgentTree() async {
    guard !isReadingAgentTree else { return }
    isReadingAgentTree = true
    defer { isReadingAgentTree = false }
    do {
      let tree = try await core.agentTree(sessionId: sessionID)
      if tree != agentTree { agentTree = tree }
      if agentTreeError != nil { agentTreeError = nil }
    } catch {
      agentTreeError = coreError(error)
    }
  }

  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() {
    if lastError != nil { lastError = nil }
  }

  @discardableResult
  private func changeGoal(_ write: (ClientCore) async throws -> SessionGoal?) async -> Bool {
    guard !isBusy else { return false }
    goalRevision &+= 1
    let revision = goalRevision
    return await run { core in
      let result = try await write(core)
      if revision == goalRevision { setGoal(result) }
    }
  }

  private func setGoal(_ goal: SessionGoal?) {
    if goal != self.goal { self.goal = goal }
    if !isGoalLoaded { isGoalLoaded = true }
    goalChanged?(
      .init(
        goal: goal, reportedAt: lastGoalObservation?.reportedAt ?? .min,
        source: lastGoalObservation?.source ?? goalScope.source))
  }

  /// Runs one request, keeping its failure. Returns whether it succeeded.
  @discardableResult
  private func run(_ body: (ClientCore) async throws -> Void) async -> Bool {
    guard !isBusy else { return false }
    isBusy = true
    defer { isBusy = false }
    do {
      try await body(core)
      dismissError()
      return true
    } catch {
      lastError = coreError(error)
      return false
    }
  }
}
