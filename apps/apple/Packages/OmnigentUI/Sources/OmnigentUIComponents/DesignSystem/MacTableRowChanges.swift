#if os(macOS)
  import AppKit

  /// Offsets before and after a table update. Folding a section changes one contiguous range.
  nonisolated struct MacTableRowChanges {
    private(set) var removed = IndexSet()
    private(set) var inserted = IndexSet()

    init<ID: Hashable>(from old: [ID], to new: [ID]) {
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
      for change in new.difference(from: old) {
        switch change {
        case .remove(let index, _, _): removed.insert(index)
        case .insert(let index, _, _): inserted.insert(index)
        }
      }
    }

    @MainActor func apply(to table: NSTableView) {
      guard !removed.isEmpty || !inserted.isEmpty else { return }
      table.beginUpdates()
      if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
      if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
      table.endUpdates()
    }
  }
#endif
