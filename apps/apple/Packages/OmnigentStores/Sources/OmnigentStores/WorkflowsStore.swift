import Foundation
public import Observation
public import OmnigentCoreFFI

/// Saved workflows for Chat's Run a workflow sheet and deep links.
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
  /// A workflow a deep link asked the Workflows page to open.
  public var requestedWorkflowID: String?
  let core: ClientCore
  @ObservationIgnored private var owner: String?
  init(core: ClientCore) { self.core = core }
  func belong(to owner: String) {
    guard owner != self.owner else { return }
    self.owner = owner
    reset()
  }
  func reset() {
    (owned, ownedCursor, shared, sharedCursor, requestedWorkflowID) = (.idle, nil, .idle, nil, nil)
  }
  /// The caller's workflow or one shared with them, from the lists.
  public func listed(_ id: String) -> SavedWorkflow? {
    owned.value?.first { $0.id == id } ?? shared.value?.first { $0.id == id }
  }
  private var ownedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    .init(items: \.owned, cursor: \.ownedCursor, loading: \.isLoadingMoreOwned)
  }
  private var sharedSlot: PagedSlot<WorkflowsStore, SavedWorkflow> {
    .init(items: \.shared, cursor: \.sharedCursor, loading: \.isLoadingMoreShared)
  }
  /// Reads the first page of the caller's workflows and optionally shared workflows.
  public func loadLists(sharing: Bool) async {
    await loadPage(ownedSlot, items: \.workflows, cursor: \.nextCursor) {
      try await $0.workflows(after: nil)
    }
    if sharing {
      await loadPage(sharedSlot, items: \.workflows, cursor: \.nextCursor) {
        try await $0.sharedWorkflows(after: nil)
      }
    }
  }
  /// Reads the next page of the caller's workflows; a failure keeps the rows read.
  public func loadMoreOwned() async {
    await loadMore(ownedSlot, id: \.id, items: \.workflows, cursor: \.nextCursor) {
      try await $0.workflows(after: $1)
    }
  }
  /// Reads the next page of shared workflows; a failure keeps the rows read.
  public func loadMoreShared() async {
    await loadMore(sharedSlot, id: \.id, items: \.workflows, cursor: \.nextCursor) {
      try await $0.sharedWorkflows(after: $1)
    }
  }
}
/// One server's settings for the Settings window.
@Observable public final class ServerSettingsStore: CoreBackedStore {
  /// What the server offers and the caller may manage.
  public private(set) var info: CreationLoad<ServerSettingsInfo> = .idle
  /// The caller's guidance for automatic session titles.
  public private(set) var titleInstructions: CreationLoad<SessionTitleInstructionsRecord> = .idle
  /// A write is in flight.
  public private(set) var isSaving = false
  /// The last write's failure.
  public private(set) var error: CoreError?
  let core: ClientCore
  init(core: ClientCore) { self.core = core }
  /// Reads what the server offers and the caller may manage.
  public func loadInfo() async { await fetch(\.info, Core.serverSettingsInfo) }
  /// Reads the caller's title instructions.
  public func loadTitleInstructions() async {
    await fetch(\.titleInstructions, Core.sessionTitleInstructions)
  }
  /// Saves the caller's title instructions; `nil` or blank clears them.
  @discardableResult public func saveTitleInstructions(_ instructions: String?) async -> Bool {
    guard
      let saved = await write({
        try await $0.saveSessionTitleInstructions(instructions: instructions)
      })
    else { return false }
    titleInstructions = .loaded(saved)
    return true
  }
  /// Changes the caller's password.
  @discardableResult public func changePassword(current: String, new: String) async -> Bool {
    await write { try await $0.changePassword(current: current, new: new) } != nil
  }
  @discardableResult private func write<Value>(_ body: (ClientCore) async throws -> Value) async
    -> Value?
  {
    await save(busy: \.isSaving, error: \.error, body)
  }
}
