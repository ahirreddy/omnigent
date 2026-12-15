import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A part of a comment's source range visible on one line, in Unicode scalar columns.
struct SourceCommentMark: Equatable {
  let id: String
  let columns: Range<Int>

  /// Splits marks at line breaks without adding work to an uncommented file.
  static func lines(_ lines: [Substring], comments: [FileCommentLine], selected: String?) -> [Int:
    [Self]]
  {
    let positioned = comments.filter { ($0.isOpen || $0.id == selected) && $0.sourceRange != nil }
    guard !positioned.isEmpty else { return [:] }
    var offset: UInt64 = 0
    let bounds = lines.map { line in
      let end = offset + UInt64(line.unicodeScalars.count)
      defer { offset = end + 1 }
      return offset..<(line.hasSuffix("\r") ? end - 1 : end)
    }
    var marks: [Int: [Self]] = [:]
    for comment in positioned {
      guard let range = comment.sourceRange, let line = comment.line, line > 0,
        let first = Int(exactly: line - 1), first < lines.count
      else { continue }
      for index in first..<bounds.count {
        let line = bounds[index]
        if line.lowerBound >= range.upperBound { break }
        let visible = range.clamped(to: line)
        guard !visible.isEmpty else { continue }
        let start = Int(visible.lowerBound - line.lowerBound)
        let end = Int(visible.upperBound - line.lowerBound)
        marks[index, default: []].append(Self(id: comment.id, columns: start..<end))
      }
    }
    return marks
  }

  private static let scheme = "workspace-comment"

  static func link(at index: Int) -> URL? { URL(string: "\(scheme):\(index)") }

  /// Resolves only links assigned to this line's own comment ranges.
  static func comment(for url: URL, in marks: [Self]) -> String? {
    // These links have an opaque resource identifier; URL.path() can be empty.
    let prefix = scheme + ":"
    let reference = url.absoluteString
    guard reference.hasPrefix(prefix), let index = Int(reference.dropFirst(prefix.count)),
      marks.indices.contains(index), reference == "\(prefix)\(index)"
    else {
      return nil
    }
    return marks[index].id
  }

  static func apply(_ marks: [Self], to text: inout AttributedString, selected: String?) {
    // Where two ranges overlap, a click selects the first comment as in the web viewer.
    for (index, mark) in marks.enumerated().reversed() {
      let scalars = text.unicodeScalars
      guard
        let start = scalars.index(
          scalars.startIndex, offsetBy: mark.columns.lowerBound, limitedBy: scalars.endIndex),
        let end = scalars.index(start, offsetBy: mark.columns.count, limitedBy: scalars.endIndex)
      else { continue }
      text[start..<end].link = link(at: index)
      text[start..<end].backgroundColor = NativeColor.systemYellow.withAlphaComponent(
        mark.id == selected ? 0.35 : 0.16)
    }
  }
}
