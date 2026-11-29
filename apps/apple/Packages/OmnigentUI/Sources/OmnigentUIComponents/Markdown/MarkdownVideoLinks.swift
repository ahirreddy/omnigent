import Foundation
import Markdown

/// Inline media supported by the native block renderer.
nonisolated extension MarkdownParser {
  /// Keeps surrounding text on either side of embedded videos and PR images.
  static func expanded(_ markup: any Markup) -> [MarkdownBlock] {
    guard let paragraph = markup as? Paragraph, paragraph.childCount > 1,
      paragraph.children.contains(where: { media($0) != nil })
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
      if let block = media(child) {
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

  private static func media(_ markup: any Markup) -> MarkdownBlock? {
    protectedImage(markup) ?? videoLink(markup)
  }

  /// The player for a link to a recording; `nil` for anything else.
  private static func videoLink(_ markup: any Markup) -> MarkdownBlock? {
    guard let link = markup as? Markdown.Link, let destination = link.destination,
      MarkdownVideoSource(destination) != nil
    else { return nil }
    return .video(source: destination, title: String(inline(link.children).characters))
  }
}
