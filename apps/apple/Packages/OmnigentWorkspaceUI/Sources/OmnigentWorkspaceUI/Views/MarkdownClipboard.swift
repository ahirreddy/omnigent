import Foundation
import cmark_gfm
import cmark_gfm_extensions

#if os(macOS)
  import AppKit
#else
  import UIKit
  import UniformTypeIdentifiers
#endif

/// Source for a plain-text paste and rendered, sanitized HTML for rich-text destinations.
enum MarkdownClipboard {
  static func copy(_ source: String, selection: NSRange) {
    let text = selectedSource(source, range: selection)
    let html = renderedHTML(text)
    #if os(macOS)
      let item = NSPasteboardItem()
      item.setString(text, forType: .string)
      if let html { item.setString(html, forType: .html) }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects([item])
    #else
      var item: [String: Any] = [UTType.utf8PlainText.identifier: Data(text.utf8)]
      if let html { item[UTType.html.identifier] = Data(html.utf8) }
      UIPasteboard.general.items = [item]
    #endif
  }

  /// Completes formatting that starts before or ends after the selected source text.
  static func selectedSource(_ source: String, range: NSRange) -> String {
    guard range.length > 0, let selected = Range(range, in: source) else { return source }
    let slice = String(source[selected])
    guard slice != source,
      let parsed = try? AttributedString(
        markdown: source, options: .init(appliesSourcePositionAttributes: true))
    else { return slice }
    let sourceLength = source.utf16.count
    var prefix = ""
    var suffix = ""
    for run in parsed.runs {
      guard let position = run.markdownSourcePosition,
        let start = NSRange(position, in: source)?.location
      else { continue }
      let content = String(parsed[run.range].characters)
      let end = start + content.utf16.count
      guard end <= sourceLength,
        let runRange = Range(NSRange(location: start, length: end - start), in: source),
        source[runRange] == content
      else { continue }
      var left = ""
      var right = ""
      if let link = run.link {
        left = "["
        right = "](<" + link.absoluteString.replacingOccurrences(of: ">", with: "%3E") + ">)"
      }
      for (intent, marker): (InlinePresentationIntent, String) in [
        (.stronglyEmphasized, "**"), (.emphasized, "*"), (.strikethrough, "~~"), (.code, "`"),
      ] where run.inlinePresentationIntent?.contains(intent) == true {
        left += marker
        right = marker + right
      }
      if (start..<end).contains(range.location) { prefix = left }
      if range.upperBound > start && range.upperBound <= end { suffix = right }
    }
    return prefix + slice + suffix
  }

  static func renderedHTML(_ text: String) -> String? {
    unsafe WorkspaceMarkdownParser.read(text) { parser, document in
      guard
        let html = unsafe cmark_render_html(
          document, CMARK_OPT_DEFAULT, cmark_parser_get_syntax_extensions(parser))
      else { return nil }
      defer { unsafe free(html) }
      return unsafe String(cString: html)
    }
  }
}

enum WorkspaceMarkdownParser {
  static func read<Value>(
    _ text: String,
    _ read: (UnsafeMutablePointer<cmark_parser>, UnsafeMutablePointer<cmark_node>) -> Value?
  ) -> Value? {
    cmark_gfm_core_extensions_ensure_registered()
    guard let parser = unsafe cmark_parser_new(CMARK_OPT_DEFAULT) else { return nil }
    defer { unsafe cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "autolink", "tasklist"] {
      if let syntax = unsafe cmark_find_syntax_extension(name) {
        unsafe cmark_parser_attach_syntax_extension(parser, syntax)
      }
    }
    unsafe cmark_parser_feed(parser, text, text.utf8.count)
    guard let document = unsafe cmark_parser_finish(parser) else { return nil }
    defer { unsafe cmark_node_free(document) }
    return unsafe read(parser, document)
  }
}

#if os(macOS)
  final class MarkdownCopyTextView: NSTextView {
    var copiesMarkdown = false
    var focusWhenAttached = false

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if focusWhenAttached, let window = unsafe self.window {
        focusWhenAttached = false
        window.makeFirstResponder(self)
      }
    }

    override func copy(_ sender: Any?) {
      guard copiesMarkdown, selectedRange().length > 0 else {
        super.copy(sender)
        return
      }
      MarkdownClipboard.copy(string, selection: selectedRange())
    }
  }
#else
  final class MarkdownCopyTextView: UITextView {
    var copiesMarkdown = false
    var focusWhenAttached = false

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if focusWhenAttached, window != nil {
        focusWhenAttached = false
        becomeFirstResponder()
      }
    }

    override func copy(_ sender: Any?) {
      guard copiesMarkdown, selectedRange.length > 0 else {
        super.copy(sender)
        return
      }
      MarkdownClipboard.copy(text, selection: selectedRange)
    }
  }
#endif
