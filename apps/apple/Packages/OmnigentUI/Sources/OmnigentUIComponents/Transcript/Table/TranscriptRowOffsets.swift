import Foundation
import OmnigentPlatform

/// Row heights and their prefix sums for a single transcript column.
nonisolated struct TranscriptRowOffsets: Equatable, Sendable {
  private var heights: [CGFloat] = []
  /// A Fenwick tree. Each one-based slot sums the rows in its lowest set bit's span.
  private var sums: [CGFloat] = [0]
  private(set) var contentHeight: CGFloat = 0

  var count: Int { heights.count }
  var isEmpty: Bool { heights.isEmpty }

  mutating func rebuild(count: Int, height: (Int) -> CGFloat) {
    heights = (0..<count).map(height)
    sums = [0] + heights
    contentHeight = 0
    for index in heights.indices {
      contentHeight += heights[index]
      let slot = index + 1
      let parent = slot + (slot & -slot)
      if parent <= count { sums[parent] += sums[slot] }
    }
  }

  /// A structural edit keeps the heights already given to the viewport for surviving rows.
  mutating func replace(_ removed: Range<Int>, with inserted: Range<Int>, height: (Int) -> CGFloat)
  {
    if removed.count == count {
      rebuild(count: inserted.count, height: height)
      return
    }
    if removed.count == inserted.count {
      update(IndexSet(integersIn: inserted), height: height)
      return
    }

    let prefix = removed.lowerBound
    heights.replaceSubrange(removed, with: inserted.map(height))
    sums.removeLast(sums.count - prefix - 1)
    contentHeight = top(of: prefix)
    for index in prefix..<count {
      // Sums before the edit still address the same rows. Join their spans up to this row.
      let slot = index + 1
      let start = slot - (slot & -slot)
      var cursor = index
      var sum = heights[index]
      while cursor > start {
        sum += sums[cursor]
        cursor -= cursor & -cursor
      }
      sums.append(sum)
      contentHeight += heights[index]
    }
  }

  /// Only rows with new measurements need another height from the layout model.
  mutating func update(_ indexes: IndexSet, height: (Int) -> CGFloat) {
    for index in indexes where heights.indices.contains(index) {
      let next = height(index)
      let delta = next - heights[index]
      guard delta != 0 else { continue }
      heights[index] = next
      contentHeight += delta
      var slot = index + 1
      while slot <= count {
        sums[slot] += delta
        slot += slot & -slot
      }
    }
  }

  func top(of index: Int) -> CGFloat {
    var slot = index
    var total: CGFloat = 0
    while slot > 0 {
      total += sums[slot]
      slot -= slot & -slot
    }
    return total
  }

  func height(of index: Int) -> CGFloat { heights[index] }

  /// The row under the point, clamped to the nearest row outside the content.
  func row(at point: CGFloat) -> Int? {
    guard !isEmpty else { return nil }
    var slot = 0
    var top: CGFloat = 0
    // Descend through successively smaller spans to find the last top at or before the point.
    var span = 1 << (Int.bitWidth - count.leadingZeroBitCount - 1)
    while span > 0 {
      let next = slot + span
      if next <= count, top + sums[next] <= point {
        top += sums[next]
        slot = next
      }
      span >>= 1
    }
    return min(slot, count - 1)
  }

  /// The rows that reach into `minY..<maxY`, top to bottom.
  func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    guard !isEmpty, maxY > minY, maxY > 0, minY < contentHeight,
      let first = row(at: minY), let last = row(at: maxY)
    else { return 0..<0 }
    // A row starting exactly at `maxY` does not reach into the range.
    let end = top(of: last) < maxY ? last + 1 : last
    return first..<max(first, end)
  }
}

/// What a row's height depends on besides its content and width: the text's size and weight, and
/// the transcript's appearance (style, text sizes, column). A change measures every row again.
struct TranscriptTableMetrics: Equatable {
  var layoutWidth: LayoutWidth
  var hasHinge: Bool
  var dynamicTypeSize: InterfaceTextSize
  var legibilityWeight: InterfaceTextWeight?
  var appearance: TranscriptAppearance

  init(_ environment: NativeViewContext) {
    layoutWidth = environment.layoutWidth
    hasHinge = environment.hasDeviceHinge
    dynamicTypeSize = environment.dynamicTypeSize
    legibilityWeight = environment.legibilityWeight
    appearance = environment.transcriptAppearance
  }
}
