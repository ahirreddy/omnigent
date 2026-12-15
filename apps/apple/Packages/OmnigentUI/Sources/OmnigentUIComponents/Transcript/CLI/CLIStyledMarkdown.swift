import Foundation
import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Styled output: the shared markdown parse (``MarkdownParser``) drawn the way the Codex CLI
/// draws it: heading markers kept and colored, accent bold and italic, green inline code, blue
/// underlined links followed by their URL, `>` down a quote's lines and ruled tables.
struct CLIStyledMarkdown {
  let text: String
  var isStreaming = false

  func makeView(in context: NativeViewContext) -> NativeCLIText {
    let view = NativeCLIText(frame: .zero)
    update(view, in: context)
    return view
  }

  func update(_ view: NativeCLIText, in context: NativeViewContext) {
    if isStreaming {
      let blocks = view.markdown.blocks(for: text, isStreaming: true)
      view.show(.blocks(Self.withCursor(blocks)), in: context)
    } else {
      view.show(.styled(text), in: context)
    }
  }

  static func withCursor(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
    var result = blocks
    let cursor = AttributedString(CLICursor.glyph)
    switch result.last {
    case .paragraph(let text): result[result.count - 1] = .paragraph(text + cursor)
    case .heading(let level, let text):
      result[result.count - 1] = .heading(level: level, text: text + cursor)
    case .code(let language, let code):
      result[result.count - 1] = .code(language: language, code: code + CLICursor.glyph)
    default: result.append(.paragraph(cursor))
    }
    return result
  }
}

/// Inline markdown restyled with CLI colors.
nonisolated enum CLIInline {
  static func styled(_ text: AttributedString, palette: CLIPalette) -> AttributedString {
    var result = AttributedString()
    let runs = Array(text.runs)
    for (index, run) in runs.enumerated() {
      var piece = AttributedString(text[run.range])
      piece.backgroundColor = nil
      let intent = run.inlinePresentationIntent ?? []
      if intent.contains(.code) {
        piece.foregroundColor = palette.code.color
      } else if intent.contains(.stronglyEmphasized) {
        piece.foregroundColor = palette.bold.color
      } else if intent.contains(.emphasized) {
        piece.foregroundColor = palette.italic.color
      }
      if let link = run.link {
        piece.foregroundColor = palette.link.color
        piece.underlineStyle = .single
        result.append(piece)
        let next = index + 1 < runs.count ? runs[index + 1].link : nil
        let label = String(text[run.range].characters)
        // The URL follows the link text, as a terminal shows it, unless the text is the URL.
        if next != link, label != link.absoluteString {
          var url = AttributedString(link.absoluteString)
          url.link = link
          url.foregroundColor = palette.link.color
          url.underlineStyle = .single
          result.append(AttributedString(" ("))
          result.append(url)
          result.append(AttributedString(")"))
        }
        continue
      }
      result.append(piece)
    }
    return result
  }
}

/// Fenced code colored with the CLI palette, as a terminal theme colors it: keywords in the
/// emphasis color, strings green, comments dim, numbers in the heading color and types cyan;
/// diffs add green and remove red. Cached by code, language and palette.
@MainActor
final class CLICodeHighlightCache {
  static let shared = CLICodeHighlightCache(limit: 128)

  private struct Key: Hashable {
    var code: String
    var language: String?
    var palette: CLIPalette
  }

  private var entries: BoundedCache<Key, AttributedString>

  init(limit: Int) {
    entries = BoundedCache(limit: limit)
  }

  func attributed(_ code: String, language: String?, palette: CLIPalette) -> AttributedString {
    entries.value(for: Key(code: code, language: language, palette: palette)) {
      var colored = CodeHighlighting.attributed(
        code, spans: CodeSpanCache.shared.spans(code, language: language)
      ) { Self.color($0, palette).color }
      for run in colored.runs where run.foregroundColor == nil {
        colored[run.range].foregroundColor = palette.body.color
      }
      return colored
    }
  }

  nonisolated static func color(_ token: CodeToken, _ palette: CLIPalette) -> SRGB {
    switch token {
    case .syntax(.keyword): palette.italic
    case .syntax(.string): palette.code
    case .syntax(.comment): palette.dim
    case .syntax(.number): palette.heading
    case .syntax(.type): palette.marker
    case .inserted: palette.added
    case .deleted: palette.failure
    case .header: palette.strong
    }
  }
}
