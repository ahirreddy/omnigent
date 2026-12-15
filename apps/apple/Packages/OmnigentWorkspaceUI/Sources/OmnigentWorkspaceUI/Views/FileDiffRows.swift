import Foundation

enum PatchRow {
  case header(Int, String)
  case line(DiffLine)
  case pair(SplitCell?, SplitCell?)
}

extension PatchRow {
  enum Anchor: Equatable {
    case hunk(Int)
    case old(UInt64)
    case new(UInt64)
  }

  var anchor: Anchor? {
    switch self {
    case .header(let index, _): .hunk(index)
    case .line(let line): line.newNumber.map(Anchor.new) ?? line.oldNumber.map(Anchor.old)
    case .pair(let left, let right): right.map { .new($0.number) } ?? left.map { .old($0.number) }
    }
  }

  func contains(_ anchor: Anchor) -> Bool {
    if case .pair(let left, let right) = self {
      switch anchor {
      case .old(let number): return left?.number == number
      case .new(let number): return right?.number == number
      case .hunk: return false
      }
    }
    if case .line(let line) = self, case .old(let number) = anchor {
      return line.oldNumber == number
    }
    return self.anchor == anchor
  }
}

struct FileDiffRows {
  private(set) var rows: [PatchRow] = []
  private(set) var headers: [Int: Int] = [:]

  init() {}

  init(_ diff: FileDiff, split: Bool) {
    if split {
      for row in diff.splitRows {
        switch row {
        case .hunk(let index, let title): appendHeader(index, title)
        case .line(let left, let right): rows.append(.pair(left, right))
        }
      }
    } else {
      for (index, hunk) in diff.hunks.enumerated() {
        appendHeader(index, hunk.header)
        rows.append(contentsOf: hunk.lines.map(PatchRow.line))
      }
    }
  }

  private mutating func appendHeader(_ index: Int, _ title: String) {
    headers[index] = rows.count
    rows.append(.header(index, title))
  }

  func widestLine(font: PlatformFont) -> CGFloat {
    let measure = PatchLineMeasure(font: font)
    var width: CGFloat = 0
    for case .line(let line) in rows { width = max(width, measure.width(of: line)) }
    return width
  }

}
