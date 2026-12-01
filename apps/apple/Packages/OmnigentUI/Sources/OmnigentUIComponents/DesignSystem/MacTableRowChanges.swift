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
      let oldMiddle = old[first..<oldEnd]
      let newMiddle = new[first..<newEnd]
      // A single move shifts the rest of the changed range by one.
      if oldMiddle.count == newMiddle.count {
        if old[first] == new[newEnd - 1], oldMiddle.dropFirst().elementsEqual(newMiddle.dropLast())
        {
          removed.insert(first)
          inserted.insert(newEnd - 1)
          return
        }
        if old[oldEnd - 1] == new[first], oldMiddle.dropLast().elementsEqual(newMiddle.dropFirst())
        {
          removed.insert(oldEnd - 1)
          inserted.insert(first)
          return
        }
      }
      if diffUniqueRows(from: oldMiddle, to: newMiddle) { return }
      for change in newMiddle.difference(from: oldMiddle) {
        switch change {
        case .remove(let index, _, _): removed.insert(first + index)
        case .insert(let index, _, _): inserted.insert(first + index)
        }
      }
    }

    private struct Match {
      let old: Int
      let new: Int
      let previous: Int?
    }

    // With unique IDs, the rows we can keep are a longest increasing sequence of old offsets.
    private mutating func diffUniqueRows<ID: Hashable>(
      from old: ArraySlice<ID>, to new: ArraySlice<ID>
    ) -> Bool {
      var oldOffsets: [ID: Int] = [:]
      for index in old.indices {
        guard oldOffsets.updateValue(index, forKey: old[index]) == nil else { return false }
      }
      var seen = Set<ID>()
      var matches: [Match] = []
      var tails: [Int] = []
      for index in new.indices {
        guard seen.insert(new[index]).inserted else { return false }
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

      removed = IndexSet(integersIn: old.indices)
      inserted = IndexSet(integersIn: new.indices)
      var retained = tails.last
      while let index = retained {
        let match = matches[index]
        removed.remove(match.old)
        inserted.remove(match.new)
        retained = match.previous
      }
      return true
    }

    @MainActor func apply(to table: NSTableView, beforeFinishing: () -> Void = {}) {
      guard !removed.isEmpty || !inserted.isEmpty else { return }
      table.beginUpdates()
      if !removed.isEmpty { table.removeRows(at: removed, withAnimation: []) }
      if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: []) }
      beforeFinishing()
      table.endUpdates()
    }
  }
#endif
