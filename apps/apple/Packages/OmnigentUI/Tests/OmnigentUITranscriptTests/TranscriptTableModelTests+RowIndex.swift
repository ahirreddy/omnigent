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
