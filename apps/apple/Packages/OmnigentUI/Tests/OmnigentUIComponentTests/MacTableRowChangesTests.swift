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

    @Test("Replaying row offsets restores the requested order")
    func replayChanges() {
      let lists = [[], [1], [1, 2, 3], [2, 4, 1, 3], [3, 2, 1], [1, 1, 2], [5, 6]]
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
