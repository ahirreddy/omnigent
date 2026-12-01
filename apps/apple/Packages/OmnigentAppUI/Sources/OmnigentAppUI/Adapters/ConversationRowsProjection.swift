import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

/// A transcript's view rows. The reader applies every core patch since its last visible update.
final class ConversationRowsProjection {
  typealias ViewRow = OmnigentUIComponents.Row

  private let project: (OmnigentCoreFFI.Row) -> ViewRow
  private weak var store: ConversationStore?
  private var changes: ConversationRowChanges?
  private var rowGeneration: UInt64?
  private var pendingGeneration: UInt64?
  private var pendingCount = 0
  private var rows: [ViewRow] = []
  private var revision: UInt64 = 0

  init(project: @escaping (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init) {
    self.project = project
  }

  func read(_ source: ConversationStore) -> (rows: [ViewRow], revision: UInt64) {
    let switched = source !== store
    if switched {
      store = source
      changes = source.observeRowChanges()
    }
    guard let changes else { return (rows, revision) }
    let generation = changes.generation
    let pending = source.pendingMessages.generation
    guard switched || generation != rowGeneration || pending != pendingGeneration else {
      return (rows, revision)
    }
    switch changes.takeChanges() {
    case .patch(let operations):
      do {
        try applyRowOps(operations, to: &rows, id: \.id, project: project)
        if pending != pendingGeneration {
          rows.removeLast(pendingCount)
          appendPending(source)
        }
      } catch {
        // The mirror missed a structural change. Replace it with the store's accepted rows.
        rebuild(source)
      }
    case .reset:
      rebuild(source)
    }
    revision =
      rowGeneration == nil ? source.displayRevision : max(revision &+ 1, source.displayRevision)
    rowGeneration = generation
    pendingGeneration = pending
    return (rows, revision)
  }

  private func rebuild(_ source: ConversationStore) {
    rows = source.rows.map(project)
    appendPending(source)
  }

  private func appendPending(_ source: ConversationStore) {
    let pending = Self.pendingRows(source.pendingMessages, project: project)
    pendingCount = pending.count
    rows.append(contentsOf: pending)
  }

  static func pendingRows(
    _ pending: PendingMessages, project: (OmnigentCoreFFI.Row) -> ViewRow = ViewRow.init
  )
    -> [ViewRow]
  {
    pending.mapRows { row, sentAt in
      var result = project(row)
      result.awaitingAgentSince = sentAt
      return result
    }
  }
}
