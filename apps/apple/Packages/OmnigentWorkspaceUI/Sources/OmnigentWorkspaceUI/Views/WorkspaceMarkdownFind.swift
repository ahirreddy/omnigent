public import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Non-document highlights for the workspace editor and its supplied Markdown renderer.
public enum WorkspaceMarkdownFind {
  static let passive = NativeColor.systemYellow.withAlphaComponent(0.38)
  static let active = NativeColor.systemOrange.withAlphaComponent(0.68)

  /// Marks visible text while keeping fonts, links and all other inline attributes intact.
  public static func highlighting(_ text: AttributedString, query: String) -> AttributedString {
    let plain = String(text.characters)
    return marking(text, source: plain, ranges: MarkdownFindProjection.ranges(of: query, in: plain))
  }

  static func marking(
    _ text: AttributedString, source: String, ranges: [NSRange], current: NSRange? = nil
  )
    -> AttributedString
  {
    var marked = text
    for span in ranges {
      guard let range = Range(span, in: source),
        let lower = AttributedString.Index(range.lowerBound, within: marked),
        let upper = AttributedString.Index(range.upperBound, within: marked)
      else { continue }
      marked[lower..<upper].backgroundColor = span == current ? active : passive
    }
    return marked
  }
}
