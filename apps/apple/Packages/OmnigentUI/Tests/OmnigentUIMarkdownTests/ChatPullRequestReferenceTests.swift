import Foundation
import Testing

@testable import OmnigentUIComponents

@Suite("Session-scoped pull request references")
@MainActor
struct ChatPullRequestReferenceTests {
  private let url = "https://example.com/project/pull/42"

  @Test("Only one distinct eligible URL identifies a bare reference")
  func scope() throws {
    let duplicates = ChatPullRequestReferences(links: [
      (42, url), (42, url.uppercased() + "/?q=1#top"), (7, "javascript:alert(1)"),
    ])
    let text = try #require(duplicates.resolve("See #42 and #7."))
    #expect(text.spans.map(\.link?.absoluteString) == [url])
    #expect(text.markdown == "See [#42](<\(url)>) and #7.")
    let ambiguous = ChatPullRequestReferences(links: [
      (42, url), (42, "https://example.com/another/pull/42"),
    ])
    #expect(ambiguous.resolve("#42") == nil)
    #expect(duplicates.resolve("example/app#99") == nil)
  }

  @Test("Prose references stay out of code, existing links, paths, fragments and escapes")
  func sourceRanges() throws {
    let scope = ChatPullRequestReferences(workspaceHost: "github.com", links: [(42, url)])
    let source = ##"""
      Fix **#42**, example/app#99, 変更#42です.
      `#42` [#42](https://example.com) docs/README#42 docs/setup.md#42
      https://example.com/#42 \#42 &#35;42 &#x23;42 #042 #42.md feature/login#42
      <code>#42</code> <a href="/">#42</a>
      ```
      #42
      ```
      """##
    let linked = try #require(scope.resolve(source))
    #expect(
      linked.spans.map(\.link?.absoluteString) == [
        url, "https://github.com/example/app/pull/99", url,
      ])
    let bytes = Array(source.utf8)
    #expect(
      linked.spans.compactMap { String(bytes: bytes[$0.range], encoding: .utf8) } == [
        "#42", "example/app#99", "#42",
      ])
    #expect(linked.markdown.contains("**[#42]("))
    #expect(linked.markdown.contains("<code>#42</code>"))
  }

  @Test("A settled transcript picks up newly associated PRs without editing the original text")
  func memo() throws {
    var state = ConversationViewState(
      header: SessionHeader(id: "s", title: "Example"),
      rows: [Row(id: "answer", role: .assistant, text: "See #42.")])
    let memo = TranscriptLayoutMemo()
    #expect(memo.entries(for: state).first?.decorations["answer"]?.linkedText == nil)
    state.chatPullRequestReferences = ChatPullRequestReferences(links: [(42, url)])
    let updated = try #require(memo.entries(for: state).first?.decorations["answer"]?.linkedText)
    #expect(updated.spans.count == 1)
    #expect(state.rows.first?.text == "See #42.")
  }
}
