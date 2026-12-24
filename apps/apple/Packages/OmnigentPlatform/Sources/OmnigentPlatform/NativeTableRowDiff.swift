public import Foundation

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Minimal row removals and insertions between two ordered row snapshots.
public nonisolated struct NativeTableRowDiff: Equatable, Sendable {
  /// Row offsets in the old snapshot that were removed.
  public let removed: IndexSet
  /// Row offsets in the new snapshot that were inserted.
  public let inserted: IndexSet

  /// True when both snapshots have identical row identities in the same order.
  public var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }

  /// Computes a minimal diff using unique-ID LCS, falling back to `CollectionDifference` on duplicates.
  public init<ID: Hashable>(from old: [ID], to new: [ID]) {
    let shared = min(old.count, new.count)
    var first = 0
    while first < shared, old[first] == new[first] { first += 1 }
    var suffix = 0
    while suffix < shared - first, old[old.count - suffix - 1] == new[new.count - suffix - 1] {
      suffix += 1
    }

    let oldEnd = old.count - suffix
    let newEnd = new.count - suffix
    if oldEnd == first || newEnd == first {
      removed = IndexSet(integersIn: first..<oldEnd)
      inserted = IndexSet(integersIn: first..<newEnd)
      return
    }
    let oldMiddle = old[first..<oldEnd]
    let newMiddle = new[first..<newEnd]
    // A single move shifts the rest of the changed range by one.
    if oldMiddle.count == newMiddle.count {
      if old[first] == new[newEnd - 1], oldMiddle.dropFirst().elementsEqual(newMiddle.dropLast()) {
        removed = IndexSet(integer: first)
        inserted = IndexSet(integer: newEnd - 1)
        return
      }
      if old[oldEnd - 1] == new[first], oldMiddle.dropLast().elementsEqual(newMiddle.dropFirst()) {
        removed = IndexSet(integer: oldEnd - 1)
        inserted = IndexSet(integer: first)
        return
      }
    }
    if let unique = Self.diffUniqueRows(from: oldMiddle, to: newMiddle) {
      removed = unique.removed
      inserted = unique.inserted
      return
    }
    var fallbackRemoved = IndexSet()
    var fallbackInserted = IndexSet()
    for change in newMiddle.difference(from: oldMiddle) {
      switch change {
      case .remove(let index, _, _): fallbackRemoved.insert(first + index)
      case .insert(let index, _, _): fallbackInserted.insert(first + index)
      }
    }
    removed = fallbackRemoved
    inserted = fallbackInserted
  }

  private struct Match {
    let old: Int
    let new: Int
    let previous: Int?
  }

  // With unique IDs, the retained rows are a longest increasing sequence of old offsets.
  private static func diffUniqueRows<ID: Hashable>(
    from old: ArraySlice<ID>, to new: ArraySlice<ID>
  ) -> (removed: IndexSet, inserted: IndexSet)? {
    var oldOffsets: [ID: Int] = [:]
    for index in old.indices {
      guard oldOffsets.updateValue(index, forKey: old[index]) == nil else { return nil }
    }
    var seen = Set<ID>()
    var matches: [Match] = []
    var tails: [Int] = []
    for index in new.indices {
      guard seen.insert(new[index]).inserted else { return nil }
      guard let original = oldOffsets[new[index]] else { continue }
      var lower = 0
      var upper = tails.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if matches[tails[middle]].old < original { lower = middle + 1 } else { upper = middle }
      }
      let previous = lower == 0 ? nil : tails[lower - 1]
      let match = matches.count
      matches.append(Match(old: original, new: index, previous: previous))
      if lower == tails.count { tails.append(match) } else { tails[lower] = match }
    }

    var removed = IndexSet(integersIn: old.indices)
    var inserted = IndexSet(integersIn: new.indices)
    var retained = tails.last
    while let index = retained {
      let match = matches[index]
      removed.remove(match.old)
      inserted.remove(match.new)
      retained = match.previous
    }
    return (removed, inserted)
  }

  #if os(macOS)
    /// Applies removals and insertions without animation inside a single table update batch.
    @MainActor public func apply(to table: NSTableView, beforeFinishing: () -> Void = {}) {
      guard !isEmpty else { return }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        table.beginUpdates()
        if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
        if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
        beforeFinishing()
        table.endUpdates()
      }
    }
  #else
    /// Applies deletions and insertions without animation inside a single batch update.
    @MainActor public func apply(to table: UITableView, section: Int = 0) {
      guard !isEmpty else { return }
      let deletes = removed.map { IndexPath(row: $0, section: section) }
      let inserts = inserted.map { IndexPath(row: $0, section: section) }
      UIView.performWithoutAnimation {
        table.performBatchUpdates {
          if !deletes.isEmpty { table.deleteRows(at: deletes, with: .none) }
          if !inserts.isEmpty { table.insertRows(at: inserts, with: .none) }
        }
      }
    }
  #endif
}
