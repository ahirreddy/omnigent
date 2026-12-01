import Foundation
import Testing

@testable import OmnigentUIComponents

extension TranscriptTableModelTests {
  @Test("Native viewport positions match the active turn across history edits and duplicate IDs")
  @MainActor
  func visibleTurnAfterHistoryEdit() {
    let rail = TurnRailModel()
    var rows = TranscriptRowIndex()
    let turns = ["early", "first", "later"]
    rail.setTurns(turns.map { TranscriptTurn(id: $0, text: $0) })
    rows.replace(
      0..<0, with: ["header", "first"] + (0..<80).map { "tool-\($0)" } + ["later", "footer"])
    func check(_ visible: Range<Int>) {
      rail.setActive(in: rows, visible: visible)
      let shown = Set(rows.ids[visible.clamped(to: rows.ids.indices)])
      #expect(
        rail.activeID
          == TurnRailModel.activeTurn(order: rows.ids, turns: Set(turns), visible: shown))
    }
    // One tall row is visible with the nearest prompt behind its tool output.
    check(5..<6)
    #expect(rail.places == nil)
    rows.replace(1..<1, with: ["early", "reply"])
    check(7..<8)
    #expect(rail.places == nil)
    rows.replace(1..<3, with: [])
    check(0..<1)
    check(1..<5)
    check(45..<49)
    check(81..<85)
    rows.replace(1..<1, with: ["early", "reply"])
    check(1..<4)
    check(45..<50)
    rows.replace(5..<6, with: ["footer"])
    check(4..<6)
    check(85..<90)
    check(100..<105)
    check(0..<0)
  }

  @Test("Row lookup survives prepends, edits at either end, and reused IDs")
  func shiftingRowPositions() {
    var index = TranscriptRowIndex()
    var expected: [String] = []
    var seen: Set<String> = []
    func edit(_ removed: Range<Int>, _ inserted: [String]) {
      index.replace(removed, with: inserted)
      expected.replaceSubrange(removed, with: inserted)
      seen.formUnion(inserted)
      #expect(index.ids == expected)
      for id in seen {
        #expect(index.index(of: id) == expected.lastIndex(of: id))
      }
    }
    edit(0..<0, ["header", "a", "b", "c", "d", "footer"])
    edit(1..<1, ["earlier", "page"])
    edit(1..<2, ["merged", "older"])
    edit(7..<8, ["edited", "appended"])
    edit(2..<6, [])
    edit(0..<1, [])
    edit(1..<1, ["merged", "extra"])
    edit(0..<2, ["new"])
    edit(0..<expected.count, [])
    edit(0..<0, ["a"])
  }
}

extension TranscriptTableModelTests {
  @Test("A structural edit requests only incoming row heights and preserves viewport boundaries")
  func structuralRowOffsets() {
    var offsets = TranscriptRowOffsets()
    var heights = (0..<4097).map { CGFloat($0 % 17 + 1) * 0.5 }
    offsets.rebuild(count: heights.count) { heights[$0] }

    func replace(_ removed: Range<Int>, count: Int) {
      let inserted = removed.lowerBound..<(removed.lowerBound + count)
      heights.replaceSubrange(removed, with: inserted.map { CGFloat($0 % 29 + 1) * 0.5 })
      var reads: [Int] = []
      offsets.replace(removed, with: inserted) {
        reads.append($0)
        return heights[$0]
      }
      #expect(reads == Array(inserted))
      var top: CGFloat = 0
      for index in heights.indices {
        if offsets.height(of: index) != heights[index] || offsets.top(of: index) != top
          || offsets.row(at: top) != index
        {
          Issue.record(
            "Incorrect offset at row \(index) after replacing \(removed) with \(inserted)")
          return
        }
        top += heights[index]
      }
      #expect(offsets.count == heights.count && offsets.contentHeight == top)
      #expect(offsets.top(of: heights.count) == top)
    }

    replace(4096..<4096, count: 4)
    replace(3..<3, count: 50)
    replace(2046..<2051, count: 2)
    replace(15..<18, count: 3)
    replace(0..<1, count: 0)
    replace(heights.count - 3..<heights.count, count: 0)
    replace(0..<heights.count, count: 0)
    replace(0..<0, count: 3)
  }
}
