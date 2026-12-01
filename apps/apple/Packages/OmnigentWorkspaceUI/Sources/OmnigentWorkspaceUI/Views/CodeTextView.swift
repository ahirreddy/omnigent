import SwiftUI

/// Lines with a gutter, rendered lazily so a long file scrolls smoothly. With a review context,
/// lines with comments show a marker in the gutter and every line's context menu offers
/// Comment, Attach to Agent and Ask About This (a long press on touch screens).
struct CodeTextView: View {
  let preview: TextPreview
  let markedLine: UInt64?
  var path = ""
  var review: FileReviewContext?
  var selectedCommentID: String?
  /// Opens the comment composer for a span.
  var comment: (FileTextSpan) -> Void = { _ in }
  /// Shows a comment in the comments panel (a gutter marker's tap).
  var showComment: (String) -> Void = { _ in }

  /// Split on `\n` scalars, so CRLF lines (one `Character` each) split too.
  var lines: [Substring] {
    var lines = preview.text.unicodeScalars
      .split(separator: "\n", omittingEmptySubsequences: false).map(Substring.init)
    if preview.text.unicodeScalars.last == "\n" { lines.removeLast() }
    return lines
  }

  var body: some View {
    #if os(macOS)
      MacSourceText(
        viewer: self, font: CodeTypography.shared.nativeFont(size: 12),
        gutterFont: CodeTypography.shared.nativeFont(size: 11),
        lineHeight: WorkspaceTheme.lineHeight)
    #else
      MobileSourceText(
        viewer: self, font: CodeTypography.shared.nativeFont(size: 12),
        gutterFont: CodeTypography.shared.nativeFont(size: 11),
        lineHeight: WorkspaceTheme.lineHeight)
    #endif
  }

  @ViewBuilder func lineMenu(_ line: UInt64, comments: [FileCommentLine]) -> some View {
    if comments.count > 1 {
      Menu("Show Comment") {
        ForEach(comments) { item in Button(item.body) { showComment(item.id) } }
      }
      Divider()
    }
    if let review, let span = FileTextSpan.line(line, in: preview.text, path: path) {
      FileSpanActions(span: span, review: review, comment: comment)
      Divider()
      Button("Copy Line", systemImage: "doc.on.doc") { WorkspacePlatform.copy(span.text) }
    }
  }
}

enum Highlighting {
  /// `text` with `range` (UTF-16 or UTF-8 offsets) given `background`.
  static func marked(
    _ text: String, range: Range<String.Index>?, background: Color
  ) -> AttributedString {
    var attributed = AttributedString(text)
    guard let range,
      let lower = AttributedString.Index(range.lowerBound, within: attributed),
      let upper = AttributedString.Index(range.upperBound, within: attributed)
    else { return attributed }
    attributed[lower..<upper].backgroundColor = background
    attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
    return attributed
  }
}
