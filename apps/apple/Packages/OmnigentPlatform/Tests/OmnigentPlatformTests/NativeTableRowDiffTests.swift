import Foundation
import OmnigentPlatform
import Testing

@Suite("NativeTableRowDiff")
struct NativeTableRowDiffTests {
  /// Replays a diff's removals and insertions onto `old` and returns the resulting array.
  private func replay<ID>(_ old: [ID], into new: [ID], using diff: NativeTableRowDiff) -> [ID] {
    var result = old
    for index in diff.removed.reversed() { result.remove(at: index) }
    for index in diff.inserted { result.insert(new[index], at: index) }
    return result
  }

  @Test("Identical snapshots produce an empty diff")
  func identical() {
    let diff = NativeTableRowDiff(from: ["a", "b", "c"], to: ["a", "b", "c"])
    #expect(diff.isEmpty)
    #expect(diff.removed.isEmpty)
    #expect(diff.inserted.isEmpty)
  }

  @Test("Contiguous insertions and removals match exact ranges")
  func contiguousInsertAndRemove() {
    let inserted = NativeTableRowDiff(from: ["a", "d"], to: ["a", "b", "c", "d"])
    #expect(inserted.removed.isEmpty)
    #expect(inserted.inserted == IndexSet([1, 2]))
    let insertedResult = replay(["a", "d"], into: ["a", "b", "c", "d"], using: inserted)
    #expect(insertedResult == ["a", "b", "c", "d"])

    let removed = NativeTableRowDiff(from: ["a", "b", "c", "d"], to: ["a", "d"])
    #expect(removed.removed == IndexSet([1, 2]))
    #expect(removed.inserted.isEmpty)
    #expect(replay(["a", "b", "c", "d"], into: ["a", "d"], using: removed) == ["a", "d"])
  }

  @Test("Single forward and backward moves remove and insert one row")
  func singleMoves() {
    let forwardOld = ["a", "b", "c", "d", "e"]
    let forwardNew = ["a", "c", "d", "b", "e"]
    let forward = NativeTableRowDiff(from: forwardOld, to: forwardNew)
    #expect(forward.removed == IndexSet(integer: 1))
    #expect(forward.inserted == IndexSet(integer: 3))
    #expect(replay(forwardOld, into: forwardNew, using: forward) == forwardNew)

    let backOld = ["a", "b", "c", "d", "e"]
    let backNew = ["a", "d", "b", "c", "e"]
    let back = NativeTableRowDiff(from: backOld, to: backNew)
    #expect(back.removed == IndexSet(integer: 3))
    #expect(back.inserted == IndexSet(integer: 1))
    #expect(replay(backOld, into: backNew, using: back) == backNew)
  }

  @Test("Unique-ID LCS preserves the longest increasing subsequence")
  func uniqueLCS() {
    let old = [1, 2, 3, 4, 5]
    let new = [5, 1, 2, 6, 4]
    let diff = NativeTableRowDiff(from: old, to: new)
    // Retain 1, 2, 4 -> remove indices 2 (3) and 4 (5); insert indices 0 (5) and 3 (6).
    #expect(diff.removed == IndexSet([2, 4]))
    #expect(diff.inserted == IndexSet([0, 3]))
    #expect(replay(old, into: new, using: diff) == new)
  }

  @Test("Duplicate IDs fall back cleanly to CollectionDifference")
  func duplicateFallback() {
    let old = ["a", "b", "a", "c", "b"]
    let new = ["b", "a", "a", "d", "b"]
    let diff = NativeTableRowDiff(from: old, to: new)
    #expect(replay(old, into: new, using: diff) == new)
  }

  @Test("Edge transitions between empty and populated snapshots replay accurately")
  func emptyTransitions() {
    let populate = NativeTableRowDiff(from: [Int](), to: [10, 20, 30])
    #expect(populate.removed.isEmpty)
    #expect(populate.inserted == IndexSet(0..<3))
    #expect(replay([], into: [10, 20, 30], using: populate) == [10, 20, 30])

    let clear = NativeTableRowDiff(from: [10, 20, 30], to: [Int]())
    #expect(clear.removed == IndexSet(0..<3))
    #expect(clear.inserted.isEmpty)
    #expect(replay([10, 20, 30], into: [], using: clear).isEmpty)
  }
}
