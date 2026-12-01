#if os(macOS)
  import Foundation
  import Testing

  @testable import OmnigentUIComponents

  @Suite("Native table row updates")
  struct MacTableRowChangesTests {
    @Test("Collapsing and reopening a section keeps its surrounding rows")
    func sectionChanges() {
      let opened = Array(0..<2_000)
      let folded = Array(opened[..<4]) + opened[1_500...]
      let range = IndexSet(integersIn: 4..<1_500)
      let collapse = MacTableRowChanges(from: opened, to: folded)
      #expect(collapse.removed == range && collapse.inserted.isEmpty)
      let expand = MacTableRowChanges(from: folded, to: opened)
      #expect(expand.inserted == range && expand.removed.isEmpty)
    }

    @Test("Large reorders preserve the longest ordered run and both surrounding ranges")
    func reorderSections() {
      let count = 4_000
      let old = Array(0..<count)
      let half = count / 2
      let reorders: [([Int], Int)] = [
        (Array(old.reversed()), count - 1),
        (Array(old[half...]) + Array(old[..<half]), half),
        ([count - 1] + Array(old.dropLast()), 1),
      ]
      for (rows, moves) in reorders {
        let prefix = [-3, -2]
        let suffix = [-1]
        let before = prefix + old + suffix
        let after = prefix + rows + suffix
        let changes = MacTableRowChanges(from: before, to: after)
        #expect(changes.removed.count == moves && changes.inserted.count == moves)
        let keptBefore = before.indices.filter { !changes.removed.contains($0) }.map { before[$0] }
        let keptAfter = after.indices.filter { !changes.inserted.contains($0) }.map { after[$0] }
        #expect(keptBefore == keptAfter)
        #expect(!changes.removed.contains(0) && !changes.inserted.contains(after.count - 1))
      }
    }

    @Test("Replaying row offsets restores the requested order")
    func replayChanges() {
      let lists = [
        [], [1], [1, 2, 3], [2, 4, 1, 3], [3, 2, 1], [1, 1, 2], [1, 2, 2, 4, 3], [1, 4, 2, 2, 3],
        [5, 6],
      ]
      for old in lists {
        for new in lists {
          let changes = MacTableRowChanges(from: old, to: new)
          var replay = old
          for index in changes.removed.reversed() { replay.remove(at: index) }
          for index in changes.inserted { replay.insert(new[index], at: index) }
          #expect(replay == new)
          if old == new { #expect(changes.removed.isEmpty && changes.inserted.isEmpty) }
        }
      }
    }
  }
#endif
