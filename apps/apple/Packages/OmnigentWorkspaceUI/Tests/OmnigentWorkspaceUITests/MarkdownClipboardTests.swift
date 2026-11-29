import Foundation
import Testing

@testable import OmnigentWorkspaceUI

@Suite("Copy Markdown from the workspace editor")
struct MarkdownClipboardTests {
  @Test func unsavedSourceAndPartialSelection() throws {
    let source = "🥝 **bold** and [docs](https://example.org)"
    #expect(
      MarkdownClipboard.selectedSource(source, range: NSRange(location: 0, length: 0)) == source)
    func selected(_ text: String) throws -> NSRange {
      NSRange(try #require(source.range(of: text)), in: source)
    }
    #expect(MarkdownClipboard.selectedSource(source, range: try selected("old")) == "**old**")
    #expect(
      MarkdownClipboard.selectedSource(source, range: try selected("docs"))
        == "[docs](<https://example.org>)")
    #expect(
      MarkdownClipboard.selectedSource(source, range: try selected("**bold**")) == "**bold**")
  }

  @Test func richTargetsReceiveFormattingAndTables() throws {
    let html = try #require(
      MarkdownClipboard.renderedHTML(
        "# Heading\n\n**bold**\n\n| a | b |\n|---|---|\n|1|2|\n\n<script>raw()</script>"))
    #expect(html.contains("<h1>Heading</h1>"))
    #expect(html.contains("<strong>bold</strong>"))
    #expect(html.contains("<table>"))
    #expect(!html.contains("<script>"))
  }
}
