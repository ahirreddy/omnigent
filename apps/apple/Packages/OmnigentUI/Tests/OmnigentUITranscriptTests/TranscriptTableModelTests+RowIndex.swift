import Foundation
import Testing

@testable import OmnigentUIComponents

extension TranscriptTableModelTests {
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
