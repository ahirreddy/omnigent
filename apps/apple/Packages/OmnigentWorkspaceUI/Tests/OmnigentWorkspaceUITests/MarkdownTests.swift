import Foundation
import OmnigentCoreFFI
import OmnigentPlatform
@testable import OmnigentWorkspaceUI
import Testing

// MARK: - Formatting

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

  @Test("editable blocks retain separators, tables, code fences, and Unicode offsets")
  func richBlocks() throws {
    let original =
      "\n# Note 🐚\n\n| Field | Value |\n|---|---|\n| A | B |\n\n~~~mermaid\nflowchart LR\nA --> B\n~~~\n\nEnd.\n"
    let document = MarkdownEditingDocument(original)
    #expect(document.source == original && document.blocks.count == 4)
    let candidate = document.blocks.first(where: \.isDiagram)
    let diagram = try #require(candidate)
    #expect(diagram.isCode && !diagram.startsInSource)
    #expect(MarkdownEditingDocument("~~~mermaid\n~~~").blocks.first?.startsInSource == true)
    diagram.source = diagram.source.replacingOccurrences(of: "A --> B", with: "B --> C")
    #expect(document.source == original.replacingOccurrences(of: "A --> B", with: "B --> C"))
    let match = try #require(document.matches("B -->").ordered.first)
    let selected = document.rangeInDocument(match.range, block: diagram)
    #expect((document.source as NSString).substring(with: selected) == "B -->")
    let comment = FileCommentLine(id: "c", line: 10, body: "Check", anchor: "B -->")
    #expect(document.selection(for: comment) == match)
  }

  @Test("find maps rendered phrases across emphasis, links, code, entities, and tables")
  func findRendered() throws {
    let unicodeDoc = MarkdownEditingDocument("🐚Beta BETa\n\n~~~mermaid\nbeTa\n~~~")
    let hits = unicodeDoc.matches(" beta ").ordered
    #expect(hits.map(\.range.location) == [2, 7, 11])
    #expect(unicodeDoc.matches("  \n").ordered.isEmpty)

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
    #expect(selected("&") == ["&amp;"] && selected("final. separate").isEmpty)
    #expect(document.matches("target").sourceBlocks == [0])
    let table = MarkdownEditingDocument("| **First** cell | Next |\n| --- | --- |")
    #expect(table.matches("first cell").ordered.count == 1)
    #expect(table.matches("cell next").ordered.isEmpty)
  }

  @Test("inline, link, cross-block, and block formats toggle markers and preserve carets")
  func formattingRules() {
    #expect(apply(.bold, "a «word» b") == "a **«word»** b")
    #expect(apply(.bold, "a **«word»** b") == "a «word» b")
    #expect(apply(.italic, "«x»") == "*«x»*")
    #expect(apply(.code, "run «ls»") == "run `«ls»`")
    #expect(apply(.strikethrough, "«»") == "~~«»~~")
    #expect(apply(.link, "see «docs» now") == "see [docs](«https://») now")

    let prose = "«# Heading\n\n🐚 one\n\n- two»"
    let boldProse = "«# **Heading**\n\n**🐚 one**\n\n- **two**»"
    #expect(apply(.bold, prose) == boldProse && apply(.bold, boldProse) == prose)

    #expect(apply(.heading2, "«Title»") == "«## Title»")
    #expect(apply(.heading2, "«## Title»") == "«Title»")
    #expect(apply(.bulletList, "«one\ntwo»") == "«- one\n- two»")
    #expect(apply(.numberedList, "«one\n\ntwo»") == "«1. one\n\n2. two»")
    #expect(apply(.taskList, "«- one»") == "«- [ ] one»")
    #expect(apply(.quote, "«one\n»two") == "«> one»\ntwo")
    #expect(apply(.paragraph, "«# a\n- b»") == "«a\nb»")
    #expect(apply(.heading1, "x\nab«»c\ny") == "x\n# ab«»c\ny")
  }
}
// swiftlint:enable legacy_objc_type

// MARK: - Outline & Clipboard

@Suite("Markdown outline and clipboard")
struct MarkdownOutlineAndClipboardTests {
  @Test("outline splits sections at headings outside fenced or indented code and preserves refs")
  func outline() {
    let file = """
      Intro with a [ref][docs] link.

      # Setup ##
      Install it.

      ```sh
      # not a heading
      ```

      ## Use **the** `cli`
      ####### seven marks is text
      ### [Links](https://example.com)

      [docs]: https://example.com/docs
      """
    let outline = MarkdownOutline(file)
    #expect(outline.headings.map(\.title) == ["Setup", "Use the cli", "Links"])
    #expect(outline.headings.map(\.level) == [1, 2, 3])
    #expect(outline.sections[1].text.contains("# not a heading"))
    #expect(outline.sections[1].text.hasSuffix("[docs]: https://example.com/docs"))
    #expect(MarkdownOutline("Just text.").headings.isEmpty)
  }

  @Test("clipboard preserves partial Markdown formatting and strips script tags in HTML")
  func clipboard() throws {
    let source = "🥝 **bold** and [docs](https://example.org)"
    func selected(_ text: String) throws -> NSRange {
      NSRange(try #require(source.range(of: text)), in: source)
    }
    #expect(MarkdownClipboard.selectedSource(source, range: try selected("old")) == "**old**")
    #expect(
      MarkdownClipboard.selectedSource(source, range: try selected("docs"))
        == "[docs](<https://example.org>)")
    let html = try #require(
      MarkdownClipboard.renderedHTML(
        "# Heading\n\n**bold**\n\n| a | b |\n|---|---|\n|1|2|\n\n<script>raw()</script>"))
    #expect(html.contains("<h1>Heading</h1>") && html.contains("<table>") && !html.contains("<script>"))
  }
}

// MARK: - Markdown Table

@MainActor
@Suite("Editing Markdown tables")
struct WorkspaceMarkdownTableTests {
  @Test("cell edits escape pipes and preserve Unicode offsets")
  func editSource() throws {
    let source = "\n| One  | Two |\n|:-----|----:|\n| 🐈  | `a\\|b` |\n\n"
    var table = try #require(MarkdownTableSource(source))
    let cell = MarkdownTableSource.Cell(row: 1, column: 1)
    #expect(String(source[try #require(Range(table.range(of: cell), in: source))]) == "`a\\|b`")
    table.set("**ok** | 値", at: cell)
    #expect(table.source == source.replacingOccurrences(of: "`a\\|b`", with: "**ok** \\| 値"))
    #expect(MarkdownTableSource(table.source)?.text(at: cell) == "**ok** \\| 値")
  }

  @Test("table insertion, alignment, and row/column moves preserve valid Markdown")
  func insertAlignAndMove() throws {
    let text = "前\n\nreplace me\n後"
    let range = NSRange(try #require(text.range(of: "replace me")), in: text)
    let change = try #require(
      MarkdownTableSource.insertion(rows: 3, columns: 2, into: text, at: range))
    let full = text.replacingCharacters(
      in: try #require(Range(change.range, in: text)), with: change.text)
    let document = MarkdownEditingDocument(full)
    #expect(document.blocks.count == 3 && document.blocks[1].isTable)
    #expect(MarkdownTableSource.insertion(rows: 0, columns: 1, into: "", at: range) == nil)

    var padded = try #require(MarkdownTableSource("| A | B |\n| --- |   -----  |"))
    padded.align(column: 1, to: .center)
    #expect(padded.source.hasSuffix("| --- |   :-----:  |"))
    padded.align(column: 1, to: .right)
    #expect(padded.alignment(of: 1) == .right && padded.source.hasSuffix("| --- |   -----:  |"))
    padded.align(column: 1, to: nil)
    #expect(padded.alignment(of: 1) == nil)

    var table = try #require(MarkdownTableSource("A | B\n:--- | ---:\nα | β\none"))
    table.move(.column, from: 0, to: 1)
    #expect(table.rows.map { $0.text(0) } == ["B", "β", ""] && table.delimiter.text(0) == "---:")
    table.insert(.row, at: 1)
    table.set("two", at: .init(row: 1, column: 0))
    table.move(.row, from: 1, to: 3)
    #expect(table.rows[3].text(0) == "two")
    table.remove(.column, at: 1)
    #expect(MarkdownTableSource(table.source)?.width == 1)
  }

  @Test("table edits integrate with undo, redo, save, and CRLF line endings")
  func history() async throws {
    let text = "| A | B |\n|---|---|\n| 1 | 2 |"
    let doc = MarkdownEditingDocument(text)
    let block = try #require(doc.blocks.first)
    var table = try #require(MarkdownTableSource(block.source))
    var writes: [String] = []
    let editor = FileEditor(
      path: "table.md", text: text.replacingOccurrences(of: "\n", with: "\r\n"), lineEnding: .crlf
    ) { new, _ in
      writes.append(new)
      return .saved
    }
    editor.autosaveDelay = nil
    let undo = UndoManager()
    undo.groupsByEvent = false
    undo.beginUndoGrouping()
    table.set("3", at: .init(row: 1, column: 1))
    block.source = table.source
    editor.textEdited { doc.source }
    doc.rememberTableChange(from: text, editor: editor, undo: undo)
    undo.endUndoGrouping()
    #expect(editor.isDirty && editor.text.hasSuffix("3 |"))
    undo.undo()
    #expect(doc.source == text && !editor.isDirty)
    undo.redo()
    #expect(doc.source == table.source)
    await editor.save()
    #expect(writes == [table.source.replacingOccurrences(of: "\n", with: "\r\n")])
  }
}
