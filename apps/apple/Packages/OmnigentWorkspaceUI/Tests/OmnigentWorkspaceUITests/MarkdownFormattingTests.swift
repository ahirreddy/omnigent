import Foundation
import Testing

@testable import OmnigentWorkspaceUI

// Text views count in UTF-16 offsets, as `NSString` does.
// swiftlint:disable legacy_objc_type

@Suite("Markdown formatting")
struct MarkdownFormattingTests {
  /// Applies `format` to the selection marked `«…»` in `marked` and marks the result's.
  private func apply(_ format: MarkdownFormat, _ marked: String) -> String {
    let start = (marked as NSString).range(of: "«").location
    let end = (marked as NSString).range(of: "»").location
    let text = marked.replacingOccurrences(of: "«", with: "").replacingOccurrences(
      of: "»", with: "")
    let selection = NSRange(location: start, length: end - start - 1)
    let edit = MarkdownFormatting.apply(format, to: text, selection: selection)
    let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.text) as NSString
    let after = result.replacingCharacters(
      in: NSRange(location: NSMaxRange(edit.selection), length: 0), with: "»")
    return (after as NSString).replacingCharacters(
      in: NSRange(location: edit.selection.location, length: 0), with: "«")
  }

  @Test(
    "Editable blocks retain Markdown separators, tables, code fences and Unicode source offsets")
  func richBlocks() throws {
    let original =
      "\n# Note 🐚\n\n| Field | Value |\n|---|---|\n| A | B |\n\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n\nEnd.\n"
    let document = MarkdownEditingDocument(original)
    #expect(document.source == original && document.blocks.count == 4)
    let candidate = document.blocks.first(where: \.isDiagram)
    let diagram = try #require(candidate)
    #expect(diagram.isCode && !diagram.startsInSource)
    #expect(MarkdownEditingDocument("~~~mermaid\n~~~").blocks.first?.startsInSource == true)
    #expect(MarkdownEditingDocument("~~~mermaid\na").blocks.first?.startsInSource == false)
    diagram.source = diagram.source.replacingOccurrences(of: "A --> B", with: "B --> C")
    #expect(document.source == original.replacingOccurrences(of: "A --> B", with: "B --> C"))
    let match = try #require(document.matches("B -->").ordered.first)
    #expect(match.block == diagram.id)
    let selected = document.rangeInDocument(match.range, block: diagram)
    #expect((document.source as NSString).substring(with: selected) == "B -->")
    let comment = FileCommentLine(id: "c", line: 10, body: "Check", anchor: "B -->")
    #expect(document.selection(for: comment) == match)
    diagram.source = ""
    #expect(document.source.contains("| A | B |\n\n\n\nEnd."))
  }

  @Test("Find counts live case-insensitive matches and keeps Unicode selections in their blocks")
  func findMatches() throws {
    let document = MarkdownEditingDocument("🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~")
    let diagram = try #require(document.blocks.last)
    let hits = document.matches(" beta ").ordered
    #expect(hits.map(\.block) == [0, 0, diagram.id])
    #expect(hits.map(\.range.location) == [2, 7, 11])
    diagram.source = "~~~mermaid\nupdated\n~~~"
    #expect(document.matches("beta").ordered.count == 2)
    #expect(document.matches("updated").ordered.first?.block == diagram.id)
    #expect(document.matches("  \n").ordered.isEmpty)
  }

  @Test("Rendered phrases map to source across emphasis, links, code and soft wraps")
  func findRendered() {
    let source =
      "🐚 See **Café** [guide](https://example.org/target) and `code`\nnext &amp; final.\n\nSeparate."
    let document = MarkdownEditingDocument(source)
    func selected(_ query: String) -> [String] {
      document.matches(query).ordered.map { (source as NSString).substring(with: $0.range) }
    }
    #expect(selected("see café guide") == ["See **Café** [guide"])
    #expect(
      selected("GUIDE AND CODE NEXT & FINAL") == [
        "guide](https://example.org/target) and `code`\nnext &amp; final"
      ])
    #expect(selected("🐚 see") == ["🐚 See"])
    #expect(selected("Café") == ["Café"])
    #expect(selected("&") == ["&amp;"])
    #expect(selected("&amp;") == ["&amp;"])
    let escaped = MarkdownEditingDocument("🐚 **go** \\* and İ end")
    #expect(escaped.matches("*").ordered.last?.range == NSRange(location: 10, length: 2))
    #expect(escaped.matches("end").ordered.last?.range == NSRange(location: 19, length: 3))
    #expect(selected("**Café**") == ["**Café**"])
    #expect(document.matches("target").sourceBlocks == [0])
    #expect(selected("final. separate").isEmpty)
    let table = MarkdownEditingDocument("| **First** cell | Next |\n| --- | --- |")
    #expect(table.matches("first cell").ordered.count == 1)
    #expect(table.matches("cell next").ordered.isEmpty)
  }

  @Test("inline formats wrap the selection, and wrapping again unwraps it")
  func inline() {
    #expect(apply(.bold, "a «word» b") == "a **«word»** b")
    #expect(apply(.bold, "a **«word»** b") == "a «word» b")
    #expect(apply(.bold, "a «**word**» b") == "a «word» b")
    #expect(apply(.italic, "«x»") == "*«x»*")
    #expect(apply(.code, "run «ls»") == "run `«ls»`")
    #expect(apply(.strikethrough, "«»") == "~~«»~~")
  }

  @Test(
    "continuous prose selections preserve heading and list markers when formatted or unformatted")
  func crossBlockFormat() {
    let original = "«# Heading\n\n🐚 one\n\n- two»"
    let formatted = "«# **Heading**\n\n**🐚 one**\n\n- **two**»"
    #expect(apply(.bold, original) == formatted)
    #expect(apply(.bold, formatted) == original)
    #expect(apply(.bold, "«> ## A\n\n> - B»") == "«> ## **A**\n\n> - **B**»")
    #expect(apply(.italic, "start «here\n\nend» here") == "start «*here*\n\n*end*» here")
    let document = MarkdownEditingDocument("# Heading\n\n🐚 one\n\n- two\n\n~~~\nx\n~~~\n\nAfter")
    #expect(document.blocks.count == 3)
    #expect(document.blocks.first?.source == "# Heading\n\n🐚 one\n\n- two")
    #expect(document.blocks[1].isCode)
  }

  @Test("a link takes the selection as its text and selects the address")
  func link() {
    #expect(apply(.link, "see «docs» now") == "see [docs](«https://») now")
    #expect(apply(.link, "x «»") == "x [«»](https://)")
  }

  @Test("block formats toggle a marker on every selected line")
  func blocks() {
    #expect(apply(.heading2, "«Title»") == "«## Title»")
    #expect(apply(.heading2, "«## Title»") == "«Title»")
    #expect(apply(.heading1, "«## Title»") == "«# Title»")
    #expect(apply(.bulletList, "«one\ntwo»") == "«- one\n- two»")
    #expect(apply(.numberedList, "«one\n\ntwo»") == "«1. one\n\n2. two»")
    #expect(apply(.taskList, "«- one»") == "«- [ ] one»")
    #expect(apply(.bulletList, "«- [ ] one»") == "«- one»")
    #expect(apply(.quote, "«> a\n> b»") == "«a\nb»")
    #expect(apply(.paragraph, "«# a\n- b»") == "«a\nb»")
  }

  @Test("a caret keeps its place in the line's text")
  func caret() {
    #expect(apply(.heading1, "x\nab«»c\ny") == "x\n# ab«»c\ny")
    #expect(apply(.heading1, "# ab«»c") == "ab«»c")
  }

  @Test("a selection ending at the next line's start leaves that line alone")
  func trailingBreak() {
    #expect(apply(.quote, "«one\n»two") == "«> one»\ntwo")
  }
}
// swiftlint:enable legacy_objc_type
