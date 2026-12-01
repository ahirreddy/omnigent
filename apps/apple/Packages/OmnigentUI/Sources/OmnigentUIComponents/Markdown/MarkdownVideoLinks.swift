import Foundation
import Markdown

/// Inline media supported by the native block renderer.
nonisolated extension MarkdownParser {
  /// Keeps surrounding text on either side of embedded PR images.
  static func expanded(_ markup: any Markup) -> [MarkdownBlock] {
    guard let paragraph = markup as? Paragraph, paragraph.childCount > 1,
      paragraph.children.contains(where: { protectedImage($0) != nil })
    else { return block(markup).map { [$0] } ?? [] }
    var result: [MarkdownBlock] = []
    var text = AttributedString()
    func flush() {
      if !String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        result.append(.paragraph(text))
      }
      text = AttributedString()
    }
    for child in paragraph.children {
      if let block = protectedImage(child) {
        flush()
        result.append(block)
      } else {
        text.append(inline(child))
      }
    }
    flush()
    return result
  }

  static func protectedImage(_ markup: any Markup) -> MarkdownBlock? {
    if let tag = markup as? InlineHTML { return PullRequestAttachmentTag.block(tag.rawHTML) }
    guard let image = markup as? Markdown.Image, let source = image.source,
      PullRequestMarkdownAttachment(source) != nil
    else { return nil }
    return .image(source: source, alt: String(inline(image.children).characters))
  }

}

/// Marks an actual link in rendered prose, including one that spans several styled runs.
nonisolated struct MarkdownVideoLink: AttributedStringKey, Hashable, Sendable {
  typealias Value = Self
  static let name = "omnigent.markdownVideoLink"
  let source: MarkdownVideoSource
  let title: String

  init(_ source: MarkdownVideoSource, title: String) {
    self.source = source
    self.title = title
  }

  /// Adds one row after all the message's blocks, including already-closed streaming blocks.
  static func appendingRow(to blocks: [MarkdownBlock], source: String) -> [MarkdownBlock] {
    let bytes = source.utf8
    guard bytes.contains(UInt8(ascii: "]")) || bytes.contains(UInt8(ascii: ":"))
    else { return blocks }
    var videos: [Self] = []
    var seen: Set<MarkdownVideoSource> = []
    func collect(_ text: AttributedString) {
      for (link, _) in text.runs[Self.self] {
        if let link, seen.insert(link.source).inserted { videos.append(link) }
      }
    }
    MarkdownBlock.visitInlineText(in: blocks, collect)
    guard !videos.isEmpty, allowsPreviews(source) else { return blocks }
    return blocks + [.videos(videos)]
  }

  /// The web's Markdown length and unbroken-token limits, measured in UTF-16 code units.
  private static func allowsPreviews(_ source: String) -> Bool {
    var length = 0
    var unbroken = 0
    for unit in source.utf16 {
      length += 1
      unbroken = unit == 32 || (9...13).contains(unit) ? 0 : unbroken + 1
      if length > 50_000 || unbroken > 5_000 { return false }
    }
    return true
  }
}

nonisolated extension Array where Element == MarkdownBlock {
  /// The block a stream is writing. A preview row follows it even as that block grows.
  var lastSourceIndex: Int? {
    lastIndex { block in
      if case .videos = block { return false }
      return true
    }
  }
}
