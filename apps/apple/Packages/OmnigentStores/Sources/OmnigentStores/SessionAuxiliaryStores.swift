import Foundation
public import Observation
public import OmnigentCoreFFI

/// The Canvas page.
@Observable public final class CanvasStore {
  /// The caller's canvas sessions.
  public private(set) var sessions: CreationLoad<[SessionSummary]> = .idle
  /// The rest of the list is loading behind the sidebar's rows on screen.
  public private(set) var isRefreshing = false
  /// The list on screen is the sidebar's rows, until the first full read lands.
  public private(set) var isPreview = false
  /// The last reload's failure, while the earlier list stays on screen.
  public private(set) var refreshError: CoreError?
  /// Saved card spots by session.
  public private(set) var saved: [String: CanvasPosition] = [:]
  /// The board on screen: ``mainCanvasId()`` or a project's ``projectCanvasId(project:)``.
  public private(set) var activeBoard = mainCanvasId()
  /// Every listed card's position, saved or on its board's grid.
  public private(set) var positions: [String: CanvasPosition] = [:]
  /// The board each listed session is on.
  public private(set) var boardOf: [String: String] = [:]
  /// The board id of each project, in the projects' order.
  public private(set) var projectBoards: [String] = []
  /// The board, and the session beside it, a `/canvas` link asks the page to show.
  public var requestedLink: CanvasLinkRequest?
  private let core: ClientCore
  private let defaults: UserDefaults
  @ObservationIgnored private var loadID: UUID?
  @ObservationIgnored private var partialCount = 0
  @ObservationIgnored private var key: String?
  @ObservationIgnored private var projects: [ProjectSummary] = []
  @ObservationIgnored private var viewerID: String?
  init(core: ClientCore, defaults: UserDefaults = .standard) {
    (self.core, self.defaults) = (core, defaults)
  }
  /// Loads the spots and board saved for `key` (one server and user).
  public func bind(key: String) {
    guard self.key != key else { return }
    if self.key != nil {
      (loadID, sessions, isRefreshing, isPreview, refreshError, boardOf) = (
        nil, .idle, false, false, nil, [:]
      )
    }
    (self.key, positions) = (key, [:])
    let stored = defaults.dictionary(forKey: "\(key).positions") as? [String: [Int]] ?? [:]
    saved = stored.compactMapValues {
      $0.count == 2 ? snapCanvasPosition(x: Int64($0[0]), y: Int64($0[1])) : nil
    }
    activeBoard = defaults.string(forKey: "\(key).board") ?? mainCanvasId()
  }
  /// Reads the sessions, keeping the list on screen until the read lands.
  public func load(viewerID: String?, preview: [SessionSummary] = []) async {
    let id = UUID()
    (loadID, partialCount) = (id, 0)
    let wantsProgress = sessions.value == nil || isPreview
    if sessions.value == nil {
      if preview.isEmpty {
        sessions = .loading
      } else {
        (sessions, isPreview) = (.loaded(preview), true)
        relayout(projects: projects, viewerID: viewerID)
      }
    }
    isRefreshing = isPreview
    defer { if loadID == id { (loadID, isRefreshing) = (nil, false) } }
    do {
      let loaded = try await fetchCanvasSessions(
        viewerID: viewerID, preview: preview, id: id, withProgress: wantsProgress)
      guard loadID == id, !Task.isCancelled else { return }
      let wasPreview = isPreview
      isPreview = false
      if sessions.value != loaded || wasPreview {
        sessions = .loaded(loaded)
        relayout(projects: projects, viewerID: viewerID)
      }
      setIfChanged(on: self, \.refreshError, to: nil)
    } catch {
      guard loadID == id, !Task.isCancelled else { return }
      if sessions.value == nil {
        sessions = .failed(coreError(error))
      } else {
        refreshError = coreError(error)
      }
    }
  }
  private func fetchCanvasSessions(
    viewerID: String?, preview: [SessionSummary], id: UUID, withProgress: Bool
  ) async throws -> [SessionSummary] {
    guard withProgress else { return try await core.canvasSessions(viewerId: viewerID) }
    let listener = CanvasPageRelay { [weak self] rows in
      Task { @MainActor in self?.showPartial(rows, id: id, preview: preview, viewerID: viewerID) }
    }
    return try await core.canvasSessionsWithProgress(viewerId: viewerID, listener: listener)
  }
  private func showPartial(
    _ rows: [SessionSummary], id: UUID, preview: [SessionSummary], viewerID: String?
  ) {
    guard loadID == id, rows.count > partialCount else { return }
    (partialCount, isPreview, isRefreshing) = (rows.count, true, true)
    sessions = .loaded(rows.appendingUnseen(preview, by: \.id))
    relayout(projects: projects, viewerID: viewerID)
  }
  /// Shows `board`, remembered for the next visit.
  public func select(board: String) {
    guard activeBoard != board else { return }
    activeBoard = board
    if let key { defaults.set(board, forKey: "\(key).board") }
  }
  /// Places every listed card on its board and, once the full list is known, saves each spot.
  public func relayout(projects: [ProjectSummary], viewerID: String?) {
    (self.projects, self.viewerID) = (projects, viewerID)
    setIfChanged(on: self, \.projectBoards, to: projects.map { projectCanvasId(project: $0) })
    guard let listed = sessions.value else { return }
    let shown = saved.merging(positions) { _, onScreen in onScreen }
    let next = canvasPositions(
      sessions: listed, projects: projects, saved: shown, viewerId: viewerID)
    setIfChanged(on: self, \.positions, to: next)
    setIfChanged(
      on: self, \.boardOf,
      to: listed.keyedFirst {
        ($0.id, canvasIdFor(session: $0, projects: projects, viewerId: viewerID))
      })
    guard !isPreview, next != saved else { return }
    saved = next
    persist()
  }
  /// Drops `sessionID`'s card with its top-left corner at `(left, top)`, snapped to the grid.
  public func move(_ sessionID: String, left: Int64, top: Int64) {
    let position = snapCanvasPosition(x: left, y: top)
    guard saved[sessionID] != position else { return }
    saved[sessionID] = position
    persist()
    if positions[sessionID] != nil { positions[sessionID] = position }
  }
  /// Lays the active board's cards out afresh.
  public func resetLayout() {
    guard let listed = sessions.value else { return }
    saved = resetCanvasPositions(
      sessions: listed, projects: projects, saved: saved, viewerId: viewerID, canvasId: activeBoard)
    persist()
    positions = positions.filter { boardOf[$0.key] != activeBoard }
    relayout(projects: projects, viewerID: viewerID)
  }
  private func persist() {
    guard let key else { return }
    defaults.set(
      saved.mapValues { [Int($0.x), Int($0.y)] } as [String: [Int]], forKey: "\(key).positions")
  }
}
/// What a `/canvas?canvas=<board>` or `/canvas/c/<session>` link opens on the Canvas page.
public struct CanvasLinkRequest: Equatable, Sendable {
  /// The board; `nil` is Main.
  public var board: String?
  /// The session shown beside the board.
  public var sessionID: String?
  /// Creates a request.
  public init(board: String?, sessionID: String?) {
    (self.board, self.sessionID) = (board, sessionID)
  }
}
private nonisolated final class CanvasPageRelay: CanvasPageListener, Sendable {
  let receive: @Sendable ([SessionSummary]) -> Void
  init(_ receive: @escaping @Sendable ([SessionSummary]) -> Void) { self.receive = receive }
  func onPage(sessions: [SessionSummary]) { receive(sessions) }
}
/// Notifications the core decided to show, and the app badge.
@Observable public final class NotificationsStore {
  /// Notifications not yet taken by the presenter, oldest first.
  public private(set) var pending: [AttentionNotification] = []
  /// Sessions the core's notification tracker counts: waiting for input and not being viewed.
  public private(set) var badgeSessionIDs: [String] = []
  /// Whether the app may show notifications.
  public private(set) var isAllowed = false
  /// Hosts that went offline, for the runner-offline notification.
  public let offlineHosts = OfflineHosts()
  private let core: ClientCore
  private let list: SessionListStore
  private var rollup = ChildNotificationRollup()
  @ObservationIgnored private var ownTurnEnds: Set<Int> = []
  init(core: ClientCore, list: SessionListStore) { (self.core, self.list) = (core, list) }
  /// The badge count.
  public var badgeCount: Int { Int(list.attentionTotals.sessionsNeedingYou) }
  /// Hands the pending notifications to the presenter.
  public func take() -> [AttentionNotification] {
    defer {
      (pending, ownTurnEnds) = ([], [])
      rollup.reset()
    }
    return pending
  }
  /// Hands the pending notifications to the presenter, as the web does.
  public func takeWithReplyPreviews() async -> (
    notifications: [AttentionNotification], failures: [CoreError]
  ) {
    let previewed = ownTurnEnds
    var notifications = take()
    var failures: [CoreError] = []
    for index in previewed.sorted() where notifications.indices.contains(index) {
      do {
        if let preview = try await core.latestOutput(sessionId: notifications[index].sessionId)?
          .preview, !preview.isEmpty
        {
          notifications[index].body = preview
        }
      } catch { failures.append(coreError(error)) }
    }
    return (notifications, failures)
  }
  /// Records whether notification permission was granted.
  public func setAllowed(_ allowed: Bool) {
    isAllowed = allowed
    core.setNotificationsAllowed(allowed: allowed)
  }
  func notify(_ notification: AttentionNotification) {
    let parent = list.parent(of: notification.sessionId).map {
      ChildNotificationRollup.Parent(id: $0, title: list.session($0)?.title)
    }
    if notification.kind == .completed, parent == nil || parent?.id == notification.sessionId {
      ownTurnEnds.insert(pending.count)
    }
    rollup.add(
      notification, to: &pending, parent: parent,
      childTitle: list.session(notification.sessionId)?.title)
  }
  func badge(_ ids: [String]) { badgeSessionIDs = ids }
}
/// Rolls sub-agent notifications into their parent, as Warp and the roadmap describe.
public struct ChildNotificationRollup: Sendable {
  /// A child's parent, as the session list knows it.
  public struct Parent: Hashable, Sendable {
    /// The parent session.
    public var id: String
    /// Its title, when known.
    public var title: String?
    /// Creates a parent.
    public init(id: String, title: String?) { (self.id, self.title) = (id, title) }
  }
  private struct Key: Hashable {
    let parent: String
    let kind: NotificationKind
  }
  private var children: [Key: [String]] = [:]
  /// Creates an empty rollup.
  public init() {}
  /// Adds `notification` to `pending`, rolled into its parent when it comes from a child.
  public mutating func add(
    _ notification: AttentionNotification, to pending: inout [AttentionNotification],
    parent: Parent?, childTitle: String? = nil
  ) {
    guard let parent, parent.id != notification.sessionId else {
      pending.append(notification)
      return
    }
    let key = Key(parent: parent.id, kind: notification.kind)
    let name = notification.title ?? childTitle ?? "A subagent"
    let previous = children[key] ?? []
    var names = previous
    if !names.contains(name) { names.append(name) }
    children[key] = names
    let rolled = AttentionNotification(
      sessionId: parent.id, kind: notification.kind, title: parent.title,
      body: Self.body(kind: notification.kind, names: names))
    let earlier = previous.isEmpty ? nil : Self.body(kind: notification.kind, names: previous)
    if let earlier,
      let index = pending.firstIndex(where: {
        $0.sessionId == parent.id && $0.kind == notification.kind && $0.body == earlier
      })
    {
      pending[index] = rolled
    } else {
      pending.append(rolled)
    }
  }
  /// The presenter took everything pending; the next child notification starts a new group.
  public mutating func reset() { children = [:] }
  static func body(kind: NotificationKind, names: [String]) -> String {
    let subject =
      names.count == 1 ? "Subagent \u{201C}\(names[0])\u{201D}" : "\(names.count) subagents"
    return switch kind {
    case .approval: "\(subject) \(names.count == 1 ? "is" : "are") asking for your input."
    case .completed: "\(subject) finished."
    case .failed: "\(subject) failed."
    }
  }
}
/// A host that was online and went offline, for the "A runner goes offline" notification.
public struct HostWentOffline: Hashable, Sendable {
  /// The host's id.
  public let hostID: String
  /// Its display name.
  public let name: String
  /// Creates the record.
  public init(hostID: String, name: String) { (self.hostID, self.name) = (hostID, name) }
}
struct HostOfflineWatch: Equatable {
  private var online: [String: Bool] = [:]
  mutating func observe(_ hosts: [CreationHost]) -> [HostWentOffline] {
    guard !hosts.isEmpty else { return [] }
    var wentOffline: [HostWentOffline] = []
    var next: [String: Bool] = [:]
    for host in hosts where host.sandboxProvider == nil {
      let isOnline = host.status == "online"
      next[host.hostId] = isOnline
      if online[host.hostId] == true, !isOnline {
        wentOffline.append(HostWentOffline(hostID: host.hostId, name: host.name))
      }
    }
    online = next
    return wentOffline
  }
}
/// The hosts that went offline since the notifier last took them.
@Observable public final class OfflineHosts {
  /// Waiting for the notifier, oldest first.
  public private(set) var pending: [HostWentOffline] = []
  @ObservationIgnored private var watch = HostOfflineWatch()
  init() {}
  func observe(_ hosts: [CreationHost]) {
    let offline = watch.observe(hosts)
    if !offline.isEmpty { pending.append(contentsOf: offline) }
  }
  /// Hands the pending hosts to the notifier.
  public func take() -> [HostWentOffline] {
    defer { if !pending.isEmpty { pending = [] } }
    return pending
  }
}
/// The decision cards of one conversation. A pending card is never hidden.
@Observable public final class DecisionStore {
  /// Every card, pending or locally answered.
  public private(set) var cards: [DecisionCard] = []
  /// Answers given here, by card id.
  public private(set) var answers: [String: DecisionResponse] = [:]
  /// The last failed answer, by card id.
  public private(set) var errors: [String: CoreError] = [:]
  private var answeredAttempts: [String: String] = [:]
  private let sessionID: String
  private let core: ClientCore
  private let listStatus: ListStatusExpectation
  init(
    sessionID: String, core: ClientCore, listStatus: ListStatusExpectation = ListStatusExpectation()
  ) { (self.sessionID, self.core, self.listStatus) = (sessionID, core, listStatus) }
  /// Cards the user has not answered.
  public var pending: [DecisionCard] { cards.filter { !$0.answered && answers[$0.id] == nil } }
  /// The outstanding human task for this page, from its own session.
  public func browserHandoff(remote: Bool, tabID: String) -> DecisionCard? {
    pending.first {
      $0.targetSessionId == sessionID && $0.browserHandoff?.remote == remote
        && $0.browserHandoff?.tabId == tabID
    }
  }
  /// Sends `response` for `card`, once.
  public func resolve(_ card: DecisionCard, with response: DecisionResponse) async {
    guard answers[card.id] == nil else { return }
    let othersPending = pending.contains { $0.id != card.id }
    (answers[card.id], answeredAttempts[card.id], errors[card.id]) = (
      response, card.permissions.nativeDelivery?.attempt, nil
    )
    let expectation = othersPending ? nil : listStatus.expect(.running)
    do {
      try await core.resolveDecision(sessionId: sessionID, decisionId: card.id, response: response)
    } catch {
      expectation?.withdraw()
      if answers[card.id] != nil { answers[card.id] = nil }
      errors[card.id] = coreError(error)
    }
  }
  func replace(_ cards: [DecisionCard]) {
    self.cards = cards
    let ids = Set(cards.map(\.id))
    errors = errors.filter { ids.contains($0.key) }
    for id in answers.keys where !ids.contains(id) { answers[id] = nil }
    // Reopen a card when an unconfirmed terminal verdict returns under a new attempt.
    for card in cards where answers[card.id] != nil {
      guard let delivery = card.permissions.nativeDelivery, delivery.state == .unconfirmed,
        delivery.attempt != answeredAttempts[card.id]
      else { continue }
      answers[card.id] = nil
    }
    answeredAttempts = answeredAttempts.filter { answers[$0.key] != nil }
  }
}
/// One conversation's Add menu tools through the core.
@Observable public final class SessionToolsStore: CoreBackedStore {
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
  /// Most recent timestamped terminal observation, including a confirmed clear.
  public private(set) var lastGoalObservation: SessionGoalObservation?
  let core: ClientCore
  private var isReadingAgentTree = false
  @ObservationIgnored var goalChanged: ((SessionListStore.OpenGoal?) -> Void)?
  private var goalScope = SessionGoalScope.unknown
  private var goalRevision: UInt64 = 0
  private var goalReadSequence: UInt64 = 0
  init(sessionID: String, core: ClientCore) { (self.sessionID, self.core) = (sessionID, core) }
  func scopeGoal(to next: SessionGoalScope) {
    guard next != .unknown, next != goalScope else { return }
    let previous = goalScope
    (goalScope, goalRevision) = (next, goalRevision &+ 1)
    if previous == .unknown, lastGoalObservation.map({ next.accepts($0.source) }) ?? !isGoalLoaded {
      return
    }
    (lastGoalObservation, goal, isGoalLoaded) = (nil, nil, false)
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
    (lastGoalObservation, goalRevision) = (observation, goalRevision &+ 1)
    setGoal(observation.goal)
  }
  /// Reads the goal.
  public func loadGoal() async { await refreshGoal(quietly: false) }
  /// Reads the live Codex goal without taking the mutation lock.
  @discardableResult public func refreshGoal(quietly: Bool) async -> Bool {
    guard !isBusy else { return false }
    goalReadSequence &+= 1
    let (sequence, revision) = (goalReadSequence, goalRevision)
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
  /// Sets the goal's objective and token cap (`nil` clears it).
  @discardableResult public func saveGoal(objective: String, tokenBudget: UInt64?, activate: Bool)
    async -> Bool
  {
    await changeGoal {
      try await $0.setSessionGoal(
        sessionId: sessionID, objective: objective, tokenBudget: tokenBudget,
        active: activate ? true : nil)
    }
  }
  /// Pauses or resumes the goal.
  public func setGoalActive(_ active: Bool) async {
    await changeGoal { try await $0.setSessionGoalActive(sessionId: sessionID, active: active) }
  }
  /// Clears the goal.
  public func clearGoal() async {
    await changeGoal {
      _ = try await $0.clearSessionGoal(sessionId: sessionID)
      return nil
    }
  }
  /// Turns Codex plan mode on or off; the session's sections report the result.
  public func setPlanMode(_ enabled: Bool) async {
    await run { _ = try await $0.setPlanMode(sessionId: sessionID, on: enabled) }
  }
  /// Sends a new side chat's first message the way this session's `harness` takes it.
  public func startSideChat(
    text: String, harness: String?, model: String? = nil, effort: String? = nil
  ) async throws(CoreError) -> StartedSideChat {
    try await coreCall {
      try await $0.startSideChat(
        sessionId: sessionID, harness: harness, text: text, modelOverride: model,
        reasoningEffort: effort)
    }
  }
  /// Reads the spawn tree. A read already in flight is not repeated.
  public func loadAgentTree() async {
    guard !isReadingAgentTree else { return }
    isReadingAgentTree = true
    defer { isReadingAgentTree = false }
    await runCatching(error: \.agentTreeError) {
      setIfChanged(on: self, \.agentTree, to: try await $0.agentTree(sessionId: sessionID))
    }
  }
  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() { setIfChanged(on: self, \.lastError, to: nil) }
  @discardableResult private func changeGoal(_ write: (ClientCore) async throws -> SessionGoal?)
    async -> Bool
  {
    guard !isBusy else { return false }
    goalRevision &+= 1
    let revision = goalRevision
    return await run {
      let result = try await write($0)
      if revision == goalRevision { setGoal(result) }
    }
  }
  private func setGoal(_ goal: SessionGoal?) {
    setIfChanged(on: self, \.goal, to: goal)
    setIfChanged(on: self, \.isGoalLoaded, to: true)
    goalChanged?(
      .init(
        goal: goal, reportedAt: lastGoalObservation?.reportedAt ?? .min,
        source: lastGoalObservation?.source ?? goalScope.source))
  }
  @discardableResult private func run(_ body: (ClientCore) async throws -> Void) async -> Bool {
    await performSaving(busy: \.isBusy, error: \.lastError, rejectIfBusy: true, body) != nil
  }
}
/// One session's journal for the Tasks tab (web `useSessionJournal`).
@Observable public final class SessionTasksStore: CoreBackedStore {
  /// Where the journal read stands.
  public enum Journal: Equatable {
    case idle, unsupported, loading
    case loaded([JournalEntry])
    case failed(CoreError)
  }
  /// The session.
  public let sessionID: String
  /// The journal.
  public private(set) var journal = Journal.idle
  /// A task the tab should scroll to and flash, from its chat marker; the tab clears it.
  public var taskToShow: String?
  /// The plan's latest Stop pressed here.
  public private(set) var planStop: PlanStop?
  let core: ClientCore
  @ObservationIgnored weak var panel: SessionPanelStore?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var catchingUp = false
  @ObservationIgnored private var stopCount = 0
  @ObservationIgnored private var settlement = PlanStopSettlement()
  init(sessionID: String, core: ClientCore) { (self.sessionID, self.core) = (sessionID, core) }
  /// The entries read, oldest first; none until the journal is read.
  public var entries: [JournalEntry] {
    if case .loaded(let entries) = journal { entries } else { [] }
  }
  /// Learns whether the server keeps journals, then reads this one; once, until a failure.
  public func load() async { if journal == .idle { await start(refresh: false) } }
  /// Reads the journal again, after a failure.
  public func retry() async { await start(refresh: true) }
  private func start(refresh: Bool) async {
    generation += 1
    let current = generation
    let features: PanelFeatures
    do {
      if let panel {
        features = try await panel.readFeatures(forJournal: true, refresh: refresh)
      } else {
        features = try await core.panelFeatures()
      }
    } catch is CancellationError { return } catch {
      if current == generation { journal = .failed(coreError(error)) }
      return
    }
    guard current == generation else { return }
    if features.sessionJournal {
      await read()
    } else {
      setIfChanged(on: self, \.journal, to: .unsupported)
    }
  }
  func entryAppended(_ entry: JournalEntry?) async {
    guard case .loaded(let entries) = journal else { return }
    guard let entry else {
      await catchUp()
      return
    }
    journal = .loaded(mergeJournalEntries(entries: entries, added: [entry]))
  }
  func streamReopened() async { await catchUp() }
  func journalAppended(_ entry: JournalEntry?) { Task { await entryAppended(entry) } }
  func linkChanged(_ state: LinkState) { if state == .live { Task { await streamReopened() } } }
  private func read() async {
    generation += 1
    let current = generation
    journal = .loading
    let result = await coreTry { try await $0.sessionJournal(sessionId: sessionID) }
    guard current == generation else { return }
    switch result {
    case .success(let entries): journal = .loaded(entries)
    case .failure(let error): journal = .failed(error)
    }
  }
  private func catchUp() async {
    guard !catchingUp, case .loaded(let entries) = journal else { return }
    guard let newest = entries.last else {
      await read()
      return
    }
    catchingUp = true
    defer { catchingUp = false }
    let current = generation
    let missed: [JournalEntry]
    do {
      guard
        let caught = try await core.sessionJournalSince(sessionId: sessionID, afterId: newest.id)
      else {
        if current == generation { await read() }
        return
      }
      missed = caught
    } catch {
      if current == generation { journal = .failed(coreError(error)) }
      return
    }
    if current == generation, case .loaded(let known) = journal, !missed.isEmpty {
      journal = .loaded(mergeJournalEntries(entries: known, added: missed))
    }
  }
  /// Starts a Stop, before its message goes out.
  public func beginPlanStop(latest: LatestRequest?) -> PlanStop {
    stopCount += 1
    let stop = PlanStop(id: stopCount, baselineRequestID: latest?.id)
    planStop = stop
    return stop
  }
  /// The stop message went out (`taken`), or didn't, which brings Stop back.
  public func planStopDelivered(_ stop: PlanStop, taken: Bool) {
    guard planStop?.id == stop.id else { return }
    if taken { planStop?.sent = true } else { planStop = nil }
  }
  /// Whether the run is stopping.
  public func isPlanStopping(working: Bool, latest: LatestRequest?) -> Bool {
    settlement.stopping(planStop, working: working, latest: latest)
  }
}
extension ConnectionStore {
  func dropStores(of sessionID: String) {
    (workspaceStores[sessionID], terminalStores[sessionID], tasksStores[sessionID]) = (
      nil, nil, nil
    )
  }
  /// The Tasks tab's journal of `sessionID`, created on first use.
  public func tasks(_ sessionID: String, sharingFeaturesWith panel: SessionPanelStore? = nil)
    -> SessionTasksStore?
  {
    guard let core else { return nil }
    let store = tasksStores[sessionID] ?? SessionTasksStore(sessionID: sessionID, core: core)
    if let panel, panel.sessionID == sessionID, panel.core === core { store.panel = panel }
    if tasksStores[sessionID] == nil { tasksStores[sessionID] = store }
    return store
  }
}
/// One session's terminals.
@Observable public final class SessionTerminalsStore: CoreBackedStore {
  /// The session.
  public let sessionID: String
  /// Every terminal with its badge, oldest first.
  public private(set) var rows: [TerminalRow] = []
  /// What the session's Terminal view can show. `notTerminalFirst` until the core reports it.
  public private(set) var harness: HarnessTerminal = .notTerminalFirst
  /// The last failure of a call made here.
  public private(set) var lastError: CoreError?
  /// A create or delete is in flight.
  public private(set) var isBusy = false
  /// The terminal names the session's agent declares, in order.
  public private(set) var declaredTerminalNames: [String] = []
  /// ``loadDeclaredTerminalNames()`` finished and the server reported the names.
  public private(set) var knowsDeclaredTerminalNames = false
  let core: ClientCore
  init(sessionID: String, core: ClientCore) { (self.sessionID, self.core) = (sessionID, core) }
  /// The user's shells: every terminal except the agent's own.
  public var userShells: [TerminalRow] { rows.filter { !$0.terminal.isAgentTerminal } }
  /// The newest of ``userShells`` the runner does not report exited, ahead of older leftovers.
  public var newestLiveShell: TerminalRow? { userShells.last { $0.status != .exited } }
  /// Re-reads the terminals; the result arrives through the core's events.
  public func refresh() { core.refreshTerminals(sessionId: sessionID) }
  /// Reads every terminal now, an authoritative list (the events may still be refilling it).
  public func list() async -> Result<[TerminalResource], CoreError> {
    let result = await coreTry { try await $0.listTerminals(sessionId: sessionID) }
    lastError = if case .failure(let failure) = result { failure } else { nil }
    return result
  }
  /// Reads ``declaredTerminalNames`` from the session's agent.
  public func loadDeclaredTerminalNames() async {
    await runCatching(error: \.lastError) {
      let names = try await $0.declaredTerminalNames(sessionId: sessionID)
      (declaredTerminalNames, knowsDeclaredTerminalNames) = (names ?? [], names != nil)
    }
  }
  /// Launches a terminal (for example a host shell such as `zsh`).
  @discardableResult public func create(_ name: String) async -> TerminalResource? {
    await performSaving(busy: \.isBusy, error: \.lastError) {
      try await $0.createTerminal(sessionId: sessionID, terminalName: name)
    }
  }
  /// Reads current jobs before closing. Older runners and failed reads require confirmation.
  public func shellActivity(_ terminalID: String) async -> ShellActivity {
    (try? await core.terminalShellActivity(sessionId: sessionID, terminalId: terminalID))
      ?? .unknown
  }
  /// Closes a terminal.
  public func delete(_ terminalID: String) async {
    await performSaving(busy: \.isBusy, error: \.lastError) {
      _ = try await $0.deleteTerminal(sessionId: sessionID, terminalId: terminalID)
    }
  }
  /// An attach to `terminalID`, idle until started.
  public func attach(terminalID: String, permissionLevel: Int64?, hostID: String?) -> TerminalAttach
  {
    TerminalAttach(
      core: core, sessionID: sessionID, terminalID: terminalID, permissionLevel: permissionLevel,
      hostID: hostID)
  }
  /// Clears ``lastError`` after the user has seen it.
  public func dismissError() { lastError = nil }
  func apply(terminals: [TerminalRow], harness: HarnessTerminal) {
    (rows, self.harness) = (terminals, harness)
  }
}
/// One event from a terminal attach, in order.
public enum TerminalAttachEvent: Equatable, Sendable {
  case state(TerminalAttachState)
  case output([UInt8])
  case resetScreen
  case clipboardWrite(String)
  case inputDropped(byteCount: UInt64, reason: TerminalInputDropReason)
  case notice(String)
}
nonisolated final class TerminalAttachRelay: TerminalAttachListener, Sendable {
  let events: AsyncStream<TerminalAttachEvent>
  private let continuation: AsyncStream<TerminalAttachEvent>.Continuation
  init() { (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded) }
  func onState(state: TerminalAttachState) { continuation.yield(.state(state)) }
  func onOutput(bytes: Data) { continuation.yield(.output(Array(bytes))) }
  func onResetScreen() { continuation.yield(.resetScreen) }
  func onClipboardWrite(text: String) { continuation.yield(.clipboardWrite(text)) }
  func onInputDropped(byteCount: UInt64, reason: TerminalInputDropReason) {
    continuation.yield(.inputDropped(byteCount: byteCount, reason: reason))
  }
  func onNotice(message: String) { continuation.yield(.notice(message)) }
  func finish() { continuation.finish() }
}
/// One terminal attach driven by the core's `TerminalAttach` machine.
public final class TerminalAttach {
  /// The session.
  public let sessionID: String
  /// The terminal.
  public let terminalID: String
  /// Every event, in order. Exactly one consumer.
  public let events: AsyncStream<TerminalAttachEvent>
  private let driver: TerminalAttachDriver
  private let relay: TerminalAttachRelay
  init(
    core: ClientCore, sessionID: String, terminalID: String, permissionLevel: Int64?,
    hostID: String?
  ) {
    let relay = TerminalAttachRelay()
    (self.relay, self.sessionID, self.terminalID, events) = (
      relay, sessionID, terminalID, relay.events
    )
    driver = core.terminalAttach(
      sessionId: sessionID, terminalId: terminalID, permissionLevel: permissionLevel,
      hostId: hostID, listener: relay)
  }
  isolated deinit {
    driver.stop()
    relay.finish()
  }
  /// Attaches (or reattaches after a close or failure).
  public func start() { driver.start() }
  /// Detaches.
  public func stop() { driver.stop() }
  /// The app or window became visible: a pending reconnect runs now.
  public func foreground() { driver.foreground() }
  /// Sends encoded input bytes as one binary frame.
  public func send(_ bytes: [UInt8]) { driver.sendInput(bytes: Data(bytes)) }
  /// Reports the renderer's grid size.
  public func resize(columns: UInt16, rows: UInt16) throws(CoreError) {
    do { try driver.resize(cols: columns, rows: rows) } catch { throw coreError(error) }
  }
}
