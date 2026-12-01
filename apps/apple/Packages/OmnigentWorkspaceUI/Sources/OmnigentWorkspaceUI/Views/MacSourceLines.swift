#if os(macOS)
  import AppKit

  /// Source lines retain their original UTF-16 positions, including CRLF terminators.
  struct MacSourceLines {
    var text: [Substring] = []
    var offsets: [Int] = []

    init(_ lines: [Substring] = []) {
      text = lines
      var offset = 0
      offsets.reserveCapacity(lines.count)
      for line in lines {
        offsets.append(offset)
        offset += line.utf16.count + 1
      }
    }

    func index(at offset: Int) -> Int? {
      guard !offsets.isEmpty else { return nil }
      var lower = 0
      var upper = offsets.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if offsets[middle] <= offset { lower = middle + 1 } else { upper = middle }
      }
      return max(0, lower - 1)
    }

    func content(_ index: Int) -> Substring {
      let line = text[index]
      return line.hasSuffix("\r") ? line.dropLast() : line
    }

    func range(of index: Int) -> NSRange {
      NSRange(location: offsets[index], length: content(index).utf16.count)
    }

    func range(for mark: SourceCommentMark, on index: Int) -> NSRange? {
      let line = content(index)
      let scalars = line.unicodeScalars
      guard
        let start = scalars.index(
          scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
        let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex)
      else { return nil }
      return NSRange(
        location: offsets[index] + line[..<start].utf16.count, length: line[start..<end].utf16.count
      )
    }
  }
#endif
