public import CoreGraphics
public import Foundation

/// What saving an edited file did (`workspace::FileSave`).
nonisolated public enum FileSaveResult: Hashable, Sendable {
  /// The text was written.
  case saved
  /// Someone else changed the file since it was read, so nothing was written. `latest` is its
  /// text now, `nil` when it was deleted or is no longer text.
  case conflict(latest: String?)
}

/// A review comment on a file and the line it starts on.
nonisolated public struct FileCommentLine: Hashable, Sendable, Identifiable {
  /// The comment's id.
  public var id: String
  /// The 1-based line; `nil` when it has no position in the current text.
  public var line: UInt64?
  /// Its half-open range in the current source, in Unicode scalar offsets.
  public var sourceRange: Range<UInt64>?
  /// The comment.
  public var body: String
  /// The commented text when it was left.
  public var anchor: String?
  /// Who left it; `nil` in single-user mode.
  public var author: String?
  /// When it was left.
  public var createdAt: Date
  /// Open (the web's `draft`); `false` once sent to the agent or resolved (`addressed`).
  public var isOpen: Bool
  /// The viewer may edit and delete it: they wrote it, or nobody is recorded as its author.
  public var canModify: Bool
  /// Where it is on a PDF's page, for a comment on a PDF's selected text.
  public var pdfMark: PdfMark?
  /// On an HTML file, which copy of its anchor (0-based, in rendered order) the preview marks.
  public var htmlOccurrence: Int?

  /// A comment.
  /// - Parameters:
  ///   - id: Its id.
  ///   - line: The 1-based line it starts on.
  ///   - body: The comment.
  ///   - anchor: The commented text.
  ///   - author: Who left it.
  ///   - createdAt: When.
  ///   - isOpen: Not yet sent or resolved.
  ///   - canModify: The viewer may edit and delete it.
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

/// Text selected on a PDF's page (the web's PDF comment anchor).
nonisolated public struct PdfMark: Hashable, Sendable {
  /// The 1-based page.
  public var page: Int
  /// The selected lines, as fractions of the page from its top left corner.
  public var rects: [CGRect]

  /// A mark.
  /// - Parameters:
  ///   - page: The page.
  ///   - rects: The lines.
  public init(page: Int, rects: [CGRect]) {
    self.page = page
    self.rects = rects
  }
}

/// A span of a file's text chosen for review: a selection, or a whole line.
nonisolated public struct FileTextSpan: Hashable, Sendable {
  /// The file.
  public var path: String
  /// Where it starts: a 0-based character (Unicode scalar) offset, as comments count.
  public var start: UInt64
  /// Where it ends, exclusive.
  public var end: UInt64
  /// The first 1-based line.
  public var firstLine: UInt64
  /// The last 1-based line.
  public var lastLine: UInt64
  /// The text.
  public var text: String
  /// Where on a PDF's page the text was selected; the comment then stores the selection.
  public var pdfMark: PdfMark?

  /// A span.
  /// - Parameters:
  ///   - path: The file.
  ///   - start: The start offset.
  ///   - end: The end offset, exclusive.
  ///   - firstLine: The first line.
  ///   - lastLine: The last line.
  ///   - text: The text.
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

  /// `range` of `text`, or `nil` when it is empty or only whitespace.
  /// - Parameters:
  ///   - range: The selected range.
  ///   - text: The file's text, with `\n` line breaks.
  ///   - path: The file.
  ///   - crlf: The file on disk breaks lines with `\r\n`: offsets and text count each `\r`.
  /// - Returns: The span.
  public static func selection(
    _ range: Range<String.Index>, in text: String, path: String, crlf: Bool = false
  ) -> Self? {
    let selected = String(text[range])
    guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    let before = text[..<range.lowerBound].unicodeScalars
    let breaksBefore = UInt64(before.count { $0 == "\n" })
    let firstLine = breaksBefore + 1
    // A selection that ends with the line break stays on the line it breaks.
    let scalars = selected.unicodeScalars
    let selectedBreaks = UInt64(scalars.count { $0 == "\n" })
    let lastLine = firstLine + selectedBreaks - (scalars.last == "\n" ? 1 : 0)
    let start = UInt64(before.count) + (crlf ? breaksBefore : 0)
    let length = UInt64(scalars.count) + (crlf ? selectedBreaks : 0)
    return Self(
      path: path, start: start, end: start + length, firstLine: firstLine, lastLine: lastLine,
      text: crlf ? selected.replacingOccurrences(of: "\n", with: "\r\n") : selected)
  }

  /// The 1-based `line` of `text`, without its line break, or `nil` past the last line.
  /// - Parameters:
  ///   - line: The line.
  ///   - text: The file's text, with `\n` line breaks.
  ///   - path: The file.
  /// - Returns: The span.
  public static func line(_ line: UInt64, in text: String, path: String) -> Self? {
    guard let range = range(ofLine: line, in: text) else { return nil }
    let start = UInt64(text[..<range.lowerBound].unicodeScalars.count)
    let content = text[range]
    return Self(
      path: path, start: start, end: start + UInt64(content.unicodeScalars.count),
      firstLine: line, lastLine: line, text: String(content))
  }

  /// The source range for a 1-based line, excluding its terminator.
  static func range(ofLine line: UInt64, in text: String) -> Range<String.Index>? {
    guard line > 0 else { return nil }
    let scalars = text.unicodeScalars
    var start = scalars.startIndex
    for _ in 1..<line {
      guard let newline = scalars[start...].firstIndex(of: "\n") else { return nil }
      start = scalars.index(after: newline)
    }
    let end = scalars[start...].firstIndex(of: "\n") ?? scalars.endIndex
    let row = scalars[start..<end]
    return start..<(row.last == "\r" ? scalars.index(before: end) : end)
  }

  /// The composer's reference to the span, as the web's "Attach to agent": `path:3-7`.
  public var reference: String { "\(path):\(firstLine)-\(lastLine)" }

  /// "line 3" or "lines 3-7"; "page 2" for a PDF's text.
  public var linesTitle: String {
    if let pdfMark { return "page \(pdfMark.page)" }
    return firstLine == lastLine ? "line \(firstLine)" : "lines \(firstLine)-\(lastLine)"
  }

  /// Text selected in an HTML file's rendered preview, stored as the web stores it: the
  /// rendered text, with the offsets of the same text in the source.
  /// - Parameters:
  ///   - selected: The rendered text.
  ///   - range: Where it is in `text`, in characters; `nil` when the source doesn't have it.
  ///   - text: The file's source.
  ///   - path: The file.
  /// - Returns: The span; its lines are the source's.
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
    let firstLine = UInt64(scalars[..<lower].count { $0 == "\n" }) + 1
    let within = scalars[lower..<upper]
    let breaks = UInt64(within.count { $0 == "\n" })
    let lastLine = firstLine + breaks - (within.last == "\n" ? 1 : 0)
    return Self(
      path: path, start: bounds.lowerBound, end: bounds.upperBound, firstLine: firstLine,
      lastLine: lastLine, text: selected)
  }

  /// Text selected on a PDF's page.
  /// - Parameters:
  ///   - text: The text.
  ///   - mark: Where it is.
  ///   - path: The file.
  /// - Returns: The span; its offsets are set when the comment is stored.
  public static func pdf(_ text: String, mark: PdfMark, path: String) -> Self {
    var span = Self(
      path: path, start: 0, end: 0, firstLine: UInt64(mark.page), lastLine: UInt64(mark.page),
      text: text)
    span.pdfMark = mark
    return span
  }
}
