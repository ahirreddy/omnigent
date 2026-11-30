import Foundation
import OmnigentWorkspaceUI
import Synchronization
import Testing

@testable import OmnigentUIComponents

@Suite("Large workspace Markdown previews")
struct WorkspaceMarkdownPreviewTests {
  @Test(
    "Cold preparation resolves references before lazy grouping and keeps heading scroll anchors")
  func groups() throws {
    let paragraphs = (0..<67).map { "Paragraph \($0)" }.joined(separator: "\n\n")
    let source =
      "# First\n\n[the guide][guide]\n\n" + paragraphs
      + "\n\n## Café **魚**\n\n```swift\n# inside a fence\n```\n\n[guide]: https://example.com/guide"
    let blocks = MarkdownParser.parse(source)
    let groups = WorkspaceMarkdownPreviews.groups(blocks)
    #expect(groups.map(\.blocks.count) == [32, 32, 5, 2])
    #expect(groups.map(\.heading.id) == [0, 1, 2, 3])
    #expect(groups.compactMap(\.heading.title) == ["First", "Café 魚"])
    #expect(groups.last?.heading.level == 2)
    #expect(groups.flatMap(\.blocks) == blocks)
    #expect(groups[1].previous == groups[0].blocks.last)
    guard case .paragraph(let linked) = groups[0].blocks[1] else {
      Issue.record("Missing the paragraph containing a reference link")
      return
    }
    #expect(linked.runs.first?.link?.absoluteString == "https://example.com/guide")
  }

  @Test("Preview reuse respects recency, exact source bytes and both memory limits")
  func revisits() async {
    let parses = Mutex(0)
    let previews = WorkspaceMarkdownPreviews(entryLimit: 2, byteLimit: 6) { source in
      parses.withLock { $0 += 1 }
      return MarkdownParser.parse(source)
    }
    let cancelled = Task {
      try? await Task.sleep(for: .seconds(30))
      return await previews.prepare("abandoned")
    }
    cancelled.cancel()
    #expect(await cancelled.value == nil)
    for source in ["a", "bb", "a", "ccc", "a", "bb"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 4)
    for source in ["12345", "bb", "1234567", "1234567"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 8)
    for source in ["é", "e\u{301}", "é"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 10)
    for source in ["a\u{315}\u{300}", "a\u{300}\u{315}"] { _ = await previews.prepare(source) }
    #expect(parses.withLock { $0 } == 12, "Canonically equivalent paths can have different bytes")
  }
}
