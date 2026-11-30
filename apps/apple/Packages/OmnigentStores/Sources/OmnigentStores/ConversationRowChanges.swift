import Foundation
public import Observation
public import OmnigentCoreFFI

/// The row operations since one transcript reader's last publication.
@Observable
public final class ConversationRowChanges {
  /// A full replacement or the ordered edits since this reader last read its rows.
  public enum Batch {
    case reset
    case patch([RowOp])
  }

  /// Changes for every row patch or replacement, even when the core reopens at an earlier revision.
  public private(set) var generation: UInt64 = 0
  @ObservationIgnored private var needsReset = true
  @ObservationIgnored private var pending: [RowOp] = []

  fileprivate func record(_ batch: Batch) {
    generation &+= 1
    guard !needsReset else { return }
    guard case .patch(let operations) = batch, pending.count + operations.count <= 512 else {
      needsReset = true
      pending.removeAll()
      return
    }
    pending.append(contentsOf: operations)
  }

  /// Consumes a batch. A reset asks the reader to use the authoritative rows.
  public func takeChanges() -> Batch {
    defer {
      needsReset = false
      pending = []
    }
    return needsReset ? .reset : .patch(pending)
  }
}

extension ConversationStore {
  /// The store holds readers weakly. Only a transcript that has actually read rows tracks changes.
  public func observeRowChanges() -> ConversationRowChanges {
    let reader = ConversationRowChanges()
    rowChangeReaders.add(reader)
    return reader
  }

  func publishRowChanges(_ batch: ConversationRowChanges.Batch) {
    for reader in rowChangeReaders.allObjects { reader.record(batch) }
  }
}
