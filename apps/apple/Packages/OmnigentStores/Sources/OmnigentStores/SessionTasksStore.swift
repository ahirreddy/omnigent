public import Observation
public import OmnigentCoreFFI

/// One session's journal for the Tasks tab (web `useSessionJournal`).
@Observable
public final class SessionTasksStore {
  /// Where the journal read stands.
  public enum Journal: Equatable {
    case idle
    case unsupported
    case loading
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

  private let core: ClientCore
  @ObservationIgnored weak var panel: SessionPanelStore?
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var catchingUp = false
  @ObservationIgnored private var stopCount = 0
  @ObservationIgnored private var settlement = PlanStopSettlement()

  init(sessionID: String, core: ClientCore) {
    self.sessionID = sessionID
    self.core = core
  }

  /// The entries read, oldest first; none until the journal is read.
  public var entries: [JournalEntry] {
    if case .loaded(let entries) = journal { return entries }
    return []
  }

  /// Learns whether the server keeps journals, then reads this one; once, until a failure.
  public func load() async {
    guard journal == .idle else { return }
    await start(refresh: false)
  }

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
    } catch is CancellationError {
      return
    } catch {
      if current == generation { journal = .failed(coreError(error)) }
      return
    }
    guard current == generation else { return }
    if features.sessionJournal {
      await read()
    } else if journal != .unsupported {
      journal = .unsupported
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
    let result = await coreResult { try await core.sessionJournal(sessionId: sessionID) }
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
        // Too many were missed to merge: read the journal again.
        if current == generation { await read() }
        return
      }
      missed = caught
    } catch {
      if current == generation { journal = .failed(coreError(error)) }
      return
    }
    guard current == generation, case .loaded(let known) = journal else { return }
    if !missed.isEmpty { journal = .loaded(mergeJournalEntries(entries: known, added: missed)) }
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
    workspaceStores[sessionID] = nil
    terminalStores[sessionID] = nil
    tasksStores[sessionID] = nil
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
