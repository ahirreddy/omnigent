import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Lines with a gutter, rendered lazily so a long file scrolls smoothly. With a review context,
/// lines with comments show a marker in the gutter and every line's context menu offers
/// Comment, Attach to Agent and Ask About This (a long press on touch screens).
struct CodeTextView: WorkspaceScreen {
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

  func makeView() -> NativeView {
    let pane = SourcePane(frame: .zero)
    update(pane)
    return pane
  }

  func update(_ view: NativeView, context: NativeViewContext?) {
    guard let pane = view as? SourcePane else { return }
    pane.bind(context) { [weak pane] in
      pane?.show(
        SourcePresentation(
          viewer: self, font: CodeTypography.shared.nativeFont(size: 12),
          gutterFont: CodeTypography.shared.nativeFont(size: 11),
          lineHeight: WorkspaceTheme.lineHeight))
    }
  }

  func reviewCommands(for line: UInt64) -> (actions: [FileSpanCommand], span: FileTextSpan)? {
    guard let review, let span = FileTextSpan.line(line, in: preview.text, path: path) else {
      return nil
    }
    return (FileSpanCommand.available(for: span, review: review, comment: comment), span)
  }
}

struct SourcePresentation {
  let viewer: CodeTextView
  let font: NativeFont
  let gutterFont: NativeFont
  let lineHeight: CGFloat
}

private final class SourcePane: WorkspaceSurface {
  #if os(macOS)
    private let source = MacSourceScrollView()
  #else
    private let source = MobileSourceList()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(source)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  func show(_ presentation: SourcePresentation) {
    #if os(macOS)
      source.locale = context.locale
    #endif
    source.show(presentation, scheme: context.colorScheme)
  }

  override func placeContents() { source.place(in: bounds) }
}
