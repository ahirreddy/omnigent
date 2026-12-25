public import CoreGraphics
public import Foundation

/// Result of saving an edited file.
nonisolated public enum FileSaveResult: Hashable, Sendable {
  /// Edit was saved.
  case saved
  /// Concurrent edit detected with optional latest file contents.
  case conflict(latest: String?)
}

/// Review comment anchored to a file and optional line or mark.
nonisolated public struct FileCommentLine: Hashable, Sendable, Identifiable {
  /// Unique comment identifier.
  public var id: String
  /// 1-based starting line number, if positioned in current text.
  public var line: UInt64?
  /// Half-open Unicode scalar offset range in current source.
  public var sourceRange: Range<UInt64>?
  /// Comment body text.
  public var body: String
  /// Quoted anchor text when the comment was created.
  public var anchor: String?
  /// Author display name in multi-user sessions.
  public var author: String?
  /// Creation timestamp.
  public var createdAt: Date
  /// Whether the comment is still open.
  public var isOpen: Bool
  /// Whether the viewer can edit or delete this comment.
  public var canModify: Bool
  /// PDF highlight location for PDF comments.
  public var pdfMark: PdfMark?
  /// 0-based rendered occurrence index for HTML comments.
  public var htmlOccurrence: Int?

  /// Creates a file comment line.
  public init(
    id: String, line: UInt64?, body: String, anchor: String? = nil, author: String? = nil,
    createdAt: Date = .now, isOpen: Bool = true, canModify: Bool = true
  ) {
    self.id = id
    self.line = line
    self.body = body
    self.anchor = anchor
    self.author = author
    self.createdAt = createdAt
    self.isOpen = isOpen
    self.canModify = canModify
  }
}

/// Fractional text highlight region on a PDF page.
nonisolated public struct PdfMark: Hashable, Sendable {
  /// 1-based page number.
  public var page: Int
  /// Selected line rects as fractions of page dimensions from top-left.
  public var rects: [CGRect]

  /// Creates a PDF mark.
  public init(page: Int, rects: [CGRect]) {
    self.page = page
    self.rects = rects
  }
}

/// Selected or single-line text span in a file chosen for review.
nonisolated public struct FileTextSpan: Hashable, Sendable {
  /// Environment-relative file path.
  public var path: String
  /// 0-based Unicode scalar start offset.
  public var start: UInt64
  /// Exclusive Unicode scalar end offset.
  public var end: UInt64
  /// First 1-based line number.
  public var firstLine: UInt64
  /// Last 1-based line number.
  public var lastLine: UInt64
  /// Selected text content.
  public var text: String
  /// Optional PDF mark when selected from a PDF page.
  public var pdfMark: PdfMark?

  /// Creates a file text span.
  public init(
    path: String, start: UInt64, end: UInt64, firstLine: UInt64, lastLine: UInt64, text: String
  ) {
    self.path = path
    self.start = start
    self.end = end
    self.firstLine = firstLine
    self.lastLine = lastLine
    self.text = text
  }

  /// Creates a span from `range` in `text`, returning `nil` for empty or whitespace selections.
  public static func selection(
    _ range: Range<String.Index>, in text: String, path: String, crlf: Bool = false
  ) -> Self? {
    let selected = String(text[range])
    guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let before = text[..<range.lowerBound].unicodeScalars
    let scalars = text[range].unicodeScalars
    let (firstLine, lastLine, breaksBefore, selectedBreaks) = lineBounds(
      before: before, within: scalars)
    let start = UInt64(before.count) + (crlf ? breaksBefore : 0)
    let length = UInt64(scalars.count) + (crlf ? selectedBreaks : 0)
    return Self(
      path: path, start: start, end: start + length, firstLine: firstLine, lastLine: lastLine,
      text: crlf ? selected.replacingOccurrences(of: "\n", with: "\r\n") : selected)
  }

  /// Creates a span covering 1-based `line` in `text` without its line break.
  public static func line(_ line: UInt64, in text: String, path: String) -> Self? {
    guard let range = range(ofLine: line, in: text) else { return nil }
    let start = UInt64(text[..<range.lowerBound].unicodeScalars.count)
    let content = text[range]
    return Self(
      path: path, start: start, end: start + UInt64(content.unicodeScalars.count),
      firstLine: line, lastLine: line, text: String(content))
  }

  static func range(ofLine line: UInt64, in text: String) -> Range<String.Index>? {
    guard line > 0 else { return nil }
    let scalars = text.unicodeScalars
    var start = scalars.startIndex
    for _ in 1..<line {
      guard let newline = scalars[start...].firstIndex(of: "\n") else { return nil }
      start = scalars.index(after: newline)
    }
    let end = scalars[start...].firstIndex(of: "\n") ?? scalars.endIndex
    return start..<(scalars[start..<end].last == "\r" ? scalars.index(before: end) : end)
  }

  /// Composer attachment reference (`path:first-last`).
  public var reference: String { "\(path):\(firstLine)-\(lastLine)" }

  /// Human-readable line or page range title.
  public var linesTitle: String {
    if let pdfMark { return "page \(pdfMark.page)" }
    return firstLine == lastLine ? "line \(firstLine)" : "lines \(firstLine)-\(lastLine)"
  }

  /// Creates a span for rendered HTML text mapped to source scalar offsets.
  public static func html(
    _ selected: String, range: Range<UInt64>?, in text: String, path: String
  ) -> Self {
    let scalars = text.unicodeScalars
    let bounds = range ?? 0..<0
    let lower =
      scalars.index(
        scalars.startIndex, offsetBy: Int(clamping: bounds.lowerBound), limitedBy: scalars.endIndex)
      ?? scalars.endIndex
    let upper =
      scalars.index(lower, offsetBy: Int(clamping: bounds.count), limitedBy: scalars.endIndex)
      ?? scalars.endIndex
    let (firstLine, lastLine, _, _) = lineBounds(
      before: scalars[..<lower], within: scalars[lower..<upper])
    return Self(
      path: path, start: bounds.lowerBound, end: bounds.upperBound, firstLine: firstLine,
      lastLine: lastLine, text: selected)
  }

  /// Creates a span anchored to a PDF page selection.
  public static func pdf(_ text: String, mark: PdfMark, path: String) -> Self {
    var span = Self(
      path: path, start: 0, end: 0, firstLine: UInt64(mark.page), lastLine: UInt64(mark.page),
      text: text)
    span.pdfMark = mark
    return span
  }

  private static func lineBounds(
    before: Substring.UnicodeScalarView, within: Substring.UnicodeScalarView
  ) -> (first: UInt64, last: UInt64, beforeBreaks: UInt64, withinBreaks: UInt64) {
    let beforeBreaks = UInt64(before.count { $0 == "\n" })
    let withinBreaks = UInt64(within.count { $0 == "\n" })
    let first = beforeBreaks + 1
    return (first, first + withinBreaks - (within.last == "\n" ? 1 : 0), beforeBreaks, withinBreaks)
  }
}
